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

    /// Rerank KV-prefix reuse (pure form for tests).
    /// Score graph masks KV past prefix_length, so a
    /// cached prefill serves a shorter prefill that
    /// is its prefix (shrink), or a longer one it
    /// prefixes when appended d + widest suffix fit
    /// width 8 (absorb; caller shifts fed/targets
    /// by d, sums logp past d). Divergence, incl.
    /// truncation sliding, returns nil.
    static func prefillReuse(
        cached: [Int32], prefill: [Int32],
        maxSuffix: Int
    ) -> (prefixLength: Int, absorb: Int)? {
        if prefill.count <= cached.count {
            return cached.starts(with: prefill)
                ? (prefill.count, 0) : nil
        }
        let absorb = prefill.count - cached.count
        guard absorb + maxSuffix <= 8,
              prefill.starts(with: cached)
        else { return nil }
        return (cached.count, absorb)
    }

    /// Cloud-dictionary quality gate, before any
    /// position claim. One evidence rule per band,
    /// on the shared log-frequency scale: a strong
    /// word (score>=4500, lowEvidence off) always
    /// earns the head; a floor word (score<=3800,
    /// the server floor, lowEvidence on) carries no
    /// frequency evidence and merges only into a
    /// true coverage gap (no local full-coverage
    /// candidate, localFullBest nil) -- partial
    /// floor words used to pass whenever their
    /// consumed length had no local full row, which
    /// is almost always, and the old third branch's
    /// 3800 threshold passed floor words by
    /// construction (fhyidm: six kept, all 3800,
    /// three merged at the partial tier's head);
    /// a mid word (3800<score<4500) must beat the
    /// best local exact word at its consumed
    /// length, or, with none there, the best local
    /// full-coverage score it would sit beside.
    static func cloudWordPassesGate(
        score: Int, lowEvidence: Bool, consumed: Int,
        bufferCount: Int, localExactBest: Int?,
        localFullBest: Int?
    ) -> Bool {
        guard consumed <= bufferCount else { return false }
        if score >= 4500 { return !lowEvidence }
        if lowEvidence || score <= 3800 {
            return localFullBest == nil
        }
        return score > (localExactBest
            ?? localFullBest ?? Int.min)
    }

    /// Where gated head-claim cloud words (score
    /// above the floor band) enter the list. Head
    /// position (index 1) is the aggressive claim a
    /// gated word earns; index 0 additionally
    /// requires a strong full-coverage word and no
    /// local exact full-coverage word on top: cloud
    /// scores are not calibrated against the local
    /// scale (2026-12-18 log: a cloud row scored
    /// 5911 for a rare homophone and displaced the
    /// local exact top word at 5633), so an
    /// uncalibrated cloud score never outranks a
    /// local exact word on score alone; it still
    /// lands at index 1, visible. A partial word
    /// inserted at index 1 is partitioned below the
    /// full tier by finalize, at the partial tier's
    /// head -- no separate insert index needed.
    /// Floor-band words never come here: the merge
    /// places its one floor word inside the partial
    /// tier by score. Pure form for tests.
    static func cloudInsertIndex(
        bestConsumed: Int?, bestScore: Int,
        bufferCount: Int, listCount: Int,
        topIsExactFull: Bool, topScore: Int
    ) -> Int {
        if bestConsumed == bufferCount,
           bestScore >= 4500, listCount > 0,
           !topIsExactFull, bestScore > topScore {
            return 0
        }
        return min(1, listCount)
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
        // Small table (cloud words) keyed by text, big
        // list probed by its existing strings: the
        // interpolated composite key allocated once
        // per list row (full set ~800) per merge.
        var cloudByText: [String: Set<Int>] = [:]
        cloudByText.reserveCapacity(cloudWords.count)
        for word in cloudWords {
            cloudByText[word.text, default: []]
                .insert(word.consumed)
        }
        var out = Set<Int>()
        for (index, cand) in list.enumerated()
        where cand.source != .cloudDict
            && cloudByText[cand.text]?
                .contains(cand.consumed) == true {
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
        // Cloud partial holds head only into a
        // coverage gap (see CoverageDiscipline).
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

    /// The one rerank blend formula, shared by
    /// runRerank ordering and the PerfLog bl= field
    /// (detail receives the blends ordering already
    /// computed; it never recomputes). Constants
    /// live here, not at call sites: model weight
    /// 200 per nat for every lane (the per-lane
    /// split was three copies of 200), exact-lane
    /// extra 234 (= 434 - 200, the dictionary
    /// score's log-prior slope 1000/ln(10) above the
    /// base weight) on logp centred on the group's
    /// exact mean once context reaches a clause
    /// (6 chars; below that the model score is
    /// mostly prior), logp bounded to +/-6 nats
    /// around the group median (raw logp unbounded
    /// below let a register outlier at -20 nats
    /// take a -4000 penalty and bury the engine
    /// leader; 6 nats is beyond the flip gate's
    /// decisive-lead tiers, so only the tail is
    /// clipped). Exact-like lanes drop the model
    /// term at empty context. An unscored slot
    /// (logp nil, gram-only group) gets no model
    /// term and no exact extra: pricing nil as
    /// model 0 paid it 234 * (0 - exactMean), a
    /// large positive bonus for having no score.
    /// Learned boost L (= learnInScore) is inside
    /// the engine score; the blend keeps alpha
    /// (alpha = 0.5) and deducts (1 - alpha) * L,
    /// so with L continuous in pick count the net
    /// learned term alpha * L moves continuously
    /// instead of jumping at pin thresholds.
    static func rerankBlend(
        engineScore: Int, logp: Double?,
        groupMedian: Double, beamPriorFactor: Double,
        exactLike: Bool, contextCount: Int,
        exactMeanLogp: Double, gramTerm: Double,
        boost: Double
    ) -> Double {
        let learnAlpha = 0.5
        let model = logp.map {
            groupMedian
                + min(6, max(-6, $0 - groupMedian))
        }
        var key = Double(engineScore)
            + (model ?? 0) * 200 * beamPriorFactor
        if exactLike {
            if contextCount == 0 {
                key = Double(engineScore)
            } else if contextCount >= 6, let model {
                key += 234 * (model - exactMeanLogp)
            }
        }
        return key + gramTerm
            - (1 - learnAlpha) * boost
    }

    /// Beam corrected-edge intent: illegal-segment
    /// buffers take the downstream typo lane's
    /// typing guard (mid-word rows were computed
    /// then discarded); segProbe unaffected. Pure
    /// form; guard closure unevaluated off-branch.
    static func correctionIntent(
        n: Int, segsEmpty: Bool, coverage: Int,
        fullExactCoverage: Bool,
        typingInProgress: () -> Bool,
        segProbe: Bool
    ) -> Bool {
        guard n >= 5 else { return false }
        if segProbe { return true }
        return segsEmpty && coverage * 2 >= n
            && !fullExactCoverage
            && !typingInProgress()
    }

    /// Net learning after a cap cut (cap eats
    /// learning first; rerank deducts only net).
    static func learnNetAfterCap(
        learn: Int, preCap: Int, postCap: Int
    ) -> Int {
        max(0, learn - max(0, preCap - postCap))
    }

    /// Pinned texts, unique, head order.
    static func pinnedTexts(
        _ head: [Candidate]
    ) -> [String] {
        var seen = Set<String>()
        return head.filter { $0.learnPinned }
            .map(\.text)
            .filter { seen.insert($0).inserted }
    }

    /// Derived strip/expand title width for titles
    /// made only of fullwidth scalars (CJK, fullwidth
    /// forms/punctuation): at the fixed 20pt strip
    /// font each such scalar advances exactly 1em, so
    /// width is count x fontSize with no NSString
    /// measurement. Candidate titles are new words
    /// almost every keystroke, so the measured-width
    /// cache missed 7839 times in the 1.0.58 log
    /// (633 rebuilds) and its half-evictions landed
    /// on the strip p95. nil = not derivable (ASCII,
    /// symbols, mixed): caller measures and caches as
    /// before, so a whitelist miss only loses the
    /// saving, never mis-sizes a button. The unit
    /// test pins the 1em claim against NSString.size
    /// for both strip weights.
    static func fullwidthTitleWidth(
        _ title: String, fontSize: Double
    ) -> Double? {
        var count = 0
        for scalar in title.unicodeScalars {
            switch scalar.value {
            case 0x3000...0x303F, 0x3400...0x4DBF,
                 0x4E00...0x9FFF, 0xF900...0xFAFF,
                 0xFF00...0xFF60, 0x20000...0x2FA1F:
                count += 1
            default:
                return nil
            }
        }
        return count > 0 ? Double(count) * fontSize : nil
    }

    /// Expand-grid manual-frame packing (the strip's
    /// mechanism): greedy rows of 50pt cells separated
    /// by 0.5pt rules, wrapping only when a cell
    /// genuinely does not fit. Pure so the packing
    /// order is unit-tested without UIKit; the VC
    /// chunk builder feeds cell widths 30 at a time
    /// and carries (endX, endY) across chunks.
    static func expandGridPlacements(
        cellWidths: [Double], gridWidth: Double,
        startX: Double = 0, startY: Double = 0
    ) -> (placements: [(x: Double, y: Double)],
          endX: Double, endY: Double) {
        var x = startX
        var y = startY
        var placements: [(x: Double, y: Double)] = []
        placements.reserveCapacity(cellWidths.count)
        for width in cellWidths {
            if x > 0, x + width > gridWidth {
                x = 0
                y += 50.5
            }
            placements.append((x, y))
            x += width
        }
        return (placements, x, y)
    }

    /// A learned phrase may pin as full coverage only
    /// when its glyph count reaches the buffer's
    /// syllable count (symbol picks exempt: one glyph
    /// under a multi-syllable name). Same rule the
    /// quanpin engine applies to its learned lane;
    /// the shuangpin VC pin lacked it, so a legacy
    /// single-char phrase row could be manufactured
    /// into a consumed=bufferCount candidate and
    /// stand over every longer reading.
    static func phrasePinAllowed(
        text: String, syllableCount: Int
    ) -> Bool {
        text.count >= syllableCount
            || (!text.isEmpty
                && !text.unicodeScalars.contains {
                    (0x3400...0x9FFF).contains($0.value)
                })
    }

    /// Flip gate: a challenger overtakes an
    /// engine-earlier visible incumbent only on
    /// a clear verdict (margin/lead scaled by
    /// context, engine gap, evidence, length).
    static func flipAllowed(
        contextCount: Int, engineGap: Int,
        blendMargin: Double, modelLead: Double?,
        challengerLowEvidence: Bool,
        challengerWordCount: Int,
        incumbentWordCount: Int,
        incumbentPinned: Bool = false
    ) -> Bool {
        let base: Double = contextCount == 0 ? 500
            : contextCount < 6 ? 350 : 150
        var needed = base + Double(max(0, engineGap))
            * (contextCount < 6 ? 0.25 : 0.1)
        if challengerLowEvidence { needed += 300 }
        // A pinned incumbent is the user's own taught
        // word: near challengers do not displace it;
        // a decisive context verdict still can.
        if incumbentPinned { needed += 1000 }
        needed += Double(max(
            0, challengerWordCount - incumbentWordCount)) * 50
        guard blendMargin >= needed else { return false }
        guard let modelLead else { return true }
        var neededLead: Double = contextCount == 0 ? 4
            : contextCount < 6 ? 3 : 1.5
        if challengerLowEvidence { neededLead += 1 }
        if incumbentPinned { neededLead += 2 }
        return modelLead >= neededLead
    }

    /// Gated group order (stable topological):
    static func gatedGroupOrder(
        ranked: [Int],
        flip: (Int, Int) -> Bool
    ) -> (order: [Int], blocked: Int,
          blockedTop1: Int) {
        var blockedBy: [Int: Set<Int>] = [:]
        var blocked = 0
        var blockedTop1 = 0
        let leader = ranked.min()
        for (position, challenger) in ranked.enumerated() {
            for incumbent in ranked[(position + 1)...]
            where incumbent < challenger {
                if !flip(challenger, incumbent) {
                    blockedBy[challenger, default: []]
                        .insert(incumbent)
                    blocked += 1
                    if incumbent == leader {
                        blockedTop1 += 1
                    }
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
        return (out, blocked, blockedTop1)
    }

    static func mergeCodeCorrections(
        into list: inout [Candidate],
        bufferCount: Int, bestExact: Int,
        words: [(String, Int)]
    ) -> (merged: Int, inHead: Int, top1: Int) {
        var merged = 0, inHead = 0, top1 = 0
        for (word, rawScore) in words {
            // Evidence-graded cap (2026-12-24 audit):
            // the flat bestExact-200 cap pinned every
            // correction under the typed reading even
            // when that reading was a weak garble and
            // the correction a far stronger word
            // (removing it: typo top1 +7pt, weak-word
            // clean top1 -3pt). The margin itself is
            // the evidence: excess over the old cap
            // is spent at 1/4 rate, capped +600, so a
            // correction barely stronger than a weak
            // clean word stays under it (weak clean
            // top1 loss 0 offline) while a decisive
            // margin crosses. Strong exact never
            // reaches here (caller gate).
            let score: Int
            if bestExact > 0, rawScore > bestExact - 200 {
                score = bestExact - 200 + min(
                    600, (rawScore - bestExact + 200) / 4)
            } else {
                score = rawScore
            }
            list.removeAll {
                $0.text == word && $0.source != .exact
            }
            if list.contains(where: {
                $0.text == word
            }) { continue }
            let candidate = Candidate(
                text: word, consumed: bufferCount,
                score: score, source: .corrected)
            // Ahead of beam stitchings only within
            // an evidence window: beam scores carry
            // a composition intercept (up to 3400)
            // the correction price does not, so raw
            // score comparison alone would bury
            // every correction -- but the old rule
            // jumped ALL beam rows unconditionally,
            // putting a 2902 floor-band correction
            // over a 4650 clean composition. Within
            // 1000 points the intercept explains the
            // gap and the correction goes first;
            // beyond it the clean reading stands and
            // gram/rerank evidence must promote.
            let at = list.firstIndex {
                $0.score < score
                    || ($0.source == .beamClean
                        && $0.consumed == bufferCount
                        && $0.score < score + 1000)
            } ?? list.count
            list.insert(candidate, at: at)
            merged += 1
            if at < 16 { inHead += 1 }
            if at == 0 { top1 += 1 }
        }
        return (merged, inHead, top1)
    }

    /// Rerank trigger delay by heat tier. The fair
    /// tier used to add a 120ms debounce on top of
    /// its 800ms minimum interval: the interval is
    /// what caps inference rate (and heat), the
    /// debounce only made the settled order land
    /// visibly late after typing stopped -- the
    /// "not following the finger" feel in the
    /// 2026-12-23 fair-thermal log (rerank-land
    /// p95 20ms, yet flips arrived a beat late).
    /// Fair now triggers immediately, still at most
    /// once per 800ms; serious keeps both brakes.
    static func rerankTriggerDelay(
        heatTier: Int, sinceLast: TimeInterval
    ) -> TimeInterval {
        let tier = min(max(heatTier, 0), 2)
        let minInterval = [0.0, 0.8, 2.0][tier]
        let debounce = [0.0, 0.0, 0.25][tier]
        return max(debounce, minInterval - sinceLast)
    }
}
