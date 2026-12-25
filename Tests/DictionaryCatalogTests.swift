import XCTest
@testable import Shuangpin

/// Manifest-driven packs: a new pack of a known kind
/// needs only a manifest entry; unknown kinds are
/// ignored, never treated as the base dictionary.
final class DictionaryCatalogTests: XCTestCase {
    private func pack(
        _ id: String, kind: String?,
        version: String = "2"
    ) -> CloudDictionary {
        CloudDictionary(
            id: id, name: id, version: version,
            url: "https://example.invalid/\(id)",
            sha256: "", bytes: 0, entries: 0,
            description: nil, kind: kind, patches: nil)
    }

    func testDecodeCatalog_dropsUnknownKind() {
        let json = """
        {"dictionaries":[
          {"id":"base1","name":"基础","version":"1",
           "url":"u","sha256":"","bytes":1,"entries":1},
          {"id":"rare1","name":"生僻","version":"1",
           "url":"u","sha256":"","bytes":1,"entries":1,
           "kind":"addon"},
          {"id":"future1","name":"未来","version":"1",
           "url":"u","sha256":"","bytes":1,"entries":1,
           "kind":"hologram"}
        ]}
        """
        let catalog = CloudDictionary.decodeCatalog(
            Data(json.utf8))
        XCTAssertEqual(
            catalog?.map(\.id), ["base1", "rare1"])
    }

    func testPendingPacks_newAddonIdNeedsNoAppChange() {
        let catalog = [
            pack("base1", kind: nil),
            pack("brand-new-pack", kind: "addon"),
            pack("future1", kind: "hologram"),
        ]
        let pending = CloudDictionary.pendingPacks(
            catalog: catalog, hasBase: true,
            importedVersion: { $0.id == "base1" ? "2" : nil })
        XCTAssertEqual(
            pending.map(\.id), ["brand-new-pack"])
    }

    func testPendingPacks_enwordsIsNotBase() {
        let catalog = [
            pack("en1", kind: "enwords"),
            pack("base1", kind: "base"),
        ]
        let pending = CloudDictionary.pendingPacks(
            catalog: catalog, hasBase: false,
            importedVersion: { _ in nil })
        XCTAssertEqual(pending.first?.id, "base1")
        XCTAssertEqual(
            Set(pending.map(\.id)), ["base1", "en1"])
    }

    func testPendingPacks_installedBaseUpdateOnly() {
        let catalog = [
            pack("base1", kind: nil),
            pack("other-base", kind: nil),
        ]
        let pending = CloudDictionary.pendingPacks(
            catalog: catalog, hasBase: true,
            importedVersion: {
                $0.id == "base1" ? "1" : nil
            })
        XCTAssertEqual(pending.map(\.id), ["base1"])
    }
}
