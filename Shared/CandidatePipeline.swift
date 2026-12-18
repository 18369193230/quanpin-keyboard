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
            if c.consumed == bufferCount
                || (c.source == .cloudDict
                    && cloudHoldsHeadSlot(
                        consumed: c.consumed,
                        bufferCount: bufferCount)) {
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

    /// Where gated cloud words enter the list. Head
    /// position (index 1) is the aggressive claim a
    /// gated word earns; index 0 additionally requires
    /// that no local exact full-coverage word holds
    /// the top slot. Cloud scores are not calibrated
    /// against the local scale (2026-12-18 log: a
    /// cloud row scored 5911 for a rare homophone and
    /// displaced the local exact top word at 5633),
    /// so an uncalibrated cloud score never outranks
    /// a local exact word on score alone; it still
    /// lands at index 1, visible. A partial-coverage
    /// cloud word merges below the best full-coverage
    /// local candidate. Pure form for tests.
    static func cloudInsertIndex(
        bestConsumed: Int?, bestScore: Int,
        bufferCount: Int, listCount: Int,
        firstFullIndex: Int?,
        topIsExactFull: Bool, topScore: Int
    ) -> Int {
        var insertAt = min(1, listCount)
        if let bestConsumed, bestConsumed < bufferCount,
           let firstFullIndex,
           firstFullIndex >= insertAt {
            insertAt = firstFullIndex + 1
        }
        if bestConsumed == bufferCount,
           bestScore >= 4500,
           listCount > 0,
           !topIsExactFull,
           bestScore > topScore {
            insertAt = 0
        }
        return insertAt
    }

    /// Cloud lookup extension tolerance: an in-flight
    /// lookup survives while the buffer only extends
    /// its snapshot in the same mode (the response
    /// lands as partial candidates); a divergent or
    /// shortened buffer, or a mode switch, cancels.
    /// Pure form for tests; the VC owns the task.
    static func cloudLookupSurvives(
        inFlight: String?, inFlightQuanpin: Bool,
        snapshot: String, quanpin: Bool
    ) -> Bool {
        guard let inFlight,
              inFlightQuanpin == quanpin else {
            return false
        }
        return snapshot.hasPrefix(inFlight)
    }

    /// Indices of local candidates the cloud lookup
    /// also returned (same text, same consumed).
    /// Confirmation is marker-only: no gate, no
    /// position claim, no score change -- the cloud
    /// returning the local word is itself the
    /// evidence the user paid traffic for. Pure form
    /// for tests; the VC applies the flags.
    static func cloudConfirmedIndices(
        list: [Candidate], cloudWords: [Candidate]
    ) -> Set<Int> {
        var cloudKeys = Set<String>()
        for word in cloudWords {
            cloudKeys.insert(
                "\(word.consumed)\u{1}\(word.text)")
        }
        var out = Set<Int>()
        for (index, cand) in list.enumerated()
        where cand.source != .cloudDict
            && cloudKeys.contains(
                "\(cand.consumed)\u{1}\(cand.text)") {
            out.insert(index)
        }
        return out
    }

    /// Whether a gated cloud word holds a head-tier
    /// slot at this buffer length. Coverage decides,
    /// not age: a cloud word covering at least half
    /// the buffer is a live segment candidate and
    /// keeps the merge position; one covering less
    /// than half has been typed past and returns to
    /// the partial tier with every other partial
    /// candidate (still reachable, never deleted).
    /// 2026-12-19 log: 式神/十神 c4 held ranks 2-3
    /// at buffer 10 while typing 是什么样子， because
    /// the head-tier exemption ignored coverage.
    static func cloudHoldsHeadSlot(
        consumed: Int, bufferCount: Int
    ) -> Bool {
        consumed * 2 >= bufferCount
    }

    /// Pure predicate form for tests.
    static func invariantHolds(
        _ list: [Candidate], bufferCount: Int
    ) -> Bool {
        var seenPartial = false
        for c in list {
            // Cloud-dict words hold a head slot by
            // gate decision, partial or not (see
            // CoverageDiscipline).
            if c.consumed == bufferCount
                || (c.source == .cloudDict
                    && cloudHoldsHeadSlot(
                        consumed: c.consumed,
                        bufferCount: bufferCount)) {
                if seenPartial { return false }
            } else {
                seenPartial = true
            }
        }
        return true
    }
}
