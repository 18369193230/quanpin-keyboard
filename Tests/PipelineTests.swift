import XCTest
@testable import Shuangpin

/// CandidatePipeline (框架补强 4): final order has
/// one owner; finalize is stable inside tiers.
final class PipelineTests: XCTestCase {
    private func cand(_ t: String, _ c: Int) -> Candidate {
        Candidate(text: t, consumed: c, score: 4000)
    }

    func testRerankHead_upstreamOrderPrefix() {
        // Upstream-original engine (2026-12-27):
        // head is the plain upstream-order prefix,
        // no lane reservation.
        let list: [Candidate] = (0..<24).map {
            Candidate(text: "正\($0)", consumed: 4,
                      logScore: -9, source: .engineExact)
        }
        let head = CandidatePipeline.rerankHead(list)
        XCTAssertEqual(head.map(\.text),
                       (0..<16).map { "正\($0)" })
        // Short lists pass through untouched.
        XCTAssertEqual(CandidatePipeline.rerankHead(
            Array(list.prefix(5))).count, 5)
    }

    func testTxir_exactSentence_notBuriedByWords() {
        // txir (tie chuan): no exact tie-chuan word
        // exists; near words score ti xuan -16.5 /
        // tong chuan -16.8 / tiao chuan -17.1 /
        // tie chuang -18.5 (wanxiang dict weights).
        // The exact sentence (tie+chuan) poet
        // weight is -46.2 with grammar inert,
        // exported normalised (-46.2 + 10*2)/2 =
        // -13.1 (candidate_query SentenceExportScore,
        // wanxiang collocation constant). Guard: on
        // that exported scale the rerank blend keeps
        // the exact sentence head even when the
        // model prefers another word by 3 nats; raw
        // poet weight would bury it ~29 nats under.
        let sentence = Candidate(
            text: "铁船", consumed: 4, logScore: -13.10,
            source: .engineSentence)
        let others = [
            Candidate(text: "体癣", consumed: 4,
                      logScore: -16.53,
                      source: .engineExact),
            Candidate(text: "同传", consumed: 4,
                      logScore: -16.81,
                      source: .engineExact),
            Candidate(text: "条船", consumed: 4,
                      logScore: -17.10,
                      source: .engineExact),
            Candidate(text: "铁窗", consumed: 4,
                      logScore: -18.53,
                      source: .engineExact),
        ]
        let list = [sentence] + others
        XCTAssertEqual(
            CandidatePipeline.finalize(
                list, bufferCount: 4).first?.text,
            "铁船")
        func blend(_ cand: Candidate,
                   _ logp: Double) -> Double {
            CandidatePipeline.rerankBlend(
                engineScore: cand.score, logp: logp,
                groupMedian: -10, boost: 0,
                groupMeanBoost: 0)
        }
        for other in others {
            XCTAssertGreaterThan(
                blend(sentence, -10),
                blend(other, -7),
                "\(other.text) buried exact sentence")
        }
    }

    func testPairedSymbol_textAfterCursor_noCompletion() {
        // Cursor mid-sentence: only the typed symbol.
        XCTAssertFalse(CandidatePipeline
            .shouldCompletePair(contextAfterInput: "字"))
        XCTAssertFalse(CandidatePipeline
            .shouldCompletePair(contextAfterInput: "abc"))
        XCTAssertFalse(CandidatePipeline
            .shouldCompletePair(contextAfterInput: "）"))
        // End of text / whitespace after: complete.
        XCTAssertTrue(CandidatePipeline
            .shouldCompletePair(contextAfterInput: nil))
        XCTAssertTrue(CandidatePipeline
            .shouldCompletePair(contextAfterInput: ""))
        XCTAssertTrue(CandidatePipeline
            .shouldCompletePair(contextAfterInput: " 字"))
        XCTAssertTrue(CandidatePipeline
            .shouldCompletePair(contextAfterInput: "\n字"))
    }

    func testPipeline_mixedLanes_invariantAndStable() {
        // Engine whole word, singles, beam whole word,
        // English full, partial prefix: full tier keeps
        // lane order, partials keep theirs.
        let list = [cand("开门", 4), cand("开", 2),
                    cand("凯", 2), cand("开们", 4),
                    cand("kmen", 4), cand("开门大", 6)]
        let out = CandidatePipeline.finalize(
            list, bufferCount: 4)
        XCTAssertEqual(out.map(\.text),
                       ["开门", "开们", "kmen",
                        "开", "凯", "开门大"])
        XCTAssertTrue(CandidatePipeline.invariantHolds(
            out, bufferCount: 4))
    }

    func testCloudLookup_extensionSurvives() {
        // Buffer only extends the in-flight snapshot:
        // the lookup must not be cancelled by the
        // next keystroke (2026-12-18 log: 8 of 13
        // requests cancelled, cloudMerged=0).
        XCTAssertTrue(CandidatePipeline
            .cloudLookupSurvives(
                inFlight: "xnzl", inFlightQuanpin: false,
                snapshot: "xnzlbuxy", quanpin: false))
        XCTAssertTrue(CandidatePipeline
            .cloudLookupSurvives(
                inFlight: "xnzl", inFlightQuanpin: false,
                snapshot: "xnzl", quanpin: false))
    }

    func testCloudLookup_divergentOrModeSwitch_cancels() {
        XCTAssertFalse(CandidatePipeline
            .cloudLookupSurvives(
                inFlight: "xnzl", inFlightQuanpin: false,
                snapshot: "xnz", quanpin: false))
        XCTAssertFalse(CandidatePipeline
            .cloudLookupSurvives(
                inFlight: "xnzl", inFlightQuanpin: false,
                snapshot: "buxy", quanpin: false))
        XCTAssertFalse(CandidatePipeline
            .cloudLookupSurvives(
                inFlight: "xnzl", inFlightQuanpin: false,
                snapshot: "xnzlbuxy", quanpin: true))
        XCTAssertFalse(CandidatePipeline
            .cloudLookupSurvives(
                inFlight: nil, inFlightQuanpin: false,
                snapshot: "xnzl", quanpin: false))
    }

    func testFinalize_cloudPartial_besideLocalFull_sinks() {
        // Cloud partial follows local partial
        // discipline (2026-12-19 audit: half-coverage
        // cloud exempt from sinking sat in head slots
        // over full readings). Beside local full
        // rows it sinks to the partial tier, kept in
        // the list, never deleted.
        var cloud = cand("试师", 4)
        cloud.source = .cloudDict
        let list = [cand("实施侵害", 7), cloud,
                    cand("事实亲和", 7), cand("事", 2)]
        let out = CandidatePipeline.finalize(
            list, bufferCount: 7)
        XCTAssertEqual(out.map(\.text),
                       ["实施侵害", "事实亲和",
                        "试师", "事"])
        XCTAssertTrue(CandidatePipeline.invariantHolds(
            out, bufferCount: 7))
    }

    func testFinalize_cloudPartial_coverageGap_keepsHead() {
        // Root cure: cloud partial is partial like
        // every source; stable order inside tier.
        var cloud = cand("试师", 4)
        cloud.source = .cloudDict
        let list = [cand("实", 2), cloud,
                    cand("事", 2)]
        let out = CandidatePipeline.finalize(
            list, bufferCount: 7)
        XCTAssertEqual(out.map(\.text),
                       ["实", "试师", "事"])
        XCTAssertTrue(CandidatePipeline.invariantHolds(
            out, bufferCount: 7))
    }

    func testRerankBlend_oneScaleBoundedLogp() {
        // One weight every lane; outlier clipped at
        // median-6; contrastive learning term.
        let clipped = CandidatePipeline.rerankBlend(
            engineScore: 5000, logp: -40,
            groupMedian: -10,
            boost: 0, groupMeanBoost: 0)
        XCTAssertEqual(clipped, 5000 - 16 * 200)
        let learned = CandidatePipeline.rerankBlend(
            engineScore: 5000 + 779, logp: nil,
            groupMedian: 0,
            boost: 779, groupMeanBoost: 779)
        // Net learn alpha*(L-mean)=0 at the mean.
        XCTAssertEqual(learned, 5000)
    }

    func testCloudConfirmed_duplicateLocalWord_marked() {
        // Cloud returns the local top word: marker
        // only, same text+consumed required.
        let list = [cand("省市县", 6), cand("省市先", 6),
                    cand("省市", 4)]
        var dup = cand("省市县", 6)
        dup.source = .cloudDict
        var wrongConsumed = cand("省市", 6)
        wrongConsumed.source = .cloudDict
        let idx = CandidatePipeline
            .cloudConfirmedIndices(
                list: list,
                cloudWords: [dup, wrongConsumed])
        XCTAssertEqual(idx, [0])
    }

    // Cloud gate: one local-evidence definition.
    // Floor junk entered legally beside a local
    // correction or partial word because the gate
    // recognised only exact/sentence full coverage
    // and same-span exact/learned.
    private func gateCand(
        _ t: String, _ c: Int,
        _ source: Candidate.Source,
        floor: Bool = false
    ) -> Candidate {
        Candidate(text: t, consumed: c, score: 4000,
                  source: source, lowEvidence: floor)
    }

    private func blocked(
        _ cloud: Candidate, _ local: [Candidate],
        _ bufferCount: Int
    ) -> Bool {
        CandidatePipeline.cloudBlockedByLocalEvidence(
            cloud: cloud, local: local,
            bufferCount: bufferCount)
    }

    func testCloudGate_floor_besideLocalFull_blocked() {
        // Quanpin shape: buffer 8, local 花木兰
        // full, cloud floor 花木蓝 same span.
        let floor = gateCand("花木蓝", 8, .cloudDict,
                             floor: true)
        XCTAssertTrue(blocked(
            floor,
            [gateCand("花木兰", 8, .engineExact)],
            8))
        // Shuangpin shape: buffer 6, same relation;
        // the merge (and gate) is shared by modes.
        XCTAssertTrue(blocked(
            gateCand("花慕岚", 6, .cloudDict,
                     floor: true),
            [gateCand("花木兰", 6, .engineExact)],
            6))
        // Local full also blocks a floor word at a
        // shorter span (segment-query prefix).
        XCTAssertTrue(blocked(
            gateCand("花木", 5, .cloudDict, floor: true),
            [gateCand("花木兰", 8, .engineExact)],
            8))
    }

    func testCloudGate_floor_besidePartialWord_blocked() {
        // Local partial word, floor word full: the
        // old gate let it in and finalize's full
        // tier lifted it over the partial word.
        let floorFull = gateCand("花木蓝啊", 10,
                                 .cloudDict, floor: true)
        XCTAssertTrue(blocked(
            floorFull,
            [gateCand("花木兰", 8, .engineExact)], 10))
        // Partial local word, floor partial at a
        // different span: still local evidence.
        XCTAssertTrue(blocked(
            gateCand("花木", 5, .cloudDict, floor: true),
            [gateCand("花木兰", 8, .engineExact)],
            10))
        // Partial sentence/learned words count too.
        XCTAssertTrue(blocked(
            floorFull,
            [gateCand("花木兰", 8, .engineSentence)], 10))
        XCTAssertTrue(blocked(
            floorFull,
            [gateCand("花木兰", 8, .learnedPhrase)],
            10))
    }

    func testCloudGate_floor_genuineLocalGap_allowed() {
        // Only partial singles locally: no word at
        // any span is the gap floor words may fill.
        // The raw-buffer English fallback (full
        // coverage, present exactly when the engine
        // has no reading) and calculator rows are
        // not word evidence and must not close it.
        let floor = gateCand("花木蓝", 8, .cloudDict,
                             floor: true)
        XCTAssertFalse(blocked(
            floor,
            [gateCand("花", 3, .engineExact),
             gateCand("华", 3, .engineExact),
             gateCand("huamulan", 8, .english,
                      floor: true),
             gateCand("8", 8, .calculator)],
            8))
        XCTAssertFalse(blocked(floor, [], 8))
    }

    func testCloudGate_floor_besideFullSingle_blocked() {
        // Preserves the old exact-full floor block,
        // now for every evidence source: a full-
        // coverage single is a local reading.
        XCTAssertTrue(blocked(
            gateCand("花木", 2, .cloudDict, floor: true),
            [gateCand("花", 3, .engineExact)], 3))
        XCTAssertTrue(blocked(
            gateCand("花木", 2, .cloudDict, floor: true),
            [gateCand("花", 3, .engineSentence)], 3))
    }

    func testCloudGate_strongCloud_unchangedTiers() {
        // Non-floor cloud: same-span exact/sentence/
        // learned still blocks (unchanged)...
        let strong = gateCand("花木蓝", 8, .cloudDict)
        for source in [Candidate.Source.engineExact,
                       .engineSentence, .learnedPhrase] {
            XCTAssertTrue(blocked(
                strong,
                [gateCand("花木兰", 8, source)], 8))
        }
        // ...and a partial word at another span
        // does not block it either: tightening the
        // floor gate must not make yellow cloud
        // disappear.
        XCTAssertFalse(blocked(
            gateCand("花木蓝啊", 10, .cloudDict),
            [gateCand("花木兰", 8, .engineExact)], 10))
    }

    func testPipeline_alreadyOrdered_unchanged() {
        let list = [cand("什么", 4), cand("甚么", 4),
                    cand("神", 2)]
        XCTAssertEqual(
            CandidatePipeline.finalize(
                list, bufferCount: 4).map(\.text),
            ["什么", "甚么", "神"])
    }

    func testFullwidthTitleWidth_cjk_derivesOneEmPerScalar() {
        XCTAssertEqual(
            CandidatePipeline.fullwidthTitleWidth(
                "李白", fontSize: 20), 40)
        XCTAssertEqual(
            CandidatePipeline.fullwidthTitleWidth(
                "上京广场。", fontSize: 20), 100)
        // The 1em claim against real measurement, both
        // strip weights, sample across the whitelist.
        // Measured advance is ~19.5pt/scalar (李白
        // measures 39), so derivation is a safe upper
        // bound within 1pt per scalar, never narrower
        // than the real title.
        for weight in [UIFont.Weight.regular, .semibold] {
            let font = UIFont.systemFont(
                ofSize: 20, weight: weight)
            for title in ["李白", "龘", "ＡＢ", "、"] {
                let measured = ceil(
                    (title as NSString).size(
                        withAttributes: [.font: font]).width)
                let derived = CandidatePipeline
                    .fullwidthTitleWidth(
                        title, fontSize: 20) ?? 0
                XCTAssertGreaterThanOrEqual(
                    derived, Double(measured), title)
                XCTAssertLessThanOrEqual(
                    derived - Double(measured),
                    Double(title.count), title)
            }
        }
    }

    func testFullwidthTitleWidth_mixedOrAscii_fallsBack() {
        XCTAssertNil(CandidatePipeline
            .fullwidthTitleWidth("hello", fontSize: 20))
        XCTAssertNil(CandidatePipeline
            .fullwidthTitleWidth("神像LCD", fontSize: 20))
        XCTAssertNil(CandidatePipeline
            .fullwidthTitleWidth("", fontSize: 20))
        XCTAssertNil(CandidatePipeline
            .fullwidthTitleWidth("℃", fontSize: 20))
    }

    func testExpandGridPlacements_greedyWrap_packsRows() {
        // 100+100 fits 250, third wraps to row 2
        // (50pt cell + 0.5 separator pitch).
        let layout = CandidatePipeline
            .expandGridPlacements(
                cellWidths: [100, 100, 100, 52],
                gridWidth: 250)
        XCTAssertEqual(layout.placements.map(\.x),
                       [0, 100, 0, 100])
        XCTAssertEqual(layout.placements.map(\.y),
                       [0, 0, 50.5, 50.5])
        XCTAssertEqual(layout.endX, 152)
        XCTAssertEqual(layout.endY, 50.5)
        // Exact fit does not wrap; a full-width cell
        // after a partial row wraps and sits alone.
        let exact = CandidatePipeline
            .expandGridPlacements(
                cellWidths: [125, 125, 250],
                gridWidth: 250)
        XCTAssertEqual(exact.placements.map(\.y),
                       [0, 0, 50.5])
        // Chunk carry: startX/startY continue the
        // row the previous chunk ended in.
        let carried = CandidatePipeline
            .expandGridPlacements(
                cellWidths: [100], gridWidth: 250,
                startX: layout.endX,
                startY: layout.endY)
        XCTAssertEqual(carried.placements.first?.x, 0)
        XCTAssertEqual(carried.placements.first?.y, 101)
        XCTAssertTrue(CandidatePipeline
            .expandGridPlacements(
                cellWidths: [], gridWidth: 250)
            .placements.isEmpty)
        // Chunked materialisation must pack exactly
        // like one pass: 52pt single-char cells on a
        // 364pt grid are 7 per row, so a 30-cell chunk
        // ends 2 cells into a row and the next chunk
        // continues that row instead of breaking it
        // (2026-12-22 shi expand screenshot).
        let widths = [Double](repeating: 52, count: 65)
        let whole = CandidatePipeline
            .expandGridPlacements(
                cellWidths: widths, gridWidth: 364)
        var chunked: [(x: Double, y: Double)] = []
        var carryX = 0.0
        var carryY = 0.0
        for start in stride(from: 0, to: widths.count,
                            by: 30) {
            let part = CandidatePipeline
                .expandGridPlacements(
                    cellWidths: Array(
                        widths[start..<min(
                            start + 30, widths.count)]),
                    gridWidth: 364,
                    startX: carryX, startY: carryY)
            chunked += part.placements
            carryX = part.endX
            carryY = part.endY
        }
        XCTAssertEqual(chunked.map(\.x),
                       whole.placements.map(\.x))
        XCTAssertEqual(chunked.map(\.y),
                       whole.placements.map(\.y))
    }

    func testPhrasePin_shorterThanSyllables_rejected() {
        // Single char under a 3-syllable code is a
        // partial pick, never a full-coverage pin.
        XCTAssertFalse(CandidatePipeline.phrasePinAllowed(
            text: "看", syllableCount: 3))
        XCTAssertTrue(CandidatePipeline.phrasePinAllowed(
            text: "李白", syllableCount: 2))
        XCTAssertTrue(CandidatePipeline.phrasePinAllowed(
            text: "看", syllableCount: 1))
        // Symbol pick under its multi-syllable name.
        XCTAssertTrue(CandidatePipeline.phrasePinAllowed(
            text: "℃", syllableCount: 3))
    }

    // Rerank KV-prefix reuse boundaries.
    func testPrefillReuse_boundaries() {
        func reuse(_ cached: [Int32],
                   _ prefill: [Int32],
                   _ maxSuffix: Int) -> [Int]? {
            CandidatePipeline.prefillReuse(
                cached: cached, prefill: prefill,
                maxSuffix: maxSuffix)
                .map { [$0.prefixLength, $0.absorb] }
        }
        // Equal and shrink.
        XCTAssertEqual(reuse([1, 2, 3, 4],
                             [1, 2, 3, 4], 8), [4, 0])
        XCTAssertEqual(reuse([1, 2, 3, 4],
                             [1, 2], 8), [2, 0])
        // Absorb: d=3, d+maxSuffix=8 fits, 9 not.
        XCTAssertEqual(reuse([1, 2],
                             [1, 2, 3, 4, 5], 5), [2, 3])
        XCTAssertNil(reuse([1, 2], [1, 2, 3, 4, 5], 6))
        // Divergence and truncation sliding.
        XCTAssertNil(reuse([1, 2, 3], [1, 9], 4))
        XCTAssertNil(reuse([1, 2], [1, 9, 3], 4))
        XCTAssertNil(reuse([1, 2, 3, 4],
                           [1, 3, 4, 5, 6], 2))
    }

    func testRerankDelay_fairTier_noDebounce_rateStillCapped() {
        // Fair: immediate once the 800ms interval has
        // passed, never sooner (heat cap intact).
        XCTAssertEqual(CandidatePipeline.rerankTriggerDelay(
            heatTier: 1, sinceLast: 5), 0, accuracy: 0.001)
        XCTAssertEqual(CandidatePipeline.rerankTriggerDelay(
            heatTier: 1, sinceLast: 0.3), 0.5, accuracy: 0.001)
        // Nominal: always immediate. Serious: both brakes.
        XCTAssertEqual(CandidatePipeline.rerankTriggerDelay(
            heatTier: 0, sinceLast: 0), 0, accuracy: 0.001)
        XCTAssertEqual(CandidatePipeline.rerankTriggerDelay(
            heatTier: 2, sinceLast: 5), 0.25, accuracy: 0.001)
        XCTAssertEqual(CandidatePipeline.rerankTriggerDelay(
            heatTier: 2, sinceLast: 0), 2.0, accuracy: 0.001)
    }

}

extension PipelineTests {
    func testLearnNetAfterCap_capEatsLearningFirst() {
        XCTAssertEqual(CandidatePipeline
            .learnNetAfterCap(
                learn: 779, preCap: 6000,
                postCap: 6000), 779)
        XCTAssertEqual(CandidatePipeline
            .learnNetAfterCap(
                learn: 779, preCap: 6000,
                postCap: 5600), 379)
        XCTAssertEqual(CandidatePipeline
            .learnNetAfterCap(
                learn: 438, preCap: 6000,
                postCap: 5000), 0)
    }

    func testPinnedTexts_uniqueHeadOrder() {
        var a = cand("甲", 2); a.learnPinned = true
        var dup = cand("甲", 4); dup.learnPinned = true
        let plain = cand("乙", 2)
        var b = cand("丙", 2); b.learnPinned = true
        XCTAssertEqual(CandidatePipeline
            .pinnedTexts([a, plain, dup, b]),
            ["甲", "丙"])
        // Default identity: unpriced lanes pin never
        // and carry no learning into rerank.
        XCTAssertEqual(plain.learnInScore, 0)
        XCTAssertFalse(plain.learnPinned)
    }

    func testRerankBlend_contrastiveLearn() {
        // Above-mean learning keeps alpha of the
        // excess; group level never lifts.
        let above = CandidatePipeline.rerankBlend(
            engineScore: 5000 + 779, logp: nil,
            groupMedian: 0,
            boost: 779, groupMeanBoost: 0)
        XCTAssertEqual(above, 5000 + 389.5)
    }
}

extension PipelineTests {
    func testCloudRerank_pinAndLongSentence_notPromoted() {
        var pin = cand("我的词", 8); pin.learnPinned = true
        let list = [pin, cand("大铁筷子", 8), cand("大铁块子", 8),
                    cand("这是一个很长的句子候选啊", 8)]
        let out = CandidatePipeline.cloudReranked(
            list, order: [3, 2, 1, 0])
        XCTAssertEqual(out[0].text, "我的词")
        XCTAssertEqual(out[1].text, "大铁块子")
        XCTAssertEqual(out.last?.text, "这是一个很长的句子候选啊")
    }
    func testPrompt_baselineKept_supplementAppended() {
        let p = LLMClient.prompt(
            custom: "偏爱口语", fallback: "基准角色",
            guardrail: "只输出数组")
        XCTAssertTrue(p.hasPrefix("基准角色"))
        XCTAssertTrue(p.contains("偏爱口语"))
        XCTAssertTrue(p.hasSuffix("只输出数组"))
        let q = LLMClient.prompt(
            custom: "基准角色", fallback: "基准角色",
            guardrail: "只输出数组")
        XCTAssertEqual(q, "基准角色\n只输出数组")
    }
    func testParseIndices_dedupAndBounds() {
        XCTAssertEqual(
            LLMClient.parseIndices("[2,0,2,9]", count: 3),
            [2, 0])
    }
}
