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
        // Coverage is a display feature of the list,
        // not of the lane that produced the row:
        // stamp it here, the one place that knows
        // the buffer (ENGINE-DESIGN §3).
        let stamped = list.map { cand -> Candidate in
            var cand = cand
            cand.coverage = bufferCount > 0
                ? Double(cand.consumed)
                    / Double(bufferCount)
                : 0
            return cand
        }
        let ordered = CoverageDiscipline.disciplined(
            stamped, bufferCount: bufferCount) { $0 }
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

    /// The one "local already has a word"
    /// definition for the cloud-dict gate, both
    /// modes (the merge is shared; only the query
    /// key differs). Local word evidence is an
    /// exact, sentence, correction or learned row;
    /// English (incl. the raw-buffer fallback,
    /// which is present exactly when the engine
    /// has no reading) and calculator rows are not
    /// word evidence, or a genuine local gap would
    /// read as covered.
    ///
    /// Tiered by cloud strength: a same-span local
    /// exact/sentence/learned word blocks any cloud
    /// word at that span (unchanged). A floor-band
    /// cloud word (lowEvidence, no server evidence)
    /// is additionally blocked by any local word
    /// evidence at all -- correction full coverage,
    /// a partial-coverage word, a full-coverage
    /// single -- so it only enters a genuine local
    /// word gap (partial singles only). The old
    /// gate recognised only exact/sentence full
    /// coverage and same-span exact/learned, so
    /// floor junk （花木蓝 class) entered legally
    /// beside a local correction （花木兰） or a
    /// partial word, then finalize's source-blind
    /// full tier lifted it over the partial word.
    /// A strong cloud word may still compete with
    /// a correction, which is a typo guess, not a
    /// reading of the typed code. Pure form for
    /// tests; the VC owns pricing and insertion.
    static func cloudBlockedByLocalEvidence(
        cloud: Candidate, local: [Candidate],
        bufferCount: Int
    ) -> Bool {
        for cand in local {
            switch cand.source {
            case .rimeExact, .rimeSentence,
                 .rimeCorrection, .learnedPhrase:
                break
            case .cloudDict, .english, .calculator:
                continue
            }
            let sameSpan =
                cand.consumed == cloud.consumed
            if sameSpan,
               cand.source != .rimeCorrection {
                return true
            }
            guard cloud.lowEvidence else { continue }
            if sameSpan
                || cand.consumed == bufferCount
                || cand.text.count >= 2 {
                return true
            }
        }
        return false
    }

    /// Rerank head selection (2026-12-27): the
    /// engine head can be correction-heavy (12/16
    /// on device), burying exact words past the
    /// rerank window so context never gets to
    /// decide exact vs correction.  Reserve half
    /// the head for non-correction candidates
    /// (exact/sentence/learned/English/cloud),
    /// pulling them up from beyond the window;
    /// relative order inside each class is kept
    /// and the blend still decides final order --
    /// this is admission to context scoring, not
    /// exact priority.
    static func rerankHead(
        _ list: [Candidate], limit: Int = 16
    ) -> [Candidate] {
        guard list.count > limit else { return list }
        var head = Array(list.prefix(limit))
        let reserve = limit / 2
        var exactInHead = head.filter {
            !$0.source.isCorrection
        }.count
        guard exactInHead < reserve else { return head }
        for cand in list.dropFirst(limit)
        where !cand.source.isCorrection {
            if exactInHead >= reserve { break }
            if head.contains(where: {
                $0.text == cand.text
                    && $0.consumed == cand.consumed
            }) { continue }
            // Replace the lowest-ranked correction.
            guard let at = head.lastIndex(where: {
                $0.source.isCorrection
            }) else { break }
            head[at] = cand
            exactInHead += 1
        }
        return head
    }

    /// Paired-symbol completion gate (2026-12-27
    /// user detail): with text after the cursor the
    /// closing half would land mid-sentence, so only
    /// the typed symbol is inserted.  Whitespace or
    /// a newline after the cursor still completes.
    static func shouldCompletePair(
        contextAfterInput: String?
    ) -> Bool {
        guard let first = contextAfterInput?.first
        else { return true }
        return first.isWhitespace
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

    /// The one rerank blend, one scale for every
    /// lane (root cure R5, 2026-12-25): engine
    /// score (log-frequency points, channel/edit
    /// penalties already priced in) + model logp at
    /// one weight (200/nat, fitted; the exact-lane
    /// 234 extra and the context/beam-prior branches
    /// were lane-identity patches and are deleted)
    /// + contrastive learning: the
    /// engine score carries L, the blend keeps
    /// alpha*(L - groupMeanL), so learning expresses
    /// relative preference inside the group and
    /// never lifts the whole group. Logp bounded to
    /// +/-6 nats around the group median (tail clip
    /// only). Unscored slot: no model term.
    static func rerankBlend(
        engineScore: Int, logp: Double?,
        groupMedian: Double,
        boost: Double, groupMeanBoost: Double
    ) -> Double {
        let model = logp.map {
            groupMedian
                + min(6, max(-6, $0 - groupMedian))
        }
        return Double(engineScore)
            + (model ?? 0) * 200
            - 0.5 * boost - 0.5 * groupMeanBoost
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
