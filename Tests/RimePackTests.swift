import XCTest
@testable import Shuangpin

/// Rime packs (ENGINE-DESIGN §4) + learning import
/// (§5): manifest kinds, tar bundle extraction,
/// fuzzy schema generation, snapshot migration.
final class RimePackTests: XCTestCase {
    private func entry(
        _ id: String, kind: String,
        version: String = "2026.12.26.1",
        requiresBaseVersion: String? = nil
    ) -> RimePackEntry {
        RimePackEntry(
            id: id, name: id, version: version,
            url: "https://example.invalid/\(id).tar",
            sha256: "", bytes: 0, entries: 0,
            description: nil, kind: kind,
            requiresBaseVersion: requiresBaseVersion)
    }

    func testDecodeCatalog_rimeKindsOnly() {
        let json = """
        {"dictionaries":[
          {"id":"natural-standard","name":"基础",
           "version":"1","url":"u","sha256":"",
           "bytes":1,"entries":1},
          {"id":"rime-wanxiang-quanpin","name":"万象全拼",
           "version":"2026.12.26.1","url":"u","sha256":"",
           "bytes":1,"entries":1,"kind":"rime-base"},
          {"id":"rime-wanxiang-grammar","name":"语法",
           "version":"2026.12.26.1","url":"u","sha256":"",
           "bytes":1,"entries":0,"kind":"rime-grammar",
           "requires_base_version":"2026.12.26.1"},
          {"id":"ziran-font","name":"生僻字字体",
           "version":"2026.12.27.1","url":"u","sha256":"",
           "bytes":1,"entries":16588,"kind":"font-pack"},
          {"id":"future1","name":"未来","version":"1",
           "url":"u","sha256":"","bytes":1,"entries":1,
           "kind":"hologram"}
        ]}
        """
        let catalog = RimePackEntry.decodeCatalog(
            Data(json.utf8))
        XCTAssertEqual(
            catalog?.map(\.id),
            ["rime-wanxiang-quanpin",
             "rime-wanxiang-grammar",
             "ziran-font"])
        XCTAssertEqual(
            catalog?[1].requiresBaseVersion,
            "2026.12.26.1")
        // The app decoder drops the legacy base kind
        // and keeps rime entries; pendingPacks routes
        // them bases-first, grammar last.
        let legacy = CloudDictionary.decodeCatalog(
            Data(json.utf8))
        XCTAssertEqual(legacy?.count, 3)
        let pending = CloudDictionary.pendingPacks(
            catalog: legacy ?? [], hasBase: false,
            importedVersion: { _ in nil })
        XCTAssertEqual(
            pending.map(\.id),
            ["rime-wanxiang-quanpin",
             "ziran-font",
             "rime-wanxiang-grammar"])
    }

    func testPending_bothBasesThenPackThenGrammar() {
        let catalog = [
            entry("rime-wanxiang-grammar",
                  kind: "rime-grammar"),
            entry("rime-wanxiang-rare", kind: "rime-pack"),
            entry("rime-wanxiang-ziranma",
                  kind: "rime-base"),
            entry("rime-wanxiang-quanpin",
                  kind: "rime-base"),
        ]
        let pending = RimePackEntry.pending(
            catalog: catalog,
            installedVersion: {
                $0 == "rime-wanxiang-quanpin"
                    ? "2026.12.26.1" : nil
            })
        XCTAssertEqual(
            pending.map(\.id),
            ["rime-wanxiang-ziranma",
             "rime-wanxiang-rare",
             "rime-wanxiang-grammar"])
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
        // 1.0.87 rejected that as badBundle on import.
        var bundle = Data(count: 512)
        bundle.replaceSubrange(
            0..<2, with: Array("./".utf8))
        bundle.replaceSubrange(
            124..<135, with: Array("00000000000".utf8))
        bundle[156] = UInt8(ascii: "5")
        bundle.append(tarData([
            ("./wanxiang_qp.table.bin", Data([1, 2, 3])),
            ("./wanxiang_quanpin.schema.yaml",
             Data("schema: {}".utf8)),
        ]))
        try bundle.write(to: tarURL)
        let out = dir.appendingPathComponent("out")
        let names = try RimeTar.extract(tarURL, to: out)
        XCTAssertEqual(
            names,
            ["wanxiang_qp.table.bin",
             "wanxiang_quanpin.schema.yaml"])
        XCTAssertEqual(
            try Data(contentsOf: out.appendingPathComponent(
                "wanxiang_qp.table.bin")),
            Data([1, 2, 3]))
        // A traversal name is flattened to its last
        // component, never written outside staging.
        let evilURL = dir.appendingPathComponent("e.tar")
        try tarData([("../evil.txt", Data([9]))])
            .write(to: evilURL)
        let evilOut = dir.appendingPathComponent("evil")
        XCTAssertEqual(
            try RimeTar.extract(evilURL, to: evilOut),
            ["evil.txt"])
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(
                "evil.txt").path))
    }

    func testSchemaWithFuzzy_togglesCommentLines() {
        let yaml = """
        speller:
          algebra:
            __patch:
              # - wanxiang_algebra:/模糊音_nl
              - wanxiang_algebra:/模糊音_z_zh
              # - wanxiang_algebra:/模糊音_an_ang
              - wanxiang_algebra:/base/全拼
        """
        let updated = RimePackManager.schemaWithFuzzy(
            yaml, enabled: ["l_n", "an_ang"])
        XCTAssertTrue(updated.contains(
            "\n      - wanxiang_algebra:/模糊音_nl"))
        XCTAssertTrue(updated.contains(
            "\n      # - wanxiang_algebra:/模糊音_z_zh"))
        XCTAssertTrue(updated.contains(
            "\n      - wanxiang_algebra:/模糊音_an_ang"))
        XCTAssertTrue(updated.contains(
            "- wanxiang_algebra:/base/全拼"))
        // Idempotent: same switches, same text (no
        // spurious prism rebuild).
        XCTAssertEqual(
            RimePackManager.schemaWithFuzzy(
                updated, enabled: ["l_n", "an_ang"]),
            updated)
    }

    func testSchemaWithExtraPack_survivesBaseSchema() {
        // Base pack schemas reference only the rare
        // pack; reinstalling a base must not unmount
        // the classification pack.
        let base = """
        translator:
          dictionary: wanxiang_qp
          packs:
            - wanxiang_rare
          enable_user_dict: true
        """
        let updated =
            RimePackManager.schemaWithExtraPack(base)
        XCTAssertTrue(updated.contains(
            "    - wanxiang_rare\n"
                + "    - wanxiang_soft\n"
                + "    - wanxiang_extra\n"))
        // Idempotent, and a schema without the packs
        // anchor is left alone.
        XCTAssertEqual(
            RimePackManager.schemaWithExtraPack(updated),
            updated)
        XCTAssertEqual(
            RimePackManager.schemaWithExtraPack(
                "translator: {}"),
            "translator: {}")
    }

    func testSchemaRegeneration_keepsGrammarAndMountedPacks() {
        // Base schema as shipped: grammar block in
        // the base pack, packs anchor at wanxiang_
        // rare only, fuzzy lines commented. Schema
        // regeneration (fuzzy toggle / base reinstall)
        // must keep the grammar block verbatim --
        // dropping it would silently unload the .gram
        // -- and re-mount classification/soft packs.
        let base = """
        schema:
          schema_id: wanxiang_quanpin
        speller:
          algebra:
            __patch:
              # - wanxiang_algebra:/模糊音_nl
              - wanxiang_algebra:/base/全拼
        translator:
          dictionary: wanxiang_qp
          packs:
            - wanxiang_rare
          enable_user_dict: true
        grammar:
          language: wanxiang-lts-zh-hans
          collocation_max_length: 7
          collocation_min_length: 2
          collocation_penalty: -12
          non_collocation_penalty: -3
          weak_collocation_penalty: -35
          rear_penalty: -12
        """
        let updated = RimePackManager.schemaWithExtraPack(
            RimePackManager.schemaWithFuzzy(
                base, enabled: ["l_n"]))
        XCTAssertTrue(updated.contains(
            "grammar:\n"
                + "  language: wanxiang-lts-zh-hans\n"
                + "  collocation_max_length: 7"))
        XCTAssertTrue(updated.contains(
            "    - wanxiang_rare\n"
                + "    - wanxiang_soft\n"
                + "    - wanxiang_extra\n"))
        XCTAssertTrue(updated.contains(
            "\n      - wanxiang_algebra:/模糊音_nl"))
        // Idempotent: regenerating again (every
        // deploy does) changes nothing, so no
        // spurious prism rebuild and the grammar
        // block survives repeated passes.
        XCTAssertEqual(
            RimePackManager.schemaWithExtraPack(
                RimePackManager.schemaWithFuzzy(
                    updated, enabled: ["l_n"])),
            updated)
    }

    func testSchemaWithUpstreamConfig_forkSchemaRewritten() {
        // Installed packs carry fork-era schema text;
        // regeneration must land on upstream librime
        // + wanxiang recipe values with no re-download:
        // correction off (wanxiang recipe; on floods
        // the head with near-syllable words), fork
        // keys dropped, grammar
        // -10/-20/-35/-12, initial_quality 3.
        let fork = """
        schema:
          schema_id: wanxiang_quanpin
        translator:
          dictionary: wanxiang_qp
          enable_correction: true
          enable_correction_edges: true
          correction_gate_floor: 2.61
          correction_abbrev_delta: 1.5
          abbrev_prior_lambda: 0.5
          abbrev_prior_file: abbrev_prior.tsv
          initial_quality: 0
          packs:
            - wanxiang_rare
        grammar:
          language: wanxiang-lts-zh-hans
          collocation_penalty: -12
          non_collocation_penalty: -3
          weak_collocation_penalty: -35
          rear_penalty: -12
        """
        let updated =
            RimePackManager.schemaWithUpstreamConfig(fork)
        XCTAssertTrue(updated.contains(
            "  enable_correction: false"))
        XCTAssertTrue(updated.contains(
            "  initial_quality: 3"))
        XCTAssertTrue(updated.contains(
            "  collocation_penalty: -10"))
        XCTAssertTrue(updated.contains(
            "  non_collocation_penalty: -20"))
        XCTAssertTrue(updated.contains(
            "  weak_collocation_penalty: -35"))
        XCTAssertTrue(updated.contains(
            "  rear_penalty: -12"))
        for dropped in ["enable_correction_edges",
                        "correction_gate_",
                        "correction_abbrev_delta",
                        "abbrev_prior_"] {
            XCTAssertFalse(updated.contains(dropped),
                           dropped)
        }
        // Idempotent: regenerating on every deploy
        // changes nothing further (no spurious
        // prism rebuild).
        XCTAssertEqual(
            RimePackManager.schemaWithUpstreamConfig(
                updated),
            updated)
        // Missing keys are inserted under their
        // block, not duplicated on the next pass.
        let bare = """
        translator:
          dictionary: wanxiang_qp
        grammar:
          language: wanxiang-lts-zh-hans
        """
        let filled =
            RimePackManager.schemaWithUpstreamConfig(bare)
        XCTAssertTrue(filled.contains(
            "translator:\n  enable_correction: false\n"
                + "  initial_quality: 3\n"
                + "  dictionary: wanxiang_qp"))
        XCTAssertTrue(filled.contains(
            "grammar:\n  collocation_penalty: -10\n"
                + "  non_collocation_penalty: -20\n"
                + "  weak_collocation_penalty: -35\n"
                + "  rear_penalty: -12\n"
                + "  language: wanxiang-lts-zh-hans"))
        XCTAssertEqual(
            RimePackManager.schemaWithUpstreamConfig(
                filled),
            filled)
    }

    func testGrammarCompatible_basesMustMatchRequired() {
        let grammar = entry(
            "rime-wanxiang-grammar", kind: "rime-grammar",
            requiresBaseVersion: "2026.12.26.1")
        let catalog = [
            entry("rime-wanxiang-quanpin",
                  kind: "rime-base"),
            entry("rime-wanxiang-ziranma",
                  kind: "rime-base"),
            grammar,
        ]
        func compatible(
            _ installed: [String: String]
        ) -> Bool {
            RimePackManager.grammarCompatible(
                grammar, catalog: catalog,
                installedVersion: { installed[$0] })
        }
        // Both bases at the required version: install.
        XCTAssertTrue(compatible([
            "rime-wanxiang-quanpin": "2026.12.26.1",
            "rime-wanxiang-ziranma": "2026.12.26.1",
        ]))
        // One base failed / not yet updated: refuse
        // before downloading the .gram.
        XCTAssertFalse(compatible([
            "rime-wanxiang-quanpin": "2026.12.26.1",
        ]))
        XCTAssertFalse(compatible([
            "rime-wanxiang-quanpin": "2026.12.26.1",
            "rime-wanxiang-ziranma": "2026.12.20.1",
        ]))
        // No catalog: cannot prove the base, fail
        // closed for a bound grammar.
        XCTAssertFalse(RimePackManager.grammarCompatible(
            grammar, catalog: [],
            installedVersion: { _ in "2026.12.26.1" }))
        // Unbound grammar (older manifest) and
        // non-grammar entries always pass.
        XCTAssertTrue(RimePackManager.grammarCompatible(
            entry("rime-wanxiang-grammar",
                  kind: "rime-grammar"),
            catalog: [], installedVersion: { _ in nil }))
        XCTAssertTrue(RimePackManager.grammarCompatible(
            entry("rime-wanxiang-quanpin",
                  kind: "rime-base"),
            catalog: [], installedVersion: { _ in nil }))
    }

    func testFormatGram_statesAreExplicit() {
        // Healthy: module loaded, model installed.
        XCTAssertEqual(
            PerfLog.formatGram(
                registered: true,
                file: "wanxiang-lts-zh-hans.gram",
                bytes: 401_000_000,
                version: "2026.12.26.1"),
            "gram: registered=1"
                + " file=wanxiang-lts-zh-hans.gram"
                + " bytes=401000000"
                + " version=2026.12.26.1")
        // The 1.0.93 state, now visible instead of
        // n/a: model installed, module not loaded.
        XCTAssertEqual(
            PerfLog.formatGram(
                registered: false,
                file: "wanxiang-lts-zh-hans.gram",
                bytes: 401_000_000,
                version: "2026.12.26.1"),
            "gram: registered=0"
                + " file=wanxiang-lts-zh-hans.gram"
                + " bytes=401000000"
                + " version=2026.12.26.1")
        // Not installed reads missing/none, never n/a.
        XCTAssertEqual(
            PerfLog.formatGram(
                registered: true, file: nil,
                bytes: nil, version: nil),
            "gram: registered=1 file=missing"
                + " bytes=missing version=none")
        XCTAssertEqual(
            PerfLog.formatGram(
                registered: false, file: nil,
                bytes: nil, version: nil),
            "gram: registered=0 file=missing"
                + " bytes=missing version=none")
    }

    func testLearningMigration_snapshotAndIdempotent()
        throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let learning = root.appendingPathComponent("l")
        let rime = root.appendingPathComponent("r")
        try FileManager.default.createDirectory(
            at: learning, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        // nihk = ni hao (shuangpin), odd code = skip.
        try JSONEncoder().encode(
            ["nihk": ["你好": 3], "nih": ["你": 1]])
            .write(to: learning.appendingPathComponent(
                "user_code_counts.json"))
        try JSONEncoder().encode(["世界": 2, "查无": 5])
            .write(to: learning.appendingPathComponent(
                "user_counts.json"))
        let resolve: LearningMigration.ReadingResolver = {
            word, toneless in
            switch word {
            case "你好": return ["nǐ", "hǎo"]
            case "世界": return ["shì", "jiè"]
            default: return nil
            }
        }
        let report = LearningMigration.runIfNeeded(
            learningDir: learning, rimeDir: rime,
            now: 1_800_000_000, resolve: resolve)
        XCTAssertEqual(report?.imported, 2)
        XCTAssertEqual(report?.fromCodeCounts, 1)
        XCTAssertEqual(report?.fromUserCounts, 1)
        XCTAssertEqual(report?.skippedBadCode, 1)
        XCTAssertEqual(report?.skippedNoReading, 1)
        let snapshot = try String(
            contentsOf: rime.appendingPathComponent(
                "wanxiang_qp.userdb.txt"),
            encoding: .utf8)
        XCTAssertTrue(snapshot.contains(
            "nǐ hǎo \t你好\tc=3"))
        XCTAssertTrue(snapshot.contains(
            "shì jiè \t世界\tc=2"))
        XCTAssertTrue(snapshot.contains("#@/tick\t2"))
        // Both dictionaries get the same snapshot;
        // originals untouched; second run is a no-op.
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: rime.appendingPathComponent(
                "wanxiang_sp.userdb.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: learning.appendingPathComponent(
                "user_code_counts.json").path))
        XCTAssertNil(LearningMigration.runIfNeeded(
            learningDir: learning, rimeDir: rime,
            now: 1_800_000_100, resolve: resolve))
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
