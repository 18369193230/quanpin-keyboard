import XCTest
@testable import Shuangpin

/// Unit tests written against the four project docs
/// (需求 / 设计 / 开发 / 已知缺陷清单). Naming and
/// layering follow 开发文档 5.1:
/// test<机制>_<场景>_<期望>, pure-function layer and
/// mechanism layer; ranking quality over corpora is
/// the offline audits' job (需求 6.3, 设计 8), not
/// these tests'. Each case names its requirement /
/// design clause and defect id.
///
/// Defect coverage (已知缺陷清单 D1-D8):
/// - D1 整词压单字: CoverageDiscipline cases below
///   pin the tier invariant; corpus rate
///   (partialAboveExactFull) is eval_audit's.
/// - D2 英文准入: wholeBufferEnglish cases pin the
///   admission judgment; sampled hit rate and the
///   Chinese-collision first place are eval_audit
///   en-mixed's. Note: carplay is NOT in
///   en_words.txt (verified), so no case asserts it;
///   the mechanism admits it the day the list does.
/// - D3 删图释放: only the assertable part (file
///   clear idempotent) is here; layer teardown and
///   arena return are device-log verified.
/// - D4 compute p95: not unit-testable (timing);
///   offline replay + device logs.
/// - D5 frag/arena: cache bound / registry reclaim
///   invariants below; arena behaviour is
///   device-log verified.
/// - D6 rerank 翻盘: model fusion weight, offline
///   fit + audit; display tier is the D1 backstop.
/// - D7 学习数据迁移: not decided (需求 3.3.5);
///   migration lands with old-format sample tests.
/// - D8 无单测/CI 门: this target + CI test job
///   (build needs test) is the fix itself.
final class ShuangpinTests: XCTestCase {

    private func cand(
        _ text: String, _ consumed: Int,
        _ source: Candidate.Source = .exact,
        score: Int = 4000
    ) -> Candidate {
        Candidate(text: text, consumed: consumed,
                  score: score, source: source)
    }

    private func disciplined(
        _ list: [Candidate], _ bufferCount: Int
    ) -> [String] {
        CoverageDiscipline.disciplined(
            list, bufferCount: bufferCount) { $0 }
            .map(\.text)
    }

    // MARK: 展示序纪律 (需求 3.2.1, 设计 3, D1)

    func testCoverageDiscipline_exactWordsAfterSingles_allAbovePartials() {
        // Best whole word first, then a row of
        // singles, then more exact whole words: the
        // exact tier moves ahead of every partial,
        // stable inside tiers.
        let list = [
            cand("什么", 4), cand("神", 2), cand("深", 2),
            cand("甚么", 4), cand("身", 2), cand("深没", 4),
        ]
        XCTAssertEqual(
            disciplined(list, 4),
            ["什么", "甚么", "深没", "神", "深", "身"])
    }

    func testCoverageDiscipline_noExactRow_anchorBeamAboveSingles() {
        // No exact row: the clean-beam composition
        // is the anchor and must not sit behind
        // single chars (需求 3.2.1 最佳全覆盖).
        let list = [
            cand("这", 2), cand("着", 2),
            cand("这是啥", 6, .beamClean),
            cand("这是", 4),
        ]
        XCTAssertEqual(
            disciplined(list, 6),
            ["这是啥", "这", "着", "这是"])
    }

    func testCoverageDiscipline_correctionWholeWord_notBehindPartials() {
        // 需求 3.2.6 / 设计 3: correction reaching
        // the head must not be pushed behind singles.
        let list = [
            cand("单", 2),
            cand("但子", 4, .corrected),
            cand("但", 2),
        ]
        XCTAssertEqual(
            disciplined(list, 4), ["但子", "单", "但"])
    }

    func testCoverageDiscipline_beamWholeWords_allAboveSingles() {
        // D1 invariant: full coverage is coverage
        // alone, source does not matter -- beam whole
        // words sit with exact whole words, ahead of
        // every single (kai'men device order had a
        // row of singles between 开门 and 开们).
        let list = [
            cand("开门", 4), cand("开", 2), cand("凯", 2),
            cand("开们", 4, .beamClean),
            cand("开闷", 4, .beamClean), cand("慨", 2),
        ]
        XCTAssertEqual(
            disciplined(list, 4),
            ["开门", "开们", "开闷", "开", "凯", "慨"])
    }

    func testCoverageDiscipline_randomOrder_invariantHolds() {
        // Invariant-level: for shuffled mixes of
        // sources and consumed lengths, no partial
        // ever precedes a full row, tier order is
        // the input order, and nothing is dropped.
        var rng = SystemRandomNumberGenerator()
        let sources: [Candidate.Source] = [
            .exact, .beamClean, .fuzzy, .corrected,
            .cloudDict,
        ]
        for trial in 0..<200 {
            let n = [2, 4, 6, 8][trial % 4]
            var list: [Candidate] = []
            for i in 0..<24 {
                let consumed = [2, 4, 6, 8, 10][
                    Int.random(in: 0..<5, using: &rng)]
                list.append(cand(
                    "w\(i)", consumed,
                    sources[Int.random(
                        in: 0..<sources.count,
                        using: &rng)]))
            }
            let out = CoverageDiscipline.disciplined(
                list, bufferCount: n) { $0 }
            XCTAssertEqual(out.count, list.count)
            XCTAssertEqual(
                Set(out.map(\.text)), Set(list.map(\.text)))
            // Head tier: full coverage, plus gated
            // cloud-dict words only into a coverage
            // gap (no local full-coverage row);
            // beside local full readings cloud
            // partial follows local partial
            // discipline (2026-12-19 audit).
            let hasLocalFull = list.contains {
                $0.consumed == n
                    && $0.source != .cloudDict
            }
            func headTier(_ c: Candidate) -> Bool {
                c.consumed == n
                    || (c.source == .cloudDict
                        && !hasLocalFull
                        && CandidatePipeline
                            .cloudHoldsHeadSlot(
                                consumed: c.consumed,
                                bufferCount: n))
            }
            let firstPartial = out.firstIndex {
                !headTier($0)
            } ?? out.count
            XCTAssertTrue(out[firstPartial...].allSatisfy {
                !headTier($0)
            })
            XCTAssertEqual(
                out.filter { headTier($0) }.map(\.text),
                list.filter { headTier($0) }
                    .map(\.text))
            XCTAssertEqual(
                out.filter { !headTier($0) }.map(\.text),
                list.filter { !headTier($0) }
                    .map(\.text))
        }
    }

    func testCoverageDiscipline_singlesAfterWholeWords_stillReachable() {
        // 需求 3.2.4 单字全集可达: singles move
        // after whole words, never out of the list.
        let list = [
            cand("神", 2), cand("什么", 4), cand("深", 2),
        ]
        let out = disciplined(list, 4)
        XCTAssertEqual(out.first, "什么")
        XCTAssertTrue(out.prefix(3).contains("神"))
        XCTAssertEqual(out.count, 3)
    }

    func testCoverageDiscipline_rawEnglishSecondPlace_preserved() {
        // 需求 3.2.2 / 设计 3: deliberate English
        // second place survives the partition.
        let list = [
            cand("戳死", 6), cand("iOS", 6, score: 0),
            cand("戳", 2),
        ]
        XCTAssertEqual(
            disciplined(list, 6), ["戳死", "iOS", "戳"])
    }

    // MARK: 英文整串准入 (需求 3.2.2, 设计 3, D2)

    func testWholeBufferEnglish_casingListWord_listCasingReturned() {
        XCTAssertEqual(
            EnglishWordList.shared
                .wholeBufferEnglish("ios"), "iOS")
        XCTAssertEqual(
            EnglishWordList.shared
                .wholeBufferEnglish("wifi"), "WiFi")
    }

    func testWholeBufferEnglish_commonSetWord_admittedAsTyped() {
        // Words the list lacks stay admitted via
        // the common set (no per-word additions).
        XCTAssertEqual(
            EnglishWordList.shared
                .wholeBufferEnglish("iphone"), "iphone")
        XCTAssertEqual(
            EnglishWordList.shared
                .wholeBufferEnglish("ok"), "ok")
    }

    func testWholeBufferEnglish_repeatedWord_admitted() {
        XCTAssertEqual(
            EnglishWordList.shared
                .wholeBufferEnglish("okok"), "okok")
        XCTAssertNil(
            EnglishWordList.shared
                .wholeBufferEnglish("nihknihk"))
    }

    func testWholeBufferEnglish_nonWord_rejected() {
        // A shuangpin code that is not an English
        // word must not gain a raw candidate.
        XCTAssertNil(
            EnglishWordList.shared
                .wholeBufferEnglish("nihk"))
    }

    // MARK: 双拼解码 (需求 2, 设计 1/2; parity 抽样)

    func testDecode_knownCodes_pinyinAndBoundaries() {
        XCTAssertEqual(
            PinyinDisplay.decode("nihk").pinyin, "nihao")
        XCTAssertEqual(
            PinyinDisplay.decode("veuiua").pinyin,
            "zheshisha")
        XCTAssertEqual(
            PinyinDisplay.decode("ufme").pinyin, "shenme")
        // 2026-12-17 womldmnl: natural code l=ai,
        // k=ao (dict codes ml=买 nl=奶 nk=脑 dm=电);
        // nl decoding to nai is correct (我买点奶);
        // 我买电脑 on device was correction overreach.
        XCTAssertEqual(
            PinyinDisplay.decode("womldmnl").pinyin,
            "womaidiannai")
        XCTAssertEqual(
            PinyinDisplay.decode("womldmnk").pinyin,
            "womaidiannao")
        // W dual mapping ia/ua (2026-12-17 lw
        // decoded lua, 俩 unreachable): ia branch
        // initials jqxld, ua elsewhere; yo likewise.
        XCTAssertEqual(
            PinyinDisplay.decode("lw").pinyin, "lia")
        XCTAssertEqual(
            PinyinDisplay.decode("dw").pinyin, "dia")
        XCTAssertEqual(
            PinyinDisplay.decode("gw").pinyin, "gua")
        XCTAssertEqual(
            PinyinDisplay.decode("yo").pinyin, "yo")
        let decoded = PinyinDisplay.decode("nihk")
        XCTAssertEqual(
            decoded.boundaries.map { $0.0 }, [0, 2, 5])
        XCTAssertEqual(
            decoded.boundaries.map { $0.1 }, [0, 2, 4])
    }

    func testDecode_danglingInitial_keptAsLetters() {
        XCTAssertEqual(
            PinyinDisplay.decode("nih").pinyin, "nih")
        XCTAssertEqual(
            PinyinDisplay.preview(for: "nihk"), "ni hao")
    }

    // MARK: 长串边界 (需求 6.5, 设计 6; pack 溢出类)

    func testSyllablePack_spanGuard_rejectsLongSpans() {
        XCTAssertTrue(SyllablePack.isValidSpan(
            pos: 0, length: 6, count: 20))
        XCTAssertFalse(SyllablePack.isValidSpan(
            pos: 0, length: 7, count: 20))
        XCTAssertFalse(SyllablePack.isValidSpan(
            pos: 0, length: 14, count: 20))
        XCTAssertFalse(SyllablePack.isValidSpan(
            pos: 18, length: 6, count: 20))
        XCTAssertFalse(SyllablePack.isValidSpan(
            pos: 0, length: 0, count: 20))
    }

    func testSyllablePack_pack_distinctAndPrefixStable() {
        XCTAssertNotEqual(
            SyllablePack.pack(Array("zhuang")),
            SyllablePack.pack(Array("zhuagn")))
        XCTAssertEqual(
            SyllablePack.pack(Array("nihao"), 0, 2),
            SyllablePack.pack(Array("ni")))
    }

    // MARK: 冷启预热门控 (需求 5.4, 设计 7)

    func testPrewarmGate_substrateBuilding_waits() {
        XCTAssertEqual(
            PrewarmGate.decision(
                substrateReady: false, attempt: 0),
            .wait)
    }

    func testPrewarmGate_substrateReady_loads() {
        XCTAssertEqual(
            PrewarmGate.decision(
                substrateReady: true, attempt: 0),
            .load)
    }

    func testPrewarmGate_attemptCapReached_loadsAnyway() {
        // A wedged substrate cannot defer the model
        // forever.
        XCTAssertEqual(
            PrewarmGate.decision(
                substrateReady: false,
                attempt: PrewarmGate.maxAttempts),
            .load)
    }

    // MARK: 缓存回收机制 (需求 5.3/5.8, 设计 5, D5)

    func testHalfEvictingCache_overLimit_evictsOldestHalf() {
        var cache = HalfEvictingCache<String, Int>(
            limit: 4, byteLimit: 1_000_000,
            keyCost: { _ in 0 })
        for i in 0..<4 { cache["k\(i)"] = i }
        cache["k4"] = 4
        XCTAssertLessThanOrEqual(cache.count, 4)
        XCTAssertNil(cache["k0"])
        XCTAssertEqual(cache["k4"], 4)
    }

    func testHalfEvictingCache_trimHalf_dropsOldestHalf() {
        var cache = HalfEvictingCache<String, Int>(
            limit: 100, byteLimit: 1_000_000,
            keyCost: { _ in 0 })
        for i in 0..<20 { cache["k\(i)"] = i }
        cache.trimHalf()
        XCTAssertEqual(cache.count, 10)
        for i in 0..<10 {
            XCTAssertNil(cache["k\(i)"])
            XCTAssertEqual(cache["k\(i + 10)"], i + 10)
        }
        // Second trim halves again (offset order).
        cache.trimHalf()
        XCTAssertEqual(cache.count, 5)
        XCTAssertNil(cache["k14"])
        XCTAssertEqual(cache["k19"], 19)
    }

    func testHalfEvictingCache_byteLimit_evictsOldest() {
        var cache = HalfEvictingCache<String, Int>(
            limit: 100, byteLimit: 100,
            keyCost: { _ in 0 },
            costOf: { _ in 30 })
        for i in 0..<10 { cache["k\(i)"] = i }
        XCTAssertLessThanOrEqual(cache.totalCost, 100)
        XCTAssertNil(cache["k0"])
        XCTAssertEqual(cache["k9"], 9)
    }

    func testHalfEvictingCache_touch_protectsFromEviction() {
        var cache = HalfEvictingCache<String, Int>(
            limit: 8, byteLimit: 1_000_000,
            keyCost: { _ in 0 })
        for i in 0..<8 { cache["k\(i)"] = i }
        // k0 is past the half-window stamp guard, so
        // touch re-stamps it newest; the overflow
        // eviction then drops k1-k4, not k0.
        cache.touch("k0")
        cache["k8"] = 8
        XCTAssertEqual(cache["k0"], 0)
        XCTAssertNil(cache["k1"])
        XCTAssertEqual(cache["k8"], 8)
    }

    func testHalfEvictingCache_longRun_staysBounded() {
        // Offset eviction over many cycles: count and
        // cost stay bounded, newest always present.
        var cache = HalfEvictingCache<String, Int>(
            limit: 64, byteLimit: 1_000_000,
            keyCost: { _ in 0 })
        for i in 0..<5000 {
            cache["k\(i % 200)"] = i
            if i % 500 == 499 { cache.trimHalf() }
        }
        XCTAssertLessThanOrEqual(cache.count, 64)
        XCTAssertEqual(cache["k\(4999 % 200)"], 4999)
    }

    func testHalfEvictingCache_removeAll_emptiesAndZeroesCost() {
        var cache = HalfEvictingCache<String, Int>(
            limit: 8, byteLimit: 1_000_000,
            keyCost: { _ in 0 })
        cache["a"] = 1
        cache["b"] = 2
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(cache.totalCost, 0)
    }

    func testCacheRegistry_clearGroup_onlyGroupedEntriesCleared() {
        // One reclaim list, subset clears by group
        // (开发 5.1 机制层; leaves image cache rides
        // the trim group the same way).
        let registry = CacheRegistry()
        var trimCleared = false
        var otherCleared = false
        registry.register(
            "trimCache", groups: ["trim"],
            clear: { trimCleared = true },
            stats: { (1, 0) })
        registry.register(
            "otherCache",
            clear: { otherCleared = true },
            stats: { (1, 0) })
        registry.clear(group: "trim")
        XCTAssertTrue(trimCleared)
        XCTAssertFalse(otherCleared)
    }

    func testCacheRegistry_reregisterSameName_replacesEntry() {
        let registry = CacheRegistry()
        var clears = 0
        registry.register(
            "cache", clear: { clears += 1 },
            stats: { (1, 0) })
        registry.register(
            "cache", clear: { clears += 10 },
            stats: { (1, 0) })
        registry.clearAll()
        XCTAssertEqual(clears, 10)
    }

    // MARK: 背景图删除释放 (需求 4/5.5, 设计 5, D3)

    func testKeyboardBackground_clear_idempotentAndFileGone() {
        // Assertable part only: clear() leaves no
        // file behind and is safe to repeat; layer
        // teardown / arena return need device logs.
        KeyboardBackground.clear()
        XCTAssertFalse(KeyboardBackground.exists)
        KeyboardBackground.clear()
        XCTAssertFalse(KeyboardBackground.exists)
    }
}
