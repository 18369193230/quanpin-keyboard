import XCTest
@testable import Shuangpin

/// 真机日志回放集 (框架补强 2): replays device-
/// observed buffers from ReplayCases.json through
/// the real engine (fixture dictionary) + coverage
/// discipline, the same final-order path the strip
/// uses. Cases are acceptance samples only.
final class ReplayTests: XCTestCase {

    private struct Cases: Decodable {
        struct SP: Decodable {
            let code: String
            let expectTop: String?
            let expectInTop: [ExpectInTop]?
            struct ExpectInTop: Decodable {
                let text: String
                let rank: Int
                init(from decoder: Decoder) throws {
                    var c = try decoder
                        .unkeyedContainer()
                    text = try c.decode(String.self)
                    rank = try c.decode(Int.self)
                }
            }
        }
        struct EN: Decodable {
            let buffer: String
            let expectAdmission: String?
            let expectedFailAdmission: Bool?
        }
        let shuangpin: [SP]
        let english: [EN]
    }

    override class func setUp() {
        super.setUp()
        EngineInvariantTests.setUp()
    }

    private func loadCases() throws -> Cases {
        let bundle = Bundle(for: ReplayTests.self)
        let url = try XCTUnwrap(bundle.url(
            forResource: "ReplayCases",
            withExtension: "json"))
        return try JSONDecoder().decode(
            Cases.self, from: Data(contentsOf: url))
    }

    private func finalOrder(code: String) -> [Candidate] {
        let (pinyin, boundaries) =
            PinyinDisplay.decode(code)
        let ranked = QuanpinEngine.shared.fullCandidates(
            for: pinyin, boundaries: boundaries.map(\.0))
        let mapped = ranked.map { c in
            Candidate(
                text: c.text,
                consumed: PinyinDisplay.codeOffset(
                    forPinyinConsumed: c.consumed,
                    boundaries: boundaries,
                    bufferCount: code.count),
                score: c.score, source: c.source)
        }
        return CoverageDiscipline.disciplined(
            mapped, bufferCount: code.count) { $0 }
    }

    func testReplay_shuangpinCases_finalOrder() throws {
        for c in try loadCases().shuangpin {
            let ordered = finalOrder(code: c.code)
            let texts = ordered.map(\.text)
            XCTAssertEqual(
                ordered.first?.consumed, c.code.count,
                "\(c.code): top not full coverage \(texts.prefix(8))")
            if let top = c.expectTop {
                XCTAssertEqual(
                    texts.first, top,
                    "\(c.code): \(texts.prefix(8))")
            }
            if let e = c.expectInTop?.first {
                XCTAssertTrue(
                    texts.prefix(e.rank).contains(e.text),
                    "\(c.code): \(e.text) not in top\(e.rank) \(texts.prefix(8))")
            }
        }
    }

    func testReplay_englishCases_admission() throws {
        for c in try loadCases().english {
            let admitted = EnglishWordList.shared
                .wholeBufferEnglish(c.buffer)
            if let expect = c.expectAdmission {
                XCTAssertEqual(admitted, expect, c.buffer)
            }
            if c.expectedFailAdmission == true {
                // Known gap: flips loudly when the
                // wordlist source gains the word.
                XCTAssertNil(admitted, c.buffer)
            }
        }
    }
}
