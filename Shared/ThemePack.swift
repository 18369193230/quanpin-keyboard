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
        "2026.12.30.11"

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
        pack.id != "typewriter"
            || isVersion(pack.version,
                         atLeast: builtInTypewriterVersion)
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
        guard let pack = loadInstalled(id: id),
              isCurrent(pack)
        else { return nil }
        return pack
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
