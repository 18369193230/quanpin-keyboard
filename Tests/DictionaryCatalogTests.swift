import XCTest
@testable import Shuangpin

/// Manifest-driven packs: engine kinds +
/// poetry/enwords are known; legacy base/addon,
/// rime-* and unknown kinds are dropped, never
/// imported by this build.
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
          {"id":"engine-main","name":"主词库","version":"1",
           "url":"u","sha256":"","bytes":1,"entries":1,
           "kind":"engine-data"},
          {"id":"future1","name":"未来","version":"1",
           "url":"u","sha256":"","bytes":1,"entries":1,
           "kind":"hologram"}
        ]}
        """
        let catalog = CloudDictionary.decodeCatalog(
            Data(json.utf8))
        XCTAssertEqual(catalog?.map(\.id), ["engine-main"])
    }

    func testPendingPacks_dataFirstFontLast() {
        let catalog = [
            pack("font", kind: "font-pack"),
            pack("en1", kind: "enwords"),
            pack("soft", kind: "engine-pack"),
            pack("main", kind: "engine-data"),
            pack("poetry", kind: "poetry"),
        ]
        let pending = CloudDictionary.pendingPacks(
            catalog: catalog, hasBase: false,
            importedVersion: {
                $0.id == "main" ? "2" : nil
            })
        XCTAssertEqual(
            pending.map(\.id),
            ["soft", "en1", "poetry", "font"])
    }

    func testPendingPacks_installedSkipped() {
        let catalog = [
            pack("main", kind: "engine-data"),
            pack("soft", kind: "engine-pack"),
        ]
        let pending = CloudDictionary.pendingPacks(
            catalog: catalog, hasBase: true,
            importedVersion: { _ in "2" })
        XCTAssertTrue(pending.isEmpty)
    }
}
