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
        assert(invariantHolds(list,
                              bufferCount: bufferCount),
               "full-coverage behind partial")
        #endif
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
        // Cloud partial words follow the same
        // coverage discipline as local partials;
        // they hold a head slot only into a coverage
        // gap (no local full-coverage candidate),
        // where the yellow word is the segment
        // reading the user paid traffic for.
        let hasLocalFull = list.contains {
            $0.consumed == bufferCount
                && $0.source != .cloudDict
        }
        var seenPartial = false
        for c in list {
            if c.consumed == bufferCount
                || (c.source == .cloudDict
                    && !hasLocalFull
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

    /// Rerank flip gate for every visible head
    /// slot, not only the group leader at short
    /// context (2026-12-19 log: garbage took slots
    /// 2-3 by beating only the engine #2/#3 of its
    /// group on model prior). A challenger may
    /// overtake an engine-earlier visible incumbent
    /// only on a clear verdict: blend margin scaled
    /// by context length and the engine-score gap
    /// it must overcome, a model lead scaled the
    /// same way, and extra margin when the
    /// challenger carries no frequency evidence or
    /// sums more logp terms than the incumbent.
    /// Gram-only rerank (no model lead) is judged
    /// on blend margin alone. Pure form for tests.
    static func flipAllowed(
        contextCount: Int, engineGap: Int,
        blendMargin: Double, modelLead: Double?,
        challengerLowEvidence: Bool,
        challengerWordCount: Int,
        incumbentWordCount: Int
    ) -> Bool {
        let base: Double = contextCount == 0 ? 500
            : contextCount < 6 ? 350 : 150
        var needed = base + Double(max(0, engineGap))
            * (contextCount < 6 ? 0.25 : 0.1)
        if challengerLowEvidence { needed += 300 }
        needed += Double(max(
            0, challengerWordCount - incumbentWordCount)) * 50
        guard blendMargin >= needed else { return false }
        guard let modelLead else { return true }
        var neededLead: Double = contextCount == 0 ? 4
            : contextCount < 6 ? 3 : 1.5
        if challengerLowEvidence { neededLead += 1 }
        return modelLead >= neededLead
    }

    /// Apply the flip gate to a group's reranked
    /// visible order: stable insertion, a challenger
    /// lands behind the last engine-earlier
    /// incumbent it could not clearly beat, ahead
    /// of the ones it did. Slots are head indices
    /// (engine order = ascending slot). Returns the
    /// gated order and how many overtakes were
    /// blocked, for the log counters.
    static func gatedGroupOrder(
        ranked: [Int],
        flip: (Int, Int) -> Bool
    ) -> (order: [Int], blocked: Int) {
        // Blocked-by relation over the whole group:
        // a challenger ranked ahead of an
        // engine-earlier incumbent it could not
        // clearly beat must land behind it, even
        // when the challenger heads the reranked
        // order (no incumbent placed yet). Stable
        // topological placement: repeatedly take
        // the first remaining candidate whose
        // blockers are all placed.
        var blockedBy: [Int: Set<Int>] = [:]
        var blocked = 0
        for (position, challenger) in ranked.enumerated() {
            for incumbent in ranked[(position + 1)...]
            where incumbent < challenger {
                if !flip(challenger, incumbent) {
                    blockedBy[challenger, default: []]
                        .insert(incumbent)
                    blocked += 1
                }
            }
        }
        var out: [Int] = []
        var remaining = ranked
        while !remaining.isEmpty {
            let at = remaining.firstIndex {
                (blockedBy[$0] ?? []).isSubset(of: out)
            } ?? 0
            out.append(remaining.remove(at: at))
        }
        return (out, blocked)
    }

    /// Code-space correction merge, one
    /// implementation for the strip list and the
    /// replay harness: priced below the best exact
    /// full-coverage score so a correction never
    /// steals top-1 by price, dedup-upgrading a
    /// beam/partial row of the same text. Returns
    /// merged / in-head-16 / top-1 counts for the
    /// log counters.
    static func mergeCodeCorrections(
        into list: inout [Candidate],
        bufferCount: Int, bestExact: Int,
        words: [(String, Int)]
    ) -> (merged: Int, inHead: Int, top1: Int) {
        var merged = 0, inHead = 0, top1 = 0
        for (word, rawScore) in words {
            let score = min(rawScore, bestExact > 0
                ? bestExact - 200 : rawScore)
            list.removeAll {
                $0.text == word && $0.source != .exact
            }
            if list.contains(where: {
                $0.text == word
            }) { continue }
            let candidate = Candidate(
                text: word, consumed: bufferCount,
                score: score, source: .corrected)
            let at = list.firstIndex {
                $0.score < score
            } ?? list.count
            list.insert(candidate, at: at)
            merged += 1
            if at < 16 { inHead += 1 }
            if at == 0 { top1 += 1 }
        }
        return (merged, inHead, top1)
    }
}
