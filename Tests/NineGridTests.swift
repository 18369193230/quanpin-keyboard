import XCTest
@testable import Shuangpin

/// Nine-grid （九宫格）: digit-pattern mapping,
/// expand sidebar boundaries, layout setting.
final class NineGridTests: XCTestCase {

    func testNinePattern_syllable_keypadDigits() {
        XCTAssertEqual(
            LibimeBridge.ninePattern("ni"), "64")
        XCTAssertEqual(
            LibimeBridge.ninePattern("hao"), "426")
        XCTAssertEqual(
            LibimeBridge.ninePattern("zhong"), "94664")
        XCTAssertEqual(
            LibimeBridge.ninePattern("xie"), "943")
        // v lives on the TUV key.
        XCTAssertEqual(
            LibimeBridge.ninePattern("nv"), "68")
        XCTAssertEqual(
            LibimeBridge.ninePattern(""), "")
        XCTAssertEqual(
            LibimeBridge.ninePattern("n1"), "")
    }

    func testNineBoundaries_fullCoverage_cumulative() {
        let boundaries = LibimeBridge.nineBoundaries(
            intendedCode: "ni hao", buffer: "64426")
        XCTAssertEqual(boundaries.map(\.title),
                       ["ni", "hao"])
        XCTAssertEqual(boundaries.map(\.consumed),
                       [2, 5])
    }

    func testNineBoundaries_separator_consumedCountsIt() {
        // xi'an typed 94'264: the second boundary
        // covers the separator too, so a sidebar
        // filter drops exactly the picked prefix.
        let boundaries = LibimeBridge.nineBoundaries(
            intendedCode: "xi an", buffer: "94'264")
        XCTAssertEqual(boundaries.map(\.title),
                       ["xi", "an"])
        XCTAssertEqual(boundaries.map(\.consumed),
                       [2, 6])
    }

    func testNineBoundaries_mismatch_empty() {
        // Syllables that do not spell the digits
        // (jianpin top candidate, partial tail)
        // give no sidebar rather than wrong filters.
        XCTAssertTrue(LibimeBridge.nineBoundaries(
            intendedCode: "gong cheng",
            buffer: "42").isEmpty)
        XCTAssertTrue(LibimeBridge.nineBoundaries(
            intendedCode: "", buffer: "64").isEmpty)
    }

    func testQuanpinLayout_roundtrip_normalised() {
        let before = Settings.quanpinLayout
        defer { Settings.quanpinLayout = before }
        Settings.quanpinLayout = "nine_grid"
        XCTAssertEqual(Settings.quanpinLayout,
                       "nine_grid")
        Settings.quanpinLayout = "full"
        XCTAssertEqual(Settings.quanpinLayout, "full")
        // Unknown values fall back to the full
        // keyboard, never a broken layout.
        Settings.quanpinLayout = "bogus"
        XCTAssertEqual(Settings.quanpinLayout, "full")
    }
}
