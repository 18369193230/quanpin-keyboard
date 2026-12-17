import XCTest
@testable import Shuangpin

/// Poetry next-line association: committed segment tail
/// (>=4 chars) offers the next line whole; no hit, no guess.
final class PoetryLinesTests: XCTestCase {
    func testPoetry_fullLine_nextLine() {
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "白日依山尽"),
            ["黄河入海流"])
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "床前明月光"),
            ["疑是地上霜"])
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "春眠不觉晓"),
            ["处处闻啼鸟"])
    }

    func testPoetry_tailAnchorAndPunctuation() {
        // >=4-char tail of the line matches.
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "日依山尽"),
            ["黄河入海流"])
        // Trailing punctuation and preceding prose are fine.
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "他说白日依山尽，"),
            ["黄河入海流"])
        // Chain: the next line leads to the line after it.
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "黄河入海流"),
            ["欲穷千里目"])
    }

    func testPoetry_noHit_empty() {
        XCTAssertTrue(PoetryLines.nextLines(
            afterContext: "今天天气不错").isEmpty)
        XCTAssertTrue(PoetryLines.nextLines(
            afterContext: "我给你截图看").isEmpty)
        // Already typing past the line: no stale offer.
        XCTAssertTrue(PoetryLines.nextLines(
            afterContext: "白日依山尽，黄河").isEmpty)
        XCTAssertTrue(PoetryLines.nextLines(
            afterContext: "").isEmpty)
    }
}
