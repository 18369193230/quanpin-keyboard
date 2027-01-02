import Foundation

/// Pushable theme packs (user 2026-12-30: themes
/// must ship without an app update). A theme pack
/// is one small JSON file listed in the same
/// manifest as the dictionary packs, kind
/// "theme-pack" (the dictionary catalog drops
/// unknown kinds, so it never shows as a dict).
/// The host app downloads it into the App Group
/// themes/ directory after sha256 verification;
/// the keyboard only reads the installed file.
/// A pack carries data only, never code.
/// Format 2 (user 2027-01-02: the theme
/// system is a generic rendering layer, every
/// future theme ships by push): the pack
/// declares the keycap style (`cap`) and the
/// whole 3D scene (`scene`: material table +
/// element generators + press actions), and
/// one generic interpreter renders it. The
/// app knows element kinds (band strips, key
/// links, snow piles, bulb glow, primitives,
/// a typeball...), never theme names, so a
/// new theme is a new composition of elements
/// in a pushed JSON. Only a genuinely new
/// element kind needs an app build, once.
/// `mechanism` stays for old builds: a format
/// 2 pack for an existing theme keeps its old
/// mechanism value, so a pre-1.0.164 build
/// ignores the unknown cap/scene fields and
/// renders palette/params/decor as before; a
/// brand-new theme uses mechanism "scene",
/// which old builds reject at install (safe,
/// never a crash or half-render).
struct ThemePack: Codable, Equatable {
    let id: String
    let name: String
    let version: String
    let subtitle: String?
    /// Legacy renderer pick for old builds:
    /// "typewriter" / "glass" / "scene" (new
    /// themes only the generic layer can read).
    let mechanism: String
    /// Pack format revision; absent = 1
    /// (palette/params/decor only, scene is
    /// synthesised from mechanism+decor).
    var format: Int? = nil
    /// Keycap style declaration (shape +
    /// geometry params). Absent: derived from
    /// mechanism (typewriter = round, else
    /// glass).
    var cap: ThemeCapSpec? = nil
    /// Generic scene description. Absent:
    /// synthesised for legacy packs.
    var scene: ThemeSceneSpec? = nil
    var palette: [String: String]
    /// Geometry knobs for the mechanism (points /
    /// pitch ratios), so hole/rod size and position
    /// ship by push too, not only colours. Missing
    /// keys use the renderer's built-in defaults;
    /// values are range-checked in isValid.
    var params: [String: Double]? = nil
    /// Declarative decoration elements rendered by
    /// the generic interpreter (2026-12-30, Baidu-
    /// style skin packs): a pack declares WHAT to
    /// draw (snow/leaves/bulb/catHat/expandIcon/
    /// frost/motif)
    /// with params, the app renders it -- new
    /// themes ship by push, no app update. Old
    /// packs without decor decode as nil.
    var decor: [ThemeDecor]?
    /// Key-press sound declaration (generic
    /// layer): type picks a synthesised
    /// sample in the app ("typeball" clack,
    /// "typewriter" strike, "bell" soft
    /// bell; future mechanical-switch types
    /// land here by push once the app knows
    /// them), volume 0...1 (0/absent = off).
    /// Unknown types stay valid and silent,
    /// so a pack pushed ahead of the app
    /// never half-renders.
    var sound: ThemeSoundSpec? = nil

    var isValid: Bool {
        ThemeStore.isValidID(id)
            && (mechanism == "typewriter"
                || mechanism == "glass"
                || mechanism == "scene")
            && (format ?? 1) >= 1
            && (format ?? 1) <= 2
            && palette.values.allSatisfy {
                ThemePack.rgb($0) != nil
            }
            && Self.paramsValid(params)
            && (decor ?? []).allSatisfy(\.isValid)
            && (decor?.count ?? 0) <= 16
            && (cap?.isValid ?? true)
            && (scene?.isValid ?? true)
            && (sound?.isValid ?? true)
    }

    /// Keycap style the generic layer applies:
    /// declared cap wins, legacy mechanism
    /// derives it, so old packs render as-is.
    var effectiveCap: ThemeCapSpec {
        cap ?? ThemeCapSpec(
            shape: mechanism == "typewriter"
                ? "round" : "glass",
            params: nil)
    }

    /// Scene the generic interpreter renders:
    /// declared scene wins; a legacy pack
    /// synthesises the equivalent scene from
    /// mechanism + decor (same elements, same
    /// params), so a pack pushed before format
    /// 2 renders identically on the new layer.
    var effectiveScene: ThemeSceneSpec? {
        if let scene { return scene }
        if mechanism == "typewriter" {
            return .bandLinkage
        }
        if decorElement("snow") != nil
            || decorElement("bulb") != nil {
            return .pileGlow(decor: decor ?? [])
        }
        return nil
    }

    /// Param range rule, one place for
    /// pack/decor validation and reads.
    static func paramsValid(
        _ params: [String: Double]?
    ) -> Bool {
        (params ?? [:]).allSatisfy {
            paramValid($0.value)
        }
    }
    /// Wide range: geometry offsets can be
    /// negative (band shift, gradient shade
    /// -0.40) and sizes can exceed 100; the
    /// bound only rejects garbage/NaN packs.
    static func paramValid(_ v: Double) -> Bool {
        v.isFinite && v >= -1000 && v <= 1000
    }

    /// Key title -> glyph lookup key. Chinese
    /// mode titles are fullwidth/CJK punctuation
    /// (，。？！；：) while pack glyphs carry
    /// the halfwidth forms (, . ? ! ; :), so a
    /// literal match never rotates/prints them
    /// (user 2027-01-02). Normalize generically:
    /// fullwidth ASCII folds to halfwidth, CJK
    /// punctuation maps to its ASCII counterpart.
    /// Static: glyphKey runs on the press
    /// path, rebuilding this table per call
    /// was pure heap churn.
    private static let cjkPunctuation:
        [Unicode.Scalar: Character] = [
            "\u{3002}": ".", "\u{3001}": ",",
            "\u{300C}": "\"", "\u{300D}": "\"",
            "\u{300E}": "'", "\u{300F}": "'",
            "\u{3010}": "[", "\u{3011}": "]",
            "\u{300A}": "<", "\u{300B}": ">",
            "\u{3008}": "<", "\u{3009}": ">",
            "\u{00B7}": ".", "\u{2014}": "-",
            "\u{2013}": "-", "\u{2018}": "'",
            "\u{2019}": "'", "\u{201C}": "\"",
            "\u{201D}": "\"", "\u{3000}": " ",
        ]
    static func glyphKey(_ title: String) -> String {
        var out = ""
        for scalar in title.unicodeScalars {
            if let mapped = cjkPunctuation[scalar] {
                out.append(mapped)
            } else if (0xFF01...0xFF5E)
                .contains(scalar.value),
                let half = Unicode.Scalar(
                    scalar.value - 0xFEE0) {
                out.unicodeScalars.append(half)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out.uppercased()
    }

    func decorElement(_ type: String) -> ThemeDecor? {
        decor?.first { $0.type == type }
    }

    /// "#RRGGBB" / "#RRGGBBAA" -> components
    /// (alpha 1 for the 6-digit form), nil
    /// when malformed.
    static func rgb(
        _ hex: String
    ) -> (Double, Double, Double, Double)? {
        var text = hex
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 || text.count == 8,
              let value = UInt64(text, radix: 16)
        else { return nil }
        if text.count == 6 {
            return (Double((value >> 16) & 0xFF) / 255,
                    Double((value >> 8) & 0xFF) / 255,
                    Double(value & 0xFF) / 255, 1)
        }
        return (Double((value >> 24) & 0xFF) / 255,
                Double((value >> 16) & 0xFF) / 255,
                Double((value >> 8) & 0xFF) / 255,
                Double(value & 0xFF) / 255)
    }
}

/// One declarative decoration element. `type`
/// picks the generic renderer, `params` tunes it
/// (density 0-1, sizes in pt, mode 0 day / 1
/// night / 2 both), `colors` overrides
/// its palette (#RRGGBB[AA]), `style` names a variant
/// (expandIcon: "christmasTree"). Unknown types
/// are rejected at install so a typo'd pack never
/// half-renders.
struct ThemeDecor: Codable, Equatable {
    let type: String
    var params: [String: Double]? = nil
    var colors: [String]? = nil
    var style: String? = nil

    static let knownTypes: Set<String> = [
        "snow", "leaves", "bulb", "catHat",
        "expandIcon", "frost", "motif",
    ]

    var isValid: Bool {
        Self.knownTypes.contains(type)
            && ThemePack.paramsValid(params)
            && (params?["mode"].map {
                $0 == 0 || $0 == 1 || $0 == 2
            } ?? true)
            && (colors ?? []).allSatisfy {
                ThemePack.rgb($0) != nil
            }
            && (colors?.count ?? 0) <= 8
            && (style.map {
                ThemeStore.isValidID($0)
            } ?? true)
    }

    func param(_ name: String,
               _ fallback: Double) -> Double {
        guard let v = params?[name],
              ThemePack.paramValid(v)
        else { return fallback }
        return v
    }

    /// Day/night visibility from params["mode"]:
    /// 0 = day only, 1 = night only, 2 = both.
    /// Missing mode keeps the element's built-in
    /// default (snow day, leaves/bulb night), so
    /// packs pushed before mode existed render
    /// unchanged.
    func showsIn(dark: Bool,
                 defaultMode: Double) -> Bool {
        switch param("mode", defaultMode) {
        case 0: return !dark
        case 1: return dark
        default: return true
        }
    }
}

/// Key-press sound: type + volume, pack
/// controlled. See ThemePack.sound.
struct ThemeSoundSpec: Codable, Equatable {
    let type: String
    var volume: Double? = nil

    var isValid: Bool {
        !type.isEmpty && type.count <= 32
            && type.allSatisfy {
                $0.isLetter || $0.isNumber
                    || $0 == "-"
            }
            && (volume.map {
                $0.isFinite && $0 >= 0 && $0 <= 1
            } ?? true)
    }
    /// Effective volume; absent = moderate.
    var level: Double { volume ?? 0.5 }

    /// Resolve the user's sound choice against
    /// the theme's declaration: a fixed type
    /// plays under every theme at its built-in
    /// volume (the levels the three packs
    /// shipped with), "off" is silent, "theme"
    /// follows the pack.
    static func resolved(
        choice: String, theme: ThemeSoundSpec?,
        volumeScale: Double = 1
    ) -> ThemeSoundSpec? {
        let base: ThemeSoundSpec?
        switch choice {
        case "off": base = nil
        case "typeball":
            base = ThemeSoundSpec(
                type: "typeball", volume: 0.6)
        case "typewriter":
            base = ThemeSoundSpec(
                type: "typewriter", volume: 0.55)
        case "bell":
            base = ThemeSoundSpec(
                type: "bell", volume: 0.4)
        default: base = theme
        }
        guard let base else { return nil }
        let level = base.level
            * min(1, max(0, volumeScale))
        return level > 0
            ? ThemeSoundSpec(
                type: base.type, volume: level)
            : nil
    }
}

/// Keycap style: shape picks the cap
/// geometry the generic layer draws
/// ("round" capsule-in-cell with metal ring,
/// "square" rounded-rect cap with ring,
/// "glass" system Liquid Glass recoloured by
/// palette), params tune it (capGrow,
/// capHeight, ringInset, faceInset,
/// capCorner, serif, deleteCapsule,
/// rowStagger (visual-only per-row cap
/// offset in pt, cumulative rightward;
/// touch geometry never moves),
/// pressScale...; missing = built-in
/// defaults, <name>Dark = night variant).
struct ThemeCapSpec: Codable, Equatable {
    let shape: String
    var params: [String: Double]? = nil

    static let knownShapes: Set<String> = [
        "round", "square", "glass",
    ]
    var isValid: Bool {
        Self.knownShapes.contains(shape)
            && ThemePack.paramsValid(params)
    }
    func param(_ name: String,
               _ fallback: Double) -> Double {
        guard let v = params?[name],
              ThemePack.paramValid(v)
        else { return fallback }
        return v
    }
    /// Visual cap offset for a letter row:
    /// rowStagger pt per row, cumulative
    /// (row 0 = 0, row 1 = +step, row 2 =
    /// +2*step), clamped to +-12pt. Half a
    /// key (~19pt) would put the visual
    /// centre on the touch boundary and
    /// mis-touch; 12pt keeps the centre
    /// well inside its own cell. Touch
    /// geometry never moves with this.
    func staggerOffset(row: Int) -> Double {
        let step = param("rowStagger", 0)
        return min(max(step * Double(row),
                       -12), 12)
    }
}

/// One material in the scene table: colour
/// from a palette key ("rod", night reads
/// "rodDark") or a literal hex, with literal
/// fallbacks per mode when the palette lacks
/// the key; Blinn specular/exponent per mode.
/// Element generators reference materials by
/// name, so a pushed theme recolours the
/// whole scene from its palette alone.
struct ThemeMaterial: Codable, Equatable {
    let name: String
    var color: String? = nil
    var fallback: String? = nil
    var fallbackDark: String? = nil
    var spec: Double? = nil
    var specNight: Double? = nil
    var exponent: Double? = nil
    var exponentNight: Double? = nil
    /// Metalness 0..1: environment-reflection
    /// shading instead of diffuse (generic,
    /// pack-controlled; absent = 0).
    var metal: Double? = nil
    var metalNight: Double? = nil
    /// Satin grain / glyph relief / meridian
    /// grooves (generic surface texture,
    /// pack-controlled; absent = 0). Real
    /// chrome-plated type elements are warm
    /// satin nickel with raised slugs, not
    /// mirror chrome (device 2027-01-02).
    var grain: Double? = nil
    var grainNight: Double? = nil
    var relief: Double? = nil
    var reliefNight: Double? = nil
    var grooves: Double? = nil

    var isValid: Bool {
        ThemeStore.isValidMaterialName(name)
            && [fallback, fallbackDark]
                .compactMap { $0 }
                .allSatisfy {
                    ThemePack.rgb($0) != nil
                }
            && [spec, specNight, exponent,
                exponentNight, metal, metalNight,
                grain, grainNight, relief,
                reliefNight, grooves]
                .compactMap { $0 }
                .allSatisfy(ThemePack.paramValid)
    }
}

/// One scene element: `type` picks a generic
/// generator in the interpreter, `params`
/// tunes it (geometry in pt, ratios, counts,
/// press-action amounts; <name>Dark night
/// variants), `mode` gates day/night (0/1/2,
/// absent = element default), `colors` /
/// `style` / `glyphs` carry element data
/// (typeball characters), `children` compose
/// groups. Unknown types are rejected at
/// install so a typo'd pack never
/// half-renders; a new element kind is the
/// one thing that still needs an app build.
struct ThemeElement: Codable, Equatable {
    let type: String
    var mode: Double? = nil
    var params: [String: Double]? = nil
    var colors: [String]? = nil
    var style: String? = nil
    var glyphs: [String]? = nil
    var children: [ThemeElement]? = nil
    /// Material table name for primitive /
    /// group / typeball elements.
    var material: String? = nil

    static let knownTypes: Set<String> = [
        // Compound generators (layout +
        // press motion built from primitives).
        "bandStrips", "keyLinks", "spaceGroups",
        "snowPiles", "frostShards", "bulbGlow",
        "flurry", "falling", "typeball",
        // Raw composition for new themes.
        "primitive", "group",
    ]

    var isValid: Bool {
        Self.knownTypes.contains(type)
            && ThemePack.paramsValid(params)
            && (mode.map {
                $0 == 0 || $0 == 1 || $0 == 2
            } ?? true)
            && (colors ?? []).allSatisfy {
                ThemePack.rgb($0) != nil
            }
            && (colors?.count ?? 0) <= 16
            && (glyphs?.count ?? 0) <= 128
            && (children?.count ?? 0) <= 32
            && (children ?? []).allSatisfy(\.isValid)
            && (material.map {
                ThemeStore.isValidMaterialName($0)
            } ?? true)
    }

    func param(_ name: String,
               _ fallback: Double) -> Double {
        guard let v = params?[name],
              ThemePack.paramValid(v)
        else { return fallback }
        return v
    }

    /// Day/night visibility; missing mode
    /// keeps the element's built-in default.
    func showsIn(dark: Bool,
                 defaultMode: Double) -> Bool {
        switch mode ?? defaultMode {
        case 0: return !dark
        case 1: return dark
        default: return true
        }
    }
}

/// The generic scene description: which side
/// of the caps it renders on, lighting,
/// frame rate, instance ceiling, material
/// table and element list. `layer` is
/// "under" (behind caps), "over" (above
/// caps) or "overDayUnderNight" (above by
/// day, behind the glass at night).
/// `probe` names the memory-probe lifecycle
/// counters (log continuity per theme).
/// Scene params: ambientDay/Night,
/// keyDay/Night, fpsDay/fpsNight, ceiling,
/// falling (0 forbids the falling-decor
/// effect in this theme), suppress2D (1 =
/// scene owns the 2D snow/glow it covers).
struct ThemeSceneSpec: Codable, Equatable {
    let layer: String
    var probe: String? = nil
    var params: [String: Double]? = nil
    var materials: [ThemeMaterial]? = nil
    var elements: [ThemeElement]

    static let knownLayers: Set<String> = [
        "under", "over", "overDayUnderNight",
    ]
    var isValid: Bool {
        Self.knownLayers.contains(layer)
            && ThemePack.paramsValid(params)
            && (materials?.count ?? 0) <= 32
            && (materials ?? []).allSatisfy(\.isValid)
            && elements.count <= 32
            && elements.allSatisfy(\.isValid)
    }
    func param(_ name: String,
               _ fallback: Double) -> Double {
        guard let v = params?[name],
              ThemePack.paramValid(v)
        else { return fallback }
        return v
    }
    func element(_ type: String) -> ThemeElement? {
        elements.first { $0.type == type }
    }

    /// Legacy typewriter mechanism as a scene:
    /// band of flat strips + per-key stem/link
    /// + space hinge groups, behind the caps,
    /// falling decor forbidden. All geometry
    /// numbers ride the pack params (the
    /// interpreter defaults equal the built-in
    /// values), so this spec is pure structure.
    static var bandLinkage: ThemeSceneSpec {
        ThemeSceneSpec(
            layer: "under", probe: "typewriter3d",
            params: ["falling": 0,
                     "ambientDay": 0.48,
                     "keyDay": 0.95,
                     "ambientNight": 0.27,
                     "keyNight": 1.18],
            materials: [
                ThemeMaterial(
                    name: "strip", color: "rod",
                    fallback: "#D9DBE0",
                    fallbackDark: "#80858C",
                    spec: 0.6, specNight: 0.7,
                    exponent: 44,
                    exponentNight: 56),
                ThemeMaterial(
                    name: "link", color: "metal",
                    fallback: "#D9DBE0",
                    fallbackDark: "#858890",
                    spec: 0.65, specNight: 0.7,
                    exponent: 48,
                    exponentNight: 56),
                ThemeMaterial(
                    name: "plate", color: "rod",
                    fallback: "#D9DBE0",
                    fallbackDark: "#80858C",
                    spec: 0.55, specNight: 0.65,
                    exponent: 36,
                    exponentNight: 44),
                ThemeMaterial(
                    name: "rivet", color: "rivet",
                    fallback: "#D9DBE0",
                    fallbackDark: "#858B94",
                    spec: 0.95, specNight: 0.95,
                    exponent: 80,
                    exponentNight: 80),
                ThemeMaterial(
                    name: "highlight",
                    color: "rodHighlight",
                    fallback: "#BFC4CC8C",
                    fallbackDark: "#ADB2BD80",
                    spec: 0.4, specNight: 0.4,
                    exponent: 24,
                    exponentNight: 24),
                ThemeMaterial(
                    name: "edge", color: "rodEdge3D",
                    fallback: "#8C8F96",
                    fallbackDark: "#4D4F57",
                    spec: 0.15, specNight: 0.15,
                    exponent: 12,
                    exponentNight: 12),
                ThemeMaterial(
                    name: "slot", color: "slot",
                    fallback: "#424449",
                    fallbackDark: "#141618",
                    spec: 0, specNight: 0,
                    exponent: 1, exponentNight: 1),
                ThemeMaterial(
                    name: "slotRim",
                    color: "slotRim",
                    fallback: "#61636980",
                    fallbackDark: "#4042474C",
                    spec: 0.3, specNight: 0.25,
                    exponent: 40,
                    exponentNight: 40),
                ThemeMaterial(
                    name: "shadow",
                    fallback: "#0000002E",
                    fallbackDark: "#00000038",
                    spec: 0, specNight: 0,
                    exponent: 1, exponentNight: 1),
            ],
            elements: [
                ThemeElement(type: "bandStrips"),
                ThemeElement(type: "keyLinks"),
                ThemeElement(type: "spaceGroups"),
            ])
    }

    /// Legacy Christmas decor as a scene:
    /// seeded snow piles + frost shards by
    /// day, per-key bulb glow at night, press
    /// flurry; above caps by day, behind the
    /// glass at night, instance ceiling 768.
    /// Element params are copied from the
    /// pack's decor entries so a legacy pack
    /// keeps every tuned number.
    static func pileGlow(
        decor: [ThemeDecor]
    ) -> ThemeSceneSpec {
        func el(_ type: String,
                from decorType: String
        ) -> ThemeElement {
            let d = decor.first {
                $0.type == decorType
            }
            return ThemeElement(
                type: type,
                mode: d?.params?["mode"],
                params: d?.params,
                colors: d?.colors, style: d?.style)
        }
        return ThemeSceneSpec(
            layer: "overDayUnderNight",
            probe: "christmas3d",
            params: ["ceiling": 768,
                     "suppress2D": 1,
                     "ambientDay": 0.72,
                     "keyDay": 0.55,
                     "ambientNight": 0.34,
                     "keyNight": 0.85,
                     "fpsDay": 30,
                     "fpsNight": 60],
            materials: [
                ThemeMaterial(
                    name: "snow", color: "snow",
                    fallback: "#FFFFFF",
                    spec: 1.4, exponent: 72),
                ThemeMaterial(
                    name: "particle",
                    color: "particle",
                    fallback: "#FFFFFF",
                    spec: 0.9, exponent: 56),
                ThemeMaterial(
                    name: "melt", color: "melt",
                    fallback: "#F0FAFFD9",
                    spec: 1.6, exponent: 96),
                ThemeMaterial(
                    name: "snowShade",
                    color: "snowShade",
                    fallback: "#DBEBFF",
                    spec: 0.9, exponent: 56),
                ThemeMaterial(
                    name: "flake", color: "flake",
                    fallback: "#FFFFFF",
                    fallbackDark: "#FFEED6",
                    spec: 0.2, exponent: 10),
                ThemeMaterial(
                    name: "frost", color: "frost",
                    fallback: "#C7E6FF",
                    spec: 1.8, exponent: 120),
                ThemeMaterial(
                    name: "flakeShade",
                    color: "flakeShade",
                    fallback: "#B3CFF2",
                    fallbackDark: "#D1BFA8",
                    spec: 0.1, exponent: 8),
            ],
            elements: [
                el("snowPiles", from: "snow"),
                el("frostShards", from: "frost"),
                el("bulbGlow", from: "bulb"),
                el("flurry", from: "snow"),
            ])
    }
}

/// One manifest row for a theme pack. Extra fields
/// (entries etc.) match the dictionary rows so
/// both parsers read the same manifest file.
struct ThemeManifestEntry: Codable, Equatable,
    Identifiable {
    let id: String
    let name: String
    let version: String
    let url: String
    let sha256: String
    let bytes: Int
    let description: String?
    let kind: String?
    let previewBody: String?
    let previewCap: String?
}

enum ThemeStore {
    /// Built-in typewriter revision shipped in this
    /// build. A downloaded pack older than this must
    /// not override it: 2026-12-30 device screenshot
    /// showed white caps on the black-cap build
    /// because a stale white pack was still installed
    /// and load() handed it to the keyboard. Newer
    /// pushed packs still win, so push updates keep
    /// working without an app update.
    static let builtInTypewriterVersion =
        "2027.01.01.1"

    static func isVersion(
        _ version: String, atLeast floor: String
    ) -> Bool {
        let a = version.split(separator: ".")
            .map { Int($0) ?? 0 }
        let b = floor.split(separator: ".")
            .map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return true
    }

    static func isCurrent(_ pack: ThemePack) -> Bool {
        if pack.id == "typewriter" {
            return isVersion(
                pack.version,
                atLeast: builtInTypewriterVersion)
        }
        if let builtIn = builtInPack(id: pack.id) {
            return isVersion(pack.version,
                             atLeast: builtIn.version)
        }
        return true
    }

    /// Built-in packs shipped in the app, declared
    /// in the same format pushed packs use, so the
    /// generic renderer treats them identically
    /// and a newer pushed pack can replace them.
    /// Typewriter: the current hard-coded
    /// palette/geometry as data (2027-01-01).
    /// Christmas (user 2026-12-30): base glass
    /// keys, per-key snow by day, pine leaves +
    /// one bulb per key at night (press lights
    /// it), cat wears a Santa hat, expand icon
    /// becomes a Christmas tree.
    static func builtInPack(id: String) -> ThemePack? {
        switch id {
        case "christmas":
            var pack = ThemePack(
                id: "christmas", name: "圣诞",
                version: "2026.12.30.1",
                subtitle: "积雪 · 彩灯 · 圣诞帽",
                mechanism: "glass",
                palette: [
                    "body": "#DEE3EA",
                    "bodyDark": "#14161A",
                    "cap": "#E8EEF6",
                    "capDark": "#34373E",
                    "capPressed": "#E0DDBD",
                    "capPressedDark": "#0E0F10",
                    "glyph": "#1E1E22",
                    "glyphDark": "#F0F0F2",
                ],
                params: [
                    "glassCapAlpha": 0.22,
                    "glassCapAlphaDark": 0.18,
                    "christmasGlassAlpha": 0.9,
                    "frostDensity": 0.15,
                    "nightDensityRatio": 0.725,
                ],
                decor: [
                    ThemeDecor(
                        type: "snow",
                        params: ["density": 0.62,
                                 "thickness": 6,
                                 "mode": 0,
                                 "shadeAlpha": 0.38,
                                 "shardAlpha": 0.6,
                                 "shardLineWidth": 0.6,
                                 "shatterDuration": 0.45,
                                 "musicBoxDelay": 0.35],
                        colors: ["#FFFFFF"], style: nil),
                    ThemeDecor(
                        type: "frost",
                        params: ["density": 0.15,
                                 "mode": 0,
                                 "alpha": 0.78,
                                 "lineWidth": 0.8],
                        colors: ["#D1EBFF"],
                        style: nil),
                    ThemeDecor(
                        type: "leaves",
                        params: ["density": 0.95,
                                 "size": 11,
                                 "mode": 2,
                                 "nightDensityRatio":
                                    0.725],
                        colors: ["#267342"],
                        style: nil),
                    ThemeDecor(
                        type: "motif",
                        params: [
                            "size": 11, "mode": 2,
                            "twoMotifChance": 0.45,
                            "alphaDay": 0.78,
                            "alphaNight": 0.62,
                            "sizeMinRatio": 0.75,
                            "sizeMaxRatio": 1.25,
                            "tiltRange": 0.35,
                            "spotJitter": 2,
                            "weightSnowflake": 0.20,
                            "weightCandy": 0.18,
                            "weightBell": 0.16,
                            "weightStar": 0.16,
                            "weightGingerbread": 0.14,
                            "weightBauble": 0.11,
                            "weightTree": 0.05,
                            "bounceScale": 1.28,
                            "bounceDip": 0.96,
                            "bounceFlash": 0.35,
                            "bounceDuration": 0.42,
                        ],
                        colors: nil, style: nil),
                    ThemeDecor(
                        type: "bulb",
                        params: [
                            "mode": 1,
                            "opacity": 0.92,
                            "strokeAlpha": 0.9,
                            "lineWidth": 1,
                            "coreOpacity": 0.9,
                            "coreStrokeAlpha": 0.9,
                            "coreLineWidth": 1.1,
                            "detailOpacity": 0.85,
                            "detailLineWidth": 1,
                            "centerY": 12,
                            "centerXInset": 9,
                            "glowWhiteAlpha": 0.88,
                            "glowColorAlpha": 0.26,
                            "glowMidLocation": 0.28,
                            "glowReach": 0.55,
                            "glowCenterY": 18,
                            "waveDuration": 1,
                            "wavePeakGain": 1.4,
                        ],
                        colors: nil, style: nil),
                    ThemeDecor(type: "catHat",
                               params: nil, colors: nil,
                               style: nil),
                    ThemeDecor(type: "expandIcon",
                               params: nil, colors: nil,
                               style: "christmas-tree"),
                ])
            pack.format = 2
            pack.cap = ThemeCapSpec(
                shape: "glass", params: nil)
            pack.scene = .pileGlow(
                decor: pack.decor ?? [])
            return pack
        case "typewriter":
            // Built-in palette/params mirror the
            // renderer's hard-coded defaults
            // exactly (hex-quantised), so the
            // stale server pack (2026.12.30.15,
            // below builtInTypewriterVersion)
            // falling back to this pack renders
            // identically; a newer pushed pack
            // still wins via isCurrent.
            var pack = ThemePack(
                id: "typewriter", name: "复古打字机",
                version: builtInTypewriterVersion,
                subtitle: "圆键帽 · 连杆 · 日夜跟随系统",
                mechanism: "typewriter",
                palette: [
                    "body": "#E7E8EB",
                    "bodyDark": "#1D1F21",
                    "cap": "#F2F0E7",
                    "capDark": "#1B1C1D",
                    "capPressed": "#E0DDBD",
                    "capPressedDark": "#0E0F10",
                    "glyph": "#212124",
                    "glyphDark": "#E8DFC8",
                    "metal": "#D9DBE0",
                    "metalDark": "#858890",
                    "metalLight": "#E0E3E6",
                    "metalLightDark": "#EBEDF0",
                    "rod": "#D9DBE0",
                    "rodDark": "#80858C",
                    "rivet": "#D9DBE0",
                    "rivetDark": "#858B94",
                    "rodHighlight": "#BFC4CC8C",
                    "rodHighlightDark": "#ADB2BD80",
                    "rodEdge": "#26282B73",
                    "rodEdgeDark": "#4C4F5780",
                    "ringShade": "#525252",
                    "ringShadeDark": "#333333",
                    "ringEdge": "#242424",
                    "ringEdgeDark": "#0D0D0D",
                    "wall": "#090909",
                    "delete": "#D91F2E",
                    "deleteDark": "#7E1420",
                    "deletePressed": "#660E18",
                    "deletePressedDark": "#570E13",
                    "slot": "#424449",
                    "slotDark": "#141618",
                    "slotRim": "#61636980",
                    "slotRimDark": "#4042474C",
                ],
                params: [
                    "topInset": 58, "topInsetMin": 58,
                    "bottomInset": 12,
                    "bottomInsetMax": 12,
                    "rowSpacing": 8,
                    "capGrow": 4, "capShrink": 2,
                    "capHeight": 40,
                    "capHeightExtra": 2,
                    "capsuleWidthRatio": 1.15,
                    "capsuleInsetX": 1,
                    "ringInset": 1, "faceInset": 2.2,
                    "faceStrokeAlpha": 0.15,
                    "faceGradTop": 0.17,
                    "faceGradMid": 0.03,
                    "faceGradBottom": -0.40,
                    "faceGradMidLocation": 0.4,
                    "wallOffset": 3.2,
                    "shadowOffsetY": 6,
                    "shadowRadius": 9,
                    "shadowOpacity": 40,
                    "shadowOpacityDark": 55,
                    "pressScale": 0.96,
                    "pressDrop": 1.5,
                    "pressDuration": 0.12,
                    "releaseDuration": 0.42,
                    "releaseDamping": 0.42,
                    "releaseVelocity": 0.6,
                    "bodyGradLight": 0.07,
                    "bodyGradDark": 0.82,
                    "bandOffset": 1.45,
                    "stripTopY": 30, "slotTopY": 14.7,
                    "hingeDrop": 12,
                    "slotHalfWidth": 4.5,
                    "slotExtraHeight": 8.7,
                    "slotRimWidth": 0.5,
                    "slotRimWidthDark": 1,
                    "stripWidth": 4, "stemWidth": 3.4,
                    "linkWidth": 2.9,
                    "headWidth": 4.4, "headHeight": 9,
                    "headTopOffset": 1,
                    "earSize": 5.8, "earCorner": 1.5,
                    "rivetCapSize": 3.4,
                    "stemTopInset": 3,
                    "stemEdgeLength": 4,
                    "stemPitchRatio": 0.62,
                    "stemMinLength": 8,
                    "stemPivotInset": 4,
                    "edgeAttachPivotInset": 24,
                    "spaceGroupSpread": 0.196,
                    "spacePlateW": 16.66,
                    "spacePlateH": 5.39,
                    "spaceRivetSpread": 5.64,
                    "spaceRivetSize": 1.67,
                    "spaceRodLen": 7.35,
                    "spaceRodW": 3.43,
                    "spaceHookSpread": 7.35,
                    "spaceHookLen": 11.76,
                    "spaceHookW": 2.21,
                    "spaceHookFootLen": 2.45,
                    "spaceHookFootW": 1.96,
                    "spaceTopInset": 1,
                    "spacePlateCorner": 2.1,
                    "spacePlateAlpha": 0.92,
                    "spaceRivetYOffset": 1.86,
                    "highlightOffsetRatio": 0.22,
                    "highlightWidthRatio": 0.2,
                    "edgeOffsetRatio": 0.34,
                    "edgeWidthRatio": 0.16,
                    "stripShadowOffsetX": 0.7,
                    "stripShadowOffsetY": 4.3,
                    "stripShadowWidth": 3.2,
                    "stripShadowAlpha": 0.18,
                    "stripShadowAlphaDark": 0.22,
                ],
                decor: nil)
            pack.format = 2
            pack.cap = ThemeCapSpec(
                shape: "round",
                params: ["serif": 1,
                         "deleteCapsule": 1])
            pack.scene = .bandLinkage
            pack.sound = ThemeSoundSpec(
                type: "typewriter", volume: 0.55)
            return pack
        default:
            return nil
        }
    }

    /// Material names are camelCase
    /// identifiers (snowShade, slotRim).
    static func isValidMaterialName(
        _ name: String
    ) -> Bool {
        !name.isEmpty && name.count <= 40
            && name.allSatisfy {
                $0.isASCII && ($0.isLetter
                    || $0.isNumber
                    || $0 == "-" || $0 == "_")
            }
    }

    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 40 && id.allSatisfy {
            $0.isASCII && ($0.isLowercase || $0.isNumber
                || $0 == "-" || $0 == "_")
        }
    }

    static var directory: URL {
        let root = SharedContainer.rootURL
            ?? FileManager.default.urls(
                for: .documentDirectory,
                in: .userDomainMask)[0]
        return root.appendingPathComponent(
            "themes", isDirectory: true)
    }

    static func fileURL(id: String) -> URL {
        directory.appendingPathComponent("\(id).json")
    }

    /// Installed pack as-is (theme page version /
    /// update state), even when stale.
    static func loadInstalled(id: String) -> ThemePack? {
        guard isValidID(id),
              let data = try? Data(
                contentsOf: fileURL(id: id))
        else { return nil }
        return decodePack(data: data, id: id)
    }

    private static func decodePack(
        data: Data, id: String
    ) -> ThemePack? {
        guard let pack = try? JSONDecoder().decode(
                ThemePack.self, from: data),
              pack.id == id, pack.isValid
        else { return nil }
        return pack
    }

    /// Pack the keyboard may apply: a stale
    /// typewriter pack falls back to the built-in
    /// palette instead of overriding it.
    static func load(id: String) -> ThemePack? {
        if let pack = loadInstalled(id: id),
           isCurrent(pack) {
            return pack
        }
        return builtInPack(id: id)
    }

    /// Size+mtime stamp so a re-pushed pack under
    /// the same id invalidates the appearance cache.
    static func stamp(id: String) -> String {
        PackageInstall.fileStamp(of: fileURL(id: id))
            ?? "none"
    }

    /// Verify sha256 + decode + id, then install
    /// atomically. A bad pack never replaces a
    /// working one.
    @discardableResult
    static func install(
        data: Data, entry: ThemeManifestEntry
    ) -> ThemePack? {
        let digest = PackageInstall.sha256Hex(of: data)
        guard digest == entry.sha256.lowercased(),
              let pack = decodePack(
                data: data, id: entry.id)
        else { return nil }
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true)
            try data.write(
                to: fileURL(id: pack.id),
                options: .atomic)
            return pack
        } catch { return nil }
    }

    /// Theme rows out of the shared manifest.
    static func decodeManifest(
        _ data: Data
    ) -> [ThemeManifestEntry] {
        struct Manifest: Codable {
            let dictionaries: [ThemeManifestEntry]
        }
        guard let manifest = try? JSONDecoder()
            .decode(Manifest.self, from: data)
        else { return [] }
        return manifest.dictionaries.filter {
            $0.kind == "theme-pack"
                && isValidID($0.id)
        }
    }
}
