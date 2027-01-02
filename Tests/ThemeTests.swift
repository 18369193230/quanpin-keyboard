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

    func testKeySoundChoice_roundTrips() {
        let before = Settings.keySoundChoice
        defer { Settings.keySoundChoice = before }
        Settings.keySoundChoice = "bell"
        XCTAssertEqual(Settings.keySoundChoice, "bell")
        Settings.keySoundChoice = "bogus"
        XCTAssertEqual(Settings.keySoundChoice, "theme")
    }

    func testKeySound_resolved_decoupled() {
        let theme = ThemeSoundSpec(
            type: "typeball", volume: 0.6)
        XCTAssertEqual(
            ThemeSoundSpec.resolved(
                choice: "theme", theme: theme), theme)
        XCTAssertNil(ThemeSoundSpec.resolved(
            choice: "off", theme: theme))
        // Fixed choice ignores the theme entirely.
        XCTAssertEqual(
            ThemeSoundSpec.resolved(
                choice: "bell", theme: theme)?.type,
            "bell")
        XCTAssertEqual(
            ThemeSoundSpec.resolved(
                choice: "typewriter", theme: nil)?.type,
            "typewriter")
        // Volume scale multiplies the level;
        // zero silences.
        XCTAssertEqual(
            ThemeSoundSpec.resolved(
                choice: "theme", theme: theme,
                volumeScale: 0.5)?.level ?? 0,
            0.3, accuracy: 0.001)
        XCTAssertNil(ThemeSoundSpec.resolved(
            choice: "bell", theme: theme,
            volumeScale: 0))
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

    func testCapStagger_cumulativeAndClamped() {
        let cap = ThemeCapSpec(
            shape: "square",
            params: ["rowStagger": 4.5,
                     "capGlow": 0])
        XCTAssertEqual(cap.staggerOffset(row: 0), 0)
        XCTAssertEqual(cap.staggerOffset(row: 1), 4.5)
        XCTAssertEqual(cap.staggerOffset(row: 2), 9)
        // Half-key steps clamp: visual centre
        // must stay inside its touch cell.
        let wild = ThemeCapSpec(
            shape: "square",
            params: ["rowStagger": 19])
        XCTAssertEqual(wild.staggerOffset(row: 2), 12)
        XCTAssertEqual(
            ThemeCapSpec(shape: "round", params: nil)
                .staggerOffset(row: 2), 0)
    }

    func testSoundSpec_validation() throws {
        let json = """
        {"id":"selectric","name":"球","version":"1",
         "mechanism":"scene","format":2,
         "palette":{"body":"#E8E2D4"},
         "sound":{"type":"typeball","volume":0.6}}
        """
        let pack = try JSONDecoder().decode(
            ThemePack.self, from: Data(json.utf8))
        XCTAssertTrue(pack.isValid)
        XCTAssertEqual(pack.sound?.type, "typeball")
        XCTAssertEqual(pack.sound?.level, 0.6)
        XCTAssertFalse(ThemeSoundSpec(
            type: "bad type!", volume: 0.5).isValid)
        XCTAssertFalse(ThemeSoundSpec(
            type: "bell", volume: 2).isValid)
        // Unknown future type: valid, silent
        // until the app knows it.
        XCTAssertTrue(ThemeSoundSpec(
            type: "mech-blue", volume: nil).isValid)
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

    // MARK: - Generic rendering layer (format 2)

    func testScenePack_decodeAndValidate() throws {
        let json = """
        {"id":"neon","name":"霓虹","version":"1",
         "mechanism":"scene","format":2,
         "palette":{"body":"#101018","cap":"#1A1A26"},
         "cap":{"shape":"square",
                "params":{"capCorner":8,"serif":0}},
         "scene":{"layer":"over","probe":"neon3d",
          "params":{"ceiling":768},
          "materials":[{"name":"glow",
                        "color":"cap",
                        "fallback":"#00FFFF",
                        "spec":0.5,"exponent":30}],
          "elements":[
            {"type":"primitive","style":"disc",
             "material":"glow","mode":1,
             "params":{"repeat":1,"x":0.5,"y":0.2,
                       "w":6,"h":6,"pressFade":0.6}},
            {"type":"group",
             "params":{"repeat":1,"probability":0.5},
             "children":[
               {"type":"primitive","style":"sphere",
                "material":"glow",
                "params":{"w":3,"h":3}}]}]}}
        """
        let pack = try JSONDecoder().decode(
            ThemePack.self, from: Data(json.utf8))
        XCTAssertTrue(pack.isValid)
        XCTAssertEqual(pack.effectiveCap.shape, "square")
        XCTAssertEqual(pack.effectiveScene?.layer, "over")
        XCTAssertEqual(
            pack.effectiveScene?.elements.count, 2)
        // Unknown element / layer / cap shape
        // are rejected at install.
        for (from, to) in [
            ("\"primitive\"", "\"confetti\""),
            ("\"over\"", "\"sideways\""),
            ("\"square\"", "\"hexagon\""),
            ("\"format\":2", "\"format\":9"),
        ] {
            let bad = try JSONDecoder().decode(
                ThemePack.self,
                from: Data(json.replacingOccurrences(
                    of: from, with: to).utf8))
            XCTAssertFalse(bad.isValid, from)
        }
    }

    func testLegacyPack_synthesisesScene() throws {
        // Pre-format-2 packs render on the
        // generic layer via synthesis.
        let tw = try JSONDecoder().decode(
            ThemePack.self, from: Data("""
            {"id":"typewriter","name":"打字机",
             "version":"2027.01.01.7",
             "mechanism":"typewriter","palette":{}}
            """.utf8))
        XCTAssertEqual(tw.effectiveCap.shape, "round")
        XCTAssertEqual(tw.effectiveScene?.layer, "under")
        XCTAssertEqual(
            tw.effectiveScene?.elements.map(\.type),
            ["bandStrips", "keyLinks", "spaceGroups"])
        XCTAssertEqual(
            tw.effectiveScene?.param("falling", 1), 0)

        let xm = try JSONDecoder().decode(
            ThemePack.self, from: Data("""
            {"id":"christmas","name":"圣诞",
             "version":"2027.01.01.2",
             "mechanism":"glass","palette":{},
             "decor":[
               {"type":"snow",
                "params":{"density":0.62,"mode":0}},
               {"type":"bulb",
                "params":{"mode":1}}]}
            """.utf8))
        XCTAssertEqual(xm.effectiveCap.shape, "glass")
        XCTAssertEqual(xm.effectiveScene?.layer,
                       "overDayUnderNight")
        // Decor params ride into the elements.
        XCTAssertEqual(
            xm.effectiveScene?
                .element("snowPiles")?
                .param("density", 0), 0.62)
        XCTAssertEqual(
            xm.effectiveScene?.param("ceiling", 0),
            768)
        // Plain glass pack: no scene.
        let plain = try JSONDecoder().decode(
            ThemePack.self, from: Data("""
            {"id":"plain","name":"素","version":"1",
             "mechanism":"glass","palette":{}}
            """.utf8))
        XCTAssertNil(plain.effectiveScene)
    }

    func testBuiltInPacks_carryScene() {
        for id in ["typewriter", "christmas"] {
            let pack = ThemeStore.builtInPack(id: id)
            XCTAssertEqual(pack?.format, 2, id)
            XCTAssertNotNil(pack?.scene, id)
            XCTAssertTrue(pack?.isValid ?? false, id)
            XCTAssertFalse(
                pack?.scene?.materials?.isEmpty
                    ?? true, id)
        }
        XCTAssertEqual(
            ThemeStore.builtInPack(id: "typewriter")?
                .effectiveCap.shape, "round")
    }

    /// The IBM Selectric typeball draft pack
    /// (docs/examples/selectric.json) must be
    /// expressible in format 2 with no code
    /// change: square caps + typeball element
    /// carrying its glyphs.
    func testSelectricDraft_expressible() throws {
        let json = """
        {"id":"selectric","name":"球型打字机",
         "version":"2027.01.02.0",
         "mechanism":"scene","format":2,
         "palette":{"body":"#E8E2D4",
                    "bodyDark":"#23211C",
                    "cap":"#F4EFE2","capDark":"#2E2B24",
                    "glyph":"#22201A",
                    "glyphDark":"#E8DFC8",
                    "ball":"#1C1C1E","rail":"#9A9C9E"},
         "params":{"topInset":64,"topInsetMin":64,
                   "bottomInset":12,
                   "bottomInsetMax":12,
                   "rowSpacing":8},
         "cap":{"shape":"square",
                "params":{"capCorner":6,"serif":1,
                          "deleteCapsule":0}},
         "scene":{"layer":"under",
                  "probe":"selectric3d",
          "params":{"falling":0,
                    "ambientDay":0.5,"keyDay":0.9,
                    "ambientNight":0.3,
                    "keyNight":1.1},
          "materials":[
            {"name":"ball","color":"ball",
             "fallback":"#B9B0A0","spec":0.45,
             "metal":0.85,"grain":0.35,
             "grooves":10,"exponent":42},
            {"name":"rail","color":"rail",
             "fallback":"#9A9C9E","spec":0.8,
             "exponent":70},
            {"name":"glyph",
             "fallback":"#C6BDA9","spec":0.4,
             "metal":0.7,"relief":1.1,
             "exponent":36}],
          "elements":[
            {"type":"typeball","material":"ball",
             "glyphs":["1","2","3","4","5","6",
                       "7","8","9","0",
                       "Q","W","E","R","T","Y",
                       "U","I","O","P",
                       "A","S","D","F","G","H",
                       "J","K","L",
                       "Z","X","C","V","B","N","M"],
             "params":{"radius":26,"x":0.5,"y":34,
                       "cols":10,"tiltRange":2.9,
                       "travel":1,"travelLeft":0.14,
                       "travelRight":0.86,
                       "travelStep":13,"paperY":63,
                       "inkRadius":5,"paperLines":3,
                       "paperScrollH":40,
                       "strikeBack":5,
                       "strikeDrop":2,
                       "pressDuration":0.12,
                       "releaseDuration":0.3}}]}}
        """
        let pack = try JSONDecoder().decode(
            ThemePack.self, from: Data(json.utf8))
        XCTAssertTrue(pack.isValid)
        XCTAssertEqual(pack.effectiveCap.shape,
                       "square")
        let ball = pack.effectiveScene?
            .element("typeball")
        XCTAssertEqual(ball?.glyphs?.count, 36)
        XCTAssertEqual(ball?.param("radius", 0), 26)
        // Glyph atlas capability: characters
        // ride the pack (incl. blank cells),
        // renderer textures them generically.
        XCTAssertTrue(
            ball?.glyphs?.contains("Q") ?? false)
        // Rotation semantics (2027-01-02):
        // glyphs wrap the full sphere by
        // longitude, tiltRange is the latitude
        // span; no spinRange wobble param.
        XCTAssertEqual(ball?.param("tiltRange", 0),
                       2.9)
        // Carriage travel (2027-01-02): ball
        // prints left->right on the paper
        // strip, feeds + returns at the end.
        XCTAssertEqual(ball?.param("travel", 0), 1)
        XCTAssertEqual(
            ball?.param("travelStep", 0), 13)
        XCTAssertEqual(ball?.param("paperY", 0), 63)
        // Scroll paper (2027-01-02): fed
        // lines stay visible rolled up.
        XCTAssertEqual(
            ball?.param("paperLines", 0), 3)
        XCTAssertEqual(
            ball?.param("paperScrollH", 0), 40)
        // Metal material (2027-01-02): pack
        // metalness drives env reflection.
        XCTAssertEqual(
            pack.effectiveScene?.materials?
                .first { $0.name == "ball" }?.metal,
            0.85)
        XCTAssertEqual(
            pack.effectiveScene?.materials?
                .first { $0.name == "ball" }?.grain,
            0.35)
        XCTAssertEqual(
            pack.effectiveScene?.materials?
                .first { $0.name == "glyph" }?.relief,
            1.1)
        XCTAssertEqual(ball?.param("spinRange", -1),
                       -1)
    }

    /// Chinese punctuation titles must find
    /// their halfwidth pack glyphs (ball
    /// rotation + paper printing).
    func testGlyphKey_chinesePunctuation() {
        XCTAssertEqual(ThemePack.glyphKey("，"), ",")
        XCTAssertEqual(ThemePack.glyphKey("。"), ".")
        XCTAssertEqual(ThemePack.glyphKey("？"), "?")
        XCTAssertEqual(ThemePack.glyphKey("！"), "!")
        XCTAssertEqual(ThemePack.glyphKey("；"), ";")
        XCTAssertEqual(ThemePack.glyphKey("："), ":")
        XCTAssertEqual(ThemePack.glyphKey("、"), ",")
        XCTAssertEqual(ThemePack.glyphKey("q"), "Q")
        XCTAssertEqual(ThemePack.glyphKey(","), ",")
    }
}
