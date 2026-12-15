import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Keyboard background image, memory-disciplined.
///
/// The picker original never enters the App Group and
/// never stays resident: the host app downsamples it
/// through ImageIO (no full-size bitmap) to at most
/// 900px on the long side -- keyboard display is
/// ~430x360pt, so @2x needs ~860x720 -- and stores one
/// JPEG (quality 0.8) in the shared container. The
/// keyboard decodes that one file through the same
/// ImageIO thumbnail path, keeps exactly one image,
/// and releases it on clear / teardown / pressure.
/// Resident cost: 900x750x4B worst case ~2.7MB decoded
/// plus the layer backing store; no cache, no preload,
/// no second copy.
enum KeyboardBackground {
    static let maxPixelSize = 900

    static var fileURL: URL? {
        SharedContainer.rootURL?
            .appendingPathComponent("keyboard-bg.jpg")
    }

    static var exists: Bool {
        guard let fileURL else { return false }
        return FileManager.default.fileExists(
            atPath: fileURL.path)
    }

    /// Downsample picked image data and store it.
    /// Returns false without touching the old file on
    /// any failure. The source data is released by the
    /// caller; only the thumbnail is ever decoded.
    @discardableResult
    static func install(imageData: Data) -> Bool {
        guard let fileURL,
              let source = CGImageSourceCreateWithData(
                  imageData as CFData, nil),
              let thumbnail = thumbnail(from: source)
        else { return false }
        let staging = fileURL.appendingPathExtension("tmp")
        guard let destination = CGImageDestinationCreateWithURL(
            staging as CFURL,
            UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(
            destination, thumbnail,
            [kCGImageDestinationLossyCompressionQuality: 0.8]
                as CFDictionary)
        guard CGImageDestinationFinalize(destination)
        else {
            try? FileManager.default.removeItem(at: staging)
            return false
        }
        do {
            if FileManager.default.fileExists(
                atPath: fileURL.path) {
                _ = try FileManager.default.replaceItemAt(
                    fileURL, withItemAt: staging)
            } else {
                try FileManager.default.moveItem(
                    at: staging, to: fileURL)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: staging)
            return false
        }
    }

    static func clear() {
        guard let fileURL else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// The one decoded image for display, or nil.
    /// ImageIO thumbnail decode: the file is already
    /// <=900px, and this path never materialises a
    /// larger bitmap even if the file is replaced.
    static func loadImage() -> UIImage? {
        guard let fileURL,
              let source = CGImageSourceCreateWithURL(
                  fileURL as CFURL, nil),
              let thumbnail = thumbnail(from: source)
        else { return nil }
        return UIImage(cgImage: thumbnail)
    }

    private static func thumbnail(
        from source: CGImageSource
    ) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary)
    }
}

/// "#RRGGBB" <-> UIColor for the three custom keyboard
/// colours. Parsing is cached by the caller (settings
/// change only, never per key).
enum KeyboardColorHex {
    static func color(_ hex: String?) -> UIColor? {
        guard let hex, hex.hasPrefix("#"), hex.count == 7,
              let value = UInt32(hex.dropFirst(), radix: 16)
        else { return nil }
        return UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1)
    }

    static func hex(_ color: UIColor) -> String? {
        var r: CGFloat = 0, g: CGFloat = 0
        var b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a)
        else { return nil }
        return String(
            format: "#%02X%02X%02X",
            Int((min(1, max(0, r)) * 255).rounded()),
            Int((min(1, max(0, g)) * 255).rounded()),
            Int((min(1, max(0, b)) * 255).rounded()))
    }
}
