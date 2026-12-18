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

    func testRerankIncumbent_emptyContextNearTie_keepsTop() {
        // Engine leader slot 0 displaced by slot 2 on a
        // 1.5-nat prior verdict: protection restores it,
        // rest of order stands.
        let out = CandidatePipeline.protectedGroupOrder(
            ranked: [2, 0, 1], incumbent: 0,
            contextCount: 0, modelLead: 1.5,
            blendMargin: 120)
        XCTAssertEqual(out, [0, 2, 1])
    }

    func testRerankIncumbent_clearVerdict_displaces() {
        let out = CandidatePipeline.protectedGroupOrder(
            ranked: [2, 0, 1], incumbent: 0,
            contextCount: 0, modelLead: 4.5,
            blendMargin: 400)
        XCTAssertEqual(out, [2, 0, 1])
    }

    func testRerankIncumbent_clauseContext_noProtection() {
        let out = CandidatePipeline.protectedGroupOrder(
            ranked: [2, 0, 1], incumbent: 0,
            contextCount: 6, modelLead: 0.5,
            blendMargin: 10)
        XCTAssertEqual(out, [2, 0, 1])
    }

    func testCloudGate_floorBesideLocalFull_blocked() {
        // Long-tail floor homophone beside a strong
        // local full-coverage word: no slot.
        XCTAssertFalse(CandidatePipeline
            .cloudWordPassesGate(
                score: 3200, textCount: 2, consumed: 4,
                localExactConsumed: [4],
                localFullConsumed: [4]))
    }

    func testCloudGate_floorInCoverageGap_passes() {
        XCTAssertTrue(CandidatePipeline
            .cloudWordPassesGate(
                score: 3200, textCount: 2, consumed: 4,
                localExactConsumed: [],
                localFullConsumed: []))
    }

    func testCloudGate_strongWord_passes() {
        XCTAssertTrue(CandidatePipeline
            .cloudWordPassesGate(
                score: 4600, textCount: 2, consumed: 4,
                localExactConsumed: [4],
                localFullConsumed: [4]))
    }

    func testCloudInsert_strongCloudBesideLocalExact_headNotTop() {
        // Uncalibrated cloud score (5911) above the
        // local exact top word (5633): visible at
        // index 1, never displaces the exact word.
        XCTAssertEqual(CandidatePipeline
            .cloudInsertIndex(
                bestConsumed: 4, bestScore: 5911,
                bufferCount: 4, listCount: 20,
                firstFullIndex: 0,
                topIsExactFull: true, topScore: 5633), 1)
    }

    func testCloudInsert_strongCloudInCoverageGap_top() {
        // No local exact word on top: a strong
        // full-coverage cloud word earns index 0.
        XCTAssertEqual(CandidatePipeline
            .cloudInsertIndex(
                bestConsumed: 4, bestScore: 5911,
                bufferCount: 4, listCount: 20,
                firstFullIndex: 0,
                topIsExactFull: false, topScore: 4000), 0)
    }

    func testCloudInsert_partialCloud_belowFullLocal() {
        XCTAssertEqual(CandidatePipeline
            .cloudInsertIndex(
                bestConsumed: 4, bestScore: 5911,
                bufferCount: 8, listCount: 20,
                firstFullIndex: 2,
                topIsExactFull: false, topScore: 4000), 3)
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

    func testFinalize_cloudPartial_keepsHeadSlot() {
        // Gated cloud segment word inserted at index 1
        // for a longer buffer must not sink below
        // every full-coverage row (2026-12-18:
        // cloudMerged=16, yellow buried at rank 13).
        var cloud = cand("试师", 4)
        cloud.source = .cloudDict
        let list = [cand("实施侵害", 7), cloud,
                    cand("事实亲和", 7), cand("事", 2)]
        let out = CandidatePipeline.finalize(
            list, bufferCount: 7)
        XCTAssertEqual(out.map(\.text),
                       ["实施侵害", "试师",
                        "事实亲和", "事"])
        XCTAssertTrue(CandidatePipeline.invariantHolds(
            out, bufferCount: 7))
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
}
