import CryptoKit
import Foundation

/// Rime dictionary packs (ENGINE-DESIGN §4): the same
/// manifest channel as the legacy packs, three new
/// kinds. Payload is a ustar bundle (the downloader
/// gunzips the .gz sibling and the manifest sha256
/// covers the tar), flat file names only:
///
/// - "rime-base": one schema's table + reverse +
///   schema/algebra/default yaml. Two entries,
///   quanpin and ziranma;
///   the tables are separate because the dictionary
///   name is baked into table.bin.
/// - "rime-pack": an extra table compiled against the
///   base syllabary (rare chars), referenced from the
///   schemas' translator/packs. Optional at load:
///   librime skips a missing pack table.
/// - "rime-grammar": the octagram .gram, version
///   bound to a base version via
///   requires_base_version; a mismatch does not
///   enable it (no grammar score, never a crash).
///
/// Install layout under the shared dicts/:
///   rime/         user data dir (yaml, .gram,
///                 *.userdb.txt,
///                 wanxiang_*.userdb/ leveldb)
///   rime/build/   deployed dir (*.table.bin,
///                 *.reverse.bin, *.prism.bin)
/// Prism is NOT shipped: it depends on the schema
/// algebra (mode x fuzzy switches), so the host app
/// compiles it locally at install / fuzzy-change
/// time through the bridge deploy (compilePrism
/// hook; DictCompiler builds prism from the table
/// syllabary + schema algebra, no dict.yaml needed.
/// reverse.bin ships in the base bundle because a
/// missing/stale reverse makes DictCompiler try to
/// rebuild the table from source we do not ship).
/// Old files stay in rime-prev-<id>/ until the new
/// pack compiles, then the version is recorded in
/// the same dict_versions suite record as legacy
/// packs; any failure restores the previous files
/// and does not record the new version.
struct RimePackEntry: Codable, Equatable {
    let id: String
    let name: String
    let version: String
    let url: String
    let sha256: String
    let bytes: Int
    let entries: Int
    let description: String?
    let kind: String?
    /// Grammar only: base pack version this .gram was
    /// tuned against. Additive manifest field; older
    /// builds ignore it (and the whole rime kind).
    let requiresBaseVersion: String?

    enum CodingKeys: String, CodingKey {
        case id, name, version, url, sha256, bytes
        case entries, description, kind
        case requiresBaseVersion = "requires_base_version"
    }

    var isRimeBase: Bool { kind == "rime-base" }
    var isRimePack: Bool { kind == "rime-pack" }
    var isRimeGrammar: Bool { kind == "rime-grammar" }
    /// Font pack rides the same tar channel;
    /// payload is .ttf + OFL license, installed
    /// under dicts/fonts/, no prism compile.
    var isFontPack: Bool { kind == "font-pack" }
    var isRime: Bool {
        isRimeBase || isRimePack || isRimeGrammar
            || isFontPack
    }
    /// Install order: bases first (prism compile and
    /// pack syllabary depend on them), grammar last.
    var installRank: Int {
        isRimeBase ? 0 : (isRimePack ? 1 : 2)
    }

    private struct Catalog: Codable {
        let dictionaries: [RimePackEntry]
    }

    /// Rime entries from a manifest; legacy and
    /// unknown kinds are dropped here (legacy kinds
    /// stay on the Engine path).
    static func decodeCatalog(
        _ data: Data
    ) -> [RimePackEntry]? {
        guard let catalog = try? JSONDecoder()
            .decode(Catalog.self, from: data)
        else { return nil }
        return catalog.dictionaries.filter(\.isRime)
    }

    /// Packs needing install, in install order. Both
    /// bases are required (mode switch must not wait
    /// on a download), unlike the legacy single base.
    static func pending(
        catalog: [RimePackEntry],
        installedVersion: (String) -> String?
    ) -> [RimePackEntry] {
        catalog
            .filter { $0.isRime
                && installedVersion($0.id) != $0.version }
            .sorted {
                ($0.installRank, $0.id)
                    < ($1.installRank, $1.id)
            }
    }
}

enum RimePackError: LocalizedError {
    case badEntry
    case shaMismatch
    case badBundle
    case compileFailed
    case grammarBaseMismatch

    var errorDescription: String? {
        switch self {
        case .badEntry: return "词库条目无效"
        case .shaMismatch: return "词库文件校验失败"
        case .badBundle: return "词库包格式无效"
        case .compileFailed: return "词库编译失败"
        case .grammarBaseMismatch:
            return "语法模型与词库版本不匹配"
        }
    }
}

/// Streaming ustar extraction, flat names only. The
/// grammar bundle is ~384MB: never held in memory,
/// copied in 256KB slices like the downloader.
enum RimeTar {
    static func extract(
        _ tarURL: URL, to directory: URL
    ) throws -> [String] {
        let input = try FileHandle(forReadingFrom: tarURL)
        defer { try? input.close() }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        var names: [String] = []
        while true {
            let header = try readExactly(input, 512)
            if header.count < 512
                || header.allSatisfy({ $0 == 0 }) {
                break
            }
            let name = field(header, 0, 100)
            let prefix = field(header, 345, 155)
            let path = prefix.isEmpty
                ? name : prefix + "/" + name
            let sizeText = field(header, 124, 12)
                .trimmingCharacters(
                    in: CharacterSet(charactersIn: " \0"))
            guard let size = Int(sizeText, radix: 8),
                  size >= 0 else {
                throw RimePackError.badBundle
            }
            let type = header[156]
            // Directory entries first: server bundles are
            // `tar -C dir .`, whose first entry is "./"
            // (lastPathComponent "."). Checking the flat
            // name guard before this rejected every real
            // bundle as badBundle (1.0.87 quanpin import).
            if type == UInt8(ascii: "5") {
                try skip(input, padded(size))
                continue
            }
            // Regular files only, flat names only: a
            // bundle must never write outside staging.
            let base = (path as NSString).lastPathComponent
            guard type == 0 || type == UInt8(ascii: "0"),
                  !base.isEmpty, base != ".", base != "..",
                  !base.contains("/") else {
                throw RimePackError.badBundle
            }
            let destination =
                directory.appendingPathComponent(base)
            FileManager.default.createFile(
                atPath: destination.path, contents: nil)
            let output = try FileHandle(
                forWritingTo: destination)
            var remaining = size
            while remaining > 0 {
                let chunk = try readExactly(
                    input, min(262_144, remaining))
                guard !chunk.isEmpty else {
                    try? output.close()
                    throw RimePackError.badBundle
                }
                try output.write(contentsOf: chunk)
                remaining -= chunk.count
            }
            try output.synchronize()
            try? output.close()
            try skip(input, padded(size) - size)
            names.append(base)
        }
        guard !names.isEmpty else {
            throw RimePackError.badBundle
        }
        return names
    }

    private static func padded(_ size: Int) -> Int {
        (size + 511) / 512 * 512
    }

    private static func field(
        _ header: Data, _ offset: Int, _ length: Int
    ) -> String {
        let slice = header[offset..<(offset + length)]
        let bytes = slice.prefix { $0 != 0 }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    private static func readExactly(
        _ input: FileHandle, _ count: Int
    ) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let chunk = try autoreleasepool(invoking: {
                try input.read(
                    upToCount: count - data.count)
            }), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        return data
    }

    private static func skip(
        _ input: FileHandle, _ count: Int
    ) throws {
        guard count > 0 else { return }
        let offset = try input.offset()
        try input.seek(toOffset: offset + UInt64(count))
    }
}

final class RimePackManager {
    static let shared = RimePackManager()

    /// Local prism compile, supplied by the bridge
    /// (rime_deploy on the rime/ dir). Called after
    /// files swap in, before the version records;
    /// false rolls the previous files back. Nil
    /// defers compilation to the next bridge deploy
    /// (keyboard appear), which rebuilds prism when
    /// the schema checksum moved.
    var compilePrism: ((URL) -> Bool)?

    private let queue = DispatchQueue(
        label: "rime-pack-install")

    func rimeDirectory() -> URL {
        SharedContainer.dictsDirectory()
            .appendingPathComponent("rime",
                                    isDirectory: true)
    }

    func installedVersion(id: String) -> String? {
        let versions = Settings.defaults
            .dictionary(forKey: "dict_versions")
            as? [String: String] ?? [:]
        guard versions[id] != nil,
              FileManager.default.fileExists(
                atPath: rimeDirectory().path)
        else { return nil }
        return versions[id]
    }

    private func recordVersion(
        id: String, version: String?
    ) {
        var versions = Settings.defaults
            .dictionary(forKey: "dict_versions")
            as? [String: String] ?? [:]
        versions[id] = version
        Settings.defaults.set(versions,
                              forKey: "dict_versions")
    }

    /// Grammar binds to a base version: installing it
    /// against another base would silently mistune
    /// every sentence score. The catalog supplies
    /// the base pack ids (manifest-driven, no
    /// hard-coded list); every base must already be
    /// installed at the required version -- bases
    /// install before grammar in pending order, so
    /// a mismatch here means a base install failed
    /// or the manifest moved on, and downloading
    /// ~384MB of .gram would only entrench it.
    /// No requires_base_version (older manifest) or
    /// a non-grammar entry is always compatible.
    static func grammarCompatible(
        _ entry: RimePackEntry,
        catalog: [RimePackEntry],
        installedVersion: (String) -> String?
    ) -> Bool {
        guard entry.isRimeGrammar,
              let required = entry.requiresBaseVersion
        else { return true }
        let bases = catalog.filter(\.isRimeBase)
        return !bases.isEmpty && bases.allSatisfy {
            installedVersion($0.id) == required
        }
    }

    func grammarCompatible(
        _ entry: RimePackEntry,
        catalog: [RimePackEntry]
    ) -> Bool {
        Self.grammarCompatible(
            entry, catalog: catalog,
            installedVersion: { installedVersion(id: $0) })
    }

    /// Installed .gram in the rime/ root (grammar
    /// bundles land there, never build/), for the
    /// PerfLog gram line. Largest wins if a stale
    /// second model lingers; nil = not installed.
    func grammarFile() -> (name: String, bytes: Int64)? {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(
            atPath: rimeDirectory().path)) ?? []
        return names
            .filter { $0.hasSuffix(".gram") }
            .compactMap { name -> (String, Int64)? in
                let path = rimeDirectory()
                    .appendingPathComponent(name).path
                let size = (try? fm.attributesOfItem(
                    atPath: path))?[.size] as? NSNumber
                return size.map { (name, $0.int64Value) }
            }
            .max { $0.1 < $1.1 }
            .map { (name: $0.0, bytes: $0.1) }
    }

    /// Recorded grammar pack version, whichever id
    /// the manifest gave it (dict_versions keys are
    /// manifest ids; the grammar one carries
    /// "grammar"). Nil when never installed.
    func grammarInstalledVersion() -> String? {
        let versions = Settings.defaults
            .dictionary(forKey: "dict_versions")
            as? [String: String] ?? [:]
        return versions.keys
            .filter { $0.contains("grammar") }
            .sorted()
            .first
            .flatMap { installedVersion(id: $0) }
    }

    func install(
        _ entry: RimePackEntry,
        catalog: [RimePackEntry],
        progress: DictionaryDownloader.Progress? = nil,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard entry.isRime,
              let url = URL(string: entry.url) else {
            completion(.failure(RimePackError.badEntry))
            return
        }
        // Grammar/base binding checked before any
        // download (grammarCompatible was defined
        // but never called): a mismatched .gram is
        // ~384MB fetched only to mistune scoring.
        // Engine passes the cached catalog; an empty
        // catalog cannot prove the base, so a bound
        // grammar fails closed here and succeeds on
        // the next catalog-backed update check.
        guard grammarCompatible(entry, catalog: catalog)
        else {
            completion(
                .failure(RimePackError.grammarBaseMismatch))
            return
        }
        DictionaryDownloader.shared.download(
            request: URLRequest(url: url),
            expectedBytes: Int64(entry.bytes),
            progress: progress
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            case .success(let payload):
                self.queue.async {
                    let outcome = self.installPayload(
                        entry, payload: payload)
                    switch outcome {
                    case .success:
                        try? FileManager.default
                            .removeItem(at: payload)
                    case .failure(RimePackError.shaMismatch):
                        // Corrupt bytes: drop everything
                        // so a retry refetches clean.
                        try? FileManager.default
                            .removeItem(at: payload)
                        DictionaryDownloader.shared
                            .discard(for: url)
                    case .failure:
                        // Verified bytes, import failed:
                        // keep the payload cached so the
                        // retry reuses the download
                        // instead of fetching it again
                        // (1.0.87 deleted it here).
                        DictionaryDownloader.shared
                            .cachePayload(payload, for: url)
                    }
                    DispatchQueue.main.async {
                        completion(outcome)
                    }
                }
            }
        }
    }

    /// Synchronous core (install queue): verify,
    /// stage, swap with rollback, compile, record.
    func installPayload(
        _ entry: RimePackEntry, payload: URL
    ) -> Result<Void, Error> {
        do {
            guard try Self.sha256(of: payload)
                    == entry.sha256.lowercased() else {
                throw RimePackError.shaMismatch
            }
            let dicts = SharedContainer.dictsDirectory()
            let staging = dicts.appendingPathComponent(
                "rime-staging-\(entry.id)",
                isDirectory: true)
            try? FileManager.default.removeItem(at: staging)
            let names = try RimeTar.extract(
                payload, to: staging)
            try validate(entry, names: names)
            try swapIn(entry, staging: staging,
                       names: names)
            try? FileManager.default.removeItem(at: staging)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func validate(
        _ entry: RimePackEntry, names: [String]
    ) throws {
        func has(_ suffix: String) -> Bool {
            names.contains { $0.hasSuffix(suffix) }
        }
        let ok: Bool
        if entry.isRimeBase {
            ok = has(".table.bin") && has(".reverse.bin")
                && has(".schema.yaml")
        } else if entry.isRimeGrammar {
            ok = has(".gram")
        } else if entry.isFontPack {
            ok = has(".ttf")
        } else {
            ok = has(".table.bin")
        }
        guard ok else { throw RimePackError.badBundle }
    }

    private func destination(
        for name: String, rimeDir: URL,
        entry: RimePackEntry? = nil
    ) -> URL {
        if entry?.isFontPack == true {
            return SharedContainer.dictsDirectory()
                .appendingPathComponent("fonts",
                                        isDirectory: true)
                .appendingPathComponent(name)
        }
        if name.hasSuffix(".table.bin")
            || name.hasSuffix(".reverse.bin")
            || name.hasSuffix(".prism.bin") {
            return rimeDir
                .appendingPathComponent("build",
                                        isDirectory: true)
                .appendingPathComponent(name)
        }
        return rimeDir.appendingPathComponent(name)
    }

    private func swapIn(
        _ entry: RimePackEntry, staging: URL,
        names: [String]
    ) throws {
        let fm = FileManager.default
        let rimeDir = rimeDirectory()
        let prev = SharedContainer.dictsDirectory()
            .appendingPathComponent(
                "rime-prev-\(entry.id)",
                isDirectory: true)
        try fm.createDirectory(
            at: rimeDir.appendingPathComponent("build"),
            withIntermediateDirectories: true)
        if entry.isFontPack {
            try fm.createDirectory(
                at: SharedContainer.dictsDirectory()
                    .appendingPathComponent("fonts"),
                withIntermediateDirectories: true)
        }
        try? fm.removeItem(at: prev)
        try fm.createDirectory(
            at: prev, withIntermediateDirectories: true)
        var swapped: [String] = []
        do {
            for name in names {
                let dest = destination(
                    for: name, rimeDir: rimeDir,
                    entry: entry)
                if fm.fileExists(atPath: dest.path) {
                    try fm.moveItem(
                        at: dest,
                        to: prev.appendingPathComponent(name))
                }
                try fm.moveItem(
                    at: staging.appendingPathComponent(name),
                    to: dest)
                swapped.append(name)
            }
            // Fuzzy switches live in the schema text;
            // regenerate before compiling so the prism
            // matches the current settings.
            if !entry.isFontPack {
                regenerateFuzzySchemas(rimeDir: rimeDir)
            }
            if !entry.isFontPack, let compilePrism,
               !compilePrism(rimeDir) {
                throw RimePackError.compileFailed
            }
        } catch {
            // Roll back: previous files return, new
            // files drop, version never recorded.
            for name in swapped {
                let dest = destination(
                    for: name, rimeDir: rimeDir,
                    entry: entry)
                try? fm.removeItem(at: dest)
                let old = prev.appendingPathComponent(name)
                if fm.fileExists(atPath: old.path) {
                    try? fm.moveItem(at: old, to: dest)
                }
            }
            regenerateFuzzySchemas(rimeDir: rimeDir)
            throw error
        }
        recordVersion(id: entry.id,
                      version: entry.version)
        PerfLog.recordCounters([
            ("rimePackInstalled", 1)])
    }

    // MARK: - Fuzzy schema generation

    /// Settings fuzzy id -> algebra group suffix.
    static let fuzzyGroups: [String: String] = [
        "nl": "l_n", "hf": "f_h", "rl": "r_l",
        "en_eng": "en_eng", "in_ing": "in_ing",
        "an_ang": "an_ang", "c_ch": "ch_c",
        "z_zh": "zh_z", "s_sh": "sh_s",
    ]

    /// Rewrite the commented fuzzy algebra lines in a
    /// schema to match the enabled switches. The
    /// schema text change is what moves the schema
    /// checksum and makes the next deploy rebuild
    /// the prism.
    static func schemaWithFuzzy(
        _ yaml: String, enabled: Set<String>
    ) -> String {
        yaml.split(separator: "\n",
                   omittingEmptySubsequences: false)
            .map { line -> String in
                let text = String(line)
                let trimmed = text.trimmingCharacters(
                    in: .whitespaces)
                let uncommented = trimmed.hasPrefix("#")
                    ? String(trimmed.dropFirst())
                        .trimmingCharacters(
                            in: .whitespaces)
                    : trimmed
                let marker =
                    "- wanxiang_algebra:/模糊音_"
                guard uncommented.hasPrefix(marker)
                else { return text }
                let group = String(
                    uncommented.dropFirst(marker.count))
                guard let setting = fuzzyGroups[group]
                else { return text }
                let indent = String(
                    text.prefix { $0 == " " })
                return indent
                    + (enabled.contains(setting)
                        ? "" : "# ")
                    + uncommented
            }
            .joined(separator: "\n")
    }

    /// Optional pack tables mounted by schema
    /// reference (classification pack, manifest id
    /// rime-wanxiang-extra; soft pack, manifest id
    /// rime-wanxiang-soft). Their bundles ship
    /// schemas referencing them, but reinstalling a
    /// base pack overwrites the schemas with base
    /// copies that do not: the packs would stay
    /// downloaded yet silently unload. Re-adding the
    /// references on every schema regeneration keeps
    /// them mounted; before a pack is downloaded
    /// librime skips the missing table (packs are
    /// optional).
    static let mountedPackNames = [
        "wanxiang_extra", "wanxiang_soft"]

    static func schemaWithExtraPack(
        _ yaml: String
    ) -> String {
        var result = yaml
        for name in mountedPackNames {
            let marker = "- \(name)"
            var lines = result.split(
                separator: "\n",
                omittingEmptySubsequences: false
            ).map(String.init)
            guard !lines.contains(where: {
                $0.trimmingCharacters(in: .whitespaces)
                    == marker
            }), let anchor = lines.firstIndex(where: {
                $0.trimmingCharacters(in: .whitespaces)
                    == "- wanxiang_rare"
            }) else { continue }
            let indent = String(
                lines[anchor].prefix { $0 == " " })
            lines.insert(
                indent + marker, at: anchor + 1)
            result = lines.joined(separator: "\n")
        }
        return result
    }

    /// Upstream-original schema config (2026-12-27
    /// user decision: librime unmodified, wanxiang
    /// recipe values). Installed packs still carry
    /// fork-era schema text; rewriting on every
    /// regeneration means no dictionary re-download
    /// and new installs land on the same config:
    /// correction off (wanxiang recipe; upstream
    /// edit-distance correction floods the head
    /// with near-syllable words -- jqco put
    /// jiu-ci/jiu-zhi/jiu-zhi behind the exact
    /// word, reproduced offline 2026-12-28),
    /// fork correction/
    /// abbrev-prior keys dropped, grammar penalties
    /// and initial_quality at recipe values.
    /// Line-based and idempotent, like the fuzzy
    /// rewrite; unknown lines pass through verbatim.
    static func schemaWithUpstreamConfig(
        _ yaml: String
    ) -> String {
        let dropPrefixes = [
            "enable_correction_edges:",
            "correction_gate_",
            "correction_abbrev_delta:",
            "abbrev_prior_",
        ]
        let setValues: [String: String] = [
            "enable_correction": "false",
            "initial_quality": "3",
            "collocation_penalty": "-10",
            "non_collocation_penalty": "-20",
            "weak_collocation_penalty": "-35",
            "rear_penalty": "-12",
        ]
        var inTranslator = false
        var inGrammar = false
        var out: [String] = []
        for raw in yaml.split(
            separator: "\n",
            omittingEmptySubsequences: false) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(
                in: .whitespaces)
            if !line.hasPrefix(" "), !trimmed.isEmpty,
               !trimmed.hasPrefix("#") {
                inTranslator = trimmed == "translator:"
                inGrammar = trimmed == "grammar:"
            }
            if dropPrefixes.contains(where: {
                trimmed.hasPrefix($0)
            }) { continue }
            var replaced = line
            for (key, value) in setValues
            where trimmed.hasPrefix(key + ":") {
                let indent = String(
                    line.prefix { $0 == " " })
                replaced = indent + key + ": " + value
            }
            out.append(replaced)
            // Missing keys land right under their
            // block header, once.
            if inTranslator, trimmed == "translator:" {
                for key in ["enable_correction",
                            "initial_quality"]
                where !yaml.contains("\n  " + key + ":") {
                    out.append(
                        "  " + key + ": "
                            + setValues[key]!)
                    }
            }
            if inGrammar, trimmed == "grammar:" {
                for key in ["collocation_penalty",
                            "non_collocation_penalty",
                            "weak_collocation_penalty",
                            "rear_penalty"]
                where !yaml.contains("\n  " + key + ":") {
                    out.append(
                        "  " + key + ": "
                            + setValues[key]!)
                    }
            }
        }
        return out.joined(separator: "\n")
    }

    /// Regenerate both installed schemas from the
    /// current fuzzy switches. Returns false when
    /// no schema is installed yet.
    @discardableResult
    func regenerateFuzzySchemas(
        rimeDir: URL? = nil
    ) -> Bool {
        let dir = rimeDir ?? rimeDirectory()
        // Fork-era abbrev prior table: upstream
        // engine never reads it; drop the pack file
        // so it cannot be mistaken for live config.
        try? FileManager.default.removeItem(
            at: dir.appendingPathComponent(
                "abbrev_prior.tsv"))
        var wrote = false
        for name in ["wanxiang_quanpin.schema.yaml",
                     "wanxiang_ziranma.schema.yaml"] {
            let url = dir.appendingPathComponent(name)
            guard let yaml = try? String(
                contentsOf: url, encoding: .utf8)
            else { continue }
            let updated = Self.schemaWithExtraPack(
                Self.schemaWithUpstreamConfig(
                    Self.schemaWithFuzzy(
                        yaml,
                        enabled: Settings.fuzzyPinyin)))
            if updated != yaml {
                try? updated.write(
                    to: url, atomically: true,
                    encoding: .utf8)
            }
            wrote = true
        }
        return wrote
    }

    /// Fuzzy switch changed in settings: regenerate
    /// schema text and recompile prism locally. On
    /// compile failure the previous schema text (and
    /// its prism) stays in service.
    func applyFuzzySettings() -> Bool {
        let dir = rimeDirectory()
        var backup: [(URL, String)] = []
        for name in ["wanxiang_quanpin.schema.yaml",
                     "wanxiang_ziranma.schema.yaml"] {
            let url = dir.appendingPathComponent(name)
            if let yaml = try? String(
                contentsOf: url, encoding: .utf8) {
                backup.append((url, yaml))
            }
        }
        guard !backup.isEmpty,
              regenerateFuzzySchemas(rimeDir: dir)
        else { return false }
        if let compilePrism, !compilePrism(dir) {
            for (url, yaml) in backup {
                try? yaml.write(
                    to: url, atomically: true,
                    encoding: .utf8)
            }
            return false
        }
        return true
    }

    static func sha256(of fileURL: URL) throws -> String {
        let input = try FileHandle(forReadingFrom: fileURL)
        defer { try? input.close() }
        var hasher = SHA256()
        while true {
            let chunk = try autoreleasepool {
                try input.read(upToCount: 262_144)
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize()
            .map { String(format: "%02x", $0) }.joined()
    }
}
