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
