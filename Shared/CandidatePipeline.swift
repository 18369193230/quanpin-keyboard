import Foundation

/// CandidatePipeline (框架补强 4): the single owner
/// of final candidate order. Lanes -- engine,
/// learned pin, cloud dict, rerank, cloud LLM
/// sentence, English -- only produce candidates and
/// scores and propose a relative order; every list
/// that reaches the strip passes finalize() here,
/// which applies the coverage invariant in exactly
/// one place. Mechanical consolidation: finalize is
/// the same stable two-tier partition the lanes
/// previously applied individually
/// (CoverageDiscipline), so ranked order inside a
/// tier is untouched and replay cases must come out
/// identical before/after.
enum CandidatePipeline {
    static func finalize(
        _ list: [Candidate], bufferCount: Int
    ) -> [Candidate] {
        let ordered = CoverageDiscipline.disciplined(
            list, bufferCount: bufferCount) { $0 }
        assertInvariant(ordered, bufferCount: bufferCount)
        return ordered
    }

    /// Generic form for rerank order strings.
    static func finalize<T>(
        _ list: [T], bufferCount: Int,
        candidate: (T) -> Candidate?
    ) -> [T] {
        CoverageDiscipline.disciplined(
            list, bufferCount: bufferCount,
            candidate: candidate)
    }

    /// Debug-only invariant check: no full-coverage
    /// candidate behind a partial-coverage one.
    /// Compiled out in release; the CI invariant and
    /// replay tests are the hard gate.
    static func assertInvariant(
        _ list: [Candidate], bufferCount: Int
    ) {
        #if DEBUG
        var seenPartial = false
        for c in list {
            if c.consumed == bufferCount {
                assert(!seenPartial,
                       "full \(c.text) behind partial")
            } else {
                seenPartial = true
            }
        }
        #endif
    }

    /// Rerank incumbent protection (2026-12-18 device
    /// log): at empty/short context the model score is
    /// mostly prior, and beam compositions flipped the
    /// engine's top choice on near-tie verdicts
    /// (a sensible composition displaced by a rarer
    /// same-sound one, twice in one session). The
    /// engine top slot of a rerank group may only be
    /// displaced when the challenger beats it by a
    /// clear model lead AND a clear blend margin;
    /// otherwise the incumbent keeps first place in
    /// its group and the rest of the reranked order
    /// stands. At clause-length context (>= 6 chars)
    /// the model has real evidence and no protection
    /// applies. Pure form for tests; slots are head
    /// indices, ranked is the group's reranked order.
    static func protectedGroupOrder(
        ranked: [Int], incumbent: Int,
        contextCount: Int,
        modelLead: Double?, blendMargin: Double
    ) -> [Int] {
        guard contextCount < 6,
              let challenger = ranked.first,
              challenger != incumbent,
              ranked.contains(incumbent)
        else { return ranked }
        let neededLead = contextCount == 0 ? 4.0 : 3.0
        if let modelLead, modelLead >= neededLead,
           blendMargin >= 300 {
            return ranked
        }
        var out = ranked
        out.removeAll { $0 == incumbent }
        out.insert(incumbent, at: 0)
        return out
    }

    /// Cloud-dictionary quality gate, before any
    /// position claim. Cloud scores share the local
    /// log-frequency scale, but the merged long tail
    /// sits at the 3100-3200 floor (no frequency
    /// evidence): floor words are mostly junk next to
    /// a local full-coverage candidate (2026-12-18
    /// log: three floor homophones returned beside a
    /// strong local exact word), while score>=4500
    /// words carry real frequency. So: a strong cloud
    /// word always earns the head; a floor word merges
    /// only into a coverage gap (no local exact or
    /// full-coverage candidate at its consumed
    /// length) or as a 3+ character exact word with
    /// some score evidence. Quality first -- only
    /// then does position get aggressive.
    static func cloudWordPassesGate(
        score: Int, textCount: Int, consumed: Int,
        localExactConsumed: Set<Int>,
        localFullConsumed: Set<Int>
    ) -> Bool {
        if score >= 4500 { return true }
        if !localExactConsumed.contains(consumed),
           !localFullConsumed.contains(consumed) {
            return true
        }
        return textCount >= 3 && score >= 3800
            && !localFullConsumed.contains(consumed)
    }

    /// Pure predicate form for tests.
    static func invariantHolds(
        _ list: [Candidate], bufferCount: Int
    ) -> Bool {
        var seenPartial = false
        for c in list {
            if c.consumed == bufferCount {
                if seenPartial { return false }
            } else {
                seenPartial = true
            }
        }
        return true
    }
}
