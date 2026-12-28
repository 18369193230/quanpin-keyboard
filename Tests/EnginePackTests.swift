import XCTest
@testable import Shuangpin

/// Engine data packs (libime swap) + learning
/// import: manifest kinds, tar bundle extraction,
/// LM log line, TSV migration.
final class EnginePackTests: XCTestCase {
    private func entry(
        _ id: String, kind: String,
        version: String = "2026.12.28.1"
    ) -> EnginePackEntry {
        EnginePackEntry(
            id: id, name: id, version: version,
            url: "https://example.invalid/\(id).tar",
            sha256: "", bytes: 0, entries: 0,
            description: nil, kind: kind)
    }

    func testDecodeCatalog_engineKindsOnly() {
        let json = """
        {"dictionaries":[
          {"id":"natural-standard","name":"基础",
           "version":"1","url":"u","sha256":"",
           "bytes":1,"entries":1},
          {"id":"rime-wanxiang-quanpin","name":"万象全拼",
           "version":"2026.12.26.1","url":"u","sha256":"",
           "bytes":1,"entries":1,"kind":"rime-base"},
          {"id":"engine-main","name":"主词库",
           "version":"2026.12.28.1","url":"u","sha256":"",
           "bytes":1,"entries":1,"kind":"engine-data"},
          {"id":"engine-soft","name":"软词库",
           "version":"2026.12.28.1","url":"u","sha256":"",
           "bytes":1,"entries":1,"kind":"engine-pack"},
          {"id":"ziran-font","name":"生僻字字体",
           "version":"2026.12.27.1","url":"u","sha256":"",
           "bytes":1,"entries":16588,"kind":"font-pack"},
          {"id":"future1","name":"未来","version":"1",
           "url":"u","sha256":"","bytes":1,"entries":1,
           "kind":"hologram"}
        ]}
        """
        let catalog = EnginePackEntry.decodeCatalog(
            Data(json.utf8))
        XCTAssertEqual(
            catalog?.map(\.id),
            ["engine-main", "engine-soft", "ziran-font"])
        // The app decoder drops legacy and rime-*
        // kinds; pendingPacks routes engine data
        // first, font last.
        let legacy = CloudDictionary.decodeCatalog(
            Data(json.utf8))
        XCTAssertEqual(legacy?.count, 3)
        let pending = CloudDictionary.pendingPacks(
            catalog: legacy ?? [], hasBase: false,
            importedVersion: { _ in nil })
        XCTAssertEqual(
            pending.map(\.id),
            ["engine-main", "engine-soft", "ziran-font"])
    }

    func testPending_dataThenPackThenFont() {
        let catalog = [
            entry("ziran-font", kind: "font-pack"),
            entry("engine-soft", kind: "engine-pack"),
            entry("engine-main", kind: "engine-data"),
        ]
        let pending = EnginePackEntry.pending(
            catalog: catalog,
            installedVersion: {
                $0 == "engine-main"
                    ? "2026.12.28.1" : nil
            })
        XCTAssertEqual(
            pending.map(\.id),
            ["engine-soft", "ziran-font"])
    }

    /// Minimal ustar writer for extraction tests.
    private func tarData(
        _ files: [(String, Data)]
    ) -> Data {
        var tar = Data()
        for (name, body) in files {
            var header = Data(count: 512)
            header.replaceSubrange(
                0..<name.utf8.count,
                with: Array(name.utf8))
            let size = String(body.count, radix: 8)
            let sizeField = String(
                repeating: "0",
                count: 11 - size.count) + size
            header.replaceSubrange(
                124..<135, with: Array(sizeField.utf8))
            header[156] = UInt8(ascii: "0")
            tar.append(header)
            tar.append(body)
            let pad = (512 - body.count % 512) % 512
            tar.append(Data(count: pad))
        }
        tar.append(Data(count: 1024))
        return tar
    }

    func testTarExtract_flatFilesAndTraversalGuard()
        throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
        }
        let tarURL = dir.appendingPathComponent("p.tar")
        // Server bundles are `tar -C dir .`: a "./"
        // directory entry first, "./"-prefixed files.
        var bundle = Data(count: 512)
        bundle.replaceSubrange(
            0..<2, with: Array("./".utf8))
        bundle.replaceSubrange(
            124..<135, with: Array("00000000000".utf8))
        bundle[156] = UInt8(ascii: "5")
        bundle.append(tarData([
            ("./sc.dict", Data([1, 2, 3])),
            ("./version.txt", Data("2026.12.28.1".utf8)),
        ]))
        try bundle.write(to: tarURL)
        let out = dir.appendingPathComponent("out")
        let names = try EngineTar.extract(tarURL, to: out)
        XCTAssertEqual(names, ["sc.dict", "version.txt"])
        XCTAssertEqual(
            try Data(contentsOf: out.appendingPathComponent(
                "sc.dict")),
            Data([1, 2, 3]))
        // A traversal name is flattened to its last
        // component, never written outside staging.
        let evilURL = dir.appendingPathComponent("e.tar")
        try tarData([("../evil.txt", Data([9]))])
            .write(to: evilURL)
        let evilOut = dir.appendingPathComponent("evil")
        XCTAssertEqual(
            try EngineTar.extract(evilURL, to: evilOut),
            ["evil.txt"])
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(
                "evil.txt").path))
    }

    func testFormatLM_statesAreExplicit() {
        XCTAssertEqual(
            PerfLog.formatLM(
                loaded: true, file: "sc.lm",
                bytes: 34_000_000,
                version: "2026.12.28.1"),
            "lm: loaded=1 file=sc.lm"
                + " bytes=34000000"
                + " version=2026.12.28.1")
        // Not installed reads missing/none, never n/a.
        XCTAssertEqual(
            PerfLog.formatLM(
                loaded: false, file: nil,
                bytes: nil, version: nil),
            "lm: loaded=0 file=missing"
                + " bytes=missing version=none")
    }

    func testLearningMigration_tsvAndIdempotent()
        throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let learning = root.appendingPathComponent("l")
        let importURL = root
            .appendingPathComponent("u/learning-import.tsv")
        try FileManager.default.createDirectory(
            at: learning, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        // nihk = ni hao (shuangpin), odd code = skip,
        // syllable/word length mismatch = skip.
        try JSONEncoder().encode(
            ["nihk": ["你好": 3], "nih": ["你": 1],
             "uiyi": ["是一点": 2]])
            .write(to: learning.appendingPathComponent(
                "user_code_counts.json"))
        try JSONEncoder().encode(["世界": 2])
            .write(to: learning.appendingPathComponent(
                "user_counts.json"))
        let report = LearningMigration.runIfNeeded(
            learningDir: learning, importURL: importURL,
            now: 1_800_000_000)
        XCTAssertEqual(report?.imported, 1)
        XCTAssertEqual(report?.fromCodeCounts, 1)
        XCTAssertEqual(report?.fromUserCounts, 0)
        XCTAssertEqual(report?.skippedBadCode, 1)
        // 是一点 (3 chars under a 2-syllable code)
        // plus the word-only 世界.
        XCTAssertEqual(report?.skippedNoReading, 2)
        let tsv = try String(
            contentsOf: importURL, encoding: .utf8)
        XCTAssertEqual(tsv, "ni hao\t你好\t3\n")
        // Originals untouched; second run is a no-op.
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: learning.appendingPathComponent(
                "user_code_counts.json").path))
        XCTAssertNil(LearningMigration.runIfNeeded(
            learningDir: learning, importURL: importURL,
            now: 1_800_000_100))
    }

    func testTonelessSyllables_shuangpinDecode() {
        XCTAssertEqual(
            LearningMigration.tonelessSyllables(
                code: "nihk"),
            ["ni", "hao"])
        XCTAssertNil(
            LearningMigration.tonelessSyllables(
                code: "nih"))
        XCTAssertNil(
            LearningMigration.tonelessSyllables(
                code: ""))
    }
}

/// Memory root fix (1.0.101): dictionaries/LM must
/// be mmap'd clean pages, not heap. The mapped-byte
/// attribution line is the device-visible proof; a
/// missing field means the log cannot attribute the
/// resident set again.
final class EngineMappedMemoryTests: XCTestCase {
    func testCacheStats_reportsMappedBytes() {
        let stats = LibimeBridge.shared.cacheStats()
        XCTAssertTrue(
            stats.contains("engineMapped="),
            "cacheStats must attribute mapped bytes: \(stats)")
        XCTAssertTrue(stats.hasSuffix("MB"))
    }
}
