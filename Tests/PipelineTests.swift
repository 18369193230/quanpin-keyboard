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

    func testPipeline_alreadyOrdered_unchanged() {
        let list = [cand("什么", 4), cand("甚么", 4),
                    cand("神", 2)]
        XCTAssertEqual(
            CandidatePipeline.finalize(
                list, bufferCount: 4).map(\.text),
            ["什么", "甚么", "神"])
    }
}
