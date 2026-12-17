import XCTest
@testable import Shuangpin

/// Poetry next-line association: committed segment tail
/// (>=3 chars) offers the next line whole with punctuation
/// (， mid-poem, 。 on the final segment); strictly admitted
/// 2-char prefixes complete the line （春眠 -> 不觉晓，).
/// No hit, no guess.
final class PoetryLinesTests: XCTestCase {
    /// No poetry data is bundled any more: tests inject the
    /// small fixture pack (Tests/Fixtures/poetry_fixture.txt,
    /// anchors extracted verbatim from the famous-source set
    /// that ships inside the full download pack).
    override func setUpWithError() throws {
        let bundle = Bundle(for: PoetryLinesTests.self)
        PoetryLines.overrideURL = try XCTUnwrap(bundle.url(
            forResource: "poetry_fixture", withExtension: "txt"))
    }

    override func tearDown() {
        PoetryLines.overrideURL = nil
        super.tearDown()
    }

    func testPoetry_noPack_emptyNoCrash() {
        // Before the first pack download poetry offers
        // nothing and must not crash.
        PoetryLines.overrideURL = FileManager.default
            .temporaryDirectory
            .appendingPathComponent("poetry-absent.txt")
        XCTAssertTrue(PoetryLines.nextLines(
            afterContext: "白日依山尽").isEmpty)
        XCTAssertTrue(PoetryLines.nextLines(
            afterContext: "春眠").isEmpty)
    }
    func testPoetry_fullLine_nextLine() {
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "白日依山尽"),
            ["黄河入海流，"])
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "床前明月光"),
            ["疑是地上霜，"])
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "春眠不觉晓"),
            ["处处闻啼鸟，"])
        // Final segment carries 。
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "欲穷千里目"),
            ["更上一层楼。"])
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "举头望明月"),
            ["低头思故乡。"])
    }

    func testPoetry_tailAnchorAndPunctuation() {
        // >=3-char tail of the line matches.
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "日依山尽"),
            ["黄河入海流，"])
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "依山尽"),
            ["黄河入海流，"])
        // Trailing punctuation and preceding prose are fine.
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "他说白日依山尽，"),
            ["黄河入海流，"])
        // Chain: the punctuated next line leads on.
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "黄河入海流，"),
            ["欲穷千里目，"])
    }

    func testPoetry_threeCharAnchor() {
        // 3-char segments are anchors too （将进酒 / 念奴娇）;
        // whole-segment matches outrank suffix collisions.
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "君不见"),
            ["黄河之水天上来，", "高堂明镜悲白发，"])
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "浪淘尽"),
            ["千古风流人物，"])
    }

    func testPoetry_twoCharPrefixCompletion() {
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "春眠"),
            ["不觉晓，"])
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "床前"),
            ["明月光，"])
        // Everyday 2-char words never trigger poetry.
        XCTAssertTrue(PoetryLines.nextLines(
            afterContext: "这个国家").isEmpty)
        XCTAssertTrue(PoetryLines.nextLines(
            afterContext: "已经").isEmpty)
    }

    func testPoetry_yuefu() {
        // 乐府/北朝民歌 (wikisource source in the build script).
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "敕勒川"),
            ["阴山下，"])
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "天苍苍"),
            ["野茫茫，"])
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "唧唧复唧唧"),
            ["木兰当户织，"])
    }

    func testPoetryPackValidation() throws {
        let dir = FileManager.default.temporaryDirectory
        let good = dir.appendingPathComponent("poetry-good.txt")
        try "敕勒川\t阴山下。\n春眠\t不觉晓，\n"
            .write(to: good, atomically: true, encoding: .utf8)
        XCTAssertTrue(Engine.isValidPoetryPack(at: good))
        let unsorted = dir.appendingPathComponent("poetry-bad.txt")
        try "春眠\t不觉晓，\n敕勒川\t阴山下。\n"
            .write(to: unsorted, atomically: true, encoding: .utf8)
        XCTAssertFalse(Engine.isValidPoetryPack(at: unsorted))
        let noTab = dir.appendingPathComponent("poetry-notab.txt")
        try "敕勒川阴山下\n"
            .write(to: noTab, atomically: true, encoding: .utf8)
        XCTAssertFalse(Engine.isValidPoetryPack(at: noTab))
        XCTAssertFalse(Engine.isValidPoetryPack(
            at: dir.appendingPathComponent("poetry-missing.txt")))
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
