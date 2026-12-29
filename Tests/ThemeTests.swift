import XCTest
@testable import Shuangpin

/// Keyboard theme setting: only known ids stick,
/// anything else falls back to the default glass
/// theme (an unknown future id must not leave the
/// keyboard unstyled).
final class ThemeTests: XCTestCase {

    func testNormalizedTheme_knownIds_kept() {
        XCTAssertEqual(
            Settings.normalizedTheme("typewriter"),
            "typewriter")
        XCTAssertEqual(
            Settings.normalizedTheme("default"), "default")
    }

    func testNormalizedTheme_unknownOrNil_default() {
        XCTAssertEqual(
            Settings.normalizedTheme(nil), "default")
        XCTAssertEqual(
            Settings.normalizedTheme(""), "default")
        XCTAssertEqual(
            Settings.normalizedTheme("neon"), "default")
    }
}
