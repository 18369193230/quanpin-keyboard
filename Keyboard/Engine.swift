import Darwin
import Foundation

/// One cloud dictionary in the catalog hosted at jtcdm.xyz/shuangpin/.
/// The app package ships without any dictionary; dictionaries are imported
/// on demand and can be maintained server-side without an app update.
struct CloudDictionary: Codable {
    let id: String
    let name: String
    let version: String
    let url: String
    let sha256: String
    let bytes: Int
    let entries: Int
    let description: String?
    /// nil/"base" = standalone dictionary DB; "addon" = small patch
    /// package merged into the active base dictionary (hot update);
    /// "poetry" = poetry_lines.txt next-line pack, stored as-is in
    /// the shared dicts/ and mmap-read by PoetryLines;
    /// "enwords" = en_words.txt English list, stored as-is in the
    /// shared dicts/ and mmap-read by EnglishWordList (bundled
    /// list is the pre-download fallback).
    /// "rime-base"/"rime-pack"/"rime-grammar" = librime
    /// packs (ENGINE-DESIGN §4), tar bundles installed
    /// by RimePackManager into dicts/rime/; older
    /// builds see them as unknown kind and ignore them.
    let kind: String?
    var isAddon: Bool { kind == "addon" }
    var isPoetry: Bool { kind == "poetry" }
    var isEnWords: Bool { kind == "enwords" }
    var isBase: Bool { kind == nil || kind == "base" }
    var isRime: Bool {
        kind == "rime-base" || kind == "rime-pack"
            || kind == "rime-grammar"
    }
    /// Manifest-driven packs: a new pack of a known
    /// kind needs only a manifest entry, no app
    /// update. An unknown kind (future pack type)
    /// is ignored safely instead of falling through
    /// to the base-DB importer.
    var isKnownKind: Bool {
        isPoetry || isEnWords || isRime
    }
    /// rime-grammar only: base version the .gram binds to.
    var requiresBaseVersion: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, version, url, sha256, bytes
        case entries, description, kind
        case requiresBaseVersion = "requires_base_version"
    }
}

private struct DictionaryCatalog: Codable {
    let dictionaries: [CloudDictionary]
}

extension CloudDictionary {
    /// Decode a manifest, dropping unknown-kind packs.
    /// Legacy base/addon kinds decode but are not
    /// known to this build: the librime packs replace
    /// them, and a manifest still listing them must
    /// not offer or import them.
    static func decodeCatalog(
        _ data: Data
    ) -> [CloudDictionary]? {
        guard let catalog = try? JSONDecoder()
            .decode(DictionaryCatalog.self, from: data)
        else { return nil }
        return catalog.dictionaries.filter(\.isKnownKind)
    }

    /// Packs needing import, in install order: rime
    /// bases first (both required, mode switch must
    /// not wait on a download), rime pack, grammar
    /// last; poetry/enwords alongside. One pure
    /// selection for the app page and the keyboard
    /// gear panel.
    static func pendingPacks(
        catalog: [CloudDictionary],
        hasBase: Bool,
        importedVersion: (CloudDictionary) -> String?
    ) -> [CloudDictionary] {
        let known = catalog.filter(\.isKnownKind)
        func rank(_ d: CloudDictionary) -> Int {
            switch d.kind {
            case "rime-base": return 0
            case "rime-pack": return 1
            case "rime-grammar": return 3
            default: return 2
            }
        }
        return known
            .filter { importedVersion($0) != $0.version }
            .sorted {
                (rank($0), $0.id) < (rank($1), $1.id)
            }
    }
}

final class Engine {
    static let shared = Engine()
    /// Learning/catalog/association substrate: the
    /// candidate engine is the librime fork behind
    /// RimeBridge; what lives here is the retained
    /// asset set (ENGINE-DESIGN §3/§5) -- manifest
    /// catalog + pack import, learning tables
    /// (codeCounts/userPhrases/userCounts/bigrams/
    /// contextCounts, pin judgement reads these),
    /// learned-bigram association.
    typealias DictionaryProgress =
        (_ fraction: Double, _ received: Int64,
         _ total: Int64) -> Void
    private enum LearningTable: Hashable {
        case userCounts, codeCounts, codeCountTimes
        case lastLearned, userPhrases, userPhraseTimes
        case bigrams, contextCounts, contextCountTimes
    }
    private var dirtyTables: Set<LearningTable> = []
    private var userCounts: [String: Int] = [:] {
        didSet { dirtyTables.insert(.userCounts) }
    }
    /// Picks keyed by the code they were chosen under.
    /// Legacy userCounts is word-only and is applied on the exact
    /// lane only, so old learning is kept but cannot cross readings
    /// into beam.
    private var codeCounts: [String: [String: Int]] = [:] {
        didSet { dirtyTables.insert(.codeCounts) }
    }
    /// Last pick time per code-counted word (code -> word -> epoch),
    /// in its own file so user_code_counts.json keeps its shape:
    /// counts recorded before this existed have no time and decay
    /// at the middle factor, like legacy phrases.
    private var codeCountTimes: [String: [String: Double]] = [:] {
        didSet { dirtyTables.insert(.codeCountTimes) }
    }
    private var lastLearned: [String: Double] = [:] {
        didSet { dirtyTables.insert(.lastLearned) }
    }
    /// Candidate search runs off the main thread. This lock is the
    /// thread boundary: every public method that touches db, caches
    /// or learning state takes it. Internal helpers assume it is held.
    private let accessLock = NSLock()
    private let substrateLock = NSLock()
    private var substrateReadyValue = false
    var substrateReady: Bool {
        substrateLock.lock()
        defer { substrateLock.unlock() }
        return substrateReadyValue
    }
    private func markSubstrateReady(
        _ ready: Bool = true
    ) {
        substrateLock.lock()
        substrateReadyValue = ready
        substrateLock.unlock()
    }
    /// Phrases the user actually picked for an exact code
    /// (code -> text -> count). A picked sentence like 午安安 for
    /// wuanan is not a dictionary entry: learn() recorded the whole
    /// text, but no query ever boosted that whole text (beam rows
    /// are its constituent words), so picking it three times
    /// changed nothing. Remembering code -> picked text and
    /// injecting it for that code is what makes it stick.
    private var userPhrases: [String: [String: Int]] = [:] {
        didSet { dirtyTables.insert(.userPhrases) }
    }
    /// Last pick time per learned phrase (code -> text -> epoch),
    /// kept in its own file so user_phrases.json keeps its original
    /// [String: [String: Int]] shape: installs from before this
    /// existed simply have no times file, their phrases decode
    /// exactly as before and rank as oldest (time 0) at the
    /// middle decay factor, so a new pick outranks an equal-count
    /// legacy phrase but not a well-established one. Without times,
    /// one accidental pick pinned its text first forever and ties
    /// broke by dictionary iteration order.
    private var userPhraseTimes: [String: [String: Double]] = [:] {
        didSet { dirtyTables.insert(.userPhraseTimes) }
    }
    /// Learned word-pair counts (previous -> next -> count).
    /// A JSON file in the learning directory like every
    /// other table; it used to live in the shared suite,
    /// where CFPreferences kept a second resident copy of
    /// the nested dictionary and every persist (and every
    /// unrelated suite write, e.g. a settings slider)
    /// re-serialized it.
    private var bigrams: [String: [String: Int]] = [:] {
        didSet { dirtyTables.insert(.bigrams) }
    }
    /// Picks keyed by context as well as code:
    /// context -> code -> word -> count, where the context
    /// is the last two characters of the word committed
    /// before the pick (see contextKey). codeCounts alone
    /// cannot tell 学校 after 去 from 学校 after 在, and
    /// bigrams know the pair but not the code the user
    /// typed, so neither can re-rank the exact lane for a
    /// repeated phrase. Two characters, not the whole
    /// previous word: a picked beam sentence is a whole
    /// clause that never repeats verbatim as a previous
    /// word, while its last two characters still identify
    /// the spot. Bounded like the other tables (5000 leaf
    /// entries, pruned to 4000 by recency in
    /// learnContextUnlocked), so resident size stays in
    /// the same class as codeCounts' 4000-pair cap.
    private var contextCounts:
        [String: [String: [String: Int]]] = [:] {
        didSet { dirtyTables.insert(.contextCounts) }
    }
    /// Last pick time per context-counted word, in its own
    /// file like codeCountTimes, so the boost decays on
    /// the same 7/30-day brackets as codeBoost.
    private var contextCountTimes:
        [String: [String: [String: Double]]] = [:] {
        didSet { dirtyTables.insert(.contextCountTimes) }
    }
    private let userCountsURL: URL
    private let bigramCountsURL: URL
    private let lastLearnedURL: URL
    private let codeCountsURL: URL
    private let codeCountTimesURL: URL
    private let userPhrasesURL: URL
    private let userPhraseTimesURL: URL
    private let contextCountsURL: URL
    private let contextCountTimesURL: URL
    private let dictsURL: URL

    static let catalogURL = URL(string: "https://jtcdm.xyz/shuangpin/manifest.json")!

    private let snapshotLock = NSLock()
    private var snapshotHasDictionary = false
    private var snapshotGeneration = 0
    /// Rime dictionary presence, published for
    /// lock-free readers (strip path): both schema
    /// yamls + both table bins in dicts/rime/.
    static func rimeDictionaryPresent() -> Bool {
        let rime = SharedContainer.dictsDirectory()
            .appendingPathComponent("rime")
        let fm = FileManager.default
        for name in ["wanxiang_quanpin.schema.yaml",
                     "wanxiang_ziranma.schema.yaml",
                     "build/wanxiang_qp.table.bin",
                     "build/wanxiang_sp.table.bin"] {
            if !fm.fileExists(
                atPath: rime.appendingPathComponent(name)
                    .path) {
                return false
            }
        }
        return true
    }

    private func publishDictionarySnapshot() {
        snapshotLock.lock()
        snapshotHasDictionary =
            Self.rimeDictionaryPresent()
        snapshotGeneration = dictionaryGenerationValue
        snapshotLock.unlock()
    }

    var hasDictionary: Bool {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return snapshotHasDictionary
    }

    private var dictionaryGenerationValue = 0
    var dictionaryGeneration: Int {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return snapshotGeneration
    }

    /// The host app installs packs into the shared
    /// container while this process runs; on keyboard
    /// appear, compare recorded versions and report
    /// a change so the controller redeploys the rime
    /// engine and recomputes. Cheap suite read when
    /// nothing changed; never per-key.
    @discardableResult
    func reloadIfDictionaryChanged() -> Bool {
        let current = Self.dictionaryStateSnapshot()
        accessLock.lock()
        defer { accessLock.unlock() }
        guard current != loadedDictionaryState else {
            publishDictionarySnapshot()
            return false
        }
        loadedDictionaryState = current
        dictionaryGenerationValue &+= 1
        publishDictionarySnapshot()
        return true
    }

    private var loadedDictionaryState: String

    private static func dictionaryStateSnapshot() -> String {
        let versions = Self.recordedDictVersions()
        return versions.keys.sorted()
            .map { $0 + "=" + (versions[$0] ?? "") }
            .joined(separator: "|")
    }

    private static func loadMigratedTable<T: Codable>(
        _ type: T.Type, url: URL, legacyKey: String
    ) -> (value: T?, needsPersist: Bool) {
        func clearLegacyKeys() {
            Settings.defaults.removeObject(forKey: legacyKey)
            if SharedContainer.isKeyboardProcess {
                UserDefaults.standard.removeObject(
                    forKey: legacyKey)
            }
        }
        if let decoded = LearningStore.load(T.self, url: url) {
            // File is authoritative; a leftover suite copy
            // is stale double residency, drop it.
            if Settings.defaults.object(forKey: legacyKey) != nil {
                clearLegacyKeys()
            }
            return (decoded, false)
        }
        guard let legacy = Settings.defaults.dictionary(
            forKey: legacyKey) as? T else {
            return (nil, false)
        }
        if LearningStore.write(legacy, url: url) {
            clearLegacyKeys()
            return (legacy, false)
        }
        return (legacy, true)
    }

    private init() {
        // One-time copy of pre-shared-suite state keys from
        // this process's standard defaults (keyboard only
        // has them; in the app this is a no-op).
        Settings.migrateIfNeeded()
        // Dictionary and learning files live in the App
        // Group shared container; SharedContainer resolves
        // to the legacy keyboard-private directory for the
        // first launch while the background copy runs, and
        // to legacy permanently if the group is unavailable.
        let learning = SharedContainer.learningDirectory()
        userCountsURL = learning.appendingPathComponent("user_counts.json")
        bigramCountsURL = learning.appendingPathComponent(
            "bigram_counts.json")
        lastLearnedURL = learning.appendingPathComponent(
            "user_last_learned.json")
        codeCountsURL = learning.appendingPathComponent("user_code_counts.json")
        codeCountTimesURL = learning.appendingPathComponent(
            "user_code_count_times.json")
        userPhrasesURL = learning.appendingPathComponent("user_phrases.json")
        userPhraseTimesURL = learning.appendingPathComponent(
            "user_phrase_times.json")
        contextCountsURL = learning.appendingPathComponent(
            "user_context_counts.json")
        contextCountTimesURL = learning.appendingPathComponent(
            "user_context_count_times.json")
        dictsURL = SharedContainer.dictsDirectory()
        loadedDictionaryState = Self.dictionaryStateSnapshot()
        userCounts = LearningStore.loadGuarded(
            [String: Int].self, url: userCountsURL) ?? [:]
        codeCounts = LearningStore.loadGuarded(
            [String: [String: Int]].self,
            url: codeCountsURL) ?? [:]
        codeCountTimes = LearningStore.loadGuarded(
            [String: [String: Double]].self,
            url: codeCountTimesURL) ?? [:]
        userPhrases = LearningStore.loadGuarded(
            [String: [String: Int]].self,
            url: userPhrasesURL) ?? [:]
        userPhraseTimes = LearningStore.loadGuarded(
            [String: [String: Double]].self,
            url: userPhraseTimesURL) ?? [:]
        // Context learning: installs from before this
        // table simply have no files, which decode as
        // empty; the first context pick creates them.
        contextCounts = LearningStore.loadGuarded(
            [String: [String: [String: Int]]].self,
            url: contextCountsURL) ?? [:]
        contextCountTimes = LearningStore.loadGuarded(
            [String: [String: [String: Double]]].self,
            url: contextCountTimesURL) ?? [:]
        // Cached in memory: userBoost runs per candidate row per
        // keystroke, reading UserDefaults there was a typing lag
        // source. Both tables are JSON files now; first launch
        // migrates them out of the shared suite (see
        // loadMigratedTable) so CFPreferences stops keeping a
        // second resident copy and re-serializing them on
        // every suite write.
        let learnedLoad = Self.loadMigratedTable(
            [String: Double].self, url: lastLearnedURL,
            legacyKey: "user_last_learned")
        lastLearned = learnedLoad.value ?? [:]
        if learnedLoad.needsPersist {
            dirtyTables.insert(.lastLearned)
        }
        let bigramLoad = Self.loadMigratedTable(
            [String: [String: Int]].self, url: bigramCountsURL,
            legacyKey: "bigram_counts")
        bigrams = bigramLoad.value ?? [:]
        // Old single-key writes keyed whole sentences;
        // fold them into tail rows once (max = idempotent).
        var foldSrc = 0, foldNewKey = 0, foldNewLeaf = 0
        for (prev, row) in bigrams where prev.count > 2 {
            foldSrc += 1
            let tail = String(prev.suffix(2))
            if bigrams[tail] == nil { foldNewKey += 1 }
            for (next, count) in row {
                let key = next.count > 4
                    ? String(next.prefix(4)) : next
                if count > (bigrams[tail]?[key] ?? 0) {
                    if bigrams[tail]?[key] == nil {
                        foldNewLeaf += 1
                    }
                    bigrams[tail, default: [:]][key] = count
                }
            }
        }
        PerfLog.recordCounters([
            ("bgKeysAfterFold", bigrams.count),
            ("bgFoldSrc", foldSrc),
            ("bgFoldNewKey", foldNewKey),
            ("bgFoldNewLeaf", foldNewLeaf)])
        if bigramLoad.needsPersist || foldNewLeaf > 0 {
            dirtyTables.insert(.bigrams)
        }
        // No dictionary substrate build any more:
        // learning tables are decoded above, the rime
        // engine mmaps its tables on first query.
        markSubstrateReady()
        publishDictionarySnapshot()
    }

    // MARK: - Cloud dictionary import

    static func recordedDictVersions() -> [String: String] {
        Settings.defaults
            .dictionary(forKey: "dict_versions")
            as? [String: String] ?? [:]
    }

    func recordDictVersions(_ updates: [String: String]) {
        var versions = Self.recordedDictVersions()
        for (key, value) in updates { versions[key] = value }
        Settings.defaults.set(versions, forKey: "dict_versions")
    }

    /// Installed version per pack kind: rime packs
    /// check their files, text packs their payload.
    func importedVersion(_ dictionary: CloudDictionary) -> String? {
        if dictionary.isRime {
            return RimePackManager.shared
                .installedVersion(id: dictionary.id)
        }
        if dictionary.isPoetry || dictionary.isEnWords {
            let versions = Self.recordedDictVersions()
            let packURL = dictionary.isPoetry
                ? PoetryLines.sharedURL
                : EnglishWordList.sharedURL
            guard FileManager.default.fileExists(
                    atPath: packURL.path)
            else { return nil }
            return versions[dictionary.id]
        }
        return nil
    }

    /// Pin judgement (ENGINE-DESIGN §5): picks under
    /// this exact code in the retained learning
    /// tables, not the rime userdb. >= 3 hard-pins.
    func pinCount(code: String, text: String) -> Int {
        accessLock.lock()
        defer { accessLock.unlock() }
        return max(codeCounts[code]?[text] ?? 0,
                   userPhrases[code]?[text] ?? 0)
    }

    private func downloadWithProgress(
        request: URLRequest, expectedBytes: Int64,
        progress: DictionaryProgress?,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        DictionaryDownloader.shared.download(
            request: request, expectedBytes: expectedBytes,
            progress: progress, completion: completion)
    }

    func pauseDictionaryDownload() {
        DictionaryDownloader.shared.pauseActive()
    }

    func resumeDictionaryDownload() {
        DictionaryDownloader.shared.resumeActive()
    }

    var dictionaryDownloadPaused: Bool {
        DictionaryDownloader.shared.isPaused
    }

    func pendingDownloadInfo()
        -> (received: Int64, total: Int64, paused: Bool)? {
        DictionaryDownloader.shared.pendingInfo()
    }

    func pendingDownloadInfos()
        -> [(url: String, received: Int64, total: Int64,
             paused: Bool)] {
        DictionaryDownloader.shared.pendingInfos()
    }

    /// UI observer for download progress, including
    /// chains this process did not start (reattached
    /// after a kill). Main queue.
    var dictionaryProgressHandler: DictionaryProgress? {
        didSet {
            DictionaryDownloader.shared.onProgress =
                dictionaryProgressHandler
        }
    }

    /// App launch / background-session wake: reattach to
    /// system-kept chunk tasks, restart chains that died
    /// with the app, then re-run the persisted pending
    /// import -- whether its payload already finished
    /// (cache hit) or is still downloading (download()
    /// dedupes onto the reattached chain). The user
    /// never has to tap 更新词库 again after a kill.
    func resumeBackgroundDownloads() {
        DictionaryDownloader.shared.onOrphanedFinish =
            { [weak self] in
                self?.resumePendingImport()
            }
        DictionaryDownloader.shared.reattach {
            [weak self] in
            self?.resumePendingImport()
        }
    }

    private var pendingImportURL: URL {
        dictsURL.appendingPathComponent(
            "pending-import.json")
    }

    private func resumePendingImport() {
        guard !SharedContainer.isKeyboardProcess,
              let data = try? Data(
                contentsOf: pendingImportURL),
              let dictionary = try? JSONDecoder().decode(
                CloudDictionary.self, from: data),
              let url = URL(string: dictionary.url),
              DictionaryDownloader.shared
                  .hasCachedPayload(for: url)
                  || DictionaryDownloader.shared
                      .pendingInfo() != nil
        else { return }
        // A user-paused download stays paused: the chain
        // is not running and import would restart it
        // against the user's explicit pause. The UI
        // restores the paused progress and its 继续 button
        // drives resumeDictionaryDownload, after which
        // the orphan finish re-runs this import.
        if DictionaryDownloader.shared.isPaused,
           !DictionaryDownloader.shared
               .hasCachedPayload(for: url) {
            return
        }
        importDictionary(
            dictionary,
            progress: dictionaryProgressHandler
        ) { _ in }
    }

    /// Last good manifest, persisted so the pack page
    /// still lists installed packs offline instead of
    /// going blank when the catalog fetch fails.
    private var catalogCacheURL: URL {
        dictsURL.appendingPathComponent(
            "catalog-cache.json")
    }

    func cachedCatalog() -> [CloudDictionary] {
        guard let data = try? Data(
            contentsOf: catalogCacheURL),
              let catalog = CloudDictionary
                .decodeCatalog(data)
        else { return [] }
        return catalog
    }

    func fetchCatalog(completion: @escaping (Result<[CloudDictionary], Error>) -> Void) {
        var request = URLRequest(url: Self.catalogURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            DispatchQueue.main.async {
                if let data,
                   let catalog = CloudDictionary
                       .decodeCatalog(data) {
                    if let self {
                        try? FileManager.default
                            .createDirectory(
                                at: self.dictsURL,
                                withIntermediateDirectories: true)
                        try? data.write(
                            to: self.catalogCacheURL,
                            options: .atomic)
                    }
                    completion(.success(catalog))
                    return
                }
                let cached = self?.cachedCatalog() ?? []
                if !cached.isEmpty {
                    completion(.success(cached))
                } else if let error {
                    completion(.failure(error))
                } else {
                    completion(.failure(EngineError.badCatalog))
                }
            }
        }.resume()
    }

    /// Download (or reuse) a dictionary, verify it, and make it active.
    private var importInProgress = false

    func importDictionary(_ dictionary: CloudDictionary,
                          progress: DictionaryProgress? = nil,
                          completion: @escaping (Result<Void, Error>) -> Void) {
        // One import at a time: concurrent imports replace the same DB
        // file and close each other's handles.
        accessLock.lock()
        let busy = importInProgress
        if !busy { importInProgress = true }
        accessLock.unlock()
        guard !busy else {
            DispatchQueue.main.async {
                completion(.failure(EngineError.importBusy))
            }
            return
        }
        if !SharedContainer.isKeyboardProcess,
           let data = try? JSONEncoder().encode(dictionary) {
            try? FileManager.default.createDirectory(
                at: dictsURL, withIntermediateDirectories: true)
            try? data.write(to: pendingImportURL,
                            options: .atomic)
        }
        let completion: (Result<Void, Error>) -> Void = { [weak self] result in
            if let self {
                self.accessLock.lock()
                self.importInProgress = false
                self.accessLock.unlock()
                // Import settled (success or failure): the
                // persisted job must not re-run on launch.
                // A paused download never reaches here --
                // its completion stays pending until resume.
                try? FileManager.default.removeItem(
                    at: self.pendingImportURL)
            }
            completion(result)
        }
        guard dictionary.isKnownKind else {
            DispatchQueue.main.async {
                completion(.failure(EngineError.badCatalog))
            }
            return
        }
        if dictionary.isRime {
            // Tar bundle install + local prism compile
            // (hook set by the bridge; nil defers to
            // the next deploy). Same progress channel
            // and dict_versions record as legacy packs.
            let entry = RimePackEntry(
                id: dictionary.id, name: dictionary.name,
                version: dictionary.version,
                url: dictionary.url,
                sha256: dictionary.sha256,
                bytes: dictionary.bytes,
                entries: dictionary.entries,
                description: dictionary.description,
                kind: dictionary.kind,
                requiresBaseVersion:
                    dictionary.requiresBaseVersion)
            _ = RimeBridge.shared  // compilePrism hook
            RimePackManager.shared.install(
                entry, progress: progress,
                completion: completion)
            return
        }
        if dictionary.isPoetry {
            importPoetry(dictionary, progress: progress,
                         completion: completion)
            return
        }
        if dictionary.isEnWords {
            importEnWords(dictionary, progress: progress,
                          completion: completion)
            return
        }
        // Legacy base/addon kinds are not known to
        // this build (isKnownKind gate above); rime,
        // poetry and enwords are the whole catalog.
        DispatchQueue.main.async {
            completion(.failure(EngineError.badCatalog))
        }
    }

    /// Text packs (poetry, English word list): one
    /// channel for both -- catalog entry, progress
    /// download, SHA-256, format validation, atomic
    /// swap of the verbatim payload in shared dicts/,
    /// dict_versions record. No DB merge, no base
    /// dictionary required; a bad pack never replaces
    /// the working file. The packs differ only in
    /// destination, validator and reload, passed in by
    /// the two thin wrappers below (these used to be
    /// two copy-pasted ~90-line importers).
    ///
    /// Poetry additionally builds its sparse index in
    /// the same streaming pass that validates
    /// (PoetryLines.buildIndex: the old Data.split
    /// validation built 2.66M slices and pinned arena
    /// segments) and swaps pack then index -- a stale
    /// index is rejected by PoetryLines' header/mtime
    /// check and healed. That is the `sidecar`.
    private struct TextPackSidecar {
        let stagingName: String
        let destination: URL
        /// Validate payload at $0, writing sidecar to $1.
        let build: (URL, URL) -> Bool
    }

    private func importTextPack(
        _ dictionary: CloudDictionary,
        retried: Bool = false,
        destination: URL, stagingName: String,
        allocStep: String,
        validate: @escaping (URL) -> Bool,
        sidecar: TextPackSidecar? = nil,
        reload: @escaping () -> Void,
        progress: DictionaryProgress?,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        let finish: (Result<Void, Error>) -> Void = { result in
            DispatchQueue.main.async { completion(result) }
        }
        if importedVersion(dictionary) == dictionary.version {
            finish(.success(()))
            return
        }
        guard let url = URL(string: dictionary.url) else {
            finish(.failure(EngineError.badCatalog))
            return
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 60
        downloadWithProgress(
            request: request,
            expectedBytes: Int64(dictionary.bytes),
            progress: progress
        ) { [weak self] result in
            guard let self else { return }
            let tempURL: URL
            switch result {
            case .failure(let error):
                finish(.failure(error))
                return
            case .success(let url):
                tempURL = url
            }
            defer { try? FileManager.default.removeItem(at: tempURL) }
            try? FileManager.default.createDirectory(
                at: self.dictsURL,
                withIntermediateDirectories: true)
            let sidecarStaging = sidecar.map {
                self.dictsURL.appendingPathComponent(
                    $0.stagingName)
            }
            let valid = Self.sha256(of: tempURL)
                    == dictionary.sha256.lowercased()
                && (sidecar.map {
                        $0.build(tempURL, sidecarStaging!)
                    } ?? validate(tempURL))
            guard valid else {
                if let sidecarStaging {
                    try? FileManager.default.removeItem(
                        at: sidecarStaging)
                }
                // Verification failure: discard every
                // persisted byte and re-download clean
                // once, instead of leaving the user to
                // retry into the same corrupt state.
                if !retried {
                    DictionaryDownloader.shared
                        .discard(for: url)
                    self.importTextPack(
                        dictionary, retried: true,
                        destination: destination,
                        stagingName: stagingName,
                        allocStep: allocStep,
                        validate: validate,
                        sidecar: sidecar, reload: reload,
                        progress: progress,
                        completion: completion)
                } else {
                    finish(.failure(
                        EngineError.badDictionary))
                }
                return
            }
            do {
                let staging = self.dictsURL
                    .appendingPathComponent(stagingName)
                try? FileManager.default.removeItem(at: staging)
                try FileManager.default.copyItem(
                    at: tempURL, to: staging)
                // Atomic replace: the keyboard mmap either
                // sees the whole old pack or the whole new
                // one.
                try PackageInstall.atomicReplace(
                    staging: staging, destination: destination)
                if let sidecar, let sidecarStaging {
                    try PackageInstall.atomicReplace(
                        staging: sidecarStaging,
                        destination: sidecar.destination)
                }
            } catch {
                finish(.failure(error))
                return
            }
            self.recordDictVersions(
                [dictionary.id: dictionary.version])
            reload()
            PerfLog.recordAllocStep(allocStep)
            ArenaRelief.boundary()
            finish(.success(()))
        }
    }

    private func importPoetry(
        _ dictionary: CloudDictionary,
        progress: DictionaryProgress? = nil,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        importTextPack(
            dictionary,
            destination: PoetryLines.sharedURL,
            stagingName: "poetry_lines.staging.txt",
            allocStep: "poetryImport",
            validate: { _ in true },
            sidecar: TextPackSidecar(
                stagingName: "poetry_lines.txt.idx.staging",
                destination: PoetryLines.indexURL(
                    for: PoetryLines.sharedURL),
                build: { PoetryLines.buildIndex(
                    from: $0, to: $1) }),
            reload: { PoetryLines.reloadIfChanged() },
            progress: progress, completion: completion)
    }

    private func importEnWords(
        _ dictionary: CloudDictionary,
        progress: DictionaryProgress? = nil,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        importTextPack(
            dictionary,
            destination: EnglishWordList.sharedURL,
            stagingName: "en_words.staging.txt",
            allocStep: "enwordsImport",
            validate: { Self.isValidEnWordsPack(at: $0) },
            reload: { EnglishWordList.reloadIfChanged() },
            progress: progress, completion: completion)
    }

    /// ASCII-letter lines strictly increasing by lowercase,
    /// at least one line. Streaming scan in EnglishWordList.
    static func isValidEnWordsPack(at url: URL) -> Bool {
        EnglishWordList.validatePack(at: url)
    }

    /// anchor<TAB>next per line, anchors non-decreasing in
    /// UTF-8 byte order, at least one line. Anything else is
    /// not a poetry pack (wrong file, truncated download).
    /// Streaming scan in PoetryLines (256KB chunks, one
    /// capped anchor buffer): validating the 106MB full
    /// pack must not allocate per line.
    static func isValidPoetryPack(at url: URL) -> Bool {
        PoetryLines.validatePack(at: url)
    }

    private static func sha256(of data: Data) -> String {
        PackageInstall.sha256Hex(of: data)
    }

    private static func sha256(of fileURL: URL) -> String? {
        try? PackageInstall.sha256Hex(ofFileAt: fileURL)
    }


    enum EngineError: LocalizedError {
        case badCatalog
        case badDictionary
        case noBaseDictionary
        case importBusy

        var errorDescription: String? {
            switch self {
            case .badCatalog: return "词库目录读取失败"
            case .badDictionary: return "词库文件校验失败"
            case .noBaseDictionary: return "请先导入基础词库"
            case .importBusy: return "正在导入词库，请稍候"
            }
        }
    }


    // MARK: - Cache registry

    /// Memo caches, registered once; reclaim walks
    /// the registry. Under accessLock.
    private lazy var cacheRegistry: CacheRegistry = {
        let registry = CacheRegistry()
        registry.register("assoc", owner: self, \.assocCache) { event, engine in
            switch event {
            case .bigram(let previous):
                engine.assocCache.removeAll(whereKey: {
                    $0 == previous
                        || $0.suffix(2) == previous
                })
            case .prune:
                engine.assocCache.removeAll()
            case .code, .phrase, .context, .learnedKeys:
                break
            }
        }
        return registry
    }()

    func clearCaches() {
        accessLock.lock()
        defer { accessLock.unlock() }
        cacheRegistry.clearAll()
    }

    func trimCaches() {
        accessLock.lock()
        defer { accessLock.unlock() }
        cacheRegistry.trimAll()
    }

    func cacheStats() -> String {
        accessLock.lock()
        defer { accessLock.unlock() }
        return "caches: " + cacheRegistry.statsLine()
            + " bigram \(bigrams.count)/"
            + "\(bigrams.values.reduce(0) { $0 + $1.count })"
            + " learn \(userCounts.count)+\(codeCounts.count)"
            + "+\(userPhrases.count)"
            + " ctx \(contextCounts.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } })"
            + " learnLeaf \(codeCounts.values.reduce(0) { $0 + $1.count })"
            + "+\(userPhrases.values.reduce(0) { $0 + $1.count })"
            + " lastLearned \(lastLearned.count)"
    }

    /// Learned phrases for an exact code, best first
    /// (merged-engine adapter: personal phrases and
    /// learned mixed picks surface over the quanpin
    /// ranking, which cannot invent them).
    func learnedPhrases(
        for code: String
    ) -> [(text: String, effective: Double)] {
        accessLock.lock()
        defer { accessLock.unlock() }
        boostNow = Date().timeIntervalSince1970
        return rankedPhrases(for: code).map {
            (text: $0.text, effective: $0.effective)
        }
    }

    /// Learned phrases for `code`, best first. Ranking is decayed
    /// count (same 7d / 30d age brackets as userBoost), then most
    /// recently picked, then text so the order is deterministic.
    /// One accidental pick (count 1, fresh) is therefore pushed
    /// back below the intended text by a single correct pick:
    /// counts tie and recency decides. Legacy phrases with no
    /// recorded time count as epoch 0 for recency and take the
    /// middle decay factor (their age is unknown, not infinite),
    /// keeping their relative count order among themselves.
    private func rankedPhrases(
        for code: String
    ) -> [(text: String, effective: Double, lastPicked: Double)] {
        guard let phrases = userPhrases[code] else { return [] }
        let times = userPhraseTimes[code] ?? [:]
        return phrases.map { text, count in
            let last = times[text] ?? 0
            let ageDays = (boostNow - last) / 86400
            let factor = last == 0 ? 0.6
                : (ageDays < 7 ? 1.0 : (ageDays < 30 ? 0.6 : 0.3))
            return (text: text,
                    effective: Double(count) * factor,
                    lastPicked: last)
        }.sorted {
            if $0.effective != $1.effective {
                return $0.effective > $1.effective
            }
            if $0.lastPicked != $1.lastPicked {
                return $0.lastPicked > $1.lastPicked
            }
            return $0.text < $1.text
        }
    }

    /// Association admission gate for cloud/LLM
    /// words: a real dictionary word (reverse lookup
    /// resolves a reading) passes at the floor.
    /// The old frequency-lane score died with the
    /// SQLite dictionary; existence is the evidence
    /// the rime table can give.
    func dictionaryWordScore(_ word: String) -> Int {
        RimeBridge.shared.resolveReading(
            word: word, toneless: nil) != nil
            ? EngineConstants.associationFloor : 0
    }

    func learnBigram(previous: String, next: String) {
        accessLock.lock()
        defer { accessLock.unlock() }
        learnBigramUnlocked(previous: previous, next: next)
    }

    static func mergedBigramRow(
        _ bigrams: [String: [String: Int]],
        after word: String
    ) -> [String: Int] {
        var merged = bigrams[word] ?? [:]
        let tail = String(word.suffix(2))
        if tail != word, let row = bigrams[tail] {
            for (next, count) in row
            where count > (merged[next] ?? 0) {
                merged[next] = count
            }
        }
        return merged
    }

    static func tieredLearned(
        _ row: [String: Int]
    ) -> (strong: [String], weak: [String]) {
        let sorted = row.sorted {
            if $0.value != $1.value {
                return $0.value > $1.value
            }
            return $0.key < $1.key
        }
        return (sorted.filter { $0.value >= 2 }
                    .map(\.key),
                sorted.filter { $0.value == 1 }
                    .map(\.key))
    }

    private func learnBigramUnlocked(previous: String, next: String) {
        guard !previous.isEmpty, !next.isEmpty,
              previous != next else {
            PerfLog.recordCounter("bgLearnNoPrev")
            return
        }
        PerfLog.recordCounter("bgLearnPairs")
        // Double-write whole word + tail key:
        // reads key on the last word, writes used
        // to key on the whole sentence (learned=0).
        let nextKey = next.count > 4
            ? String(next.prefix(4)) : next
        var keys = [String(previous.suffix(2))]
        if previous.count <= 8,
           previous != keys[0] {
            keys.append(previous)
        }
        for key in keys where key != nextKey {
            learnBigramRow(key: key, next: nextKey)
        }
        schedulePersist()
    }

    private func learnBigramRow(key previous: String,
                                 next: String) {
        var row = bigrams[previous] ?? [:]
        row[next, default: 0] += 1
        // Prune with hysteresis (48 -> 32, 2200 -> 1800): pruning
        // exactly at the cap re-sorted the whole table on every
        // commit once it filled up, which read as "gets laggier the
        // longer I type".
        if row.count > 48 {
            row = Dictionary(uniqueKeysWithValues:
                row.sorted { $0.value > $1.value }.prefix(32).map { ($0.key, $0.value) })
        }
        bigrams[previous] = row
        // One event; each cache drops what it carries
        // (cand/bestSent/assoc/lastBeam). A bulk prune
        // below re-broadcasts .prune over it.
        cacheRegistry.invalidate(.bigram(previous: previous))
        // Leaf cap as well as prev cap: 2200 prevs x 32
        // nexts was a 70k-leaf worst case no audit had
        // bounded. Keep strongest pairs (count, then
        // prev/next for determinism), hysteresis
        // 24000 -> 18000 leaves.
        let bigramLeaves = bigrams.values.reduce(0) {
            $0 + $1.count
        }
        if bigramLeaves > 24000 {
            var pairs: [(String, String, Int)] = []
            pairs.reserveCapacity(bigramLeaves)
            for (previous, row) in bigrams {
                for (next, count) in row {
                    pairs.append((previous, next, count))
                }
            }
            let keep = Set(pairs.sorted {
                if $0.2 != $1.2 { return $0.2 > $1.2 }
                if $0.0 != $1.0 { return $0.0 < $1.0 }
                return $0.1 < $1.1
            }.prefix(18000).map { $0.0 + "\u{1}" + $0.1 })
            for previous in Array(bigrams.keys) {
                // Snapshot before subscript-assign: reading
                // bigrams[previous] on the RHS of a subscript
                // assignment to the same class property is an
                // overlapping modify/read access (exclusivity
                // trap at runtime, 1.1.24 crash).
                if let row = bigrams[previous] {
                    bigrams[previous] = row.filter {
                        keep.contains(previous + "\u{1}" + $0.key)
                    }
                }
                if bigrams[previous]?.isEmpty == true {
                    bigrams.removeValue(forKey: previous)
                }
            }
            cacheRegistry.invalidate(.prune)
        }
        if bigrams.count > 2200 {
            // Tail rows (<=2 chars) are what reads key on;
            // at equal strength they outlive their long
            // source rows, or the fold cannot rebuild them.
            let kept = bigrams.sorted {
                let a = $0.value.values.max() ?? 0
                let b = $1.value.values.max() ?? 0
                if a != b { return a > b }
                return $0.key.count < $1.key.count
            }.prefix(1800)
            let keptKeys = Set(kept.map(\.key))
            let dropped = bigrams.count - kept.count
            let droppedTail = bigrams.keys.filter {
                $0.count <= 2 && !keptKeys.contains($0)
            }.count
            PerfLog.recordCounters([
                ("bgPruneKeys", dropped),
                ("bgPruneTailKeys", droppedTail)])
            bigrams = Dictionary(uniqueKeysWithValues:
                kept.map { ($0.key, $0.value) })
            // Many rows dropped at once: forget everything derived.
            cacheRegistry.invalidate(.prune)
        }
    }

    /// Instant next-word suggestions after `word` is
    /// committed: learned user bigrams first, then
    /// dictionary collocations (entries starting with
    /// the word, remainder suggested). This is the
    /// whole local association now: the on-device
    /// model only reranks candidates and no longer
    /// generates association phrases (user decision
    /// 2026-12-17, decoded phrases were unrelated).
    /// Learned bigram row only, strongest first. The
    /// association bar puts these ahead of cloud words
    /// and dictionary collocations.
    func learnedAssociations(after word: String) -> [String] {
        accessLock.lock()
        defer { accessLock.unlock() }
        let row = Self.mergedBigramRow(bigrams, after: word)
        let tiered = Self.tieredLearned(row)
        return Array((tiered.strong + tiered.weak)
            .prefix(8))
    }

    func bigramStats(after word: String)
        -> (prevs: Int, leaves: Int, strong: Int,
            weak: Int) {
        accessLock.lock()
        defer { accessLock.unlock() }
        let row = Self.mergedBigramRow(bigrams, after: word)
        let tiered = Self.tieredLearned(row)
        return (bigrams.count,
                bigrams.values.reduce(0) { $0 + $1.count },
                tiered.strong.count, tiered.weak.count)
    }

    func associations(after word: String) -> [String] {
        accessLock.lock()
        defer { accessLock.unlock() }
        if let hit = assocCache[word] { return hit }
        let result = computeAssociations(after: word)
        assocCache[word] = result
        return result
    }

    /// Associations with the committed context: a poetry segment
    /// at the context tail （白日依山尽） puts its next line
    /// （黄河入海流， up to 14 chars, exempt from the dictionary
    /// association 4-char cap) at the head of the bar, ahead of
    /// learned bigrams and dictionary collocations. The word
    /// itself is tried as context too, covering a whole line
    /// committed as one candidate when the host context lags.
    /// No poetry hit, no change: the dictionary path (and its
    /// assocCache memo) is exactly associations(after:).
    func associations(after word: String, context: String) -> [String] {
        var poetry = PoetryLines.nextLines(afterContext: context)
        if poetry.isEmpty, word.count >= 2 {
            poetry = PoetryLines.nextLines(afterContext: word)
        }
        let dictionary = associations(after: word)
        guard !poetry.isEmpty else { return dictionary }
        return Array((poetry + dictionary.filter {
            !poetry.contains($0)
        }).prefix(14))
    }

    /// Memo for associations(after:): the result depends only on the
    /// dictionary and bigrams[word], so it is dropped when the
    /// dictionary changes, when learnBigram touches that word's row,
    /// or on a memory warning.
    private var assocCache = HalfEvictingCache<String, [String]>(limit: 300, byteLimit: 250_000)

    /// Learned-bigram association only: dictionary
    /// collocation died with the SQLite dictionary
    /// (the rime table is code->word, no word-prefix
    /// index); poetry next-lines and cloud words
    /// merge in associations(after:context:) and the
    /// VC respectively.
    private func computeAssociations(after word: String) -> [String] {
        var result: [String] = []
        func add(_ text: String) {
            let t = text.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, t.count <= 4, t != word,
               !result.contains(t) { result.append(t) }
        }
        let learned = Self.tieredLearned(
            Self.mergedBigramRow(bigrams, after: word))
        for next in learned.strong.prefix(8) { add(next) }
        for next in learned.weak.prefix(8) { add(next) }
        return Array(result.prefix(14))
    }



    /// Clock for learned-phrase decay, refreshed by
    /// learnedPhrases before rankedPhrases reads it.
    private var boostNow: TimeInterval = 0

    /// Long-press a candidate to forget its personal frequency.
    func resetFrequency(_ word: String) {
        accessLock.lock()
        defer { accessLock.unlock() }
        userCounts.removeValue(forKey: word)
        // Code-keyed boost too: forgetting must forget, or the
        // word keeps its personal rank under every code.
        LearningStore.removeWord(word, from: &codeCounts)
        LearningStore.removeWord(
            word, from: &codeCountTimes)
        lastLearned.removeValue(forKey: word)
        LearningStore.removeWord(word, from: &userPhrases)
        LearningStore.removeWord(
            word, from: &userPhraseTimes)
        bigrams.removeValue(forKey: word)
        LearningStore.removeWord(word, from: &bigrams)
        // Context counts too: forgetting must forget in
        // every context, or the word keeps its rank after
        // the words it was picked after.
        for context in Array(contextCounts.keys) {
            for code in Array(
                (contextCounts[context] ?? [:]).keys) {
                contextCounts[context]?[code]?
                    .removeValue(forKey: word)
                contextCountTimes[context]?[code]?
                    .removeValue(forKey: word)
                if contextCounts[context]?[code]?.isEmpty
                    == true {
                    contextCounts[context]?
                        .removeValue(forKey: code)
                    contextCountTimes[context]?
                        .removeValue(forKey: code)
                }
            }
            if contextCounts[context]?.isEmpty == true {
                contextCounts.removeValue(forKey: context)
                contextCountTimes.removeValue(forKey: context)
            }
        }
        cacheRegistry.invalidate(.prune)
        persistNowUnlocked()
    }

    /// Shared debounced persist (3s, 10s cap): learning
    /// fires several times per commit; coalesce into
    /// one write instead of blocking on every pick.
    private let persistScheduler = DebouncedPersist(
        queue: .main, debounce: 3.0)

    private func schedulePersist() {
        persistScheduler.schedule { [weak self] in
            self?.persistNow()
        }
    }

    /// Serial queue for learning-table persistence: encoding and
    /// writing the (ever-growing) tables on the main thread 1s after
    /// every pause was a recurring hitch that worsened with use.
    private static let persistQueue =
        DispatchQueue(label: "shuangpin.persist", qos: .utility,
                      autoreleaseFrequency: .workItem)
    /// Touched only on persistQueue.
    private static var lastPersistRelief = Date.distantPast

    private func persistNow() {
        accessLock.lock()
        defer { accessLock.unlock() }
        persistNowUnlocked()
    }

    /// Caller must hold accessLock. Snapshot + prune happen
    /// under the lock; encoding/writing stays on persistQueue.
    /// Only dirty tables are written (didSet-tracked): a
    /// single learned word no longer re-encodes every table,
    /// and nothing writes the shared suite any more --
    /// bigram_counts / user_last_learned are JSON files like
    /// the rest, so a persist cannot make CFPreferences
    /// re-serialize the suite.
    private func persistNowUnlocked() {
        persistScheduler.cancel()
        // Prune before snapshot so the written tables stay bounded.
        // pruneLearningTables only runs past 4000 entries and is rare;
        // it clears the candidate cache so the next keystroke recomputes
        // without a stale boost, which is correct but can hitch once.
        pruneLearningTables()
        guard !dirtyTables.isEmpty else { return }
        let dirty = dirtyTables
        dirtyTables = []
        // Snapshot value types (copy-on-write shared until
        // the next mutation), encode/write off the lock.
        var jobs: [(LearningTable, URL, () -> Data?)] = []
        func add<T: Encodable>(
            _ table: LearningTable, _ url: URL,
            _ snapshot: T) {
            if dirty.contains(table) {
                jobs.append((table, url,
                    { try? JSONEncoder().encode(snapshot) }))
            }
        }
        add(.userCounts, userCountsURL, userCounts)
        add(.codeCounts, codeCountsURL, codeCounts)
        add(.codeCountTimes, codeCountTimesURL,
            codeCountTimes)
        add(.lastLearned, lastLearnedURL, lastLearned)
        add(.userPhrases, userPhrasesURL, userPhrases)
        add(.userPhraseTimes, userPhraseTimesURL,
            userPhraseTimes)
        add(.bigrams, bigramCountsURL, bigrams)
        add(.contextCounts, contextCountsURL, contextCounts)
        add(.contextCountTimes, contextCountTimesURL,
            contextCountTimes)
        Self.persistQueue.async { [weak self] in
            let persistBeforeMB = PerfLog.footprintMB()
            // One table at a time, dropping each snapshot
            // closure (and its copy-on-write table) before
            // encoding the next, inside its own pool:
            // holding every dirty snapshot plus encoder
            // temporaries for the whole batch set the
            // persist peak the arena then kept. Only
            // dirty tables are in jobs at all; a failed
            // write re-marks its table dirty for retry,
            // so no learning is dropped.
            var pending = jobs
            while !pending.isEmpty {
                let (table, url, encode) = pending.removeFirst()
                var written = false
                autoreleasepool {
                    written = encode().map {
                        LearningStore.write($0, url: url)
                    } ?? false
                }
                if !written {
                    guard let self else { continue }
                    self.accessLock.lock()
                    self.dirtyTables.insert(table)
                    self.accessLock.unlock()
                }
            }
            // At most one arena sweep per 30s of persists
            // (persistQueue is serial): a sweep after every
            // pause returned pages typing faulted right back.
            let now = Date()
            if now.timeIntervalSince(Engine.lastPersistRelief) >= 30 {
                Engine.lastPersistRelief = now
                ArenaRelief.boundary()
            }
            PerfLog.recordStageDelta(
                "persist", beforeMB: persistBeforeMB)
        }
    }

    /// userCounts/lastLearned grew without bound (every distinct
    /// word ever picked), inflating every persist and lookup table.
    /// Keep the 3000 most recently learned words.
    private func pruneLearningTables() {
        var pruned = false
        // lastLearned is written on every code pick
        // (learnCodeUnlocked) but the old prune only ran
        // when legacy userCounts exceeded its cap -- and
        // userCounts is migrated to empty, so lastLearned
        // grew without bound. Cap it on its own, by
        // recency, same 4000 -> 3000 hysteresis.
        if lastLearned.count > 4000 {
            let keep = Set(lastLearned
                .sorted { $0.value > $1.value }
                .prefix(3000).map { $0.key })
            lastLearned = lastLearned.filter {
                keep.contains($0.key)
            }
            userCounts = userCounts.filter {
                keep.contains($0.key)
            }
            pruned = true
        }
        if userCounts.count > 4000 {
            let keep = Set(lastLearned
                .sorted { $0.value > $1.value }
                .prefix(3000).map { $0.key })
            userCounts = userCounts.filter { keep.contains($0.key) }
            lastLearned = lastLearned.filter { keep.contains($0.key) }
            pruned = true
        }
        // Code-keyed counts get the same bound: keep the 3000
        // most recently picked (code, word) pairs. Pairs with
        // no recorded time count as oldest.
        let pairCount = codeCounts.values.reduce(0) { $0 + $1.count }
        if pairCount > 4000 {
            var pairs: [(code: String, word: String, time: Double)] = []
            for (code, row) in codeCounts {
                for word in row.keys {
                    pairs.append((code, word,
                                  codeCountTimes[code]?[word] ?? 0))
                }
            }
            let keep = Set(pairs.sorted { $0.time > $1.time }
                .prefix(3000).map { $0.code + "\u{1}" + $0.word })
            for code in Array(codeCounts.keys) {
                // Snapshot rows first: subscript-assigning a
                // class property from a filter over the same
                // subscript overlaps modify/read accesses and
                // traps (exclusivity conflict, 1.1.24 crash in
                // pruneLearningTables via schedulePersist).
                if let row = codeCounts[code] {
                    codeCounts[code] = row.filter {
                        keep.contains(code + "\u{1}" + $0.key)
                    }
                }
                if let row = codeCountTimes[code] {
                    codeCountTimes[code] = row.filter {
                        keep.contains(code + "\u{1}" + $0.key)
                    }
                }
                if codeCounts[code]?.isEmpty == true {
                    codeCounts.removeValue(forKey: code)
                    codeCountTimes.removeValue(forKey: code)
                }
            }
            pruned = true
        }
        // Orphan times: rows pruned from a counts table
        // left their time entries behind in the sibling
        // table, which then grew on its own; loaded
        // residue can also exceed every cap. Sweep times
        // to exactly the surviving keys on every persist
        // (tables are capped, so this is bounded work).
        do {
            // Assign only when the filter removed a row:
            // unconditional re-assignment rebuilt the whole
            // nested table on every persist and, through
            // didSet, marked all three times tables dirty,
            // so every persist re-encoded and rewrote them
            // even when nothing was orphaned -- an
            // allocation/encode spike 0.5-3s after a pick,
            // on the main thread under accessLock.
            LearningStore.sweepOrphans(
                &codeCountTimes, liveIn: codeCounts)
            for context in Array(contextCountTimes.keys) {
                for code in Array(
                    (contextCountTimes[context] ?? [:]).keys) {
                    let live = contextCounts[context]?[code]
                        ?? [:]
                    if let row =
                           contextCountTimes[context]?[code] {
                        let kept = row.filter {
                            live[$0.key] != nil
                        }
                        if kept.count != row.count {
                            contextCountTimes[context]?[code]
                                = kept
                        }
                    }
                    if contextCountTimes[context]?[code]?
                        .isEmpty == true {
                        contextCountTimes[context]?
                            .removeValue(forKey: code)
                    }
                }
                if contextCountTimes[context]?.isEmpty
                    == true {
                    contextCountTimes.removeValue(
                        forKey: context)
                }
            }
            LearningStore.sweepOrphans(
                &userPhraseTimes, liveIn: userPhrases)
        }
        if pruned {
            // Pruned words lose their boost: cached results
            // are stale.
            cacheRegistry.invalidate(.prune)
        }
    }

    /// Learn the words inside a committed sentence (greedy longest
    /// dictionary match), so sentence picks also train word frequency.
    func learnSentence(_ text: String) {
        accessLock.lock()
        defer { accessLock.unlock() }
        learnSentenceUnlocked(text)
    }

    private func learnSentenceUnlocked(_ text: String) {
        guard text.count >= 3 else { return }
        let chars = Array(text)
        var previousWord = ""
        var i = 0
        while i < chars.count {
            var matched: String?
            for length in stride(from: min(4, chars.count - i), through: 2, by: -1) {
                let word = String(chars[i..<(i + length)])
                let rows = query(columns: "word, score",
                                 condition: "word = ?",
                                 bind: word, limit: 1,
                                 ordered: false)
                if !rows.isEmpty { matched = word; break }
            }
            if let matched {
                if matched != text { learnWordUnlocked(matched) }
                // Train the pair too: beam context and association
                // both read bigrams, and a picked sentence is the
                // clearest signal its words belong together.
                if !previousWord.isEmpty {
                    learnBigramUnlocked(previous: previousWord, next: matched)
                }
                previousWord = matched
                i += matched.count
            } else {
                previousWord = ""
                i += 1
            }
        }
    }

    func learn(_ word: String) {
        accessLock.lock()
        defer { accessLock.unlock() }
        learnWordUnlocked(word)
    }

    private func learnWordUnlocked(_ word: String) {
        // Code-keyed only: resolve the word's dictionary code
        // instead of feeding the legacy word-only counts,
        // whose boost crossed readings.
        let rows = query(columns: "code, score",
                         condition: "word = ?",
                         bind: word, limit: 1)
        if let code = rows.first?.0, code.count >= 2 {
            learnCodeUnlocked(code: code, word: word)
        }
    }

    /// Remember that this word was picked under this code.
    func learn(code: String, word: String) {
        accessLock.lock()
        defer { accessLock.unlock() }
        learnCodeUnlocked(code: code, word: word)
    }

    private func learnCodeUnlocked(code: String, word: String) {
        guard code.count >= 2, !word.isEmpty else { return }
        codeCounts[code, default: [:]][word, default: 0] += 1
        codeCountTimes[code, default: [:]][word] =
            Date().timeIntervalSince1970
        // lastLearned is not written here: its only reader
        // is the legacy userBoost, gated on userCounts,
        // which migration empties. Writing it per pick
        // grew a dead table (capped in prune, but pure
        // persist/encode cost).
        cacheRegistry.invalidate(
            .code(code: code, word: word))
        schedulePersist()
    }

    /// Remember that `word` was picked under `code` after
    /// `previousWord`, so the same spot offers it higher
    /// next time (contextBoost). Bounds mirror the other
    /// tables, with hysteresis so pruning does not re-sort
    /// on every pick once full: a (context, code) row
    /// keeps 12 of 17+, and the whole table keeps the
    /// 4000 most recent of 5000+ leaf entries (the
    /// codeCounts pair cap class). Only candidate lists
    /// that consulted this context are dropped, like
    /// learnBigram; a whole-table prune drops everything
    /// derived, like the bigram table prune.
    /// Context-learning key: last two characters of
    /// the previous word (whole word when shorter).
    private static func contextKey(
        for previousWord: String
    ) -> String {
        String(previousWord.suffix(2))
    }

    private func learnContextUnlocked(
        previousWord: String, code: String, word: String
    ) {
        let context = Self.contextKey(for: previousWord)
        guard !context.isEmpty, code.count >= 2,
              !word.isEmpty else { return }
        contextCounts[context, default: [:]][code, default: [:]][word, default: 0] += 1
        contextCountTimes[context, default: [:]][code, default: [:]][word] =
            Date().timeIntervalSince1970
        if let row = contextCounts[context]?[code],
           row.count > 16 {
            let times = contextCountTimes[context]?[code] ?? [:]
            let keep = Set(row.sorted {
                if $0.value != $1.value {
                    return $0.value > $1.value
                }
                return (times[$0.key] ?? 0)
                    > (times[$1.key] ?? 0)
            }.prefix(12).map { $0.key })
            contextCounts[context]?[code] =
                row.filter { keep.contains($0.key) }
            contextCountTimes[context]?[code] =
                times.filter { keep.contains($0.key) }
        }
        let leafCount = contextCounts.values.reduce(0) {
            $0 + $1.values.reduce(0) { $0 + $1.count }
        }
        if leafCount > 5000 {
            var leaves: [(context: String, code: String,
                          word: String, time: Double)] = []
            for (context, byCode) in contextCounts {
                for (code, row) in byCode {
                    for word in row.keys {
                        leaves.append((
                            context, code, word,
                            contextCountTimes[context]?[code]?[word]
                                ?? 0))
                    }
                }
            }
            let keep = Set(leaves.sorted { $0.time > $1.time }
                .prefix(4000).map {
                    $0.context + "\u{1}" + $0.code
                        + "\u{1}" + $0.word
                })
            for context in Array(contextCounts.keys) {
                for code in Array(
                    (contextCounts[context] ?? [:]).keys) {
                    // Snapshot before subscript-assign:
                    // RHS reading the same class property
                    // is an overlapping modify/read access
                    // (exclusivity trap, 1.0.35 crash x8
                    // once leafCount passed 5000).
                    if let row = contextCounts[context]?[code] {
                        contextCounts[context]?[code] =
                            row.filter {
                                keep.contains(
                                    context + "\u{1}" + code
                                        + "\u{1}" + $0.key)
                            }
                    }
                    if let row =
                        contextCountTimes[context]?[code] {
                        contextCountTimes[context]?[code] =
                            row.filter {
                                keep.contains(
                                    context + "\u{1}" + code
                                        + "\u{1}" + $0.key)
                            }
                    }
                    if contextCounts[context]?[code]?.isEmpty
                        == true {
                        contextCounts[context]?
                            .removeValue(forKey: code)
                        contextCountTimes[context]?
                            .removeValue(forKey: code)
                    }
                }
                if contextCounts[context]?.isEmpty == true {
                    contextCounts.removeValue(forKey: context)
                    contextCountTimes.removeValue(
                        forKey: context)
                }
            }
            cacheRegistry.invalidate(.prune)
        } else {
            // Non-prune path too: bestSent carries the
            // context boost and must drop (it used to
            // survive until eviction on this branch).
            cacheRegistry.invalidate(.context(context))
        }
        schedulePersist()
    }

    /// Remember that `text` was picked for exactly `code`, so the
    /// same code offers it first next time even when the text is a
    /// composed sentence with no dictionary entry of its own.
    func learnPhrase(code: String, text: String) {
        accessLock.lock()
        defer { accessLock.unlock() }
        learnPhraseUnlocked(code: code, text: text)
    }

    private func learnPhraseUnlocked(code: String, text: String) {
        guard code.count >= 2, !text.isEmpty, text != code,
              text.count <= 20 else { return }
        userPhrases[code, default: [:]][text, default: 0] += 1
        userPhraseTimes[code, default: [:]][text] =
            Date().timeIntervalSince1970
        // rankedPhrases reads boostNow; outside a candidate
        // computation it may be stale, so refresh it before the
        // pruning sorts below use decayed counts.
        boostNow = Date().timeIntervalSince1970
        if let row = userPhrases[code], row.count > 10 {
            let keep = Set(rankedPhrases(for: code)
                .prefix(10).map { $0.text })
            userPhrases[code] = row.filter { keep.contains($0.key) }
            if let times = userPhraseTimes[code] {
                userPhraseTimes[code] = times.filter {
                    keep.contains($0.key)
                }
            }
        }
        if userPhrases.count > 3000 {
            // Keep codes by their best phrase's decayed count and
            // recency, not raw count alone: a code learned once
            // yesterday outranks a code picked twice last year, so
            // a fresh count-1 phrase is not pruned on arrival.
            let keep = Set(userPhrases.keys
                .map { code -> (String, Double, Double) in
                    let best = rankedPhrases(for: code).first
                    return (code, best?.effective ?? 0,
                            best?.lastPicked ?? 0)
                }
                .sorted {
                    if $0.1 != $1.1 { return $0.1 > $1.1 }
                    return $0.2 > $1.2
                }
                .prefix(2500).map { $0.0 })
            userPhrases = userPhrases.filter { keep.contains($0.key) }
            userPhraseTimes = userPhraseTimes
                .filter { keep.contains($0.key) }
            // Other codes' phrases dropped in bulk:
            // their seg/cand entries are stale too
            // (only the leaf prune used to broadcast).
            cacheRegistry.invalidate(.prune)
        }
        // Leaf cap: codes (3000) x row (10) was a 30000-
        // leaf worst case, 5-7x every other table's leaf
        // bound, with long-sentence keys on the heap.
        // Keep the 9000 best by decayed count/recency
        // (rankedPhrases order), hysteresis 12000->9000.
        let phraseLeaves = userPhrases.values.reduce(0) {
            $0 + $1.count
        }
        if phraseLeaves > 12000 {
            boostNow = Date().timeIntervalSince1970
            var leaves: [(String, String, Double, Double)] = []
            leaves.reserveCapacity(phraseLeaves)
            for code in userPhrases.keys {
                for phrase in rankedPhrases(for: code) {
                    leaves.append((code, phrase.text,
                                   phrase.effective,
                                   phrase.lastPicked))
                }
            }
            let keep = Set(leaves.sorted {
                if $0.2 != $1.2 { return $0.2 > $1.2 }
                if $0.3 != $1.3 { return $0.3 > $1.3 }
                return $0.1 < $1.1
            }.prefix(9000).map { $0.0 + "\u{1}" + $0.1 })
            for code in Array(userPhrases.keys) {
                if let row = userPhrases[code] {
                    userPhrases[code] = row.filter {
                        keep.contains(code + "\u{1}" + $0.key)
                    }
                }
                if let row = userPhraseTimes[code] {
                    userPhraseTimes[code] = row.filter {
                        keep.contains(code + "\u{1}" + $0.key)
                    }
                }
                if userPhrases[code]?.isEmpty == true {
                    userPhrases.removeValue(forKey: code)
                    userPhraseTimes.removeValue(forKey: code)
                }
            }
            cacheRegistry.invalidate(.prune)
        }
        cacheRegistry.invalidate(
            .phrase(code: code, text: text))
        schedulePersist()
    }

    /// One locked entry for a candidate pick: code boost,
    /// context boost, phrase memory, sentence words and
    /// the pair bigram.
    /// Four separate locked calls per pick each waited on any
    /// background search in flight. A mixed Chinese/English
    /// pick is remembered only as a phrase for its code.
    func learnSelection(code: String, text: String,
                        previousWord: String, mixed: Bool) {
        accessLock.lock()
        defer { accessLock.unlock() }
        if !mixed {
            learnCodeUnlocked(code: code, word: text)
            learnContextUnlocked(previousWord: previousWord,
                                 code: code, word: text)
        }
        learnPhraseUnlocked(code: code, text: text)
        if !mixed {
            learnSentenceUnlocked(text)
            learnBigramUnlocked(previous: previousWord, next: text)
        }
    }

    /// Flush debounced learning persistence now (keyboard going
    /// away): the 1s debounce otherwise loses the last picks if
    /// the extension process is reaped before it fires.
    func flushLearning() {
        accessLock.lock()
        defer { accessLock.unlock() }
        // Also flush a migration retry (dirty tables with
        // no scheduled persist, e.g. the suite->file move
        // could not write during init).
        if persistScheduler.isPending || !dirtyTables.isEmpty {
            persistNowUnlocked()
        }
    }
}

/// Decodes natural-code double pinyin codes back to full pinyin for display
/// in the host text field (marked text), e.g. "nihk" -> "nihao".
enum PinyinDisplay {
    // Zero-initial syllables, classic and final-key spellings.
    private static let zeroInitial: [String: String] = [
        "aa": "a", "ai": "ai", "al": "ai", "an": "an", "aj": "an",
        "ah": "ang", "ao": "ao", "ak": "ao",
        "ee": "e", "ei": "ei", "ez": "ei", "en": "en", "ef": "en",
        "eg": "eng", "er": "er",
        "oo": "o", "ou": "ou", "ob": "ou"
    ]

    /// Merged-engine decode: code buffer -> (pinyin,
    /// boundaries) where boundaries maps pinyin offsets
    /// to code offsets at each syllable edge (odd tail
    /// = dangling initial). Dictionary pinyin stores v,
    /// not ü (nv/lv/lve), and the engine rejects
    /// non-ASCII buffers, so decode converts ü -> v;
    /// display paths keep ü. Mirror: eval_merge.decode.
    static func decode(
        _ buffer: String
    ) -> (pinyin: String, boundaries: [(Int, Int)]) {
        let chars = Array(buffer)
        var pinyin = ""
        var boundaries = [(0, 0)]
        var index = 0
        while index + 1 < chars.count {
            pinyin += decodePair(chars[index],
                                 chars[index + 1])
                .replacingOccurrences(of: "ü", with: "v")
            index += 2
            boundaries.append((pinyin.count, index))
        }
        if index < chars.count {
            pinyin += initialName(chars[index])
            boundaries.append((pinyin.count, index + 1))
        }
        return (pinyin, boundaries)
    }

    /// Code offset a pinyin-consumed candidate maps
    /// back to: round up to the syllable edge (a code
    /// pair is atomic; leaving half a pair behind is
    /// meaningless).
    static func codeOffset(
        forPinyinConsumed consumed: Int,
        boundaries: [(Int, Int)],
        bufferCount: Int
    ) -> Int {
        for (pinyinOffset, codeOffset) in boundaries
        where consumed <= pinyinOffset {
            return codeOffset
        }
        return bufferCount
    }

    static func fullPinyin(for buffer: String) -> String {
        let chars = Array(buffer)
        var result = ""
        var index = 0
        while index + 1 < chars.count {
            result += decodePair(chars[index], chars[index + 1])
            index += 2
        }
        if index < chars.count {
            result += initialName(chars[index])
        }
        return result
    }

    /// Marked-text preview of a double-pinyin buffer: complete
    /// syllables in full pinyin, a dangling initial as its pinyin
    /// letters (v -> zh, i -> ch, u -> sh), separated by spaces
    /// ("nihk" -> "ni hao", "erq" -> "er q"). If englishTailLetters
    /// is given, that many letters at the end are an English word and
    /// are shown as given in englishTail after a space
    /// ("hfnice" -> "hen nice"). Display only: fullPinyin is unchanged.
    static func preview(for buffer: String,
                        englishTailLetters: Int = 0,
                        englishTail: String = "") -> String {
        let chars = Array(buffer)
        let chineseCount = max(0, chars.count - englishTailLetters)
        var parts: [String] = []
        var index = 0
        while index + 1 < chineseCount {
            parts.append(decodePair(chars[index], chars[index + 1]))
            index += 2
        }
        if index < chineseCount {
            parts.append(initialName(chars[index]))
        }
        var result = parts.joined(separator: " ")
        if englishTailLetters > 0, !englishTail.isEmpty {
            result = result.isEmpty ? englishTail : result + " " + englishTail
        }
        return result
    }

    private static func initialName(_ key: Character) -> String {
        switch key {
        case "v": return "zh"
        case "i": return "ch"
        case "u": return "sh"
        default: return String(key)
        }
    }

    static func decodePair(_ first: Character, _ second: Character) -> String {
        let pair = String([first, second])
        if let syllable = zeroInitial[pair] { return syllable }
        if "aeo".contains(first) { return pair }

        let initial = initialName(first)
        let final: String
        switch second {
        case "q": final = "iu"
        case "w":
            if initial == "y" { final = "a" }
            // ia branch initials are jqx plus l/d
            // (lia 俩 lw, dia 嗲 dw; dict code column
            // sweep 2026-12-17: only dw/lw/lo/yo
            // mismatched, lo stays luo -- 咯 has a
            // luo row too).
            else if "jqxld".contains(first) {
                final = "ia"
            } else { final = "ua" }
        case "e": final = "e"
        case "r": final = "uan"
        case "t": final = (first == "n" || first == "l") ? "üe" : "ue"
        case "y":
            final = ["g", "k", "h", "zh", "ch", "sh"].contains(initial) ? "uai" : "ing"
        case "u": final = "u"
        case "i": final = "i"
        case "o":
            if initial == "w" || initial == "y" {
                final = "o"
            } else if "bpmf".contains(first) {
                final = "o"
            }
            else { final = "uo" }
        case "p": final = "un"
        case "a": final = "a"
        case "s": final = "jqx".contains(first) ? "iong" : "ong"
        case "d":
            final = "jqxnl".contains(first) ? "iang"
                : (initial == "y" ? "ang" : "uang")
        case "f": final = "en"
        case "g": final = "eng"
        case "h": final = "ang"
        case "j": final = "an"
        case "k": final = "ao"
        case "l": final = "ai"
        case "z": final = "ei"
        case "x": final = initial == "y" ? "e" : "ie"
        case "c": final = initial == "y" ? "ao" : "iao"
        case "v":
            if "jqxy".contains(first) { final = "u" }
            else if first == "n" || first == "l" { final = "ü" }
            else { final = "ui" }
        case "b": final = "ou"
        case "n": final = "in"
        case "m": final = "ian"
        default: final = String(second)
        }
        return initial + final
    }
}
