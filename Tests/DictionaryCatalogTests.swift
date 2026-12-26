import XCTest
@testable import Shuangpin

/// Manifest-driven packs: rime kinds + poetry/enwords
/// are known; legacy base/addon and unknown kinds are
/// dropped, never imported by this build.
final class DictionaryCatalogTests: XCTestCase {
    private func pack(
        _ id: String, kind: String?,
        version: String = "2"
    ) -> CloudDictionary {
        CloudDictionary(
            id: id, name: id, version: version,
            url: "https://example.invalid/\(id)",
            sha256: "", bytes: 0, entries: 0,
            description: nil, kind: kind)
    }

    func testDecodeCatalog_dropsLegacyAndUnknownKind() {
        let json = """
        {"dictionaries":[
          {"id":"base1","name":"基础","version":"1",
           "url":"u","sha256":"","bytes":1,"entries":1},
          {"id":"rare1","name":"生僻","version":"1",
           "url":"u","sha256":"","bytes":1,"entries":1,
           "kind":"addon"},
          {"id":"rime-qp","name":"万象全拼","version":"1",
           "url":"u","sha256":"","bytes":1,"entries":1,
           "kind":"rime-base"},
          {"id":"future1","name":"未来","version":"1",
           "url":"u","sha256":"","bytes":1,"entries":1,
           "kind":"hologram"}
        ]}
        """
        let catalog = CloudDictionary.decodeCatalog(
            Data(json.utf8))
        XCTAssertEqual(catalog?.map(\.id), ["rime-qp"])
    }

    func testPendingPacks_basesFirstGrammarLast() {
        let catalog = [
            pack("grammar", kind: "rime-grammar"),
            pack("en1", kind: "enwords"),
            pack("rare", kind: "rime-pack"),
            pack("qp", kind: "rime-base"),
            pack("sp", kind: "rime-base"),
            pack("poetry", kind: "poetry"),
        ]
        let pending = CloudDictionary.pendingPacks(
            catalog: catalog, hasBase: false,
            importedVersion: {
                $0.id == "qp" ? "2" : nil
            })
        XCTAssertEqual(
            pending.map(\.id),
            ["sp", "rare", "en1", "poetry", "grammar"])
    }

    func testPendingPacks_installedSkipped() {
        let catalog = [
            pack("qp", kind: "rime-base"),
            pack("sp", kind: "rime-base"),
        ]
        let pending = CloudDictionary.pendingPacks(
            catalog: catalog, hasBase: true,
            importedVersion: { _ in "2" })
        XCTAssertTrue(pending.isEmpty)
    }
}
