import XCTest
@testable import Shuangpin

/// 真引擎测试 (框架补强 1): QuanpinEngine over a
/// fixture subset of the real unified dictionary
/// (Tests/Fixtures/fixture_dict.db, built by
/// tools/make_fixture_dict.py from unified_dict.db:
/// syllable-vocabulary subset, score>=4200 or single
/// char, word length<=4, top40 per pinyin).
/// Asserts the final-order invariant on real engine
/// output: no full-coverage candidate behind a
/// partial-coverage one, 2/3/4 syllables, fit and
/// test buffer sets, quanpin path and shuangpin
/// decode path.
final class EngineInvariantTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        let bundle = Bundle(for: EngineInvariantTests.self)
        guard let fixture = bundle.url(
            forResource: "fixture_dict",
            withExtension: "db") else {
            XCTFail("fixture_dict.db missing from test bundle")
            return
        }
        let dir = SharedContainer.dictsDirectory()
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(
            "natural-standard.db")
        // Idempotent install: parallel test workers
        // share the container, and remove+copy raced
        // a live query into an empty dictionary
        // (veuiua -> raw "zheshisha", CI 49936181215).
        let fixtureSize = (try? FileManager.default
            .attributesOfItem(atPath: fixture.path))?[
            .size] as? NSNumber
        let targetSize = (try? FileManager.default
            .attributesOfItem(atPath: target.path))?[
            .size] as? NSNumber
        if targetSize == nil || targetSize != fixtureSize {
            let staging = dir.appendingPathComponent(
                "natural-standard.staging.db")
            try? FileManager.default.removeItem(at: staging)
            do {
                try FileManager.default.copyItem(
                    at: fixture, to: staging)
                _ = try FileManager.default
                    .replaceItemAt(target, withItemAt: staging)
            } catch {
                XCTFail("fixture copy failed: \(error)")
            }
        }
        QuanpinEngine.shared.reloadIfDictionaryChanged()
    }

    private func assertInvariant(
        _ list: [Candidate], bufferCount: Int,
        _ label: String
    ) {
        XCTAssertFalse(list.isEmpty, "\(label): empty")
        let ordered = CoverageDiscipline.disciplined(
            list, bufferCount: bufferCount) { $0 }
        var seenPartial = false
        for c in ordered {
            if c.consumed == bufferCount {
                XCTAssertFalse(
                    seenPartial,
                    "\(label): full \(c.text) behind partial in \(ordered.map(\.text))")
            } else {
                seenPartial = true
            }
        }
        XCTAssertEqual(
            ordered.first?.consumed, bufferCount,
            "\(label): top not full coverage: \(ordered.prefix(5).map(\.text))")
    }

    private func quanpin(_ buffers: [String]) {
        for b in buffers {
            assertInvariant(
                QuanpinEngine.shared.candidates(for: b),
                bufferCount: b.count, "qp \(b)")
            assertInvariant(
                QuanpinEngine.shared.fullCandidates(for: b),
                bufferCount: b.count, "qp-full \(b)")
        }
    }

    private func shuangpin(_ codes: [String]) {
        for code in codes {
            let (pinyin, boundaries) =
                PinyinDisplay.decode(code)
            let ranked = QuanpinEngine.shared.candidates(
                for: pinyin,
                boundaries: boundaries.map(\.0))
            let mapped = ranked.map { c in
                Candidate(
                    text: c.text,
                    consumed: PinyinDisplay.codeOffset(
                        forPinyinConsumed: c.consumed,
                        boundaries: boundaries,
                        bufferCount: code.count),
                    score: c.score, source: c.source)
            }
            assertInvariant(
                mapped, bufferCount: code.count,
                "sp \(code)=\(pinyin)")
        }
    }

    func testEngine_quanpinFit_invariantHolds() {
        quanpin(["kaimen", "shenme", "nihao",
                 "zhongguoren", "womenshi",
                 "jiejuefangan", "zhongguolishi"])
    }

    func testEngine_quanpinTest_invariantHolds() {
        quanpin(["pengyou", "laoshi", "xuexi",
                 "daxuesheng", "gongzuori",
                 "jingjifazhan", "womendajia"])
    }

    func testEngine_shuangpinFit_invariantHolds() {
        shuangpin(["klmf", "ufme", "nihk",
                   "vsgorf", "womfui",
                   "jxjtfhaj", "vsgoliui"])
    }

    func testEngine_shuangpinTest_invariantHolds() {
        shuangpin(["pgyb", "lkui", "xtxi",
                   "daxtug", "gszori",
                   "jyjifavj", "womfdajw"])
    }

    func testFullCandidates_firstSyllableSingles_notTruncated() {
        // Expand full set: first-syllable single
        // characters are reachable whole, not capped
        // at the prefix lane's head-6 (device
        // 2026-12-22: ba chang showed only 吧把八爸
        // 巴罢 of the 31 ba chars in the fixture).
        // Both paths: shuangpin decode boundaries and
        // quanpin segmentation.
        let baChars = Array(
            "把吧八爸巴罢拔霸疤跋扒叭芭靶坝耙笆魃粑钯灞捌鲅岜鲃菝蚆胈羓妭朳")
        XCTAssertEqual(baChars.count, 31)
        let decoded = QuanpinEngine.shared.fullCandidates(
            for: "bachang", boundaries: [0, 2, 7])
        let quanpin = QuanpinEngine.shared
            .fullCandidates(for: "bachang")
        for (label, list) in [("sp", decoded),
                              ("qp", quanpin)] {
            let singles = Set(list.filter {
                $0.text.count == 1 && $0.consumed == 2
            }.map(\.text))
            for ch in baChars {
                XCTAssertTrue(
                    singles.contains(String(ch)),
                    "\(label) bachang missing \(ch): \(singles.count) singles")
            }
        }
        // Single-syllable buffer: the fixture carries
        // yi's top 40 chars; the full set reaches the
        // tail of them （乙/蚁/奕), same set the 单字
        // tab filters.
        let yi = QuanpinEngine.shared
            .fullCandidates(for: "yi")
        let yiSingles = Set(yi.filter {
            $0.text.count == 1 && $0.consumed == 2
        }.map(\.text))
        XCTAssertGreaterThanOrEqual(
            yiSingles.count, 40,
            "yi singles \(yiSingles.count)")
        for ch in ["乙", "蚁", "奕"] {
            XCTAssertTrue(
                yiSingles.contains(ch),
                "yi missing \(ch)")
        }
    }

    func testExactEnumeration_danglingTail_candidatesPresent() {
        // One partial token (shi + j) enumerates its
        // syllable completions and probes exact
        // pinyins; the high-frequency completions
        // must still surface, full coverage first.
        let list = QuanpinEngine.shared
            .candidates(for: "shij")
        XCTAssertTrue(
            list.contains { $0.text == "世界" },
            "shij: \(list.prefix(8).map(\.text))")
        XCTAssertEqual(
            list.first?.consumed, 4,
            "shij top not full: \(list.prefix(5).map(\.text))")
        // Range-probe lane (partial last): guan + y
        // must surface the yu completion.
        let range = QuanpinEngine.shared
            .candidates(for: "guany")
        XCTAssertTrue(
            range.contains { $0.text == "关于" },
            "guany: \(range.prefix(8).map(\.text))")
        // Multi-token tail (na ge + sh) same lane.
        let tail = QuanpinEngine.shared
            .candidates(for: "nagesh")
        XCTAssertEqual(
            tail.first?.consumed, 6,
            "nagesh top not full: \(tail.prefix(5).map(\.text))")
    }

    // Overlay retirement gate. Version comparison is
    // lexicographic, which is chronological only for
    // the zero-padded date format packs ship in;
    // these cases pin that assumption (2026.12.9.1
    // unpadded would sort after 2026.12.18.1).
    func testOverlayRetired_gateBoundaries() {
        // At cap + at base floor: retired.
        XCTAssertTrue(Engine.overlayRetired(
            id: "natural-expand",
            version: "2026.12.16.1",
            baseVersion: "2026.12.18.1"))
        XCTAssertTrue(Engine.overlayRetired(
            id: "natural-symbols",
            version: "2026.12.18.1",
            baseVersion: "2026.12.20.1"))
        XCTAssertTrue(Engine.overlayRetired(
            id: "natural-expand",
            version: "2026.12.09.3",
            baseVersion: "2027.01.01.1"))
        // Base below the merged pack: keep overlay.
        XCTAssertFalse(Engine.overlayRetired(
            id: "natural-expand",
            version: "2026.12.16.1",
            baseVersion: "2026.12.17.9"))
        // Newer than the verified merge: keep.
        XCTAssertFalse(Engine.overlayRetired(
            id: "natural-expand",
            version: "2026.12.16.2",
            baseVersion: "2026.12.18.1"))
        XCTAssertFalse(Engine.overlayRetired(
            id: "natural-symbols",
            version: "2026.12.19.1",
            baseVersion: "2026.12.20.1"))
        // Unverified packs never retire; blank
        // version (already retired) stays put.
        XCTAssertFalse(Engine.overlayRetired(
            id: "natural-adult",
            version: "2026.12.01.1",
            baseVersion: "2026.12.18.1"))
        XCTAssertFalse(Engine.overlayRetired(
            id: "natural-expand", version: "",
            baseVersion: "2026.12.18.1"))
    }

    func testFrequencyScore_shortCodeSymbol_neutral() {
        // Single-syllable symbols （· ° ∠ ㇏, stored
        // 8650) must not carry addon priority as
        // frequency: the beam composed ㇏我也.
        for (code, word) in [("na", "㇏"), ("du", "°"),
                             ("dm", "·"), ("jc", "∠")] {
            let score = Engine.shared.frequencyScore(
                code, word, 8650)
            XCTAssertLessThan(
                score, 4000, "\(word) freq \(score)")
            XCTAssertTrue(
                Engine.shared.frequencyScoreIsNeutral(
                    code, word, 8650))
        }
        // Daily single char above the ceiling keeps
        // its frequency (Han, not a symbol).
        XCTAssertEqual(
            Engine.shared.frequencyScore("de", "的", 7886),
            7886)
        // Rare-char addon row (natural-rare, stored
        // on the frequency scale, no shadow in this
        // process): priced as stored, never lifted
        // to the neutral floor among daily words.
        XCTAssertEqual(
            Engine.shared.frequencyScore("da", "龘", 1686),
            1686)
        XCTAssertFalse(
            Engine.shared.frequencyScoreIsNeutral(
                "da", "龘", 1686))
    }

    func testExactAddonLimit_fetchLimit_capsAddonPage() {
        // Banded exact fetch: addon (symbol-pack) page
        // capped at 20 so generic-name symbols cannot
        // starve the name word out of the fetch
        // (fu hao -> © headed strip/expand, 符号 never
        // fetched), and never above the fetch limit
        // itself (existence probes stay one row).
        XCTAssertEqual(QuanpinEngine.exactAddonLimit(1), 1)
        XCTAssertEqual(QuanpinEngine.exactAddonLimit(4), 4)
        XCTAssertEqual(QuanpinEngine.exactAddonLimit(12), 12)
        XCTAssertEqual(QuanpinEngine.exactAddonLimit(60), 20)
        XCTAssertEqual(QuanpinEngine.exactAddonLimit(400), 20)
    }

    func testUnionBranches_chunkSize_picksClass() {
        XCTAssertEqual(QuanpinEngine.unionBranches(1), 16)
        XCTAssertEqual(QuanpinEngine.unionBranches(16), 16)
        XCTAssertEqual(QuanpinEngine.unionBranches(17), 32)
        XCTAssertEqual(QuanpinEngine.unionBranches(32), 32)
        XCTAssertEqual(QuanpinEngine.unionBranches(33), 64)
        XCTAssertEqual(QuanpinEngine.unionBranches(64), 64)
    }
}
