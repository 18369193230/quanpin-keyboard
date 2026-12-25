import Darwin
import Foundation
import SQLite3

extension Notification.Name {
    /// Posted (main queue) after the async overlay load in Engine
    /// init lands and dictionaryGeneration bumps. The generation
    /// alone only affects the next flush/tap/keystroke; without
    /// this, candidates already on screen stay computed against
    /// the pre-overlay dictionary until the user interacts.
    static let dictionaryOverlayLoaded =
        Notification.Name("shuangpin.dictionaryOverlayLoaded")
}

struct Candidate {
    /// Which lane produced this candidate. The model rerank
    /// must know: a correction guess (fuzzy whole word or
    /// corrected beam sentence) may only reorder against
    /// other correction guesses, never cross exact / clean
    /// beam candidates. Without the lane, strong left
    /// context let the model refund the whole correction
    /// penalty (2600 = 13 log units at weight 200) and
    /// guessed typos displaced what was actually typed
    /// (tsle: 他了/她了/贴了/塌了 over exact 通了).
    enum Source {
        case exact
        case beamClean
        case fuzzy
        case corrected
        /// Cloud dictionary candidate (云端词库候选):
        /// queried from the server lexicon and merged
        /// into the strip. Not cloud LLM association
        /// (green star); the yellow cloud marker in
        /// the UI keys off this case, so provenance
        /// must survive every merge/reorder.
        case cloudDict
        var isCorrection: Bool {
            self == .fuzzy || self == .corrected
        }
    }
    let text: String
    /// How many code letters selecting this candidate consumes.
    let consumed: Int
    let score: Int
    var source: Source = .exact
    /// The cloud dictionary also returned this exact
    /// word (same text, same consumed) for the current
    /// buffer. Provenance for the yellow marker only:
    /// source, score and order stay local, so rerank
    /// grouping and learning are untouched. Without
    /// it, a cloud lookup that confirms the local top
    /// word is invisible and the traffic looks wasted
    /// (2026-12-18: cloudMerged=16, no yellow seen).
    var cloudConfirmed = false
    /// Neutral-floor frequency (no evidence);
    /// rerank's flip gate prices it.
    var lowEvidence = false
    /// Learning actually priced into `score` by
    /// the producing lane (0 for cloud/correction/
    /// English/LLM/phrase-pin); rerank deducts
    /// (1-alpha) of this, never a full-code
    /// re-lookup. learnPinned: count >= 3 under
    /// the candidate's own consumed key.
    var learnInScore = 0
    var learnPinned = false
    var wordCount: Int { text.count }
    var showsCloudMarker: Bool {
        source == .cloudDict || cloudConfirmed
    }
}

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
    let kind: String?
    var isAddon: Bool { kind == "addon" }
    var isPoetry: Bool { kind == "poetry" }
    var isEnWords: Bool { kind == "enwords" }
    var isBase: Bool { kind == nil || kind == "base" }
    /// Manifest-driven packs: a new pack of a known
    /// kind needs only a manifest entry, no app
    /// update. An unknown kind (future pack type)
    /// is ignored safely instead of falling through
    /// to the base-DB importer.
    var isKnownKind: Bool {
        isBase || isAddon || isPoetry || isEnWords
    }
    /// Incremental updates: small JSON patches chained from an older
    /// version to this one, so updating never re-downloads the full DB.
    let patches: [DictionaryPatch]?
}

struct DictionaryPatch: Codable {
    let from: String
    let to: String
    let url: String
    let sha256: String
    let bytes: Int
}

private struct PatchPayload: Codable {
    let from: String
    let to: String
    let upserts: [[String]]   // [code, word, score]
    let deletes: [[String]]   // [code, word]
    /// Dual-key rows for quanpin: [code, word, pinyin,
    /// initials] for upserts whose pinyin is known.
    /// Optional and additive: older builds decode the
    /// payload ignoring this field and merge the
    /// three-column rows exactly as before (their
    /// quanpin simply does not see addon words), so a
    /// dual-key pack never breaks an old install.
    var dual: [[String]]? = nil
}

/// Local record of one addon pack merged into a base DB: the addon
/// rows themselves plus the base rows they displaced ("shadow").
/// Keeping both is what makes updates truly incremental:
/// - an addon update downloads only the patch between addon
///   versions; deleting an addon row restores its shadow base row
///   instead of deleting the word outright;
/// - a base patch only has to restore addon rows it touched and
///   refresh their shadows, the addon stays 已最新;
/// - a full base re-download re-merges these saved rows locally,
///   without downloading the addon package again.
/// Saved as dicts/<addonID>.addon.json, written only after the DB
/// swap that it describes has succeeded. Installs from before this
/// existed have no state file: their next addon update falls back
/// to one full addon download, which then creates the state.
private struct AddonState: Codable {
    var addonID: String
    /// Addon version `rows` represents.
    var version: String
    /// Base dictionary the rows/shadows were merged into.
    var baseID: String
    var baseVersion: String
    var rows: [[String]]    // [code, word, score] or 5-col dual rows
    var shadow: [[String]]  // displaced base rows, same shape
}

private struct DictionaryCatalog: Codable {
    let dictionaries: [CloudDictionary]
}

extension CloudDictionary {
    /// Decode a manifest, dropping unknown-kind packs.
    static func decodeCatalog(
        _ data: Data
    ) -> [CloudDictionary]? {
        guard let catalog = try? JSONDecoder()
            .decode(DictionaryCatalog.self, from: data)
        else { return nil }
        return catalog.dictionaries.filter(\.isKnownKind)
    }

    /// Packs needing import, base first. One pure
    /// selection for the app page and the keyboard
    /// gear panel (the panel copy had drifted: it
    /// treated enwords as a base pack).
    static func pendingPacks(
        catalog: [CloudDictionary],
        hasBase: Bool,
        importedVersion: (CloudDictionary) -> String?
    ) -> [CloudDictionary] {
        let known = catalog.filter(\.isKnownKind)
        var pending: [CloudDictionary] = []
        if !hasBase {
            if let base = known.first(where: \.isBase) {
                pending.append(base)
            }
        } else {
            pending += known.filter {
                $0.isBase
                    && importedVersion($0) != nil
                    && importedVersion($0) != $0.version
            }
        }
        pending += known.filter {
            !$0.isBase
                && importedVersion($0) != $0.version
        }
        return pending
    }
}

/// Dictionary/learning substrate shared by both modes:
/// catalog + import, addon overlay, word-frequency
/// index, association/bigram/context/code/phrase
/// learning stores. Candidate ranking lives in
/// QuanpinEngine for both modes (merged engine);
/// shuangpin codes decode to pinyin before ranking.
final class Engine {
    static let shared = Engine()

    /// The active dictionary connection is the shared
    /// DictionaryDB (one handle/mmap/page cache for
    /// both modes); this engine owns only derived
    /// state (overlay, wordFreq, caches, learning).
    /// Addon overlay index: hashes of overlay rows plus the
    /// shadow base frequency for rows that displaced a base
    /// row (missing = new addon word, neutral floor below).
    /// A collision only mis-labels one row.
    ///
    /// Resident shape is the memory-mapped overlay-index.bin
    /// (sorted Int64 hashes, then sorted hash/score pairs)
    /// searched in place: the old Set<Int> + [Int: Int] heap
    /// copy cost ~4MB resident for data that already existed
    /// sorted on disk. Mapped clean pages are purgeable and
    /// do not count as heap footprint. Binary search is ~18
    /// unaligned loads versus a hash probe; contains runs
    /// per candidate row, and 18 simple compares is tens of
    /// nanoseconds against the ~0.02ms row queries around
    /// it. The heap fallback only exists when the index
    /// file could not be written/mapped after a rebuild.
    private struct OverlayIndex {
        var data: Data?
        var hashCount = 0
        var frequencyCount = 0
        var fallbackHashes: Set<Int> = []
        var fallbackFrequency: [Int: Int] = [:]

        var count: Int {
            data != nil ? hashCount : fallbackHashes.count
        }
        var isEmpty: Bool { count == 0 }
        var mappedBytes: Int { data?.count ?? 0 }

        func contains(_ hash: Int) -> Bool {
            guard let data else {
                return fallbackHashes.contains(hash)
            }
            return data.withUnsafeBytes { raw in
                var lo = 0
                var hi = hashCount - 1
                while lo <= hi {
                    let mid = (lo + hi) / 2
                    let entry = Int(bitPattern: UInt(
                        raw.loadUnaligned(
                            fromByteOffset: 24 + mid * 8,
                            as: UInt64.self).littleEndian))
                    if entry == hash { return true }
                    if entry < hash { lo = mid + 1 }
                    else { hi = mid - 1 }
                }
                return false
            }
        }

        func frequency(_ hash: Int) -> Int? {
            guard let data else {
                return fallbackFrequency[hash]
            }
            let base = 24 + hashCount * 8
            return data.withUnsafeBytes { raw in
                var lo = 0
                var hi = frequencyCount - 1
                while lo <= hi {
                    let mid = (lo + hi) / 2
                    let offset = base + mid * 12
                    let entry = Int(bitPattern: UInt(
                        raw.loadUnaligned(
                            fromByteOffset: offset,
                            as: UInt64.self).littleEndian))
                    if entry == hash {
                        return Int(Int32(bitPattern:
                            raw.loadUnaligned(
                                fromByteOffset: offset + 8,
                                as: UInt32.self).littleEndian))
                    }
                    if entry < hash { lo = mid + 1 }
                    else { hi = mid - 1 }
                }
                return nil
            }
        }
    }
    private var overlay = OverlayIndex()
    /// Neutral frequency for an addon word with no base row.
    /// Measured on the merged dictionary (base 2026.12.14.1 +
    /// adult/poetry/adult-plus/expand, 163583 overlay keys,
    /// only 12851 with a base shadow): base 2-syllable rows
    /// have median score 3925 and per-code top-1 median 4115,
    /// so the old 4000 floor sat above the common word for
    /// 42% of 2-syllable codes -- an addon-only word the user
    /// never picked ranked first for 1323 codes (2.35%) and
    /// in the exact top 5 for 7.4%. At 3300 addon-first drops
    /// to 0.31% of codes and the merged-dictionary eval
    /// improves top1 169->171, top5 215->216 of 235; 3500
    /// keeps that eval (171/216) with addon-first at 0.70%,
    /// so addon words step back without sinking too far:
    /// typed in full one still shows in the top 10 for at
    /// least 97.9% of codes that have one (the 3300 figure;
    /// a higher floor only ranks it higher), and one pick
    /// then learns it up. Addon packs supplement; they do
    /// not outrank daily words.
    private static let neutralFrequency = 3500
    /// Learning tables with unsaved changes. persist writes
    /// only dirty tables: rewriting every table on every
    /// debounced persist re-encoded the whole learning
    /// state (and, for the suite-resident tables, made
    /// CFPreferences re-serialize the shared suite) even
    /// when only one word was learned.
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
    /// Cold-start substrate (overlay index + wordfreq
    /// index) build completion, guarded by its own
    /// lock: the model prewarm gates on it so the two
    /// cold transients (addon-state JSON decode /
    /// wordfreq rebuild scan, MLModel specialization)
    /// never stack. A fixed 1.5s stagger was not a
    /// gate: on a fingerprint-mismatch launch the
    /// substrate decode outlasts the delay and the
    /// load transient lands on top of it (1.0.16 cold
    /// log: mem 50.5, blocksInUse 529225, model
    /// ane-loading[], no typing yet).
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

    /// Lock-free-ish snapshot for the strip path: refreshTopBar
    /// reads hasDictionary/dictionaryGeneration on the main
    /// thread per refresh, and taking accessLock there blocked
    /// the strip behind a whole background compute (strip p95
    /// 24.44ms on device, matching compute p95). Writers hold
    /// accessLock and publish under snapshotLock (lock order
    /// access -> snapshot); readers take snapshotLock only,
    /// held for two word copies, never during compute.
    private let snapshotLock = NSLock()
    private var snapshotHasDictionary = false
    private var snapshotGeneration = 0
    /// Published overlay snapshot for lock-free readers
    /// outside accessLock (quanpin Row.freq probes on
    /// its own lock while a reload rebuilds the index
    /// under accessLock). OverlayIndex is a value type
    /// over immutable mapped data / COW collections;
    /// publishing swaps the whole value under
    /// snapshotLock and readers copy it out, so no
    /// reader ever sees a half-rebuilt index.
    private var overlaySnapshot = OverlayIndex()

    /// Caller must hold accessLock (init excepted).
    private func publishOverlay(_ index: OverlayIndex) {
        overlay = index
        snapshotLock.lock()
        overlaySnapshot = index
        snapshotLock.unlock()
    }

    private func currentOverlay() -> OverlayIndex {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return overlaySnapshot
    }

    /// Caller must hold accessLock (init excepted).
    private func publishDictionarySnapshot() {
        snapshotLock.lock()
        snapshotHasDictionary = DictionaryDB.shared.isOpen
        snapshotGeneration = dictionaryGenerationValue
        snapshotLock.unlock()
    }

    var hasDictionary: Bool {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return snapshotHasDictionary
    }

    /// Bumped whenever the open dictionary or its addon overlay
    /// changes, so the controller can tell whether its candidate
    /// list was computed against the current dictionary.
    private var dictionaryGenerationValue = 0
    var dictionaryGeneration: Int {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return snapshotGeneration
    }

    var activeDictionaryID: String? {
        Settings.defaults.string(forKey: "active_dict_id")
    }

    /// The host app now installs dictionaries into the
    /// shared container while this process may already hold
    /// the old DB open (the open handle keeps the old inode,
    /// so typing is never disturbed mid-update). On keyboard
    /// appear, compare the shared state snapshot and reopen
    /// when the app changed something. Returns true when a
    /// reopen happened, so the controller can recompute the
    /// current buffer against the new dictionary. Cheap:
    /// two suite reads when nothing changed; never called
    /// on the per-key path.
    @discardableResult
    func reloadIfDictionaryChanged() -> Bool {
        let current = Self.dictionaryStateSnapshot()
        accessLock.lock()
        defer { accessLock.unlock() }
        guard current != loadedDictionaryState,
              let active = activeDictionaryID else {
            // Record even when there is nothing to open yet
            // (first install still downloading in the app),
            // so the check stays a no-op until state moves.
            loadedDictionaryState = current
            return false
        }
        // Versions are recorded by the app only after the
        // new file is swapped in, so a changed snapshot
        // means the file on disk is complete. If the open
        // still fails, keep the snapshot stale so the next
        // appear retries instead of wedging on no dictionary.
        guard openDictionaryUnlocked(id: active) else {
            return false
        }
        loadedDictionaryState = Self.dictionaryStateSnapshot()
        return true
    }

    /// Snapshot of the shared dictionary state (active id +
    /// recorded versions) this process has open. The host
    /// app installs dictionaries into the shared container
    /// and records versions in the shared suite; the
    /// keyboard compares on appear and reopens when they
    /// differ (reloadIfDictionaryChanged). Guarded by
    /// accessLock after init.
    private var loadedDictionaryState: String

    private static func dictionaryStateSnapshot() -> String {
        let versions = Self.recordedDictVersions()
        let active = Settings.defaults
            .string(forKey: "active_dict_id") ?? ""
        return active + "|" + versions.keys.sorted()
            .map { $0 + "=" + (versions[$0] ?? "") }
            .joined(separator: "|")
    }

    /// Load a learning table from its JSON file, migrating
    /// the pre-file suite value on first launch: write the
    /// file first, and only once it is safely on disk
    /// delete the suite key (plus the keyboard's legacy
    /// standard-defaults copy, so Settings.migrateIfNeeded
    /// can never resurrect the stale value). If the file
    /// write fails the legacy keys stay and needsPersist
    /// asks the next debounced persist to retry as a file
    /// write. A corrupt file falls back to the legacy
    /// value when one still exists. Old data is never
    /// dropped before its replacement exists.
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
        if let active = activeDictionaryID {
            // Do not decode addon state synchronously in init:
            // candidates compute without overlay layering for the
            // first moments, then the index lands, caches drop
            // and generation bumps so the strip recomputes. With
            // the binary index this is milliseconds; the legacy
            // first-launch JSON decode happens off the main
            // thread instead of spiking memory during launch.
            openDictionaryUnlocked(id: active, reloadOverlay: false)
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                // Cold-start attribution: substrate delta
                // in stagedelta separates overlay/wordfreq
                // build from the model-load transient the
                // prewarm gate serializes behind it.
                let substrateBeforeMB = PerfLog.footprintMB()
                defer {
                    PerfLog.recordStageDelta(
                        "substrate",
                        beforeMB: substrateBeforeMB)
                }
                accessLock.lock()
                retireMergedOverlays(
                    baseVersion: Self
                        .recordedDictVersions()[active]
                        ?? "")
                reloadAddonKeys()
                // Every overlay-dependent cache: candidates may
                // already have computed (and memoized) against
                // the pre-overlay dictionary in the first moments.
                cacheRegistry.clearAll()
                dictionaryGenerationValue &+= 1
        publishDictionarySnapshot()
                buildWordFreqIndex(
                    path: dictionaryURL(id: active).path,
                    generation: dictionaryGenerationValue)
                accessLock.unlock()
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: .dictionaryOverlayLoaded, object: nil)
                }
            }
        } else {
            markSubstrateReady()
        }
    }

    // MARK: - Cloud dictionary import

    private func dictionaryURL(id: String) -> URL {
        dictsURL.appendingPathComponent("\(id).db")
    }

    /// Recorded pack versions (id -> version, plus
    /// "<addon>@base" markers) in the shared suite.
    /// One reader/writer pair for the whole engine:
    /// this used to be a dozen inline
    /// dictionary(forKey:) reads that could drift.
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

    func importedVersion(id: String) -> String? {
        let versions = Self.recordedDictVersions()
        guard FileManager.default.fileExists(atPath: dictionaryURL(id: id).path)
        else { return nil }
        return versions[id]
    }

    /// Addon packs merge into the base DB, so they have no own .db file.
    /// A recorded addon version only counts while it was merged into
    /// the CURRENT base id+version: replacing the base DB drops the
    /// merged rows, so the addon must become pending again instead of
    /// showing 已最新 forever. Older installs have no marker and will
    /// re-merge once (upserts/deletes are idempotent), then record it.
    func importedVersion(_ dictionary: CloudDictionary) -> String? {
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
        if dictionary.isAddon {
            let versions = Self.recordedDictVersions()
            guard let version = versions[dictionary.id],
                  let baseID = activeDictionaryID,
                  let baseVersion = versions[baseID],
                  versions[dictionary.id + "@base"]
                    == baseID + "|" + baseVersion
            else { return nil }
            // Dual-key repair: an old build that downloaded
            // a dual pack merged only the three-column
            // upserts (pinyin/initials NULL) and recorded
            // the new version. Its addon state has no
            // five-column rows; treat it as not imported
            // so this build re-downloads and re-merges
            // with pinyin instead of claiming 已最新.
            if version == dictionary.version,
               let state = loadAddonState(id: dictionary.id),
               !state.rows.contains(where: { $0.count == 5 }) {
                return nil
            }
            return version
        }
        return importedVersion(id: dictionary.id)
    }

    // MARK: - Addon overlay state

    private func addonStateURL(id: String) -> URL {
        dictsURL.appendingPathComponent("\(id).addon.json")
    }

    private func loadAddonState(id: String) -> AddonState? {
        guard let data = try? Data(contentsOf: addonStateURL(id: id)),
              let state = try? JSONDecoder().decode(AddonState.self, from: data),
              state.addonID == id,
              Self.rowDict(state.rows) != nil,
              Self.rowDict(state.shadow) != nil
        else { return nil }
        return state
    }

    private func allAddonStates() -> [AddonState] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dictsURL, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasSuffix(".addon.json") }
            .compactMap {
                loadAddonState(id: String(
                    $0.lastPathComponent.dropLast(".addon.json".count)))
            }
    }

    /// Best-effort write, but a failed one is detectable: the state
    /// then disagrees with dict_versions (see
    /// addonStateIsConsistent) and the next addon update treats it
    /// as untrusted and rebuilds it from one full addon download
    /// instead of silently trusting its shadows.
    private func saveAddonState(_ state: AddonState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(
            at: dictsURL, withIntermediateDirectories: true)
        try? data.write(to: addonStateURL(id: state.addonID),
                        options: .atomic)
    }

    /// Packs merged wholesale into the base at
    /// 2026.12.18.1 (verified row by row): overlay
    /// state at or below the cap retires. Versions
    /// are zero-padded dates; lexicographic order is
    /// chronological (pinned by test).
    private static let retiredOverlays:
        [(id: String, upTo: String)] = [
            ("natural-expand", "2026.12.16.1"),
            ("natural-symbols", "2026.12.18.1"),
        ]

    static func overlayRetired(id: String,
                               version: String,
                               baseVersion: String) -> Bool {
        guard baseVersion >= "2026.12.18.1",
              !version.isEmpty else { return false }
        return retiredOverlays.contains {
            $0.id == id && version <= $0.upTo
        }
    }

    /// Cold-start retirement on recorded versions
    /// (decoding state JSON would reintroduce the
    /// launch peak the binary index avoids).
    private func retireMergedOverlays(
        baseVersion: String
    ) {
        let versions = Self.recordedDictVersions()
        var updates: [String: String] = [:]
        for (id, _) in Self.retiredOverlays {
            guard let version = versions[id],
                  Self.overlayRetired(
                      id: id, version: version,
                      baseVersion: baseVersion)
            else { continue }
            try? FileManager.default.removeItem(
                at: addonStateURL(id: id))
            updates[id] = ""
            updates[id + "@base"] = ""
        }
        if !updates.isEmpty {
            recordDictVersions(updates)
        }
    }

    private static func rowKey(_ code: String, _ word: String) -> String {
        code + "\u{1}" + word
    }

    /// Rows keyed by code+word; nil if any row is
    /// malformed, so a bad payload fails instead of
    /// half-applying. Rows are [code, word, score] or
    /// dual-key [code, word, score, pinyin, initials];
    /// when both shapes carry the same key the dual row
    /// wins (it is strictly more information).
    private static func rowDict(_ rows: [[String]]) -> [String: [String]]? {
        var dict: [String: [String]] = [:]
        for row in rows {
            guard row.count == 3 || row.count == 5,
                  Int32(row[2]) != nil else { return nil }
            let key = rowKey(row[0], row[1])
            if let existing = dict[key], existing.count == 5,
               row.count == 3 {
                continue
            }
            dict[key] = row
        }
        return dict
    }

    /// Merge a payload's dual rows into its upserts:
    /// three-column rows with a dual entry become
    /// five-column rows the merge writes with pinyin.
    private static func dualRows(
        _ payload: PatchPayload
    ) -> [String: [String]]? {
        guard var rows = rowDict(payload.upserts) else {
            return nil
        }
        for dual in payload.dual ?? [] {
            guard dual.count == 4 else { return nil }
            let key = rowKey(dual[0], dual[1])
            if let row = rows[key] {
                rows[key] = [row[0], row[1], row[2],
                             dual[2], dual[3]]
            }
        }
        return rows
    }

    /// Current rows for `keys` in a DB file (missing key = no row).
    /// Used to capture shadow base rows before an overlay lands.
    private static func rows(in dbURL: URL,
                             keys: [String]) -> [String: [String]]? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &handle,
                              SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle else { return nil }
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        // Unified DBs carry pinyin/initials; shadow rows
        // must capture them or restoring a shadow would
        // null the quanpin keys again. Old three-column
        // DBs fall back to the score-only query.
        var dual = true
        if sqlite3_prepare_v2(handle,
              "SELECT score, pinyin, initials FROM entries "
              + "WHERE code=? AND word=?",
              -1, &stmt, nil) != SQLITE_OK {
            dual = false
            guard sqlite3_prepare_v2(handle,
                  "SELECT score FROM entries "
                  + "WHERE code=? AND word=?",
                  -1, &stmt, nil) == SQLITE_OK, let stmt
            else { return nil }
        }
        guard let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var found: [String: [String]] = [:]
        for key in keys {
            let parts = key.split(separator: "\u{1}", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, String(parts[0]), -1, transient)
            sqlite3_bind_text(stmt, 2, String(parts[1]), -1, transient)
            if sqlite3_step(stmt) == SQLITE_ROW {
                var row = [String(parts[0]), String(parts[1]),
                           String(sqlite3_column_int(stmt, 0))]
                if dual,
                   let pinyin = sqlite3_column_text(stmt, 1),
                   let initials = sqlite3_column_text(stmt, 2) {
                    row.append(String(cString: pinyin))
                    row.append(String(cString: initials))
                }
                found[key] = row
            }
        }
        return found
    }

    /// A state is only trusted when it agrees with dict_versions:
    /// the recorded addon version is the state's version and the
    /// "@base" marker names exactly the base the state says its
    /// rows/shadows were merged into. Anything else means a state
    /// write was lost (extension killed between the DB swap that
    /// recorded the versions and the state save, or the save
    /// failed), so the shadows may not describe the DB on disk.
    /// Untrusted states are never used for shadow capture or
    /// restore decisions; the addon is rebuilt from a full
    /// download instead (see downloadFullAddon).
    private func addonStateIsConsistent(
        _ state: AddonState, versions: [String: String]
    ) -> Bool {
        versions[state.addonID] == state.version
            && versions[state.addonID + "@base"]
                == state.baseID + "|" + state.baseVersion
    }

    private enum OverlayPresence { case present, absent, partial }

    /// Whether a DB file actually contains a state's overlay rows,
    /// verified row by row instead of inferred from the marker.
    /// The marker alone cannot tell: switching base A -> B -> A
    /// leaves the overlay in A's file while the marker names B,
    /// and a lost state save leaves the overlay in the DB while
    /// the marker has already moved. Assuming "marker mismatch
    /// means pure base" in those cases recaptures shadows from
    /// overlay rows, after which addon deletes restore the adult
    /// score and dropped words never leave. `.partial` (some rows
    /// present, some not) is an inconsistent DB: callers must not
    /// merge on top of it, they fall back to a full addon
    /// download that cleans the old rows out first. Nil = the DB
    /// could not be read.
    private func overlayPresence(of state: AddonState,
                                 in dbURL: URL) -> OverlayPresence? {
        guard let rows = Self.rowDict(state.rows) else { return nil }
        if rows.isEmpty { return .present }
        guard let found = Self.rows(in: dbURL, keys: Array(rows.keys))
        else { return nil }
        // Compare code/word/score, plus pinyin when the
        // state row carries it: a legacy three-column
        // state over a dual-key DB is still "present".
        let matches = rows.filter { entry in
            guard let row = found[entry.key],
                  row.count >= 3, entry.value.count >= 3,
                  Array(row.prefix(3))
                      == Array(entry.value.prefix(3))
            else { return false }
            return entry.value.count < 5
                || (row.count == 5
                    && row[3] == entry.value[3])
        }.count
        if matches == rows.count { return .present }
        return matches == 0 ? .absent : .partial
    }

    /// Patch chain from `local` to the catalog version, or nil when
    /// no chain reaches it (caller then falls back to full download).
    private func patchChain(for dictionary: CloudDictionary,
                            from local: String) -> [DictionaryPatch]? {
        guard local != dictionary.version,
              let patches = dictionary.patches, !patches.isEmpty
        else { return nil }
        var chain: [DictionaryPatch] = []
        var cursor = local
        var visited: Set<String> = [cursor]
        while cursor != dictionary.version, chain.count < 32,
              let next = patches.first(where: { $0.from == cursor }),
              !visited.contains(next.to) {
            chain.append(next)
            cursor = next.to
            visited.insert(cursor)
        }
        return cursor == dictionary.version && !chain.isEmpty ? chain : nil
    }

    /// Operations that merge `newRows` as the overlay of `state`
    /// into a DB copy, plus the resulting state. `overlayPresent`
    /// says whether the DB copy already contains the state's old
    /// rows (same base) or is a pure base DB (base just replaced):
    /// shadows are kept in the first case and recaptured from the
    /// DB copy in the second. Overlay rows removed by the new pack
    /// restore their shadow base row instead of vanishing.
    private func overlayMerge(state: AddonState,
                              newRows: [String: [String]],
                              version: String,
                              overlayPresent: Bool,
                              dbURL: URL)
        -> (payload: PatchPayload, state: AddonState)? {
        let oldRows = Self.rowDict(state.rows) ?? [:]
        let oldShadow = Self.rowDict(state.shadow) ?? [:]
        // Base rows under keys the overlay does not already cover.
        let uncovered = newRows.keys.filter { oldRows[$0] == nil || !overlayPresent }
        guard let baseRows = Self.rows(in: dbURL, keys: Array(uncovered))
        else { return nil }
        var shadow: [String: [String]] = [:]
        for key in newRows.keys {
            if overlayPresent, oldRows[key] != nil {
                if let row = oldShadow[key] { shadow[key] = row }
            } else if let row = baseRows[key] {
                shadow[key] = row
            }
        }
        var upserts: [[String]] = []
        var deletes: [[String]] = []
        for (key, row) in newRows
        where !overlayPresent || oldRows[key] != row {
            upserts.append(row)
        }
        if overlayPresent {
            for key in oldRows.keys where newRows[key] == nil {
                if let row = oldShadow[key] {
                    upserts.append(row)  // restore displaced base row
                } else {
                    deletes.append([oldRows[key]![0], oldRows[key]![1]])
                }
            }
        }
        var newState = state
        newState.version = version
        newState.rows = newRows.values.sorted { $0[0] + $0[1] < $1[0] + $1[1] }
        newState.shadow = shadow.values.sorted { $0[0] + $0[1] < $1[0] + $1[1] }
        return (PatchPayload(from: state.version, to: version,
                             upserts: upserts, deletes: deletes), newState)
    }

    @discardableResult
    private func openDictionary(id: String) -> Bool {
        accessLock.lock()
        defer { accessLock.unlock() }
        return openDictionaryUnlocked(id: id)
    }

    /// Caller must hold accessLock (init excepted: no other
    /// thread can reach the engine yet).
    @discardableResult
    private func openDictionaryUnlocked(id: String,
                                        reloadOverlay: Bool = true) -> Bool {
        // One shared connection (DictionaryDB): closing
        // and reopening it here is immediately visible
        // to quanpin too, whose derived caches drop via
        // its generation check on next use/appear. All
        // derived caches go through the registry --
        // the old hand list cleared four of them twice.
        cacheRegistry.clearAll()
        let path = dictionaryURL(id: id).path
        Self.ensureWordIndex(atPath: path)
        guard DictionaryDB.shared.open(path: path) else {
            publishDictionarySnapshot()
            return false
        }
        Settings.defaults.set(id, forKey: "active_dict_id")
        if reloadOverlay { reloadAddonKeys() }
        dictionaryGenerationValue &+= 1
        publishDictionarySnapshot()
        // Build the word-frequency index only once the overlay
        // is loaded: it snapshots the overlay index,
        // and building during overlay decode would stack both
        // memory peaks. Callers that defer the overlay reload
        // (init, dictionary swap) start the build themselves
        // after reloading.
        if reloadOverlay {
            buildWordFreqIndex(path: path,
                               generation: dictionaryGenerationValue)
        }
        return true
    }

    /// Stable 64-bit FNV-1a over the row key. String.hashValue is
    /// seeded per process, so it cannot be persisted; the overlay
    /// index below is written to disk and must hash identically
    /// across launches.
    private static func stableHash(_ key: String) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return Int(bitPattern: UInt(hash))
    }

    /// stableHash(rowKey(code, word)) without building
    /// the key string: frequencyScore runs per fetched
    /// row per keystroke, and the concatenation was a
    /// heap string per row just to hash and drop it.
    /// Byte-identical input (code, 0x01, word), so
    /// persisted overlay hashes are unchanged.
    private static func stableHash(
        code: String, word: String
    ) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in code.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        hash ^= 1
        hash &*= 0x100000001b3
        for byte in word.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return Int(bitPattern: UInt(hash))
    }

    private var overlayIndexURL: URL {
        dictsURL.appendingPathComponent("overlay-index.bin")
    }

    /// Cheap fingerprint of everything reloadAddonKeys depends on:
    /// active base, recorded versions, and each addon state file's
    /// name/size/mtime. Stat only -- never decodes state JSON.
    private func overlayFingerprint() -> UInt64 {
        let versions = Self.recordedDictVersions()
        var parts = ["active=" + (activeDictionaryID ?? "")]
        for key in versions.keys.sorted() {
            parts.append(key + "=" + (versions[key] ?? ""))
        }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dictsURL, includingPropertiesForKeys:
                [.fileSizeKey, .contentModificationDateKey])) ?? []
        for file in files
        where file.lastPathComponent.hasSuffix(".addon.json") {
            let values = try? file.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = values?.fileSize ?? -1
            let mtime = values?.contentModificationDate?
                .timeIntervalSince1970 ?? -1
            parts.append("\(file.lastPathComponent):\(size):\(mtime)")
        }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in parts.sorted().joined(separator: "|").utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash
    }

    /// Compact binary overlay index: header (magic, version,
    /// fingerprint, counts), sorted Int64 hashes, then
    /// (Int64 hash, Int32 frequency) pairs. ~104918 hashes +
    /// ~12851 pairs is about 1.0MB on disk and reads in
    /// milliseconds, versus fully JSON-decoding three addon
    /// state files (104918 rows, 20-40MB transient) on every
    /// extension launch -- the jetsam peak this replaces.
    private func loadOverlayIndex(fingerprint: UInt64)
        -> OverlayIndex? {
        // Mapped, not read: the bytes stay file-backed and
        // purgeable; only the header is touched here.
        guard let data = try? Data(
            contentsOf: overlayIndexURL,
            options: .alwaysMapped),
              data.count >= 24 else { return nil }
        func u32(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
            }.littleEndian
        }
        func u64(_ offset: Int) -> UInt64 {
            data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            }.littleEndian
        }
        guard u32(0) == 0x5650_4F53,  // magic, LE bytes "SOPV"
              u32(4) == 1,
              u64(8) == fingerprint else { return nil }
        let hashCount = Int(u32(16))
        let freqCount = Int(u32(20))
        guard hashCount >= 0, freqCount >= 0,
              data.count == 24 + hashCount * 8 + freqCount * 12
        else { return nil }
        return OverlayIndex(data: data,
                            hashCount: hashCount,
                            frequencyCount: freqCount)
    }

    private func saveOverlayIndex(
        fingerprint: UInt64,
        hashes: Set<Int>,
        frequency: [Int: Int]
    ) {
        var data = Data()
        func append32(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func append64(_ value: UInt64) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        append32(0x5650_4F53)  // magic, LE bytes "SOPV"
        append32(1)
        append64(fingerprint)
        append32(UInt32(hashes.count))
        append32(UInt32(frequency.count))
        for hash in hashes.sorted() {
            append64(UInt64(bitPattern: Int64(hash)))
        }
        for (hash, score) in frequency.sorted(by: { $0.key < $1.key }) {
            append64(UInt64(bitPattern: Int64(hash)))
            append32(UInt32(bitPattern: Int32(score)))
        }
        try? FileManager.default.createDirectory(
            at: dictsURL, withIntermediateDirectories: true)
        try? data.write(to: overlayIndexURL, options: .atomic)
    }

    /// Rebuild overlay indexes from consistent addon state.
    /// Inconsistent states are ignored: the next update rebuilds
    /// them. Until then we do not relabel rows we cannot prove.
    /// Fast path reads the binary index when its fingerprint
    /// still matches; any mismatch (first launch after upgrade,
    /// addon import/update, corrupt index) falls back to decoding
    /// state JSON once and rewriting the index (self-healing).
    private func reloadAddonKeys() {
        let fingerprint = overlayFingerprint()
        if let mapped = loadOverlayIndex(
            fingerprint: fingerprint) {
            publishOverlay(mapped)
            return
        }
        let versions = Self.recordedDictVersions()
        let active = activeDictionaryID
        var hashes = Set<Int>()
        var frequency: [Int: Int] = [:]
        // Stream states one file at a time: allAddonStates()
        // retained every decoded state (149k rows of string
        // arrays) at once, a 20-40MB transient whose arena
        // pages stayed in the footprint after release.
        let stateFiles = (try? FileManager.default
            .contentsOfDirectory(at: dictsURL,
                                 includingPropertiesForKeys: nil))
            ?? []
        for file in stateFiles
        where file.lastPathComponent.hasSuffix(".addon.json") {
            // One pool per state file: JSON decode of
            // ~50-180k string-array rows autoreleases
            // Foundation objects that otherwise stay
            // live until the whole substrate block ends,
            // stacking on the model-load transient.
            autoreleasepool {
                let id = String(file.lastPathComponent
                    .dropLast(".addon.json".count))
                guard let state = loadAddonState(id: id),
                      state.baseID == active,
                      addonStateIsConsistent(
                          state, versions: versions)
                else { return }
                let shadow = Self.rowDict(state.shadow) ?? [:]
                for row in state.rows where row.count >= 2 {
                    let key = Self.rowKey(row[0], row[1])
                    let hash = Self.stableHash(key)
                    hashes.insert(hash)
                    if let base = shadow[key], base.count >= 3,
                       let score = Int(base[2]),
                       row[0].count <= 2
                           || score
                               <= EngineConstants
                                   .dailyScoreCeiling {
                        frequency[hash] = score
                    }
                }
            }
        }
        saveOverlayIndex(fingerprint: fingerprint,
                         hashes: hashes, frequency: frequency)
        if let mapped = loadOverlayIndex(
            fingerprint: fingerprint) {
            // Resident shape is the mapping; drop the heap
            // rebuild copies before asking for pages back.
            publishOverlay(mapped)
            hashes = []
            frequency = [:]
        } else {
            // Index file unwritable/unmappable: keep the
            // heap copy rather than lose overlay layering.
            publishOverlay(OverlayIndex(
                frequencyCount: frequency.count,
                fallbackHashes: hashes,
                fallbackFrequency: frequency))
        }
        // The JSON decode peak is dead now; hand its pages
        // back instead of sitting at the peak footprint.
        ArenaRelief.boundary()
    }

    private func rowHash(_ code: String, _ word: String) -> Int {
        Self.stableHash(code: code, word: word)
    }

    /// Frequency lane. Addon stored scores are source priority, not
    /// frequency: use the displaced base row's score, or the neutral
    /// floor when the addon word is new. Exact full-code does not
    /// call this.
    /// True when frequencyScore falls to the neutral
    /// floor (addon priority, no shadow): placeholder,
    /// not frequency evidence (quanpin cap anchor).
    func frequencyScoreIsNeutral(_ code: String,
                                  _ word: String,
                                  _ stored: Int) -> Bool {
        if Self.symbolFrequency(word, stored) != nil {
            return true
        }
        let hash = rowHash(code, word)
        let overlay = currentOverlay()
        guard overlay.contains(hash) else {
            return code.count > 2
                && stored > EngineConstants.dailyScoreCeiling
        }
        if let shadow = overlay.frequency(hash),
           code.count <= 2
               || shadow <= EngineConstants.dailyScoreCeiling {
            return false
        }
        // Rare-char addon rows carry a real low
        // frequency score (<= ceiling), not source
        // priority: that is evidence, not neutral.
        if overlay.frequency(hash) == nil,
           stored <= EngineConstants.dailyScoreCeiling {
            return false
        }
        return true
    }

    /// Symbol-pack rows （摄氏度 -> ℃, tools/
    /// build_symbol_addon.py): the word carries no Han
    /// and its stored score is source priority within
    /// the symbol set. Flattening every symbol to the
    /// neutral floor ties them all and text sort decides
    /// （箭头 would head with whatever scalar sorts
    /// first); keep a small priority offset over the
    /// floor instead, capped so a symbol still sits
    /// behind the name word itself, never over daily
    /// words. Han addon words are untouched.
    private static func symbolFrequency(
        _ word: String, _ stored: Int
    ) -> Int? {
        guard stored > EngineConstants.dailyScoreCeiling,
              !word.unicodeScalars.contains(where: {
                  (0x3400...0x9FFF).contains($0.value)
              })
        else { return nil }
        return neutralFrequency
            + min(120, max(0, (stored - 8500) / 2))
    }

    func frequencyScore(_ code: String, _ word: String, _ stored: Int) -> Int {
        // Symbol rows never carry frequency evidence,
        // whatever the code length: the four
        // single-syllable symbols （· ° ∠ ㇏, stored
        // 8650) escaped the neutral flattening through
        // the code.count <= 2 exemption below and the
        // beam composed ㇏我也 / 问° (2026-12-21 log).
        if let symbol = Self.symbolFrequency(word, stored) {
            return symbol
        }
        let hash = rowHash(code, word)
        let overlay = currentOverlay()
        guard overlay.contains(hash) else {
            // Stored score above the daily ceiling on a
            // multi-syllable code is addon source priority
            // (8100-9200), not frequency. It reaches here
            // only when the overlay index has not landed yet
            // (first moments after launch) or its state was
            // lost while the rows stayed merged; either way
            // it must not outrank every daily word. The base
            // dictionary has exactly two such rows, both
            // 5-syllable proper names, and single characters
            // (code.count == 2, 的 7886) are exempt.
            if code.count > 2, stored > EngineConstants.dailyScoreCeiling {
                return Self.symbolFrequency(word, stored)
                    ?? Self.neutralFrequency
            }
            return stored
        }
        // The shadow score itself can be addon priority:
        // packs merge sequentially, so a later pack
        // displacing an earlier pack's row records that
        // row (8100-9200) as the "base" shadow. Device
        // jide: 己的 shadow 8836 outranked 记得 5809+500
        // even though exact already used frequencyScore.
        // A multi-syllable shadow above the daily ceiling
        // is not frequency evidence; fall to neutral.
        if let shadow = overlay.frequency(hash),
           code.count <= 2 || shadow <= EngineConstants.dailyScoreCeiling {
            return shadow
        }
        // No shadow and stored at/below the daily
        // ceiling: the pack priced this row on the
        // frequency scale itself (natural-rare
        // single chars, 600-2600), so use it as-is
        // instead of lifting rare chars to the
        // neutral floor among daily words. Priority
        // packs store 8100-9200 and still flatten.
        if overlay.frequency(hash) == nil,
           stored <= EngineConstants.dailyScoreCeiling {
            return stored
        }
        return Self.symbolFrequency(word, stored)
            ?? Self.neutralFrequency
    }

    /// Shipped base packs carry the entries table only: the four
    /// query indexes are most of the merged pack on disk and gzip
    /// barely shrinks them (184MB download), while the table alone
    /// is 150MB / 66MB gzipped. Indexes are derived data, so build
    /// them here once at import (background staging path in
    /// downloadFullDictionary / applyPatches) instead of shipping
    /// them; later opens see them and skip. Every index is load-
    /// bearing: code (overlay merge, DISTINCT code), pinyin (exact
    /// lane), initials (initials/prefix lanes), word (assoc,
    /// charScore, word range) -- none can be dropped, only
    /// deferred to import. Internal (not private) for tests.
    ///
    /// The pinyin/initials indexes are covering (they carry the
    /// code/pinyin/word columns every quanpin lane selects):
    /// device counters (2026-12-21 log) put the dangling exact
    /// probe at ~50 materialised rows for 3.68ms with a 128MB
    /// mmap window over a 431MB file -- the cost is scattered
    /// cold table pages per row, not scan CPU, and only an
    /// index-only probe removes those touches. Offline merged
    /// pack: pinyin index 70 -> 132MB, initials 42 -> 145MB,
    /// file 411 -> 575MB, index build 9.2 -> 14.3s on the build
    /// VM (one-time import cost, download unchanged). Existing
    /// installed packs keep their old non-covering indexes --
    /// existence is checked by name, so nothing rebuilds on the
    /// keyboard open path; the covering form arrives with the
    /// next pack import, and queryExactPinyins picks its shape
    /// from the installed index definition.
    static func ensureWordIndex(atPath path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil)
                == SQLITE_OK, let handle else { return }
        defer { sqlite3_close(handle) }
        func indexExists(_ name: String) -> Bool {
            var stmt: OpaquePointer?
            var exists = false
            if sqlite3_prepare_v2(handle,
                "SELECT 1 FROM sqlite_master WHERE type='index' AND name=?",
                -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, name, -1,
                    unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                exists = sqlite3_step(stmt) == SQLITE_ROW
            }
            sqlite3_finalize(stmt)
            return exists
        }
        let wanted: [(String, String)] = [
            ("idx_code_word",
             "CREATE INDEX idx_code_word "
                 + "ON entries (code, score DESC, word)"),
            ("idx_qp_pinyin",
             "CREATE INDEX idx_qp_pinyin "
                 + "ON entries (pinyin, score DESC,"
                 + " code, word)"),
            ("idx_qp_initials",
             "CREATE INDEX idx_qp_initials "
                 + "ON entries (initials, score DESC,"
                 + " code, pinyin, word)"),
            ("idx_word",
             "CREATE INDEX idx_word ON entries (word, score DESC)"),
        ]
        let missing = wanted.filter { !indexExists($0.0) }
        guard !missing.isEmpty else { return }
        // Bound the build's footprint: sort spill goes to a temp
        // file, page cache capped at 8MB. Building four indexes
        // over 2.79M rows must not spike the extension (import
        // can run in the keyboard via pending requests); the
        // default cache/temp settings are sized for desktops.
        sqlite3_exec(handle,
                     "PRAGMA temp_store=FILE;"
                         + "PRAGMA cache_size=-8192",
                     nil, nil, nil)
        for (_, sql) in missing {
            sqlite3_exec(handle, sql, nil, nil, nil)
        }
        // The covering code index supersedes the legacy one.
        sqlite3_exec(handle, "DROP INDEX IF EXISTS idx_code",
                     nil, nil, nil)
    }

    /// Download progress: fraction in [0,1], bytes
    /// received, total bytes (manifest-declared when the
    /// server does not send a length). Fires on the main
    /// queue, throttled by the delegate to whole-percent
    /// changes so SwiftUI state does not churn per chunk.
    typealias DictionaryProgress =
        (_ fraction: Double, _ received: Int64,
         _ total: Int64) -> Void

    /// Download to a temp file with progress; caller
    /// deletes the file. Host app downloads run on a
    /// background URLSession with resume data persisted
    /// in the shared container (DictionaryDownloader):
    /// backgrounding/killing the app or a network drop
    /// continues the transfer instead of restarting the
    /// 66MB pack. Keyboard pending channel is foreground
    /// (extensions cannot use background sessions) but
    /// shares the same resume state.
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
        if dictionary.isAddon {
            importAddon(dictionary, progress: progress,
                        completion: completion)
            return
        }
        if importedVersion(id: dictionary.id) == dictionary.version,
           Self.isValidDictionary(at: dictionaryURL(id: dictionary.id)) {
            let ok = openDictionary(id: dictionary.id)
            DispatchQueue.main.async {
                completion(ok ? .success(()) : .failure(EngineError.badDictionary))
            }
            return
        }
        // Same version but the file is corrupt: fall through to a full
        // re-download (patch chain only from a valid local DB).
        // Incremental path: chain patches from the local version, so
        // an update downloads only the changed rows.
        if let local = importedVersion(id: dictionary.id),
           Self.isValidDictionary(at: dictionaryURL(id: dictionary.id)),
           let chain = patchChain(for: dictionary, from: local) {
            applyPatches(chain, dictionary: dictionary,
                         localVersion: local,
                         progress: progress) { [weak self] result in
                // A patch that fails verification (bad sha/payload)
                // must not wedge updates forever: fall back to the
                // full package once. Network errors just report, a
                // full download would fail the same way.
                if case .failure(let error) = result,
                   let engineError = error as? EngineError,
                   engineError == .badDictionary
                       || engineError == .badCatalog {
                    self?.downloadFullDictionary(
                        dictionary, progress: progress,
                        completion: completion)
                } else {
                    completion(result)
                }
            }
            return
        }
        downloadFullDictionary(dictionary, progress: progress,
                               completion: completion)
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

    /// Full base package: first install, corrupt local file, or no
    /// patch chain from the local version. Saved addon overlays
    /// belonging to this base are re-merged into the staging DB
    /// locally, so replacing the base never re-downloads an addon
    /// package; an overlay that fails to re-merge is skipped and
    /// left pending instead of blocking the base update.
    private func downloadFullDictionary(
        _ dictionary: CloudDictionary,
        retried: Bool = false,
        progress: DictionaryProgress? = nil,
        completion: @escaping (Result<Void, Error>) -> Void) {
        guard let url = URL(string: dictionary.url) else {
            completion(.failure(EngineError.badCatalog))
            return
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 120
        downloadWithProgress(
            request: request,
            expectedBytes: Int64(dictionary.bytes),
            progress: progress
        ) { [weak self] result in
            guard let self else { return }
            let finish: (Result<Void, Error>) -> Void = { result in
                DispatchQueue.main.async { completion(result) }
            }
            let tempURL: URL
            switch result {
            case .failure(let error):
                finish(.failure(error))
                return
            case .success(let url):
                tempURL = url
            }
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard
                  Self.sha256(of: tempURL) == dictionary.sha256.lowercased(),
                  Self.isValidDictionary(at: tempURL)
            else {
                if !retried {
                    DictionaryDownloader.shared
                        .discard(for: url)
                    self.downloadFullDictionary(
                        dictionary, retried: true,
                        progress: progress,
                        completion: completion)
                } else {
                    finish(.failure(
                        EngineError.badDictionary))
                }
                return
            }
            let stagingURL = self.dictsURL
                .appendingPathComponent("\(dictionary.id).staging.db")
            do {
                try FileManager.default.createDirectory(
                    at: self.dictsURL, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: stagingURL)
                try FileManager.default.copyItem(at: tempURL, to: stagingURL)
            } catch {
                finish(.failure(error))
                return
            }
            // Shipped packs are table-only (indexes are derived
            // data, built here -- see ensureWordIndex). Build
            // before the overlay re-merge below: its per-row
            // DELETE/lookup by (code, word) is a full table scan
            // per row without idx_code_word.
            Self.ensureWordIndex(atPath: stagingURL.path)
            // Re-merge saved addon overlays into the fresh base and
            // recapture their shadows against it. Only overlays
            // that belong to this base dictionary: an addon merged
            // into a different base stays pending for that base
            // (importAddon merges it locally if this base becomes
            // active), it is not silently carried across. One
            // addon failing to re-merge must not block the base
            // update itself: skip it, leave it pending, and let a
            // later check-updates retry it on its own instead of
            // failing the whole base download forever on the same
            // state.
            let versions = Self.recordedDictVersions()
            var recordVersions = [dictionary.id: dictionary.version]
            var newStates: [AddonState] = []
            var retiredIDs: [String] = []
            for state in self.allAddonStates() {
                // Retired: rows already in this base;
                // re-merging recaptures them as shadows.
                // File deleted only on swap success, so
                // rollback keeps the overlay usable.
                if Self.overlayRetired(
                    id: state.addonID,
                    version: state.version,
                    baseVersion: dictionary.version) {
                    recordVersions[state.addonID] = ""
                    recordVersions[state.addonID
                        + "@base"] = ""
                    retiredIDs.append(state.addonID)
                    continue
                }
                // If the marker would claim this addon is merged
                // into the new base but we do not merge it below,
                // invalidate the marker so it shows pending
                // instead of a false 已最新 over a DB without the
                // overlay rows.
                func invalidateMarkerIfClaimingNewBase() {
                    if versions[state.addonID + "@base"]
                        == dictionary.id + "|" + dictionary.version {
                        recordVersions[state.addonID + "@base"] = ""
                    }
                }
                guard state.baseID == dictionary.id else {
                    invalidateMarkerIfClaimingNewBase()
                    continue
                }
                guard self.addonStateIsConsistent(state,
                                                  versions: versions),
                      let rows = Self.rowDict(state.rows),
                      let merged = self.overlayMerge(
                          state: state, newRows: rows,
                          version: state.version,
                          overlayPresent: false, dbURL: stagingURL),
                      Self.apply(merged.payload, to: stagingURL)
                else {
                    invalidateMarkerIfClaimingNewBase()
                    continue
                }
                var newState = merged.state
                newState.baseID = dictionary.id
                newState.baseVersion = dictionary.version
                newStates.append(newState)
                recordVersions[state.addonID] = state.version
                recordVersions[state.addonID + "@base"] =
                    dictionary.id + "|" + dictionary.version
            }
            guard Self.isValidDictionary(at: stagingURL) else {
                finish(.failure(EngineError.badDictionary))
                return
            }
            self.swapInDictionary(
                stagingURL: stagingURL, id: dictionary.id,
                recordVersions: recordVersions,
                onSuccess: { [weak self] in
                    newStates.forEach { self?.saveAddonState($0) }
                    for id in retiredIDs {
                        if let url = self?.addonStateURL(
                            id: id) {
                            try? FileManager.default
                                .removeItem(at: url)
                        }
                    }
                },
                completion: completion)
        }
    }

    /// Addon update, cheapest first:
    /// 1. already merged at this version into the current base: done;
    /// 2. saved overlay at this version but the base changed:
    ///    re-merge locally, no download;
    /// 3. patch chain from the merged version: download only the
    ///    changed addon rows (plus local re-merge first if the base
    ///    also changed);
    /// 4. otherwise (first merge, legacy install without overlay
    ///    state, no patch chain, or a state inconsistent with
    ///    dict_versions) download the full addon package, which
    ///    also rebuilds the overlay state.
    private func importAddon(_ dictionary: CloudDictionary,
                             progress: DictionaryProgress? = nil,
                             completion: @escaping (Result<Void, Error>) -> Void) {
        let finish: (Result<Void, Error>) -> Void = { result in
            DispatchQueue.main.async { completion(result) }
        }
        if importedVersion(dictionary) == dictionary.version, hasDictionary {
            finish(.success(()))
            return
        }
        guard let baseID = activeDictionaryID, hasDictionary,
              FileManager.default.fileExists(
                atPath: dictionaryURL(id: baseID).path) else {
            finish(.failure(EngineError.noBaseDictionary))
            return
        }
        let versions = Self.recordedDictVersions()
        let baseVersion = versions[baseID] ?? ""
        let recorded = versions[dictionary.id]
        // Local paths require a state that agrees with
        // dict_versions. An inconsistent state (lost save, killed
        // extension) is untrusted: fall through to the full
        // download, which cleans the old overlay rows out and
        // rebuilds the state instead of merging on top of
        // shadows that may not describe this DB.
        if let state = loadAddonState(id: dictionary.id),
           addonStateIsConsistent(state, versions: versions) {
            // Whether the overlay rows are already in this base
            // DB is verified against the DB itself inside
            // mergeAddonLocally, never inferred from the marker:
            // marker mismatch does not mean pure base (switching
            // bases back, lost state save). A partial overlay is
            // inconsistent and falls back to the full download.
            func localOrFull(chain: [DictionaryPatch]) {
                mergeAddonLocally(
                    state: state, dictionary: dictionary,
                    baseID: baseID, baseVersion: baseVersion,
                    chain: chain, progress: progress
                ) { [weak self] result in
                    if case .failure(let error) = result,
                       let engineError = error as? EngineError,
                       engineError == .badDictionary
                           || engineError == .badCatalog {
                        self?.downloadFullAddon(
                            dictionary, baseID: baseID,
                            baseVersion: baseVersion,
                            progress: progress,
                            completion: completion)
                    } else {
                        completion(result)
                    }
                }
            }
            if recorded == dictionary.version {
                // Base changed under a current overlay: local merge.
                localOrFull(chain: [])
                return
            }
            if let recorded,
               let chain = patchChain(for: dictionary, from: recorded) {
                localOrFull(chain: chain)
                return
            }
        }
        downloadFullAddon(dictionary, baseID: baseID,
                          baseVersion: baseVersion,
                          progress: progress,
                          completion: completion)
    }

    /// Apply a saved overlay (and optionally an addon patch chain)
    /// to a copy of the base DB. Downloads only the patch files.
    private func mergeAddonLocally(
        state: AddonState, dictionary: CloudDictionary,
        baseID: String, baseVersion: String,
        chain: [DictionaryPatch],
        progress: DictionaryProgress? = nil,
        completion: @escaping (Result<Void, Error>) -> Void) {
        let finish: (Result<Void, Error>) -> Void = { result in
            DispatchQueue.main.async { completion(result) }
        }
        // Copying the DB and re-merging ~14k overlay rows must not
        // run on the caller's (main) thread.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
        let workURL = self.dictsURL.appendingPathComponent("\(baseID).merging.db")
        do {
            try FileManager.default.createDirectory(
                at: self.dictsURL, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: workURL)
            try FileManager.default.copyItem(
                at: self.dictionaryURL(id: baseID), to: workURL)
        } catch {
            finish(.failure(error))
            return
        }
        var current = state
        // Decide from the DB copy itself, using the state's
        // baseID/baseVersion only as part of the consistency
        // check the caller already did: the marker naming another
        // base does not make this DB pure (its file may still
        // carry the overlay from before a base switch).
        switch self.overlayPresence(of: state, in: workURL) {
        case .present:
            // Rows already merged. Shadows may have been captured
            // against another base version; they are kept as the
            // best available approximation (a later addon delete
            // restores that base row) instead of recapturing them
            // from the overlay rows now in the DB, which would
            // make deletes restore the addon score forever.
            break
        case .absent:
            guard let rows = Self.rowDict(state.rows),
                  let merged = self.overlayMerge(
                      state: state, newRows: rows, version: state.version,
                      overlayPresent: false, dbURL: workURL),
                  Self.apply(merged.payload, to: workURL)
            else {
                try? FileManager.default.removeItem(at: workURL)
                finish(.failure(EngineError.badDictionary))
                return
            }
            current = merged.state
        case .partial, nil:
            // Inconsistent DB: do not merge on top of it. The
            // caller falls back to a full addon download, which
            // cleans the old overlay rows out first.
            try? FileManager.default.removeItem(at: workURL)
            finish(.failure(EngineError.badDictionary))
            return
        }
        func step(_ index: Int) {
            if index == chain.count {
                guard Self.isValidDictionary(at: workURL) else {
                    try? FileManager.default.removeItem(at: workURL)
                    finish(.failure(EngineError.badDictionary))
                    return
                }
                var newState = current
                newState.baseID = baseID
                newState.baseVersion = baseVersion
                self.swapInDictionary(
                    stagingURL: workURL, id: baseID,
                    recordVersions: [
                        dictionary.id: dictionary.version,
                        dictionary.id + "@base":
                            baseID + "|" + baseVersion],
                    onSuccess: { [weak self] in
                        self?.saveAddonState(newState)
                    },
                    completion: completion)
                return
            }
            let patch = chain[index]
            guard let url = URL(string: patch.url) else {
                try? FileManager.default.removeItem(at: workURL)
                finish(.failure(EngineError.badCatalog))
                return
            }
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 60
            downloadWithProgress(
                request: request,
                expectedBytes: Int64(patch.bytes),
                progress: progress
            ) { [weak self] result in
                guard let self else { return }
                let data: Data?
                switch result {
                case .failure(let error):
                    try? FileManager.default.removeItem(at: workURL)
                    finish(.failure(error))
                    return
                case .success(let fileURL):
                    data = try? Data(contentsOf: fileURL)
                    try? FileManager.default.removeItem(at: fileURL)
                }
                guard let data,
                      Self.sha256(of: data) == patch.sha256.lowercased(),
                      let payload = try? JSONDecoder()
                          .decode(PatchPayload.self, from: data),
                      payload.from == patch.from, payload.to == patch.to,
                      payload.from == current.version,
                      let next = self.applyAddonPatch(
                          payload, state: current, dbURL: workURL)
                else {
                    try? FileManager.default.removeItem(at: workURL)
                    finish(.failure(EngineError.badDictionary))
                    return
                }
                current = next
                step(index + 1)
            }
        }
        step(0)
        }
    }

    /// One addon patch against a DB copy that already contains the
    /// overlay: upserts replace overlay rows (capturing the shadow
    /// base row for keys the overlay did not cover), deletes remove
    /// the overlay row and restore its shadow. A delete for a key
    /// the overlay does not hold is ignored, so it can never remove
    /// a plain base row. Returns the updated overlay state.
    private func applyAddonPatch(_ payload: PatchPayload,
                                 state: AddonState,
                                 dbURL: URL) -> AddonState? {
        guard let upsertRows = Self.dualRows(payload),
              payload.deletes.allSatisfy({ $0.count == 2 })
        else { return nil }
        var rows = Self.rowDict(state.rows) ?? [:]
        var shadow = Self.rowDict(state.shadow) ?? [:]
        let uncovered = upsertRows.keys.filter { rows[$0] == nil }
        guard let baseRows = Self.rows(in: dbURL, keys: Array(uncovered))
        else { return nil }
        var upserts: [[String]] = []
        var deletes: [[String]] = []
        for row in payload.deletes {
            let key = Self.rowKey(row[0], row[1])
            guard rows[key] != nil else { continue }
            rows.removeValue(forKey: key)
            if let shadowRow = shadow.removeValue(forKey: key) {
                upserts.append(shadowRow)
            } else {
                deletes.append(row)
            }
        }
        for (key, row) in upsertRows {
            if rows[key] == nil, let baseRow = baseRows[key] {
                shadow[key] = baseRow
            }
            rows[key] = row
            upserts.append(row)
        }
        let ops = PatchPayload(from: payload.from, to: payload.to,
                               upserts: upserts, deletes: deletes)
        guard Self.apply(ops, to: dbURL) else { return nil }
        var newState = state
        newState.version = payload.to
        newState.rows = rows.values.sorted { $0[0] + $0[1] < $1[0] + $1[1] }
        newState.shadow = shadow.values.sorted { $0[0] + $0[1] < $1[0] + $1[1] }
        return newState
    }

    /// Full addon package: first merge, legacy install without
    /// overlay state, or no patch chain. Rows the previous overlay
    /// held but the new package dropped restore their shadow.
    private func downloadFullAddon(
        _ dictionary: CloudDictionary, baseID: String,
        baseVersion: String,
        progress: DictionaryProgress? = nil,
        completion: @escaping (Result<Void, Error>) -> Void) {
        let finish: (Result<Void, Error>) -> Void = { result in
            DispatchQueue.main.async { completion(result) }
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
            let data: Data?
            switch result {
            case .failure(let error):
                finish(.failure(error))
                return
            case .success(let fileURL):
                data = try? Data(contentsOf: fileURL)
                try? FileManager.default.removeItem(at: fileURL)
            }
            guard let data,
                  Self.sha256(of: data) == dictionary.sha256.lowercased(),
                  let payload = try? JSONDecoder()
                      .decode(PatchPayload.self, from: data),
                  payload.to == dictionary.version,
                  var newRows = Self.dualRows(payload),
                  payload.deletes.allSatisfy({ $0.count == 2 })
            else {
                finish(.failure(EngineError.badDictionary))
                return
            }
            for row in payload.deletes {
                newRows.removeValue(forKey: Self.rowKey(row[0], row[1]))
            }
            let workURL = self.dictsURL
                .appendingPathComponent("\(baseID).merging.db")
            do {
                try FileManager.default.createDirectory(
                    at: self.dictsURL, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: workURL)
                try FileManager.default.copyItem(
                    at: self.dictionaryURL(id: baseID), to: workURL)
            } catch {
                finish(.failure(error))
                return
            }
            // Previous overlay counts only when the state agrees
            // with dict_versions AND its rows are verified present
            // in this DB copy; then shadows are kept and rows the
            // new pack dropped restore them. A consistent state
            // whose rows are absent (merged into another base)
            // recaptures shadows from the pure DB copy. Anything
            // else -- state disagreeing with dict_versions (lost
            // save) or a partial overlay -- is untrusted: clean
            // the old overlay rows out of the copy first (delete
            // them, restore their shadows) so no ghost rows
            // survive and shadows for the new pack are captured
            // from base rows, not from leftover overlay scores.
            // One residual approximation: if the DB overlay is
            // newer than the untrusted state (state save lost
            // after an addon update), keys only the newer pack
            // holds are not in the old state to clean, so their
            // recaptured shadow can be the overlay score. The
            // rows themselves are correct; only a later delete of
            // such a word restores that score instead of the base
            // row, until the next base replacement recaptures it.
            // Legacy installs have no state but may already carry
            // overlay rows in the DB: their captured shadows can
            // be the old overlay score rather than the base row,
            // so a later addon delete restores that score instead
            // of the base row. One-time approximation; the word
            // stays findable either way.
            let versions = Self.recordedDictVersions()
            let previous = self.loadAddonState(id: dictionary.id)
            var overlayPresent = false
            var baseState = AddonState(
                addonID: dictionary.id, version: "",
                baseID: baseID, baseVersion: baseVersion,
                rows: [], shadow: [])
            if let previous {
                let presence = self.addonStateIsConsistent(
                        previous, versions: versions)
                    ? self.overlayPresence(of: previous, in: workURL)
                    : nil
                switch presence {
                case .present:
                    overlayPresent = true
                    baseState = previous
                case .absent:
                    baseState = previous
                case .partial, nil:
                    let clean = PatchPayload(
                        from: previous.version, to: dictionary.version,
                        upserts: previous.shadow,
                        deletes: previous.rows.map { [$0[0], $0[1]] })
                    guard Self.apply(clean, to: workURL) else {
                        try? FileManager.default.removeItem(at: workURL)
                        finish(.failure(EngineError.badDictionary))
                        return
                    }
                }
            }
            guard let merged = self.overlayMerge(
                      state: baseState, newRows: newRows,
                      version: dictionary.version,
                      overlayPresent: overlayPresent, dbURL: workURL),
                  Self.apply(merged.payload, to: workURL),
                  Self.isValidDictionary(at: workURL)
            else {
                try? FileManager.default.removeItem(at: workURL)
                finish(.failure(EngineError.badDictionary))
                return
            }
            var newState = merged.state
            newState.baseID = baseID
            newState.baseVersion = baseVersion
            self.swapInDictionary(
                stagingURL: workURL, id: baseID,
                recordVersions: [
                    dictionary.id: dictionary.version,
                    dictionary.id + "@base": baseID + "|" + baseVersion],
                onSuccess: { [weak self] in
                    self?.saveAddonState(newState)
                },
                completion: completion)
        }
    }

    /// Download each base patch in order and apply it to a copy of
    /// the local DB; only swap the copy in after the whole chain
    /// verifies. Addon overlays merged into the old base stay
    /// merged: only overlay rows a patch touched are restored (the
    /// overlay wins over the base row, as a full re-merge would),
    /// their shadows follow the patch, and the addon marker moves
    /// to the new base version so the addon stays 已最新 instead of
    /// re-downloading its whole package.
    private func applyPatches(_ chain: [DictionaryPatch],
                              dictionary: CloudDictionary,
                              localVersion: String,
                              progress: DictionaryProgress? = nil,
                              completion: @escaping (Result<Void, Error>) -> Void) {
        let finish: (Result<Void, Error>) -> Void = { result in
            DispatchQueue.main.async { completion(result) }
        }
        let workURL = dictsURL.appendingPathComponent("\(dictionary.id).patching.db")
        do {
            try FileManager.default.createDirectory(
                at: dictsURL, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: workURL)
            try FileManager.default.copyItem(
                at: dictionaryURL(id: dictionary.id), to: workURL)
        } catch {
            finish(.failure(error))
            return
        }
        let versions = Self.recordedDictVersions()
        let overlays = allAddonStates().filter {
            $0.baseID == dictionary.id
                && $0.baseVersion == localVersion
                && versions[$0.addonID + "@base"]
                    == dictionary.id + "|" + localVersion
                && versions[$0.addonID] == $0.version
                // Retired at target base: patch rows
                // stand, no overlay restore; cold start
                // deletes state and blanks markers.
                && !Self.overlayRetired(
                    id: $0.addonID, version: $0.version,
                    baseVersion: dictionary.version)
        }
        // Final base row per touched key: score row, or nil = deleted.
        var touched: [String: [String]?] = [:]
        func step(_ index: Int) {
            if index == chain.count {
                var recordVersions = [dictionary.id: dictionary.version]
                var newStates: [AddonState] = []
                for state in overlays {
                    let rows = Self.rowDict(state.rows) ?? [:]
                    var shadow = Self.rowDict(state.shadow) ?? [:]
                    var restore: [[String]] = []
                    for (key, baseRow) in touched where rows[key] != nil {
                        restore.append(rows[key]!)
                        if let baseRow {
                            shadow[key] = baseRow
                        } else {
                            shadow.removeValue(forKey: key)
                        }
                    }
                    if !restore.isEmpty {
                        let ops = PatchPayload(
                            from: localVersion, to: dictionary.version,
                            upserts: restore, deletes: [])
                        guard Self.apply(ops, to: workURL) else {
                            try? FileManager.default.removeItem(at: workURL)
                            finish(.failure(EngineError.badDictionary))
                            return
                        }
                    }
                    var newState = state
                    newState.baseVersion = dictionary.version
                    newState.shadow = shadow.values
                        .sorted { $0[0] + $0[1] < $1[0] + $1[1] }
                    newStates.append(newState)
                    recordVersions[state.addonID] = state.version
                    recordVersions[state.addonID + "@base"] =
                        dictionary.id + "|" + dictionary.version
                }
                guard Self.isValidDictionary(at: workURL) else {
                    try? FileManager.default.removeItem(at: workURL)
                    finish(.failure(EngineError.badDictionary))
                    return
                }
                Self.ensureWordIndex(atPath: workURL.path)
                swapInDictionary(
                    stagingURL: workURL, id: dictionary.id,
                    recordVersions: recordVersions,
                    onSuccess: { [weak self] in
                        newStates.forEach { self?.saveAddonState($0) }
                    },
                    completion: completion)
                return
            }
            let patch = chain[index]
            guard let url = URL(string: patch.url) else {
                try? FileManager.default.removeItem(at: workURL)
                finish(.failure(EngineError.badCatalog))
                return
            }
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 60
            downloadWithProgress(
                request: request,
                expectedBytes: Int64(patch.bytes),
                progress: progress
            ) { result in
                let data: Data?
                switch result {
                case .failure(let error):
                    try? FileManager.default.removeItem(at: workURL)
                    finish(.failure(error))
                    return
                case .success(let fileURL):
                    data = try? Data(contentsOf: fileURL)
                    try? FileManager.default.removeItem(at: fileURL)
                }
                guard let data,
                      Self.sha256(of: data) == patch.sha256.lowercased(),
                      let payload = try? JSONDecoder()
                          .decode(PatchPayload.self, from: data),
                      payload.from == patch.from, payload.to == patch.to,
                      let dual = Self.dualRows(payload),
                      payload.deletes.allSatisfy({ $0.count == 2 }),
                      Self.apply(PatchPayload(
                          from: payload.from, to: payload.to,
                          upserts: Array(dual.values),
                          deletes: payload.deletes),
                          to: workURL)
                else {
                    try? FileManager.default.removeItem(at: workURL)
                    finish(.failure(EngineError.badDictionary))
                    return
                }
                for row in payload.deletes {
                    touched[Self.rowKey(row[0], row[1])] = .some(nil)
                }
                for row in dual.values {
                    touched[Self.rowKey(row[0], row[1])] = .some(row)
                }
                step(index + 1)
            }
        }
        step(0)
    }

    private static func apply(_ payload: PatchPayload, to dbURL: URL) -> Bool {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE, nil)
                == SQLITE_OK, let handle else { return false }
        defer { sqlite3_close(handle) }
        guard sqlite3_exec(handle, "BEGIN", nil, nil, nil) == SQLITE_OK
        else { return false }
        var deleteStmt: OpaquePointer?
        var insertStmt: OpaquePointer?
        // Dual-key insert when the DB has the columns
        // (unified base); three-column DBs keep the old
        // insert and simply drop pinyin.
        var dualInsert = true
        if sqlite3_prepare_v2(handle,
            "INSERT INTO entries (code, word, score, pinyin, "
            + "initials) VALUES (?,?,?,?,?)",
            -1, &insertStmt, nil) != SQLITE_OK {
            dualInsert = false
            sqlite3_finalize(insertStmt)
            insertStmt = nil
            _ = sqlite3_prepare_v2(handle,
                "INSERT INTO entries (code, word, score) "
                + "VALUES (?,?,?)", -1, &insertStmt, nil)
        }
        let prepared = sqlite3_prepare_v2(handle,
            "DELETE FROM entries WHERE code=? AND word=?", -1, &deleteStmt, nil)
            == SQLITE_OK && insertStmt != nil
        guard prepared, deleteStmt != nil, insertStmt != nil else {
            sqlite3_finalize(deleteStmt)
            sqlite3_finalize(insertStmt)
            sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            return false
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func bindDelete(_ code: String, _ word: String) -> Bool {
            sqlite3_reset(deleteStmt)
            sqlite3_bind_text(deleteStmt, 1, code, -1, transient)
            sqlite3_bind_text(deleteStmt, 2, word, -1, transient)
            return sqlite3_step(deleteStmt) == SQLITE_DONE
        }
        var ok = true
        for row in payload.deletes {
            guard row.count == 2, bindDelete(row[0], row[1]) else {
                ok = false; break
            }
        }
        if ok {
            for row in payload.upserts {
                guard row.count == 3 || row.count == 5,
                      let score = Int32(row[2]),
                      bindDelete(row[0], row[1]) else {
                    ok = false; break
                }
                sqlite3_reset(insertStmt)
                sqlite3_bind_text(insertStmt, 1, row[0], -1, transient)
                sqlite3_bind_text(insertStmt, 2, row[1], -1, transient)
                sqlite3_bind_int(insertStmt, 3, score)
                if dualInsert {
                    if row.count == 5 {
                        sqlite3_bind_text(insertStmt, 4, row[3],
                                          -1, transient)
                        sqlite3_bind_text(insertStmt, 5, row[4],
                                          -1, transient)
                    } else {
                        sqlite3_bind_null(insertStmt, 4)
                        sqlite3_bind_null(insertStmt, 5)
                    }
                }
                guard sqlite3_step(insertStmt) == SQLITE_DONE else {
                    ok = false; break
                }
            }
        }
        sqlite3_finalize(deleteStmt)
        sqlite3_finalize(insertStmt)
        guard ok else {
            sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            return false
        }
        return sqlite3_exec(handle, "COMMIT", nil, nil, nil) == SQLITE_OK
    }

    private static func sha256(of data: Data) -> String {
        PackageInstall.sha256Hex(of: data)
    }

    private static func sha256(of fileURL: URL) -> String? {
        try? PackageInstall.sha256Hex(ofFileAt: fileURL)
    }

    private static func isValidDictionary(at fileURL: URL) -> Bool {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(fileURL.path, &handle,
                              SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle
        else { return false }
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT count(*) FROM entries",
                                 -1, &stmt, nil) == SQLITE_OK,
              let stmt
        else { return false }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW
            && sqlite3_column_int(stmt, 0) > 0
    }

    /// Swap a validated staging DB in for `id` on the main thread,
    /// keeping the old file as backup until the new one opens. On any
    /// failure the old DB is restored and reopened, and no version is
    /// recorded. Versions are recorded only after a successful open.
    private func swapInDictionary(stagingURL: URL, id: String,
                                  recordVersions: [String: String],
                                  onSuccess: (() -> Void)? = nil,
                                  completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.main.async { [self] in
            // Hold accessLock for the whole swap: a background
            // candidate search must never step a statement this
            // thread is finalizing or use the db after close.
            // Completion fires after unlocking so a completion
            // that calls back into the engine cannot deadlock.
            accessLock.lock()
            var outcome: Result<Void, Error> =
                .failure(EngineError.badDictionary)
            defer {
                accessLock.unlock()
                completion(outcome)
            }
            let destination = dictionaryURL(id: id)
            let backupURL = dictsURL.appendingPathComponent("\(id).backup.db")
            // Registry clear-all: the old hand list here
            //漏清 pairFreqCache, so collocation scores
            // from the old dictionary survived a swap.
            cacheRegistry.clearAll()
            DictionaryDB.shared.close()
            do {
                try FileManager.default.createDirectory(
                    at: dictsURL, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: backupURL)
                let hadOld = FileManager.default.fileExists(
                    atPath: destination.path)
                if hadOld {
                    try FileManager.default.moveItem(
                        at: destination, to: backupURL)
                }
                do {
                    try FileManager.default.moveItem(
                        at: stagingURL, to: destination)
                } catch {
                    if hadOld {
                        try? FileManager.default.moveItem(
                            at: backupURL, to: destination)
                    }
                    throw error
                }
                // Overlay reload deferred until versions/state
                // are recorded below: reloading here would decode
                // against the old overlay and then again after,
                // doubling the transient peak on the main thread.
                guard openDictionaryUnlocked(id: id,
                                             reloadOverlay: false) else {
                    try? FileManager.default.removeItem(at: destination)
                    if hadOld {
                        try? FileManager.default.moveItem(
                            at: backupURL, to: destination)
                        _ = openDictionaryUnlocked(id: id)
                    }
                    outcome = .failure(EngineError.badDictionary)
                    return
                }
                try? FileManager.default.removeItem(at: backupURL)
                recordDictVersions(recordVersions)
                loadedDictionaryState =
                    Self.dictionaryStateSnapshot()
                onSuccess?()
                // The single overlay reload for this swap, now
                // that versions/state are recorded (fingerprint
                // mismatch forces one decode + binary index
                // rewrite), so score lanes apply immediately
                // after import without a restart.
                reloadAddonKeys()
                cacheRegistry.clearAll()
                dictionaryGenerationValue &+= 1
        publishDictionarySnapshot()
                buildWordFreqIndex(
                    path: destination.path,
                    generation: dictionaryGenerationValue)
                outcome = .success(())
            } catch {
                _ = openDictionaryUnlocked(id: id)
                outcome = .failure(error)
            }
        }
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

    /// Every memo/scratch, registered once; reclaim
    /// walks the registry. Under accessLock.
    private lazy var cacheRegistry: CacheRegistry = {
        let registry = CacheRegistry()
        // Merged engine: the candidate lane and its
        // caches are gone (QuanpinEngine ranks both
        // modes). What remains is the substrate:
        // pair = dictionary-only word-frequency memo
        // (no handler, stays warm), assoc = bigram
        // association memo.
        registry.register("pair", owner: self, \.pairFreqCache)
        registry.register("assoc", owner: self, \.assocCache) { event, engine in
            switch event {
            case .bigram(let previous):
                // Cached long words read the tail row too.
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

    // MARK: - Dictionary queries

    /// Drop memoization caches (memory warning). They rebuild lazily.
    /// Not called on keyboard hide any more: the dictionary-derived
    /// caches stay valid, and learning invalidates only what it affects.
    func clearCaches() {
        accessLock.lock()
        defer { accessLock.unlock() }
        cacheRegistry.clearAll()
        // The mapped word-frequency index stays mapped:
        // clean file-backed pages are purgeable and do not
        // count as heap footprint, so dropping the mapping
        // saved almost nothing and left collocation checks
        // on the SQL fallback until the next dictionary
        // open. Same reasoning as the overlay mapping.
    }

    /// Dictionary file reopened by quanpin: drop
    /// derived caches + reload overlay, as
    /// openDictionaryUnlocked does.
    func noteDictionaryReopenedExternally() {
        accessLock.lock()
        defer { accessLock.unlock() }
        cacheRegistry.clearAll()
        reloadAddonKeys()
        dictionaryGenerationValue &+= 1
        publishDictionarySnapshot()
        if let active = activeDictionaryID {
            buildWordFreqIndex(
                path: dictionaryURL(id: active).path,
                generation: dictionaryGenerationValue)
        }
        loadedDictionaryState =
            Self.dictionaryStateSnapshot()
    }

    /// Keyboard hide: drop the oldest half of every memo
    /// cache (warm half stays for the next appearance) --
    /// full clear on hide was removed earlier because it
    /// made every reappear cold. Caller follows with
    /// ArenaRelief.boundary so the arena actually
    /// returns pages; phys_footprint otherwise stays at
    /// the session peak.
    func trimCaches() {
        accessLock.lock()
        defer { accessLock.unlock() }
        cacheRegistry.trimAll()
    }

    /// Cache occupancy for PerfLog: entries/estimated KB
    /// per cache, so the next memory log shows which cache
    /// actually fills instead of guessing.
    func cacheStats() -> String {
        accessLock.lock()
        defer { accessLock.unlock() }
        return "caches: " + cacheRegistry.statsLine()
            + " wordFreq \(wordFreqCount)"
            + "/\((wordFreqData?.count ?? 0) / 1024)KBmap"
            + " overlay \(overlay.count)/\(overlay.frequencyCount)"
            + "/\(overlay.mappedBytes / 1024)KBmap"
            + " bigram \(bigrams.count)/"
            + "\(bigrams.values.reduce(0) { $0 + $1.count })"
            + " learn \(userCounts.count)+\(codeCounts.count)"
            + "+\(userPhrases.count)"
            + " ctx \(contextCounts.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } })"
            + " learnLeaf \(codeCounts.values.reduce(0) { $0 + $1.count })"
            + "+\(userPhrases.values.reduce(0) { $0 + $1.count })"
            + " lastLearned \(lastLearned.count)"
    }

    /// Two-column dictionary rows through the shared
    /// connection and the one SQL template; lanes pass
    /// columns/condition only.
    private func query(columns: String, condition: String,
                       bind: String, limit: Int,
                       ordered: Bool = true) -> [(String, Int)] {
        DictionaryDB.shared.query(
            sql: DictionaryDB.entriesSQL(
                columns: columns, condition: condition,
                ordered: ordered),
            binds: [.text(bind), .int(limit)]) { stmt in
            guard let cText = sqlite3_column_text(stmt, 0)
            else { return nil }
            return (String(cString: cText),
                    Int(sqlite3_column_int(stmt, 1)))
        }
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

    /// Frequency-lane score for the association gate:
    /// association words must be real words AND common
    /// enough to tap (词霸 3596 passed the bare
    /// dictionary gate in the 2026-12-15 phrase log).
    /// Below the wordFreq floor (associationRestFloor)
    /// this reads 0 once the index lands; lowering
    /// that floor requires a wordFreq version bump.
    func dictionaryWordScore(_ word: String) -> Int {
        accessLock.lock()
        defer { accessLock.unlock() }
        return dictionaryFrequency(word)
    }


    /// Best frequency-lane score for `word`, 0 if it is not an
    /// entry. Used as collocation evidence, not as a flat bonus.
    /// Word -> frequency index as a memory-mapped binary file
    /// (sorted 48-bit stable hashes packed with u16
    /// frequency-lane scores, 8B per entry, only scores at
    /// or above associationRestFloor kept): collocation
    /// checks ask for up to ~100 unique
    /// word pairs per beam, and each SQL lookup averaged
    /// 0.15ms -- that was the beam-expand spike. It used to be
    /// two heap arrays (~6MB resident forever); mapped clean
    /// pages are OS-managed and purgeable, binary search reads
    /// them in place. Built in the background after dictionary
    /// open (or mmap'd instantly when the on-disk fingerprint
    /// matches); until it lands, dictionaryFrequency falls
    /// back to SQL. Fingerprint = overlayFingerprint (active
    /// base + versions + addon state files), the same inputs
    /// the index content depends on.
    private var wordFreqData: Data?
    private var wordFreqCount = 0
    private var wordFreqURL: URL {
        dictsURL.appendingPathComponent("wordfreq.bin")
    }

    private func loadWordFreqIndex(fingerprint: UInt64) -> Bool {
        guard let data = try? Data(contentsOf: wordFreqURL,
                                   options: .mappedIfSafe),
              data.count >= 24 else { return false }
        func u32(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
            }.littleEndian
        }
        func u64(_ offset: Int) -> UInt64 {
            data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            }.littleEndian
        }
        let count = Int(u32(16))
        guard u32(0) == 0x3151_4657,  // magic, LE bytes "WFQ1"
              // v4: 8B packed records, floor-filtered;
              // older files rebuild.
              u32(4) == 4,
              u64(8) == fingerprint,
              count > 0,
              data.count == 24 + count * 8 else { return false }
        wordFreqData = data
        wordFreqCount = count
        // Readahead the index: pair checks binary-search
        // it at hash-scattered offsets, and cold page
        // faults there land inside beam-expand. Clean
        // pages, kernel-side, no resident heap growth.
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            madvise(UnsafeMutableRawPointer(mutating: base),
                    raw.count, MADV_WILLNEED)
        }
        return true
    }

    /// Caller must hold accessLock (init's overlay completion
    /// and the dictionary swap do; openDictionaryUnlocked's
    /// callers do): the overlay snapshot below is taken under
    /// that lock, so the background build never races a reload.
    private func buildWordFreqIndex(
        path: String, generation: Int
    ) {
        // Every build (cold start, swap, reopen)
        // re-arms the prewarm gate until its
        // transient is done.
        markSubstrateReady(false)
        wordFreqData = nil
        wordFreqCount = 0
        let fingerprint = overlayFingerprint()
        if loadWordFreqIndex(fingerprint: fingerprint) {
            markSubstrateReady()
            return
        }
        // Snapshot the overlay index (mapped Data is
        // copy-on-write shared; the fallback collections
        // are value copies) for the background build.
        let overlaySnapshot = overlay
        let outURL = wordFreqURL
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let rebuildBeforeMB = PerfLog.footprintMB()
            defer {
                PerfLog.recordStageDelta(
                    "wordfreqRebuild",
                    beforeMB: rebuildBeforeMB)
            }
            var handle: OpaquePointer?
            guard sqlite3_open_v2(path, &handle,
                                  SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
                  let handle else {
                self?.markSubstrateReady()
                return
            }
            defer { sqlite3_close(handle) }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(
                handle, "SELECT code, word, score FROM entries",
                -1, &stmt, nil) == SQLITE_OK else {
                self?.markSubstrateReady()
                return
            }
            defer { sqlite3_finalize(stmt) }
            // External merge sort, streamed end to end.
            // The old shape held every <=4-char row in one
            // flat array plus the whole output Data: at the
            // merged dictionary's 1.94M such rows that is
            // ~31MB of entries coexisting with ~28MB of
            // output in a memory-capped extension, and the
            // arena kept the peak. Now rows accumulate one
            // 128k chunk (~2MB), each chunk sorts, dedupes
            // (max score per word hash) and streams to a
            // run file; a k-way merge over the runs (64KB
            // read buffer each, ~15 runs at 1.94M rows)
            // streams the final index out through a 256KB
            // write buffer. Peak heap is single-digit MB
            // regardless of dictionary size. The floor
            // filter below keeps ~600k of the merged
            // dictionary's rows, so the mapped index is
            // ~4.6MB instead of ~27MB.
            // Cap SQLite's own page cache too: a full-table
            // scan does not need the default cache resident.
            sqlite3_exec(handle,
                         "PRAGMA cache_size=-1024;"
                         + "PRAGMA mmap_size=0;",
                         nil, nil, nil)
            let fm = FileManager.default
            let workDir = outURL.deletingLastPathComponent()
                .appendingPathComponent(
                    "wordfreq-runs-\(UUID().uuidString)",
                    isDirectory: true)
            defer { try? fm.removeItem(at: workDir) }
            guard (try? fm.createDirectory(
                    at: workDir,
                    withIntermediateDirectories: true)) != nil
            else {
                self?.markSubstrateReady()
                return
            }
            var failed = false
            func appendRecord(_ data: inout Data,
                              hash: Int, score: Int32) {
                // One u64: 48-bit hash over u16 score
                // (clamped); numeric order is hash order.
                var packed = (UInt64(hash) << 16
                    | UInt64(min(max(score, 0), 65_535)))
                    .littleEndian
                withUnsafeBytes(of: &packed) {
                    data.append(contentsOf: $0)
                }
            }
            // Phase 1: sorted, deduped run files.
            var runURLs: [URL] = []
            var entries: [(hash: Int, score: Int32)] = []
            entries.reserveCapacity(131_072)
            func flushChunk() {
                guard !entries.isEmpty, !failed else { return }
                entries.sort {
                    $0.hash != $1.hash
                        ? $0.hash < $1.hash : $0.score > $1.score
                }
                let runURL = workDir.appendingPathComponent(
                    "run-\(runURLs.count).bin")
                guard fm.createFile(atPath: runURL.path,
                                    contents: nil),
                      let out = try? FileHandle(
                        forWritingTo: runURL)
                else { failed = true; return }
                var buffer = Data()
                buffer.reserveCapacity(256 * 1024)
                var previousHash: Int?
                for entry in entries
                where entry.hash != previousHash {
                    previousHash = entry.hash
                    appendRecord(&buffer, hash: entry.hash,
                                 score: entry.score)
                    if buffer.count >= 256 * 1024 {
                        do { try out.write(contentsOf: buffer) }
                        catch { failed = true; break }
                        buffer.removeAll(keepingCapacity: true)
                    }
                }
                if !failed, !buffer.isEmpty {
                    do { try out.write(contentsOf: buffer) }
                    catch { failed = true }
                }
                try? out.close()
                if !failed { runURLs.append(runURL) }
                entries.removeAll(keepingCapacity: true)
            }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let cCode = sqlite3_column_text(stmt, 0),
                      let cText = sqlite3_column_text(stmt, 1)
                else { continue }
                let word = String(cString: cText)
                if word.count > 4 { continue }
                // Frequency lane, same as frequencyScore: an
                // overlay row contributes its shadow score, or
                // the neutral floor when it displaced nothing --
                // never its inflated stored source priority.
                // The cap branch matters once an overlay is
                // retired: its rows live in the base at
                // priority scores with no overlay entry, and
                // an uncapped scan would bake 8100-9200 in as
                // frequency. Single characters keep theirs.
                let code = String(cString: cCode)
                let rowHash = Self.stableHash(
                    code: code, word: word)
                let stored = Int(sqlite3_column_int(stmt, 2))
                let frequency: Int
                if overlaySnapshot.contains(rowHash) {
                    if let shadow = overlaySnapshot
                        .frequency(rowHash),
                       code.count <= 2
                           || shadow <= EngineConstants
                               .dailyScoreCeiling {
                        frequency = shadow
                    } else {
                        frequency = Self.symbolFrequency(
                            word, stored)
                            ?? Self.neutralFrequency
                    }
                } else if code.count > 2,
                          stored > EngineConstants
                              .dailyScoreCeiling {
                    frequency = Self.symbolFrequency(
                        word, stored)
                        ?? Self.neutralFrequency
                } else {
                    frequency = stored
                }
                if frequency < EngineConstants
                    .associationRestFloor { continue }
                entries.append((
                    Self.stableHash(word)
                        & 0xFFFF_FFFF_FFFF,
                    Int32(frequency)))
                if entries.count >= 131_072 { flushChunk() }
                if failed { break }
            }
            flushChunk()
            entries = []
            guard !failed else {
                self?.markSubstrateReady()
                return
            }
            // Phase 2: k-way merge of the runs into the
            // staging index, then atomic replace. A failed
            // merge leaves the previous index file untouched
            // (its fingerprint will not match, so lookups
            // stay on the SQL fallback until a rebuild lands).
            let stagingURL = outURL.deletingLastPathComponent()
                .appendingPathComponent(
                    "wordfreq.bin.staging-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: stagingURL) }
            guard fm.createFile(atPath: stagingURL.path,
                                contents: nil),
                  let out = try? FileHandle(
                    forWritingTo: stagingURL)
            else {
                self?.markSubstrateReady()
                return
            }
            var readers: [FileHandle] = []
            var readBuffers: [Data] = []
            var readPositions: [Int] = []
            var heads: [(hash: Int, score: Int32)?] = []
            for runURL in runURLs {
                guard let reader = try? FileHandle(
                        forReadingFrom: runURL)
                else { failed = true; break }
                readers.append(reader)
                readBuffers.append(Data())
                readPositions.append(0)
                heads.append(nil)
            }
            func advance(_ index: Int) {
                // Refill until a whole 8B record is buffered
                // or the run is exhausted. readData chunks are
                // autoreleased; the per-refill pool keeps this
                // utility block from retaining every chunk.
                while readBuffers[index].count
                        - readPositions[index] < 8 {
                    if readPositions[index] > 0 {
                        readBuffers[index] = Data(
                            readBuffers[index][
                                readPositions[index]...])
                        readPositions[index] = 0
                    }
                    var chunk = Data()
                    autoreleasepool {
                        chunk = readers[index].readData(
                            ofLength: 64 * 1024)
                    }
                    if chunk.isEmpty {
                        heads[index] = nil
                        return
                    }
                    readBuffers[index].append(chunk)
                }
                let position = readPositions[index]
                heads[index] = readBuffers[index]
                    .withUnsafeBytes { raw in
                        let packed = raw.loadUnaligned(
                            fromByteOffset: position,
                            as: UInt64.self).littleEndian
                        return (hash: Int(packed >> 16),
                                score: Int32(packed & 0xFFFF))
                    }
                readPositions[index] = position + 8
            }
            var uniqueCount = 0
            if !failed {
                for index in readers.indices { advance(index) }
                // Header placeholder; count patched after the
                // merge knows it.
                var header = Data()
                var magic = UInt32(0x3151_4657).littleEndian
                var version = UInt32(4).littleEndian
                var print64 = fingerprint.littleEndian
                var zero = UInt32(0).littleEndian
                withUnsafeBytes(of: &magic) {
                    header.append(contentsOf: $0)
                }
                withUnsafeBytes(of: &version) {
                    header.append(contentsOf: $0)
                }
                withUnsafeBytes(of: &print64) {
                    header.append(contentsOf: $0)
                }
                withUnsafeBytes(of: &zero) {
                    header.append(contentsOf: $0)
                }
                withUnsafeBytes(of: &zero) {
                    header.append(contentsOf: $0)
                }
                do { try out.write(contentsOf: header) }
                catch { failed = true }
                var buffer = Data()
                buffer.reserveCapacity(256 * 1024)
                while !failed {
                    var bestHash: Int?
                    var bestScore: Int32 = 0
                    for head in heads {
                        guard let head else { continue }
                        if bestHash == nil
                            || head.hash < bestHash! {
                            bestHash = head.hash
                            bestScore = head.score
                        } else if head.hash == bestHash!,
                                  head.score > bestScore {
                            bestScore = head.score
                        }
                    }
                    guard let hash = bestHash else { break }
                    appendRecord(&buffer, hash: hash,
                                 score: bestScore)
                    uniqueCount += 1
                    if buffer.count >= 256 * 1024 {
                        do { try out.write(contentsOf: buffer) }
                        catch { failed = true; break }
                        buffer.removeAll(keepingCapacity: true)
                    }
                    for index in heads.indices
                    where heads[index]?.hash == hash {
                        advance(index)
                    }
                }
                if !failed, !buffer.isEmpty {
                    do { try out.write(contentsOf: buffer) }
                    catch { failed = true }
                }
                if !failed {
                    var count = UInt32(uniqueCount).littleEndian
                    var countData = Data()
                    withUnsafeBytes(of: &count) {
                        countData.append(contentsOf: $0)
                    }
                    do {
                        try out.seek(toOffset: 16)
                        try out.write(contentsOf: countData)
                    } catch { failed = true }
                }
            }
            for reader in readers { try? reader.close() }
            try? out.close()
            if !failed {
                do {
                    try PackageInstall.atomicReplace(
                        staging: stagingURL,
                        destination: outURL)
                } catch { failed = true }
            }
            if failed {
                self?.markSubstrateReady()
                return
            }
            ArenaRelief.boundary()
            self?.markSubstrateReady()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.accessLock.lock()
                // Generation check inside the lock: a dictionary
                // swap must not let a stale index land.
                if self.dictionaryGenerationValue == generation {
                    _ = self.loadWordFreqIndex(
                        fingerprint: fingerprint)
                }
                self.accessLock.unlock()
            }
        }
    }

    private func dictionaryFrequency(_ word: String) -> Int {
        // Cache first even with the mapped index: a
        // binary search is ~19 hash-scattered page
        // touches in wordfreq.bin, and incremental
        // typing re-asks the same pairs every key
        // (pairMemo only bounds one beam call). The
        // bounded pair cache (4000 / 250KB quota) turns
        // repeats into a dictionary hit. Caller holds
        // accessLock, same as every cache here.
        if let hit = pairFreqCache[word] { return hit }
        if let data = wordFreqData, wordFreqCount > 0 {
            let hash = Self.stableHash(word)
                & 0xFFFF_FFFF_FFFF
            let score = data.withUnsafeBytes { raw in
                var lo = 0
                var hi = wordFreqCount - 1
                while lo <= hi {
                    let mid = (lo + hi) / 2
                    let packed = raw.loadUnaligned(
                        fromByteOffset: 24 + mid * 8,
                        as: UInt64.self).littleEndian
                    let entryHash = Int(packed >> 16)
                    if entryHash == hash {
                        return Int(packed & 0xFFFF)
                    } else if entryHash < hash {
                        lo = mid + 1
                    } else {
                        hi = mid - 1
                    }
                }
                return 0
            }
            pairFreqCache[word] = score
            return score
        }
        let rows = query(columns: "code, score",
                         condition: "word = ?",
                         bind: word, limit: 20,
                         ordered: false)
        var bestScore: Int?
        for row in rows {
            let value = frequencyScore(row.0, word, row.1)
            if bestScore == nil || value > bestScore! {
                bestScore = value
            }
        }
        let score = bestScore ?? 0
        pairFreqCache[word] = score
        return score
    }
    private var pairFreqCache = HalfEvictingCache<String, Int>(limit: 4000, byteLimit: 250_000, costOf: { _ in 16 })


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

    private func computeAssociations(after word: String) -> [String] {
        var result: [String] = []
        func add(_ text: String) {
            let t = text.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, t.count <= 4, t != word,
               !result.contains(t) { result.append(t) }
        }
        let learned = Self.tieredLearned(
            Self.mergedBigramRow(bigrams, after: word))
        for next in learned.strong.prefix(8) {
            add(next)
        }
        // Anchors: the committed word, then its tail
        // (last two chars, last char) -- but descent
        // stops at a real word: once an anchor is
        // itself a common word, shorter anchors cross
        // a word boundary and their prefix completions
        // are word formation, not collocation
        // (是什么样子 -> 样子 is a word, so 子女/子弹/
        // 子宫 must not fill the bar; 不行 -> 行为
        // likewise). A non-word tail （看啥/截图看）
        // still descends to the collocation anchor.
        var anchors = [word]
        if word.count > 2,
           dictionaryFrequency(word)
               < EngineConstants.associationSingleRestFloor {
            anchors.append(String(word.suffix(2)))
        }
        if let last = anchors.last, last.count > 1,
           dictionaryFrequency(last)
               < EngineConstants.associationSingleRestFloor {
            anchors.append(String(word.suffix(1)))
        }
        // Unified evidence ranking across anchors
        // (entry score minus anchor-shortening and
        // single-char-rest penalties) instead of
        // per-anchor sequential fill, which let a
        // short anchor's common completions flood
        // past real collocations. Single-char rests
        // pass the same rest-frequency check as
        // multi-char rests and are quota-capped:
        // they are mostly morpheme/particle
        // completions, not next words.
        var evidence: [(rest: String, score: Int)] = []
        for (anchorIndex, anchor) in anchors.enumerated()
        where !anchor.isEmpty {
            let rows: [(String, Int)] =
                DictionaryDB.shared.query(
                    sql: DictionaryDB.entriesSQL(
                        columns: "code, word, score",
                        condition: "word >= ? AND word < ?"
                            + " AND word != ?"),
                    binds: [.text(anchor),
                            .text(anchor + "\u{10FFFF}"),
                            .text(anchor), .int(300)]) { stmt in
                    guard let codeText =
                            sqlite3_column_text(stmt, 0),
                          let wordText =
                            sqlite3_column_text(stmt, 1)
                    else { return nil }
                    let entry = String(cString: wordText)
                    return (entry, self.frequencyScore(
                        String(cString: codeText), entry,
                        Int(sqlite3_column_int(stmt, 2))))
                }
            for (entry, score) in rows {
                guard score
                        >= EngineConstants.associationFloor,
                      entry.hasPrefix(anchor) else { continue }
                let rest = String(
                    entry.dropFirst(anchor.count))
                guard (1...4).contains(rest.count),
                      dictionaryFrequency(rest)
                        >= EngineConstants
                            .associationRestFloor
                else { continue }
                if rest.count == 1,
                   score < EngineConstants
                       .associationSingleRestFloor {
                    continue
                }
                evidence.append((
                    rest,
                    score - anchorIndex * 400
                        - (rest.count == 1 ? 600 : 0)))
            }
        }
        var singleRests = 0
        let dictCap = learned.weak.isEmpty
            ? 14 : max(result.count, 6)
        for item in evidence.sorted(by: { $0.score > $1.score }) {
            if result.count >= dictCap { break }
            if item.rest.count == 1 {
                if singleRests >= 2 { continue }
                singleRests += 1
            }
            add(item.rest)
        }
        for next in learned.weak.prefix(8) {
            add(next)
        }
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
    /// not ü (nv/lv/lve), and QuanpinEngine rejects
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
