import CryptoKit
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
    /// draw (snow/leaves/bulb/catHat/expandIcon)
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
            && (params ?? [:]).allSatisfy {
                $0.value.isFinite
                    && $0.value >= 0 && $0.value <= 100
            }
            && (decor ?? []).allSatisfy(\.isValid)
            && (decor?.count ?? 0) <= 16
    }

    func decorElement(_ type: String) -> ThemeDecor? {
        decor?.first { $0.type == type }
    }

    /// "#RRGGBB" -> components, nil when malformed.
    static func rgb(
        _ hex: String
    ) -> (Double, Double, Double)? {
        var text = hex
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6,
              let value = UInt32(text, radix: 16)
        else { return nil }
        return (Double((value >> 16) & 0xFF) / 255,
                Double((value >> 8) & 0xFF) / 255,
                Double(value & 0xFF) / 255)
    }
}

/// One declarative decoration element. `type`
/// picks the generic renderer, `params` tunes it
/// (density 0-1, sizes in pt, mode 0 day / 1
/// night / 2 both), `colors` overrides
/// its palette (#RRGGBB), `style` names a variant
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
        "expandIcon",
    ]

    var isValid: Bool {
        Self.knownTypes.contains(type)
            && (params ?? [:]).allSatisfy {
                $0.value.isFinite
                    && $0.value >= 0 && $0.value <= 100
            }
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
        guard let v = params?[name], v.isFinite,
              v >= 0, v <= 100 else { return fallback }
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
        "2026.12.30.15"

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
    /// Christmas (user 2026-12-30): base glass
    /// keys, per-key snow by day, pine leaves +
    /// one bulb per key at night (press lights
    /// it), cat wears a Santa hat, expand icon
    /// becomes a Christmas tree.
    static func builtInPack(id: String) -> ThemePack? {
        guard id == "christmas" else { return nil }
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
                "glyph": "#1E1E22",
                "glyphDark": "#F0F0F2",
            ],
            params: nil,
            decor: [
                ThemeDecor(
                    type: "snow",
                    params: ["density": 0.62,
                             "thickness": 6,
                             "mode": 0],
                    colors: ["#FFFFFF"], style: nil),
                ThemeDecor(
                    type: "leaves",
                    params: ["density": 0.55,
                             "size": 11,
                             "mode": 1],
                    colors: ["#267342"],
                    style: nil),
                ThemeDecor(
                    type: "bulb",
                    params: ["mode": 1],
                    colors: ["#DC3C3C", "#F0B432",
                             "#46A0DC", "#5AC86E",
                             "#E678C8"],
                    style: nil),
                ThemeDecor(type: "catHat",
                           params: nil, colors: nil,
                           style: nil),
                ThemeDecor(type: "expandIcon",
                           params: nil, colors: nil,
                           style: "christmas-tree"),
            ])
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
                contentsOf: fileURL(id: id)),
              let pack = try? JSONDecoder().decode(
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
        guard let attrs = try? FileManager.default
            .attributesOfItem(
                atPath: fileURL(id: id).path),
              let size = attrs[.size] as? NSNumber,
              let modified = attrs[.modificationDate]
                as? Date
        else { return "none" }
        return "\(size.intValue)-\(modified.timeIntervalSince1970)"
    }

    /// Verify sha256 + decode + id, then install
    /// atomically. A bad pack never replaces a
    /// working one.
    @discardableResult
    static func install(
        data: Data, entry: ThemeManifestEntry
    ) -> ThemePack? {
        let digest = SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
        guard digest == entry.sha256.lowercased(),
              let pack = try? JSONDecoder().decode(
                ThemePack.self, from: data),
              pack.id == entry.id, pack.isValid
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
