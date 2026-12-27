import CoreText
import UIKit

/// Rare-glyph font pack (kind "font-pack", cloud
/// download, never bundled): a Plangothic subset
/// renamed ZiranExt (OFL 1.1, license ships in the
/// pack) covering the rare-char pack's extension
/// glyphs iOS system fonts lack (tofu boxes in the
/// expand grid). Registered lazily, process scope,
/// only when a candidate actually carries an
/// extension scalar; common candidates never touch
/// it. The candidate font is the system font with
/// ZiranExt in its cascade list, so common glyphs
/// keep the system face and only missing ones fall
/// through.
enum CandidateFont {
    private static var registered = false
    private static var lastAttempt: TimeInterval = 0
    private static var cache: [UIFont.Weight: UIFont] = [:]

    static func needsExtensionGlyphs(_ title: String) -> Bool {
        title.unicodeScalars.contains {
            $0.value >= 0x20000
                || (0x3400...0x4DBF).contains($0.value)
        }
    }

    /// Candidate font at 20pt; `title` triggers the
    /// one-time lazy registration when it carries
    /// extension glyphs.
    static func font(
        weight: UIFont.Weight, title: String? = nil
    ) -> UIFont {
        if let title, needsExtensionGlyphs(title) {
            registerIfNeeded()
        }
        if let cached = cache[weight] { return cached }
        let base = UIFont.systemFont(
            ofSize: 20, weight: weight)
        guard registered else { return base }
        let cascade = ["ZiranExt-Regular",
                       "ZiranExt2-Regular"].map {
            UIFontDescriptor(fontAttributes: [.name: $0])
        }
        let descriptor = base.fontDescriptor
            .addingAttributes([
                UIFontDescriptor.AttributeName(
                    rawValue: kCTFontCascadeListAttribute
                        as String): cascade])
        let font = UIFont(descriptor: descriptor, size: 20)
        cache[weight] = font
        return font
    }

    private static func registerIfNeeded() {
        guard !registered else { return }
        // Pack may download while the keyboard lives;
        // recheck at most once a minute, never per
        // keystroke.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastAttempt > 60 || lastAttempt == 0
        else { return }
        lastAttempt = now
        let dir = SharedContainer.dictsDirectory()
            .appendingPathComponent("fonts",
                                    isDirectory: true)
        var any = false
        for name in ["ZiranExt1.ttf", "ZiranExt2.ttf"] {
            let url = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(
                atPath: url.path) else { continue }
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(
                url as CFURL, .process, &error) {
                any = true
            }
        }
        if any {
            registered = true
            cache.removeAll()
        }
    }
}
