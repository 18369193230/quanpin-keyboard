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
            Settings.normalizedTheme("typewriter-blue"),
            "typewriter-blue")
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
        {"id":"typewriter-blue","name":"蓝",
         "version":"2026.12.30.1","mechanism":"typewriter",
         "palette":{"body":"#DCE8DC","cap":"#F7FAF5"}}
        """
        let pack = try JSONDecoder().decode(
            ThemePack.self, from: Data(json.utf8))
        XCTAssertTrue(pack.isValid)
        XCTAssertEqual(ThemePack.rgb("#FF8000")?.0, 1)
        XCTAssertNil(ThemePack.rgb("red"))
    }

    func testThemePack_paramsDecodeAndRange() throws {
        let json = """
        {"id":"typewriter","name":"打字机",
         "version":"2","mechanism":"typewriter",
         "palette":{"rod":"#5C5E61"},
         "params":{"holeWidth":7,"holeHeight":28,"capGrow":3,"rowSpacing":2,"shadowOffsetY":4,"shadowRadius":6,"shadowOpacity":32,"shadowOpacityDark":55,"wallOffset":2.2}}
        """
        let pack = try JSONDecoder().decode(
            ThemePack.self, from: Data(json.utf8))
        XCTAssertTrue(pack.isValid)
        XCTAssertEqual(pack.params?["holeWidth"], 7)
        XCTAssertEqual(pack.params?["capGrow"], 3)
        XCTAssertEqual(pack.params?["shadowRadius"], 6)
        XCTAssertEqual(pack.params?["shadowOpacity"], 32)
        let bad = json.replacingOccurrences(
            of: "\"holeWidth\":7", with: "\"holeWidth\":9999")
        let badPack = try JSONDecoder().decode(
            ThemePack.self, from: Data(bad.utf8))
        XCTAssertFalse(badPack.isValid)
    }

    func testStaleTypewriterPack_doesNotOverrideBuiltIn() {
        // 2026-12-30 device: white caps on the
        // black-cap build -- a stale downloaded
        // pack overrode the built-in palette.
        func pack(_ id: String, _ v: String) -> ThemePack {
            ThemePack(id: id, name: "x", version: v,
                      subtitle: nil,
                      mechanism: "typewriter",
                      palette: [:], params: nil,
                      decor: nil)
        }
        XCTAssertFalse(ThemeStore.isCurrent(
            pack("typewriter", "2026.12.30.8")))
        XCTAssertTrue(ThemeStore.isCurrent(
            pack("typewriter",
                 ThemeStore.builtInTypewriterVersion)))
        XCTAssertFalse(ThemeStore.isCurrent(
            pack("typewriter", "2026.12.30.99")))
        XCTAssertTrue(ThemeStore.isCurrent(
            pack("typewriter", "2027.01.02.1")))
        // Other themes have no built-in floor.
        XCTAssertTrue(ThemeStore.isCurrent(
            pack("typewriter-blue", "1")))
        XCTAssertTrue(ThemeStore.isVersion(
            "2026.12.30.15", atLeast: "2026.12.30.9"))
        XCTAssertFalse(ThemeStore.isVersion(
            "2026.12.30.9", atLeast: "2026.12.30.15"))
    }

    func testThemePack_decorDecodeAndValidate() throws {
        let json = """
        {"id":"christmas","name":"圣诞",
         "version":"2026.12.30.1","mechanism":"glass",
         "palette":{"cap":"#E8EEF6"},
         "decor":[
           {"type":"snow","params":{"density":0.62}},
           {"type":"bulb","colors":["#DC3C3C"]},
           {"type":"expandIcon",
            "style":"christmas-tree"}]}
        """
        let pack = try JSONDecoder().decode(
            ThemePack.self, from: Data(json.utf8))
        XCTAssertTrue(pack.isValid)
        XCTAssertEqual(pack.decor?.count, 3)
        XCTAssertEqual(
            pack.decorElement("snow")?
                .param("density", 0), 0.62)
        XCTAssertEqual(
            pack.decorElement("expandIcon")?.style,
            "christmas-tree")
        // Unknown decor type / bad colour rejected.
        for bad in ["\"type\":\"snow\"",
                    "\"#DC3C3C\""] {
            let mutated = json.replacingOccurrences(
                of: bad,
                with: bad.contains("snow")
                    ? "\"type\":\"confetti\""
                    : "\"red\"")
            let badPack = try JSONDecoder().decode(
                ThemePack.self,
                from: Data(mutated.utf8))
            XCTAssertFalse(badPack.isValid)
        }
    }

    func testThemeDecor_modeParsing() throws {
        let json = """
        {"id":"christmas","name":"圣诞",
         "version":"2026.12.30.1","mechanism":"glass",
         "palette":{"cap":"#E8EEF6"},
         "decor":[
           {"type":"snow",
            "params":{"density":0.62,"mode":2},
            "colors":["#FFFFFF"]},
           {"type":"leaves","params":{"mode":0}},
           {"type":"bulb"}]}
        """
        let pack = try JSONDecoder().decode(
            ThemePack.self, from: Data(json.utf8))
        XCTAssertTrue(pack.isValid)
        let snow = pack.decorElement("snow")
        XCTAssertEqual(snow?.param("mode", -1), 2)
        // mode 2 shows day and night.
        XCTAssertTrue(snow?.showsIn(
            dark: false, defaultMode: 0) ?? false)
        XCTAssertTrue(snow?.showsIn(
            dark: true, defaultMode: 0) ?? false)
        // mode 0 is day only.
        let leaves = pack.decorElement("leaves")
        XCTAssertTrue(leaves?.showsIn(
            dark: false, defaultMode: 1) ?? false)
        XCTAssertFalse(leaves?.showsIn(
            dark: true, defaultMode: 1) ?? true)
        // Missing mode keeps the element default
        // (bulb: night), so old packs render as
        // before.
        let bulb = pack.decorElement("bulb")
        XCTAssertFalse(bulb?.showsIn(
            dark: false, defaultMode: 1) ?? true)
        XCTAssertTrue(bulb?.showsIn(
            dark: true, defaultMode: 1) ?? false)
        // Out-of-range mode is rejected.
        let bad = json.replacingOccurrences(
            of: "\"mode\":2", with: "\"mode\":3")
        let badPack = try JSONDecoder().decode(
            ThemePack.self, from: Data(bad.utf8))
        XCTAssertFalse(badPack.isValid)
    }

    func testThemePack_oldPackWithoutDecor_compatible() throws {
        let json = """
        {"id":"typewriter","name":"打字机",
         "version":"2026.12.30.15",
         "mechanism":"typewriter","palette":{}}
        """
        let pack = try JSONDecoder().decode(
            ThemePack.self, from: Data(json.utf8))
        XCTAssertTrue(pack.isValid)
        XCTAssertNil(pack.decor)
    }

    func testBuiltInChristmasPack_exists() {
        let pack = ThemeStore.builtInPack(
            id: "christmas")
        XCTAssertNotNil(pack)
        XCTAssertTrue(pack?.isValid ?? false)
        XCTAssertEqual(
            Set(pack?.decor?.map(\.type) ?? []),
            ["snow", "leaves", "bulb", "catHat",
             "expandIcon", "frost", "motif"])
        // load() falls back to built-in when no
        // downloaded pack is installed.
        XCTAssertEqual(
            ThemeStore.load(id: "christmas")?.id,
            "christmas")
        XCTAssertNil(
            ThemeStore.builtInPack(id: "nope"))
    }

    func testDecodeManifest_themeRowsOnly() {
        let json = """
        {"dictionaries":[
          {"id":"d1","name":"词库","version":"1",
           "url":"https://x/d","sha256":"aa","bytes":1,
           "kind":"engine-data"},
          {"id":"typewriter","name":"复古打字机",
           "version":"2026.12.30.4",
           "url":"https://x/typewriter.json",
           "sha256":"cc","bytes":10,
           "kind":"theme-pack"},
          {"id":"typewriter-blue","name":"蓝",
           "version":"1","url":"https://x/t.json",
           "sha256":"bb","bytes":10,
           "kind":"theme-pack"}]}
        """
        let entries = ThemeStore.decodeManifest(
            Data(json.utf8))
        // The built-in typewriter id stays in the
        // remote rows: its card downloads re-pushed
        // packs through this entry (2026-12-30).
        XCTAssertEqual(entries.map(\.id),
                       ["typewriter", "typewriter-blue"])
    }
}
