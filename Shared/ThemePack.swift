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
/// A pack carries data only -- palette + which
/// built-in mechanism renders it -- never code,
/// so a new colourway needs only a manifest
/// entry + JSON on the server. New mechanisms
/// (new shapes/motion) still need an app build.
struct ThemePack: Codable, Equatable {
    let id: String
    let name: String
    let version: String
    let subtitle: String?
    /// Built-in renderer: "typewriter" (round caps
    /// + rods) or "glass" (default caps, recoloured).
    let mechanism: String
    var palette: [String: String]
    /// Geometry knobs for the mechanism (points /
    /// pitch ratios), so hole/rod size and position
    /// ship by push too, not only colours. Missing
    /// keys use the renderer's built-in defaults;
    /// values are range-checked in isValid.
    var params: [String: Double]?
    /// Declarative decoration elements rendered by
    /// the generic interpreter (2026-12-30, Baidu-
    /// style skin packs): a pack declares WHAT to
    /// draw (snow/leaves/bulb/catHat/expandIcon/
    /// frost/motif)
    /// with params, the app renders it -- new
    /// themes ship by push, no app update. Old
    /// packs without decor decode as nil.
    var decor: [ThemeDecor]?

    var isValid: Bool {
        ThemeStore.isValidID(id)
            && (mechanism == "typewriter"
                || mechanism == "glass")
            && palette.values.allSatisfy {
                ThemePack.rgb($0) != nil
            }
            && Self.paramsValid(params)
            && (decor ?? []).allSatisfy(\.isValid)
            && (decor?.count ?? 0) <= 16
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
    var params: [String: Double]?
    var colors: [String]?
    var style: String?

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
            return ThemePack(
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
        case "typewriter":
            // Built-in palette/params mirror the
            // renderer's hard-coded defaults
            // exactly (hex-quantised), so the
            // stale server pack (2026.12.30.15,
            // below builtInTypewriterVersion)
            // falling back to this pack renders
            // identically; a newer pushed pack
            // still wins via isCurrent.
            return ThemePack(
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
        default:
            return nil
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
