import XCTest
@testable import Shuangpin

/// CandidatePipeline (框架补强 4): final order has
/// one owner; finalize is stable inside tiers.
final class PipelineTests: XCTestCase {
    private func cand(_ t: String, _ c: Int) -> Candidate {
        Candidate(text: t, consumed: c, score: 4000)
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

    func testCloudGate_floorBesideLocalFull_blocked() {
        // Long-tail floor homophone beside a strong
        // local full-coverage word: no slot.
        XCTAssertFalse(CandidatePipeline
            .cloudWordPassesGate(
                score: 3800, lowEvidence: true,
                consumed: 4, bufferCount: 6,
                localExactBest: nil,
                localFullBest: 3400))
    }

    func testCloudGate_floorInCoverageGap_passes() {
        XCTAssertTrue(CandidatePipeline
            .cloudWordPassesGate(
                score: 3800, lowEvidence: true,
                consumed: 4, bufferCount: 6,
                localExactBest: nil,
                localFullBest: nil))
    }

    func testCloudGate_strongWord_passes() {
        XCTAssertTrue(CandidatePipeline
            .cloudWordPassesGate(
                score: 4600, lowEvidence: false,
                consumed: 4, bufferCount: 4,
                localExactBest: 5633,
                localFullBest: 5633))
    }

    func testCloudInsert_strongCloudBesideLocalExact_headNotTop() {
        // Uncalibrated cloud score (5911) above the
        // local exact top word (5633): visible at
        // index 1, never displaces the exact word.
        XCTAssertEqual(CandidatePipeline
            .cloudInsertIndex(
                bestConsumed: 4, bestScore: 5911,
                bufferCount: 4, listCount: 20,
                topIsExactFull: true, topScore: 5633), 1)
    }

    func testCloudInsert_strongCloudInCoverageGap_top() {
        // No local exact word on top: a strong
        // full-coverage cloud word earns index 0.
        XCTAssertEqual(CandidatePipeline
            .cloudInsertIndex(
                bestConsumed: 4, bestScore: 5911,
                bufferCount: 4, listCount: 20,
                topIsExactFull: false, topScore: 4000), 0)
    }

    func testCloudInsert_partialCloud_belowFullLocal() {
        XCTAssertEqual(CandidatePipeline
            .cloudInsertIndex(
                bestConsumed: 4, bestScore: 5911,
                bufferCount: 8, listCount: 20,
                topIsExactFull: false, topScore: 4000), 1)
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
        // No local full-coverage row: the gated
        // cloud segment word is the coverage-gap
        // reading and keeps its head slot (yellow
        // visibility rides the gap).
        var cloud = cand("试师", 4)
        cloud.source = .cloudDict
        let list = [cand("实", 2), cloud,
                    cand("事", 2)]
        let out = CandidatePipeline.finalize(
            list, bufferCount: 7)
        XCTAssertEqual(out.map(\.text),
                       ["试师", "实", "事"])
        XCTAssertTrue(CandidatePipeline.invariantHolds(
            out, bufferCount: 7))
    }

    func testFlipGate_nearTieShortContext_blocked() {
        // Head-slot garbage shape: challenger behind
        // on engine score, small blend margin, 1-nat
        // model lead at short context.
        XCTAssertFalse(CandidatePipeline.flipAllowed(
            contextCount: 2, engineGap: 800,
            blendMargin: 200, modelLead: 1.0,
            challengerLowEvidence: false,
            challengerWordCount: 2,
            incumbentWordCount: 2))
    }

    func testFlipGate_clearVerdict_passes() {
        XCTAssertTrue(CandidatePipeline.flipAllowed(
            contextCount: 8, engineGap: 100,
            blendMargin: 900, modelLead: 4.0,
            challengerLowEvidence: false,
            challengerWordCount: 2,
            incumbentWordCount: 2))
    }

    func testFlipGate_clauseSmallMargin_blocked() {
        XCTAssertFalse(CandidatePipeline.flipAllowed(
            contextCount: 10, engineGap: 0,
            blendMargin: 100, modelLead: 2.0,
            challengerLowEvidence: false,
            challengerWordCount: 2,
            incumbentWordCount: 2))
    }

    func testFlipGate_lowEvidence_needsMore() {
        // Same numbers pass for an evidenced
        // challenger, fail for a neutral-floor one.
        XCTAssertTrue(CandidatePipeline.flipAllowed(
            contextCount: 8, engineGap: 0,
            blendMargin: 400, modelLead: 2.0,
            challengerLowEvidence: false,
            challengerWordCount: 2,
            incumbentWordCount: 2))
        XCTAssertFalse(CandidatePipeline.flipAllowed(
            contextCount: 8, engineGap: 0,
            blendMargin: 400, modelLead: 2.0,
            challengerLowEvidence: true,
            challengerWordCount: 2,
            incumbentWordCount: 2))
    }

    func testFlipGate_longerChallenger_needsMore() {
        XCTAssertFalse(CandidatePipeline.flipAllowed(
            contextCount: 8, engineGap: 0,
            blendMargin: 200, modelLead: 2.0,
            challengerLowEvidence: false,
            challengerWordCount: 5,
            incumbentWordCount: 2))
    }

    func testFlipGate_gramOnly_marginDecides() {
        XCTAssertTrue(CandidatePipeline.flipAllowed(
            contextCount: 8, engineGap: 0,
            blendMargin: 400, modelLead: nil,
            challengerLowEvidence: false,
            challengerWordCount: 2,
            incumbentWordCount: 2))
        XCTAssertFalse(CandidatePipeline.flipAllowed(
            contextCount: 8, engineGap: 0,
            blendMargin: 100, modelLead: nil,
            challengerLowEvidence: false,
            challengerWordCount: 2,
            incumbentWordCount: 2))
    }

    func testFlipGate_pinnedIncumbent_needsDecisiveVerdict() {
        // Near challenger that flips an unpinned
        // incumbent cannot displace the user's taught
        // word; a decisive margin + lead still can.
        XCTAssertFalse(CandidatePipeline.flipAllowed(
            contextCount: 8, engineGap: 0,
            blendMargin: 900, modelLead: 4.0,
            challengerLowEvidence: false,
            challengerWordCount: 2,
            incumbentWordCount: 2,
            incumbentPinned: true))
        XCTAssertTrue(CandidatePipeline.flipAllowed(
            contextCount: 8, engineGap: 0,
            blendMargin: 4037, modelLead: 4.26,
            challengerLowEvidence: false,
            challengerWordCount: 3,
            incumbentWordCount: 3,
            incumbentPinned: true))
    }

    func testGatedGroupOrder_blockedChallenger_slotsBehind() {
        // Ranked [2,0,1]: 2 may pass 1 but not the
        // engine leader 0, so it lands behind 0;
        // blocked overtake counted once.
        let result = CandidatePipeline.gatedGroupOrder(
            ranked: [2, 0, 1]) { challenger, incumbent in
            !(challenger == 2 && incumbent == 0)
        }
        XCTAssertEqual(result.order, [0, 2, 1])
        XCTAssertEqual(result.blocked, 1)
        XCTAssertEqual(result.blockedTop1, 1)
    }

    func testGatedGroupOrder_allClear_keepsRanked() {
        let result = CandidatePipeline.gatedGroupOrder(
            ranked: [2, 1, 0]) { _, _ in true }
        XCTAssertEqual(result.order, [2, 1, 0])
        XCTAssertEqual(result.blocked, 0)
    }

    func testMergeCodeCorrections_scoreOrderOnly() {
        // One scale: position follows score for
        // every lane; a correction never jumps a
        // higher-scored beam row by identity, and
        // a higher-scored correction heads it.
        var list = [Candidate(
            text: "阵地有", consumed: 6, score: 4650,
            source: .beamClean)]
        _ = CandidatePipeline.mergeCodeCorrections(
            into: &list, bufferCount: 6, bestExact: 0,
            words: [("本地游", 2902)])
        XCTAssertEqual(list.map(\.text),
                       ["阵地有", "本地游"])
        var near = [Candidate(
            text: "阵地有", consumed: 6, score: 3500,
            source: .beamClean)]
        _ = CandidatePipeline.mergeCodeCorrections(
            into: &near, bufferCount: 6, bestExact: 0,
            words: [("本地游", 3202)])
        XCTAssertEqual(near.map(\.text),
                       ["阵地有", "本地游"])
        var ahead = [Candidate(
            text: "阵地有", consumed: 6, score: 3500,
            source: .beamClean)]
        _ = CandidatePipeline.mergeCodeCorrections(
            into: &ahead, bufferCount: 6, bestExact: 0,
            words: [("本地游", 3602)])
        XCTAssertEqual(ahead.map(\.text),
                       ["本地游", "阵地有"])
    }

    func testMergeCodeCorrections_capAndDedupe() {
        let beam = Candidate(
            text: "代码", consumed: 4, score: 3000,
            source: .beamClean)
        let exact = Candidate(
            text: "太马", consumed: 4, score: 5000,
            source: .exact)
        var list = [exact, beam]
        let result = CandidatePipeline
            .mergeCodeCorrections(
                into: &list, bufferCount: 4,
                bestExact: 5000,
                words: [("代码", 4702), ("太马", 4900)])
        // Correction priced below best exact; the
        // beam duplicate is upgraded away; the exact
        // same-text row is never duplicated.
        XCTAssertEqual(list.map(\.text),
                       ["太马", "代码"])
        XCTAssertLessThan(list[1].score, 5000)
        XCTAssertEqual(result.merged, 1)
        XCTAssertEqual(result.top1, 0)
    }

    func testMergeCodeCorrections_capGradedByMargin() {
        // Barely-stronger correction stays under a
        // weak exact word; a decisive margin crosses
        // it, bounded by the +600 excess cap.
        let exact = Candidate(
            text: "弱词", consumed: 4, score: 4300,
            source: .exact)
        var near = [exact]
        _ = CandidatePipeline.mergeCodeCorrections(
            into: &near, bufferCount: 4, bestExact: 4300,
            words: [("强词", 4450)])
        XCTAssertEqual(near.first?.text, "弱词")
        var far = [exact]
        _ = CandidatePipeline.mergeCodeCorrections(
            into: &far, bufferCount: 4, bestExact: 4300,
            words: [("强词", 5600)])
        XCTAssertEqual(far.first?.text, "强词")
        XCTAssertLessThanOrEqual(far[0].score, 4300 + 400)
    }

    func testRerankBlend_boundedLogpAndExactTerms() {
        // bl口径: outlier logp clipped at median-6,
        // exact lane drops model at empty context,
        // centred extra term at clause context.
        let clipped = CandidatePipeline.rerankBlend(
            engineScore: 5000, logp: -40,
            groupMedian: -10,
            beamPriorFactor: 1, exactLike: false,
            contextCount: 3, exactMeanLogp: -10,
            gramTerm: 0, boost: 0)
        XCTAssertEqual(clipped, 5000 - 16 * 200)
        let noContext = CandidatePipeline.rerankBlend(
            engineScore: 5000, logp: -40,
            groupMedian: -10,
            beamPriorFactor: 1, exactLike: true,
            contextCount: 0, exactMeanLogp: -10,
            gramTerm: 60, boost: 100)
        // Model term dropped; gram and the boost
        // half-discount still apply, as in ordering.
        XCTAssertEqual(noContext, 5010)
        let clause = CandidatePipeline.rerankBlend(
            engineScore: 5000, logp: -9,
            groupMedian: -10,
            beamPriorFactor: 1, exactLike: true,
            contextCount: 8, exactMeanLogp: -11,
            gramTerm: 0, boost: 0)
        XCTAssertEqual(clause,
                       5000 - 9 * 200 + 234 * 2)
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

    func testCloudWord_headSlotByCoverage() {
        // Segment word c4 holds head through buffer 8
        // (half coverage), returns to partial tier
        // beyond it -- reachable, not deleted.
        XCTAssertTrue(CandidatePipeline
            .cloudHoldsHeadSlot(
                consumed: 4, bufferCount: 6))
        XCTAssertTrue(CandidatePipeline
            .cloudHoldsHeadSlot(
                consumed: 4, bufferCount: 8))
        XCTAssertFalse(CandidatePipeline
            .cloudHoldsHeadSlot(
                consumed: 4, bufferCount: 10))
        XCTAssertTrue(CandidatePipeline
            .cloudHoldsHeadSlot(
                consumed: 10, bufferCount: 10))
        // Finalize sinks the typed-past segment word
        // below full-coverage rows, keeps it in list.
        var cloud = cand("式神", 4)
        cloud.source = .cloudDict
        let out = CandidatePipeline.finalize(
            [cand("是什么样子", 10), cloud,
             cand("是什么养子", 10)],
            bufferCount: 10)
        XCTAssertEqual(out.map(\.text),
                       ["是什么样子", "是什么养子",
                        "式神"])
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
    // 1.0.82 identity mechanisms.
    func testCorrectionIntent_typingGuard_illegalOnly() {
        // Illegal segment + mid-word typing: no
        // corrected edges (rows would be discarded
        // by the downstream typo lane unused).
        XCTAssertFalse(CandidatePipeline
            .correctionIntent(
                n: 9, segsEmpty: true, coverage: 8,
                fullExactCoverage: false,
                typingInProgress: { true },
                segProbe: false))
        XCTAssertTrue(CandidatePipeline
            .correctionIntent(
                n: 9, segsEmpty: true, coverage: 8,
                fullExactCoverage: false,
                typingInProgress: { false },
                segProbe: false))
        // Segmentable probe unaffected by typing,
        // and the guard is not even evaluated.
        XCTAssertTrue(CandidatePipeline
            .correctionIntent(
                n: 8, segsEmpty: false, coverage: 8,
                fullExactCoverage: false,
                typingInProgress: {
                    XCTFail("guard evaluated")
                    return true
                },
                segProbe: true))
        // Short / exact-covered / low-coverage: off.
        XCTAssertFalse(CandidatePipeline
            .correctionIntent(
                n: 4, segsEmpty: true, coverage: 4,
                fullExactCoverage: false,
                typingInProgress: { false },
                segProbe: false))
        XCTAssertFalse(CandidatePipeline
            .correctionIntent(
                n: 9, segsEmpty: true, coverage: 8,
                fullExactCoverage: true,
                typingInProgress: { false },
                segProbe: false))
        XCTAssertFalse(CandidatePipeline
            .correctionIntent(
                n: 9, segsEmpty: true, coverage: 4,
                fullExactCoverage: false,
                typingInProgress: { false },
                segProbe: false))
    }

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

    func testRerankBlend_learnInScoreNetDeduction() {
        // e already contains L; blend keeps alpha*L:
        // net learned term is +0.5L, continuous.
        let withLearn = CandidatePipeline.rerankBlend(
            engineScore: 5000 + 779, logp: nil,
            groupMedian: 0, beamPriorFactor: 1,
            exactLike: false, contextCount: 3,
            exactMeanLogp: 0, gramTerm: 0, boost: 779)
        XCTAssertEqual(withLearn, 5000 + 389.5)
    }
}
