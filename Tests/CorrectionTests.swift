import XCTest
@testable import Shuangpin

/// Cloud LLM sentence reading admission
/// (2026-12-17): a returned sentence is inserted
/// at full coverage only when every character
/// reads as the buffer syllable at its position.
final class CorrectionTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        EngineInvariantTests.setUp()
    }

    func testSentenceAligns_exactReading_admitted() {
        XCTAssertTrue(QuanpinEngine.shared
            .sentenceAligns("开门", buffer: "kaimen"))
        XCTAssertTrue(QuanpinEngine.shared
            .sentenceAligns("开门。", buffer: "kaimen"))
    }

    func testSentenceAligns_wrongReading_rejected() {
        XCTAssertFalse(QuanpinEngine.shared
            .sentenceAligns("我们", buffer: "kaimen"))
        XCTAssertFalse(QuanpinEngine.shared
            .sentenceAligns("开门", buffer: "women"))
        // Length mismatch: extra syllable invented.
        XCTAssertFalse(QuanpinEngine.shared
            .sentenceAligns("开门了", buffer: "kaimen"))
        // Embedded ASCII cannot align.
        XCTAssertFalse(QuanpinEngine.shared
            .sentenceAligns("开men", buffer: "kaimen"))
    }

    func testSentenceAligns_ambiguousSegmentation() {
        // xian = xi+an （西安） or xian （先）: any
        // segmentation with the sentence's syllable
        // count may match.
        XCTAssertTrue(QuanpinEngine.shared
            .sentenceAligns("西安", buffer: "xian"))
    }

    func testSentenceAligns_polyphonicChar() {
        XCTAssertTrue(QuanpinEngine.shared
            .sentenceAligns("乐", buffer: "le"))
        XCTAssertTrue(QuanpinEngine.shared
            .sentenceAligns("乐", buffer: "yue"))
        XCTAssertFalse(QuanpinEngine.shared
            .sentenceAligns("乐", buffer: "wo"))
    }

    func testCodeCorrection_tlma_reachesDaima() {
        // Code-space correction lane (2026-12-19
        // revival): variant syllables must be
        // space-joined to match the dictionary
        // pinyin column, or nothing is ever found.
        let words = QuanpinEngine.shared
            .codeCorrectionWords(codeBuffer: "tlma")
        XCTAssertEqual(words.first?.0, "代码")
    }

    func testCodeCorrection_gkkt_reachesGanjue() {
        let words = QuanpinEngine.shared
            .codeCorrectionWords(codeBuffer: "gkkt")
        XCTAssertTrue(words.map { $0.0 }.contains("感觉"),
                      "\(words)")
    }

    func testCodeCorrection_typedReading_excluded() {
        // The exact typed reading is never offered
        // back as a correction (exact input must
        // not be displaced by its own lane).
        let words = QuanpinEngine.shared
            .codeCorrectionWords(codeBuffer: "nihk")
        XCTAssertFalse(words.map { $0.0 }.contains("你好"))
    }

    func testCodeCorrection_oddBuffer_empty() {
        XCTAssertTrue(QuanpinEngine.shared
            .codeCorrectionWords(codeBuffer: "tlm")
            .isEmpty)
        XCTAssertTrue(QuanpinEngine.shared
            .codeCorrectionWords(codeBuffer: "tl")
            .isEmpty)
    }

    func testBigramKeys_tailAndNextCap() {
        XCTAssertEqual(
            Engine.bigramTailKey("我今天去公司开会"),
            "开会")
        XCTAssertEqual(Engine.bigramTailKey("开会"),
                       "开会")
        XCTAssertEqual(
            Engine.bigramNextKey("明天上午开会"),
            "明天上午")
        XCTAssertEqual(Engine.bigramNextKey("明天"),
                       "明天")
    }

    func testBigramMergedRow_maxNotSum() {
        // Double-write (whole word + tail key) must
        // not double-count one pick on read.
        let bigrams = ["去公司开会": ["明天": 1],
                       "开会": ["明天": 1, "下午": 2]]
        let row = Engine.mergedBigramRow(
            bigrams, after: "去公司开会")
        XCTAssertEqual(row["明天"], 1)
        XCTAssertEqual(row["下午"], 2)
    }

    func testBigramTiered_strongBeforeWeak() {
        let tiered = Engine.tieredLearned(
            ["甲": 1, "乙": 3, "丙": 2, "丁": 1])
        XCTAssertEqual(tiered.strong, ["乙", "丙"])
        XCTAssertEqual(Set(tiered.weak), ["甲", "丁"])
    }

    func testSentenceAligns_knownBoundaries() {
        // Decoded shuangpin shape: boundaries pin
        // the syllables (gan duan piao liang).
        let bounds = [0, 3, 7, 11, 16]
        XCTAssertTrue(QuanpinEngine.shared
            .sentenceAligns("感断漂亮",
                            buffer: "ganduanpiaoliang",
                            boundaries: bounds))
        XCTAssertFalse(QuanpinEngine.shared
            .sentenceAligns("干点漂亮",
                            buffer: "ganduanpiaoliang",
                            boundaries: bounds))
    }
}
