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
        // xi'an typed 94'26: the second boundary
        // covers the separator too, so a sidebar
        // filter drops exactly the picked prefix.
        let boundaries = LibimeBridge.nineBoundaries(
            intendedCode: "xi an", buffer: "94'26")
        XCTAssertEqual(boundaries.map(\.title),
                       ["xi", "an"])
        XCTAssertEqual(boundaries.map(\.consumed),
                       [2, 5])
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

    func testNineAlternatives_ambiguousSyllable_allReadings() {
        // 9264: wang/yang/zang all read the digits;
        // sidebar must list every reading, top first.
        let alternatives = LibimeBridge.nineAlternatives(
            boundaries: [("wang", 4)], buffer: "9264",
            intendedCodes: ["wang", "yang", "zang",
                            "wang", "xian"])
        XCTAssertEqual(alternatives, [["wang", "yang", "zang"]])
    }

    func testNineAlternatives_multiSyllable_perBoundary() {
        let alternatives = LibimeBridge.nineAlternatives(
            boundaries: [("ni", 2), ("hao", 5)],
            buffer: "64426",
            intendedCodes: ["ni hao", "mi hao", "ni gao"])
        XCTAssertEqual(alternatives,
                       [["ni", "mi"], ["hao", "gao"]])
    }

    func testNextInputLayout_cycle_threeStates() {
        var next = Settings.nextInputLayout(
            mode: "shuangpin", layout: "full")
        XCTAssertEqual(next.mode, "quanpin")
        XCTAssertEqual(next.layout, "full")
        next = Settings.nextInputLayout(
            mode: next.mode, layout: next.layout)
        XCTAssertEqual(next.mode, "quanpin")
        XCTAssertEqual(next.layout, "nine_grid")
        next = Settings.nextInputLayout(
            mode: next.mode, layout: next.layout)
        XCTAssertEqual(next.mode, "shuangpin")
        XCTAssertEqual(next.layout, "full")
        // A stored nine-grid preference under
        // shuangpin still enters at 拼音全键盘，
        // never straight into the keypad.
        next = Settings.nextInputLayout(
            mode: "shuangpin", layout: "nine_grid")
        XCTAssertEqual(next.mode, "quanpin")
        XCTAssertEqual(next.layout, "full")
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
