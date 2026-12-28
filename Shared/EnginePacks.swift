import CryptoKit
import Foundation

/// Engine data packs (libime swap, 2026-12-28):
/// the same manifest channel as before, three
/// kinds. Payload is a ustar bundle (the
/// downloader gunzips the .gz sibling and the
/// manifest sha256 covers the tar), flat file
/// names only:
///
/// - "engine-data": the main dictionary set
///   (sc.dict + extb.dict + supp.dict + sc.lm +
///   version.txt), installed under dicts/engine/.
///   One pack serves both modes; shuangpin is a
///   profile over the same data, not a second
///   table.
/// - "engine-pack": extra .dict files （软词库
///   etc.), installed under
///   dicts/engine/packs/<id>/ and loaded after
///   the main set. Optional at load: a missing
///   pack simply is not there.
/// - "font-pack": .ttf + license under
///   dicts/fonts/ (unchanged from the rime era).
///
/// Old files stay in engine-prev-<id>/ until the
/// new pack validates (the bridge reloads and
/// must report a dictionary), then the version is
/// recorded in the same dict_versions suite
/// record; any failure restores the previous
/// files and does not record the new version.
/// Data is never built into the app.
struct EnginePackEntry: Codable, Equatable {
    let id: String
    let name: String
    let version: String
    let url: String
    let sha256: String
    let bytes: Int
    let entries: Int
    let description: String?
    let kind: String?

    var isEngineData: Bool { kind == "engine-data" }
    var isEnginePack: Bool { kind == "engine-pack" }
    var isFontPack: Bool { kind == "font-pack" }
    var isEngine: Bool {
        isEngineData || isEnginePack || isFontPack
    }
    /// Install order: main data first (packs load
    /// after it), font last.
    var installRank: Int {
        isEngineData ? 0 : (isEnginePack ? 1 : 2)
    }

    private struct Catalog: Codable {
        let dictionaries: [EnginePackEntry]
    }

    /// Engine entries from a manifest; legacy and
    /// unknown kinds are dropped here.
    static func decodeCatalog(
        _ data: Data
    ) -> [EnginePackEntry]? {
        guard let catalog = try? JSONDecoder()
            .decode(Catalog.self, from: data)
        else { return nil }
        return catalog.dictionaries.filter(\.isEngine)
    }

    static func pending(
        catalog: [EnginePackEntry],
        installedVersion: (String) -> String?
    ) -> [EnginePackEntry] {
        catalog
            .filter { $0.isEngine
                && installedVersion($0.id) != $0.version }
            .sorted {
                ($0.installRank, $0.id)
                    < ($1.installRank, $1.id)
            }
    }
}

enum EnginePackError: LocalizedError {
    case badEntry
    case shaMismatch
    case badBundle
    case validateFailed

    var errorDescription: String? {
        switch self {
        case .badEntry: return "词库条目无效"
        case .shaMismatch: return "词库文件校验失败"
        case .badBundle: return "词库包格式无效"
        case .validateFailed: return "词库加载失败"
        }
    }
}

/// Streaming ustar extraction, flat names only.
/// The main bundle is ~68MB: never held in
/// memory, copied in 256KB slices like the
/// downloader.
enum EngineTar {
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
                throw EnginePackError.badBundle
            }
            let type = header[156]
            // Directory entries first: server bundles
            // are `tar -C dir .`, whose first entry
            // is "./" (lastPathComponent ".").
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
                throw EnginePackError.badBundle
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
                    throw EnginePackError.badBundle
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
            throw EnginePackError.badBundle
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

final class EnginePackManager {
    static let shared = EnginePackManager()

    /// Post-swap validation, supplied by the
    /// bridge (reload the engine on the new data;
    /// false rolls the previous files back). Nil
    /// defers validation to the next bridge
    /// configure (keyboard appear).
    var validateInstall: ((URL) -> Bool)?

    private let queue = DispatchQueue(
        label: "engine-pack-install")

    func engineDirectory() -> URL {
        SharedContainer.dictsDirectory()
            .appendingPathComponent("engine",
                                    isDirectory: true)
    }

    /// User learning data (user.dict/history.bin)
    /// lives outside the pack directory so a pack
    /// swap can never touch it.
    func userDirectory() -> URL {
        SharedContainer.dictsDirectory()
            .appendingPathComponent("engine-user",
                                    isDirectory: true)
    }

    func installedVersion(id: String) -> String? {
        let versions = Settings.defaults
            .dictionary(forKey: "dict_versions")
            as? [String: String] ?? [:]
        guard versions[id] != nil,
              FileManager.default.fileExists(
                atPath: engineDirectory().path)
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

    /// Installed language model in engine/, for
    /// the PerfLog lm line. Nil = not installed.
    func lmFile() -> (name: String, bytes: Int64)? {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(
            atPath: engineDirectory().path)) ?? []
        return names
            .filter { $0.hasSuffix(".lm") }
            .compactMap { name -> (String, Int64)? in
                let path = engineDirectory()
                    .appendingPathComponent(name).path
                let size = (try? fm.attributesOfItem(
                    atPath: path))?[.size] as? NSNumber
                return size.map { (name, $0.int64Value) }
            }
            .max { $0.1 < $1.1 }
            .map { (name: $0.0, bytes: $0.1) }
    }

    /// Recorded main-data pack version, whichever
    /// id the manifest gave it (dict_versions keys
    /// are manifest ids; the main one is the
    /// engine-data entry, recorded under its id --
    /// version.txt in the bundle is the bridge's
    /// own copy). Nil when never installed.
    func dataInstalledVersion() -> String? {
        let url = engineDirectory()
            .appendingPathComponent("version.txt")
        guard let text = try? String(
            contentsOf: url, encoding: .utf8)
        else { return nil }
        let version = text.trimmingCharacters(
            in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }

    func install(
        _ entry: EnginePackEntry,
        progress: DictionaryDownloader.Progress? = nil,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard entry.isEngine,
              let url = URL(string: entry.url) else {
            completion(.failure(EnginePackError.badEntry))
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
                    case .failure(
                        EnginePackError.shaMismatch):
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
    /// stage, swap with rollback, validate,
    /// record.
    func installPayload(
        _ entry: EnginePackEntry, payload: URL
    ) -> Result<Void, Error> {
        do {
            guard try Self.sha256(of: payload)
                    == entry.sha256.lowercased() else {
                throw EnginePackError.shaMismatch
            }
            let dicts = SharedContainer.dictsDirectory()
            let staging = dicts.appendingPathComponent(
                "engine-staging-\(entry.id)",
                isDirectory: true)
            try? FileManager.default.removeItem(at: staging)
            let names = try EngineTar.extract(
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
        _ entry: EnginePackEntry, names: [String]
    ) throws {
        let ok: Bool
        if entry.isEngineData {
            // The bridge loads exactly these; a
            // bundle missing one would validate
            // against stale files from a previous
            // pack and record a version it does
            // not carry.
            ok = names.contains("sc.dict")
                && names.contains("supp.dict")
                && names.contains("sc.lm")
                && names.contains("version.txt")
        } else if entry.isFontPack {
            ok = names.contains { $0.hasSuffix(".ttf") }
        } else {
            ok = names.contains { $0.hasSuffix(".dict") }
        }
        guard ok else { throw EnginePackError.badBundle }
    }

    private func destination(
        for name: String, entry: EnginePackEntry
    ) -> URL {
        let dicts = SharedContainer.dictsDirectory()
        if entry.isFontPack {
            return dicts
                .appendingPathComponent("fonts",
                                        isDirectory: true)
                .appendingPathComponent(name)
        }
        if entry.isEnginePack {
            return engineDirectory()
                .appendingPathComponent("packs",
                                        isDirectory: true)
                .appendingPathComponent(entry.id,
                                        isDirectory: true)
                .appendingPathComponent(name)
        }
        return engineDirectory()
            .appendingPathComponent(name)
    }

    private func swapIn(
        _ entry: EnginePackEntry, staging: URL,
        names: [String]
    ) throws {
        let fm = FileManager.default
        let prev = SharedContainer.dictsDirectory()
            .appendingPathComponent(
                "engine-prev-\(entry.id)",
                isDirectory: true)
        try fm.createDirectory(
            at: engineDirectory(),
            withIntermediateDirectories: true)
        if entry.isFontPack {
            try fm.createDirectory(
                at: SharedContainer.dictsDirectory()
                    .appendingPathComponent("fonts"),
                withIntermediateDirectories: true)
        }
        if entry.isEnginePack {
            try fm.createDirectory(
                at: destination(for: "x", entry: entry)
                    .deletingLastPathComponent(),
                withIntermediateDirectories: true)
        }
        try? fm.removeItem(at: prev)
        try fm.createDirectory(
            at: prev, withIntermediateDirectories: true)
        var swapped: [String] = []
        do {
            for name in names {
                let dest = destination(
                    for: name, entry: entry)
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
            if !entry.isFontPack, let validateInstall,
               !validateInstall(engineDirectory()) {
                throw EnginePackError.validateFailed
            }
        } catch {
            // Roll back: previous files return, new
            // files drop, version never recorded.
            for name in swapped {
                let dest = destination(
                    for: name, entry: entry)
                try? fm.removeItem(at: dest)
                let old = prev.appendingPathComponent(name)
                if fm.fileExists(atPath: old.path) {
                    try? fm.moveItem(at: old, to: dest)
                }
            }
            // The bridge may have loaded the failed
            // data; point it back at the restored
            // files before anyone types on it.
            if !entry.isFontPack {
                _ = validateInstall?(engineDirectory())
            }
            throw error
        }
        recordVersion(id: entry.id,
                      version: entry.version)
        PerfLog.recordCounters([
            ("enginePackInstalled", 1)])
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
