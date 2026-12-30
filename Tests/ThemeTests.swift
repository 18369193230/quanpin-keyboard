import XCTest
@testable import Shuangpin

/// Theme ids: built-in plus downloaded packs
/// (manifest kind theme-pack) -- any well-formed
/// id sticks, malformed falls back to default.
final class ThemeTests: XCTestCase {

    func testNormalizedTheme_knownAndPackIds_kept() {
        XCTAssertEqual(
            Settings.normalizedTheme("typewriter"),
            "typewriter")
        XCTAssertEqual(
            Settings.normalizedTheme("default"), "default")
        XCTAssertEqual(
            Settings.normalizedTheme("typewriter-green"),
            "typewriter-green")
    }

    func testNormalizedTheme_malformed_default() {
        XCTAssertEqual(
            Settings.normalizedTheme(nil), "default")
        XCTAssertEqual(
            Settings.normalizedTheme(""), "default")
        XCTAssertEqual(
            Settings.normalizedTheme("../etc"), "default")
        XCTAssertEqual(
            Settings.normalizedTheme("Neon"), "default")
    }

    func testThemePack_decodeAndValidate() throws {
        let json = """
        {"id":"typewriter-green","name":"墨绿",
         "version":"2026.12.30.1","mechanism":"typewriter",
         "palette":{"body":"#DCE8DC","cap":"#F7FAF5"}}
        """
        let pack = try JSONDecoder().decode(
            ThemePack.self, from: Data(json.utf8))
        XCTAssertTrue(pack.isValid)
        XCTAssertEqual(ThemePack.rgb("#FF8000")?.0, 1)
        XCTAssertNil(ThemePack.rgb("red"))
    }

    func testDecodeManifest_themeRowsOnly() {
        let json = """
        {"dictionaries":[
          {"id":"d1","name":"词库","version":"1",
           "url":"https://x/d","sha256":"aa","bytes":1,
           "kind":"engine-data"},
          {"id":"typewriter-green","name":"墨绿",
           "version":"1","url":"https://x/t.json",
           "sha256":"bb","bytes":10,
           "kind":"theme-pack"}]}
        """
        let entries = ThemeStore.decodeManifest(
            Data(json.utf8))
        XCTAssertEqual(entries.map(\.id),
                       ["typewriter-green"])
    }
}
