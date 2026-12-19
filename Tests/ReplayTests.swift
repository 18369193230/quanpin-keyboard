import XCTest
@testable import Shuangpin

/// 真机日志回放集 (框架补强 2): replays device-
/// observed buffers from ReplayCases.json through
/// the real engine (fixture dictionary) + coverage
/// discipline, the same final-order path the strip
/// uses. Cases are acceptance samples only.
/// Case kinds: shuangpin (code decoded to pinyin),
/// quanpin (raw buffer), english (wordlist
/// admission), association (committed context ->
/// association bar, asserted on the strip's first
/// 8 slots -- all the user ever sees). Ranked
/// assertions: expectTop, expectInTop [[text, N]],
/// expectBefore [[earlier, later]] (both must be
/// present; a missing later fails, it is not a
/// pass), forbidInTop [[text, N]] -- the
/// corrected-lane overtake guard: a guess must not
/// cross the exact intent into the head of the list.
final class ReplayTests: XCTestCase {

    private struct Cases: Decodable {
        struct TextRank: Decodable {
            let text: String
            let rank: Int
            init(from decoder: Decoder) throws {
                var c = try decoder
                    .unkeyedContainer()
                text = try c.decode(String.self)
                rank = try c.decode(Int.self)
            }
        }
        struct TextPair: Decodable {
            let earlier: String
            let later: String
            init(from decoder: Decoder) throws {
                var c = try decoder
                    .unkeyedContainer()
                earlier = try c.decode(String.self)
                later = try c.decode(String.self)
            }
        }
        struct Ranked: Decodable {
            let code: String?
            let buffer: String?
            let expectTop: String?
            let expectInTop: [TextRank]?
            let expectBefore: [TextPair]?
            let forbidInTop: [TextRank]?
        }
        struct EN: Decodable {
            let buffer: String
            let expectAdmission: String?
            let expectedFailAdmission: Bool?
        }
        struct Assoc: Decodable {
            let after: String
            let context: String?
            let expectFirst: String?
            let expectContains: [String]?
            let forbid: [String]?
        }
        let shuangpin: [Ranked]
        let quanpin: [Ranked]
        let english: [EN]
        let association: [Assoc]
    }

    override class func setUp() {
        super.setUp()
        EngineInvariantTests.setUp()
        // Poetry data is download-only (no bundled copy);
        // association cases run against the small fixture.
        PoetryLines.overrideURL = Bundle(for: ReplayTests.self)
            .url(forResource: "poetry_fixture",
                 withExtension: "txt")
    }

    override class func tearDown() {
        PoetryLines.overrideURL = nil
        super.tearDown()
    }

    private func loadCases() throws -> Cases {
        let bundle = Bundle(for: ReplayTests.self)
        let url = try XCTUnwrap(bundle.url(
            forResource: "ReplayCases",
            withExtension: "json"))
        let cases = try JSONDecoder().decode(
            Cases.self, from: Data(contentsOf: url))
        // Count floors (2026-12-17 counts): an empty
        // or truncated ReplayCases.json must fail
        // loudly, not pass every loop vacuously.
        // Floors only ever rise as cases are added.
        XCTAssertGreaterThanOrEqual(
            cases.shuangpin.count, 24, "shuangpin cases")
        XCTAssertGreaterThanOrEqual(
            cases.quanpin.count, 3, "quanpin cases")
        XCTAssertGreaterThanOrEqual(
            cases.english.count, 2, "english cases")
        XCTAssertGreaterThanOrEqual(
            cases.association.count, 2,
            "association cases")
        return cases
    }

    private func finalOrder(code: String) -> [Candidate] {
        let (pinyin, boundaries) =
            PinyinDisplay.decode(code)
        let ranked = QuanpinEngine.shared.fullCandidates(
            for: pinyin, boundaries: boundaries.map(\.0))
        var mapped = ranked.map { c in
            var candidate = Candidate(
                text: c.text,
                consumed: PinyinDisplay.codeOffset(
                    forPinyinConsumed: c.consumed,
                    boundaries: boundaries,
                    bufferCount: code.count),
                score: c.score, source: c.source)
            candidate.lowEvidence = c.lowEvidence
            return candidate
        }
        // Same code-correction merge as the strip
        // (VC+Candidates): even buffer, lane skipped
        // when a strong exact reading already leads.
        let bestExact = mapped
            .filter {
                $0.source == .exact
                    && $0.consumed == code.count
            }
            .map(\.score).max() ?? 0
        if code.count % 2 == 0, bestExact < 5200 {
            _ = CandidatePipeline.mergeCodeCorrections(
                into: &mapped, bufferCount: code.count,
                bestExact: bestExact,
                words: QuanpinEngine.shared
                    .codeCorrectionWords(codeBuffer: code))
        }
        return CoverageDiscipline.disciplined(
            mapped, bufferCount: code.count) { $0 }
    }

    private func finalOrder(buffer: String) -> [Candidate] {
        let ranked = QuanpinEngine.shared.fullCandidates(
            for: buffer)
        return CoverageDiscipline.disciplined(
            ranked, bufferCount: buffer.count) { $0 }
    }

    private func assertRanked(
        _ c: Cases.Ranked, ordered: [Candidate],
        bufferCount: Int, label: String
    ) {
        let texts = ordered.map(\.text)
        XCTAssertEqual(
            ordered.first?.consumed, bufferCount,
            "\(label): top not full coverage \(texts.prefix(8))")
        if let top = c.expectTop {
            XCTAssertEqual(
                texts.first, top,
                "\(label): \(texts.prefix(8))")
        }
        for e in c.expectInTop ?? [] {
            XCTAssertTrue(
                texts.prefix(e.rank).contains(e.text),
                "\(label): \(e.text) not in top\(e.rank) \(texts.prefix(8))")
        }
        for p in c.expectBefore ?? [] {
            let earlier = texts.firstIndex(of: p.earlier)
            let later = texts.firstIndex(of: p.later)
            XCTAssertNotNil(
                earlier,
                "\(label): \(p.earlier) missing \(texts.prefix(8))")
            XCTAssertNotNil(
                later,
                "\(label): \(p.later) missing, expectBefore cannot pass \(texts.prefix(8))")
            if let earlier, let later {
                XCTAssertLessThan(
                    earlier, later,
                    "\(label): \(p.earlier) not before \(p.later) \(texts.prefix(8))")
            }
        }
        for f in c.forbidInTop ?? [] {
            XCTAssertFalse(
                texts.prefix(f.rank).contains(f.text),
                "\(label): \(f.text) inside top\(f.rank) \(texts.prefix(8))")
        }
    }

    func testReplay_shuangpinCases_finalOrder() throws {
        for c in try loadCases().shuangpin {
            let code = try XCTUnwrap(c.code)
            assertRanked(
                c, ordered: finalOrder(code: code),
                bufferCount: code.count, label: code)
        }
    }

    func testReplay_quanpinCases_finalOrder() throws {
        for c in try loadCases().quanpin {
            let buffer = try XCTUnwrap(c.buffer)
            assertRanked(
                c, ordered: finalOrder(buffer: buffer),
                bufferCount: buffer.count, label: buffer)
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

    func testReplay_associationCases_bar() throws {
        for c in try loadCases().association {
            // Same call the strip makes on commit:
            // poetry tail first, then learned bigrams
            // and dictionary collocations. A fresh CI
            // container has no learned bigrams, so
            // these assert the dictionary/poetry bar.
            // The strip shows the first 8 slots
            // (VC+AutoSpacing prefix(8)); assert on
            // exactly that window -- a wanted word
            // past slot 8 is not offered to the user,
            // and a banned word past slot 8 is not
            // shown either.
            let strip = Array(Engine.shared.associations(
                after: c.after,
                context: c.context ?? c.after).prefix(8))
            if let first = c.expectFirst {
                XCTAssertEqual(
                    strip.first, first,
                    "after \(c.after): \(strip)")
            }
            for want in c.expectContains ?? [] {
                XCTAssertTrue(
                    strip.contains(want),
                    "after \(c.after): \(want) missing from strip \(strip)")
            }
            for banned in c.forbid ?? [] {
                XCTAssertFalse(
                    strip.contains(banned),
                    "after \(c.after): \(banned) offered in strip \(strip)")
            }
        }
    }
}
