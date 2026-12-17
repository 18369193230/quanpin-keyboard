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

    func testPoetryPackValidation_streamingEdges() throws {
        let dir = FileManager.default.temporaryDirectory
        func write(_ name: String, _ text: String) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try text.write(to: url, atomically: true,
                           encoding: .utf8)
            return url
        }
        // No trailing newline, blank lines, equal anchors.
        XCTAssertTrue(Engine.isValidPoetryPack(at: try write(
            "poetry-edge1.txt",
            "\n君不见\t黄河之水天上来，\n"
                + "君不见\t高堂明镜悲白发，")))
        // Empty next field and missing anchor are invalid.
        XCTAssertFalse(Engine.isValidPoetryPack(at: try write(
            "poetry-edge2.txt", "春眠\t\n")))
        XCTAssertFalse(Engine.isValidPoetryPack(at: try write(
            "poetry-edge3.txt", "\t不觉晓，\n")))
        XCTAssertFalse(Engine.isValidPoetryPack(at: try write(
            "poetry-edge4.txt", "")))
        // A line crossing the 256KB read chunk: anchor and
        // order state must survive chunk boundaries.
        let filler = String(repeating: "长", count: 300_000)
        XCTAssertTrue(Engine.isValidPoetryPack(at: try write(
            "poetry-edge5.txt",
            "春眠\t\(filler)\n春眠不觉晓\t处处闻啼鸟，\n")))
    }

    func testPoetry_indexLookupAndStaleIndexFallback() throws {
        // Copy the fixture pack to a writable temp dir,
        // build its sparse index, and verify lookup through
        // the index; then corrupt the index header and
        // verify the plain binary-search fallback answers
        // the same (never a wrong line).
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "poetry-idx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pack = dir.appendingPathComponent("poetry_lines.txt")
        let bundle = Bundle(for: PoetryLinesTests.self)
        let fixture = try XCTUnwrap(bundle.url(
            forResource: "poetry_fixture", withExtension: "txt"))
        try FileManager.default.copyItem(at: fixture, to: pack)
        let index = PoetryLines.indexURL(for: pack)
        XCTAssertTrue(PoetryLines.buildIndex(
            from: pack, to: index))
        PoetryLines.overrideURL = pack
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "敕勒川"),
            ["阴山下，"])
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "春眠"),
            ["不觉晓，"])
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "白日依山尽"),
            ["黄河入海流，"])
        XCTAssertTrue(PoetryLines.nextLines(
            afterContext: "今天天气不错").isEmpty)
        // Stale index (header names another pack size):
        // rejected, fallback still answers.
        try "#999\n敕勒川\t0\n".write(
            to: index, atomically: true, encoding: .utf8)
        PoetryLines.overrideURL = pack
        XCTAssertEqual(
            PoetryLines.nextLines(afterContext: "敕勒川"),
            ["阴山下，"])
    }
}
