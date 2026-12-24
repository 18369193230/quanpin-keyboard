import Darwin
import UIKit

extension KeyboardViewController {
    // MARK: - Local model rerank

    var localRerankEnabled: Bool {
        // Both modes: the model scores hanzi candidates
        // against context, never the typed code, so the
        // same rerank/association path serves quanpin.
        Settings.localRerank
    }

    /// Rerank the head of the candidate list with the on-device
    /// VimeML model, conditioned on the text before the cursor.
    /// Asynchronous like cloud candidates: the local list shows
    /// first, the reordered list replaces it when scoring lands
    /// and the buffer is still the same. Only order changes;
    /// no candidate is added or removed. Single syllables are
    /// skipped: with two letters the dictionary order and the
    /// user's learning already decide. Two syllables (four
    /// letters) already rerank: same-sound word ambiguity is
    /// exactly where the model earns its latency, and most
    /// typing is short words that never reached six letters.
    func requestRerank() {
        // Landing latency is the point: the old 120ms
        // debounce + 800ms minimum interval meant the
        // reorder visibly landed ~140ms+ after typing
        // stopped, a process the user watches. Tier 0
        // (nominal thermal) now triggers on the next
        // runloop turn with no debounce and no minimum
        // interval -- even the 20ms coalescing debounce
        // was a visible step on top of ~10ms inference;
        // the latest-only gate in VimeMLReranker drops
        // stale queued inference, so per-keystroke
        // triggering cannot pile up behind itself, and
        // the signature guard in runRerank makes
        // same-buffer retriggers free. Heat tiers cap
        // the inference rate (fair once/800ms, serious
        // 250ms debounce + once/2s plus the thermal
        // skip in runRerank; see rerankTriggerDelay):
        // sustained inference heating the phone into
        // throttling was measured, and a hot phone
        // reranks slower than a cool one.
        rerankWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.runRerank()
        }
        rerankWork = work
        let delay = CandidatePipeline.rerankTriggerDelay(
            heatTier: heatTier,
            sinceLast: Date().timeIntervalSince(lastRerankAt))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay,
                                      execute: work)
    }

    private func runRerank() {
        guard viewTreeBuilt, isOnScreen else { return }
        rerankGeneration &+= 1
        let generation = rerankGeneration
        pendingRerank = nil
        let snapshot = buffer
        // Heat: inference is the main sustained CPU load while
        // typing. When the device is already hot, skip it --
        // engine order stands until it cools down.
        let thermal = ProcessInfo.processInfo.thermalState
        // Thermal serious/critical skips the neural model
        // only; the gram lookup is a few hundred mmap probes
        // and still runs (see the join below).
        let thermalSkip = thermal == .serious
            || thermal == .critical
        guard localRerankEnabled, hasFullAccess,
              snapshot.count >= (isQuanpin ? 3 : 4),
              candidatesBuffer == snapshot,
              candidates.count > 1 else { return }
        // 16, not 10: the ANE score function has a fixed
        // batch of 16 rows (extra rows repeat row 0 and are
        // discarded), so scoring 16 candidates costs the
        // same inference as scoring 10. Tier choice in
        // VimeMLReranker.scoreLocked depends on the longest
        // suffix and the prefix length, never on the
        // candidate count, so 16 rows cannot by themselves
        // force the large tier; a tail candidate longer
        // than every top-10 candidate could still raise
        // the longest suffix, and then the existing
        // avail<=64MB stay-small gate applies unchanged.
        // (The legacy CPU package batches by row count, so
        // it does pay for the extra rows; ANE is the
        // normal path.) Promotion from ranks 11-16 into
        // the top 10 is gated below.
        let head = Array(candidates.prefix(16))
        // Prefer the cached context; only read the host once
        // when nothing is cached yet. Only the last sentence
        // conditions the rerank: earlier sentences are topic
        // the user has moved on from, and at 64 characters
        // they crowd out the current sentence's own words.
        // The 64-character cap itself is unchanged (the cut
        // only shrinks), and the signature below is built
        // from the cut context, so edits to an earlier
        // sentence neither re-trigger nor wrongly suppress
        // a rerank. Carry-forward does not read context at
        // all (buffer prefix + age only), so it is
        // unaffected by the cut.
        let context = Self.lastSentenceContext(
            contextHint ?? cachedContextBefore
                ?? committedContextBefore())
        // Same buffer + context + head already scored: cloud/
        // LLM merges re-trigger rerank with an unchanged list.
        let signature = snapshot + "\u{1}" + context + "\u{1}"
            + head.map(\.text).joined(separator: "\u{2}")
        guard signature != lastRerankSignature else { return }
        lastRerankSignature = signature
        lastRerankAt = Date()
        // Learned words the user picks repeatedly under this
        // code are pinned to first place after reranking: the
        // model knows general Chinese, not this user's habits,
        // and must not bury a strongly learned word. One locked
        // batch lookup, not one Engine call per candidate on
        // the main thread.
        // One ranking engine: boosts key on the buffer
        // it ranked -- pinyin as typed in quanpin mode,
        // decoded pinyin in shuangpin mode (learn
        // double-writes under that key).
        let boosts = QuanpinEngine.shared.learnedBoosts(
            code: isQuanpin
                ? snapshot
                : PinyinDisplay.decode(snapshot).pinyin,
            words: head.map(\.text))
        let pinned = head.filter {
            (boosts[$0.text] ?? 0) >= 1000
        }.map(\.text)
        // Gram (Wanxiang collocation) scores join the model
        // scores as a second signal in the blend below.
        // Both completions land on the main queue; whichever
        // arrives second applies the reorder. Gram alone
        // still reranks when the model is unavailable (not
        // downloaded, thermal skip): collocation evidence
        // does not need the neural model to be useful, and
        // on the 13 Pro Max it is the cheaper signal.
        var gramScores: [Double]?
        var modelResult: ([Double?]?, String)?
        let dispatchedAt = CFAbsoluteTimeGetCurrent()
        let applyRerank = { [weak self] (
            scores: [Double?]?, meta: String
        ) in
            // Landing latency (dispatch -> apply entry:
            // queue wait + inference + gram join + main
            // queue) and apply本体, both invisible in
            // the model-queue `rerank` stage.
            PerfLog.recordStage("rerank-land", dispatchedAt)
            let applyT0 = CFAbsoluteTimeGetCurrent()
            defer {
                PerfLog.recordStage("rerank-apply", applyT0)
            }
            guard let self, generation == self.rerankGeneration,
                  self.viewTreeBuilt, self.isOnScreen,
                  self.buffer == snapshot,
                  self.candidatesBuffer == snapshot
            else { return }
            let gram = gramScores ?? []
            guard scores != nil || !gram.isEmpty else {
                PerfLog.recordRerankDetail(
                    "\(snapshot) scores=nil \(meta)")
                return
            }
            let effectiveScores = scores
                ?? [Double?](repeating: nil, count: head.count)
            // Reorder only within the same consumed length.
            // The model score is a sum of per-token log probs,
            // so a single character (fewer terms, all closer
            // to zero) systematically beats a word covering
            // more of the code: comparing across consumed
            // lengths pushed words down and single characters
            // up. The engine already decides how much of the
            // code a pick should cover; the model only ranks
            // candidates covering the same amount.
            // Order is built from the scored head snapshot
            // alone, never by writing reranked texts into
            // slots of the current list: a cloud/LLM word
            // that landed during inference sits in one of
            // those slots, and slot-overwriting displaced
            // it to the tail (or duplicated the reranked
            // word over it). applyRerankOrder merges this
            // head order back by text, so words inserted
            // since scoring keep their insertion position
            // and nothing is dropped or duplicated.
            var order = head.map(\.text)
            // Pure-ASCII (English) candidates keep
            // their engine slot: the Chinese model
            // score is not evidence about them
            // (vivo demoted to 7th by 执着).
            let scoredSlots = head.indices.filter {
                (effectiveScores[$0] != nil
                 || !gram.isEmpty)
                && !head[$0].text.allSatisfy {
                    $0.isASCII
                }
            }
            // Lane isolation (scheme A): correction guesses
            // (fuzzy / corrected beam) reorder only among
            // correction slots, never across exact or clean
            // beam slots. The correction penalty is additive
            // in the blend below, so strong left context
            // refunded it in full (2600 = 13 log units at
            // weight 200) and guessed typos displaced the
            // exact word actually typed (tsle: 他了 over
            // 通了). Exact same-sound ambiguity still gets
            // the full left-context benefit.
            for consumed in Set(scoredSlots.map {
                head[$0].consumed
            }) {
              for correction in [false, true] {
                let slots = scoredSlots.filter {
                    head[$0].consumed == consumed
                        && head[$0].source.isCorrection
                            == correction
                }
                guard slots.count > 1 else { continue }
                // Blend, do not replace: the engine score
                // carries frequency, learning and the typo
                // correction penalty. Pure model order put
                // corrected words (也改 for ye'tai) first
                // because the model likes the phrase and
                // never sees that a letter had to change.
                // 200 per log unit: beam sentence scores are
                // compressed (boundary cost already subtracted,
                // gaps of a few hundred), so 500 let the model
                // overturn frequency order wholesale -- 试试感觉
                // (试试 5628) lost to 时时感觉 (时时 5096) with
                // no context at all. 200 still lets context
                // reorder near-ties. It CAN overturn the
                // correction penalty under strong context,
                // which is why correction candidates are
                // lane-isolated above instead of relying on
                // the penalty surviving the blend.
                // The weight is per lane (see rerankWeight):
                // the group key is (consumed, isCorrection),
                // not the source itself, so exact words and
                // clean beam sentences of the same consumed
                // length DO compete in one group and the
                // exact weight acts on that comparison (and
                // on exact-only partial groups). All three
                // weights are 200 today, so this split is
                // behaviour-neutral until fitted on a replay
                // set.
                // Exact-lane model evidence at the derived
                // log-prior slope, centred on the group's
                // exact mean so lane-vs-lane level is
                // unchanged: dictionary score is
                // 1000*log10(weight+1) (build_unified_dict),
                // i.e. 434 points per nat, but the blend
                // weighed model logp at 200 for every lane.
                // Single-char exact gaps （诺 5307 vs 挪
                // 4664, 见 6539 vs 键 5708) then needed
                // 3.2-4.2 nats of context to overturn --
                // context the model had （小猫挪） but the
                // blend could not spend. Centring keeps
                // exact-vs-beam comparisons at the old
                // level on average; only exact-vs-exact
                // spread widens to the derived slope.
                let exactLogps = slots.filter {
                    head[$0].source == .exact
                        || head[$0].source == .cloudDict
                }.compactMap { effectiveScores[$0] }
                let exactMeanLogp = exactLogps.isEmpty
                    ? 0
                    : exactLogps.reduce(0, +)
                        / Double(exactLogps.count)
                let groupLogps = slots.compactMap {
                    effectiveScores[$0]
                }.sorted()
                let groupMedianLogp = groupLogps.isEmpty
                    ? 0
                    : groupLogps[groupLogps.count / 2]
                func blend(_ slot: Int) -> Double {
                    let model = effectiveScores[slot].map {
                        CandidatePipeline.boundedLogp(
                            $0,
                            groupMedian: groupMedianLogp)
                    } ?? 0
                    // Context-length tiering (2026-12-17
                    // audit of 15 device rerank samples):
                    // every harmful top-1 flip was at empty
                    // or near-empty context, where the model
                    // score is a prior, not evidence; with
                    // a real sentence of context the model
                    // never flipped top-1 wrongly in the
                    // sample. Exact lane already zeroes the
                    // model term at empty context; beam
                    // sentences keep half weight there (one
                    // good flip, one bad in sample -- half
                    // weight keeps clear verdicts, drops
                    // near-tie churn), and the exact extra
                    // term below only applies once the
                    // context is a clause, not a word.
                    let beamPriorFactor =
                        context.isEmpty
                        && head[slot].source == .beamClean
                        ? 0.5 : 1.0
                    var key = model
                        * Self.rerankWeight(for: head[slot].source)
                        * beamPriorFactor
                        + Double(head[slot].score)
                    if head[slot].source == .exact
                        || head[slot].source == .cloudDict {
                        if context.isEmpty {
                            // No left context: the model
                            // score is a bare prior, not
                            // contextual evidence, and a
                            // badly calibrated one (device
                            // 2026-12-17, dazi ctx empty:
                            // m 沓子 -18.28 vs 大字 -22.99 /
                            // 打字 -27.79, rare 沓子 flipped
                            // over both exact words). The
                            // engine score already carries
                            // frequency + learning, the
                            // better prior; exact words keep
                            // engine order until there is
                            // context for the model to judge.
                            // Gram below still applies (it is
                            // fragment evidence, and with no
                            // context a 2-char candidate
                            // scores 0 anyway).
                            key = Double(head[slot].score)
                        } else if context.count
                            >= Self.rerankExactExtraMinContext {
                            key += Self.rerankExactExtraWeight
                                * (model - exactMeanLogp)
                        }
                        // Short context (1-5 chars): base
                        // weight 200 only. A word or two of
                        // context does not turn the model's
                        // prior into evidence strong enough
                        // for the 434 slope; near-tie exact
                        // words still reorder at 200.
                    }
                    // Gram term: collocation score in [0, 2],
                    // same for every lane (lane isolation
                    // above still applies, so a correction
                    // guess with a strong fragment cannot
                    // cross into exact slots -- 就是他了 is
                    // exactly that trap).
                    if slot < gram.count {
                        key += Self.rerankGramWeight * gram[slot]
                    }
                    // No beam override term: it priced
                    // model evidence a second time past
                    // a 2-nat margin (beam lane at
                    // 400/nat vs exact 200), so a prior
                    // preference outweighed the engine
                    // order tenfold (2026-12-19 ihcizu:
                    // engine gap 202, model swing ~1891,
                    // 长词组 1st -> 8th). The case it was
                    // added for -- context-free learned
                    // boost vs contextual model -- is
                    // handled at the source below: the
                    // boost half of the engine score is
                    // discounted in the blend, pins
                    // (>= 1000) still hold first place.
                    key -= Double(boosts[head[slot].text]
                        ?? 0) / 2
                    return key
                }
                // Promotion gate: ranks 11-16 now score too,
                // but a tail candidate may only enter the
                // top 10 by beating the weakest top-10
                // incumbent of its group by more than
                // rerankPromotionMargin blend points;
                // otherwise it stays behind the top 10
                // (tail slots still reorder among
                // themselves). Without the gate, widening
                // the head would let the model churn the
                // visible top 10 with candidates the engine
                // ranked 11th or lower on near-ties. Swaps
                // are one-for-one against the current
                // weakest incumbent, strongest tail first;
                // the first failure ends it (later tail
                // candidates are weaker and the weakest
                // incumbent only gets stronger). Unscored
                // slots are not in the group and can neither
                // promote nor be displaced. The learned pin
                // below may still pull a tail candidate to
                // first place: strong personal learning
                // outranks the gate, as it outranked the
                // blend before.
                var topMembers = slots.filter { $0 < 10 }
                var tailMembers = slots.filter { $0 >= 10 }
                if !topMembers.isEmpty, !tailMembers.isEmpty {
                    let rankedTail = tailMembers.sorted {
                        blend($0) > blend($1)
                    }
                    for candidate in rankedTail {
                        guard let weakest = topMembers.min(by: {
                            blend($0) < blend($1)
                        }), blend(candidate) > blend(weakest)
                            + Self.rerankPromotionMargin
                        else { break }
                        topMembers.removeAll { $0 == weakest }
                        topMembers.append(candidate)
                        tailMembers.removeAll { $0 == candidate }
                        tailMembers.append(weakest)
                    }
                }
                var rankedTop = topMembers.sorted {
                    blend($0) > blend($1)
                }
                // Flip gate over every visible slot
                // (slots 2-3 were ungated before).
                let gated = CandidatePipeline
                    .gatedGroupOrder(ranked: rankedTop) {
                        challenger, incumbent in
                        let lead: Double? =
                            if let c = effectiveScores[challenger],
                               let i = effectiveScores[incumbent] {
                                c - i
                            } else { nil }
                        return CandidatePipeline.flipAllowed(
                            contextCount: context.count,
                            engineGap: head[incumbent].score
                                - head[challenger].score,
                            blendMargin: blend(challenger)
                                - blend(incumbent),
                            modelLead: lead,
                            challengerLowEvidence:
                                head[challenger].lowEvidence,
                            challengerWordCount:
                                head[challenger].wordCount,
                            incumbentWordCount:
                                head[incumbent].wordCount,
                            incumbentPinned: pinned
                                .contains(
                                    head[incumbent].text))
                    }
                rankedTop = gated.order
                if gated.blocked > 0 {
                    // Pairs, events and leader pairs
                    // separately: the pair count alone
                    // (513 in the 1.0.57 log) reads as
                    // blocked flips but counts every
                    // churn pair in the group.
                    PerfLog.recordCounter(
                        "rerankFlipBlocked",
                        by: gated.blocked)
                    PerfLog.recordCounter(
                        "rerankFlipBlockedEvents")
                    if gated.blockedTop1 > 0 {
                        PerfLog.recordCounter(
                            "rerankFlipBlockedTop1",
                            by: gated.blockedTop1)
                    }
                }
                for (slot, source) in zip(
                    slots.filter { $0 < 10 }, rankedTop) {
                    order[slot] = head[source].text
                }
                let rankedTail = tailMembers.sorted {
                    blend($0) > blend($1)
                }
                for (slot, source) in zip(
                    slots.filter { $0 >= 10 }, rankedTail) {
                    order[slot] = head[source].text
                }
              }
            }
            // Gram-backed correction promotion. Lane
            // isolation above keeps a corrected sentence
            // from crossing clean slots on model score
            // alone, but that also buried the one case
            // correction exists for: yu'gl'hk'ys, where
            // the clean beam is ungrammatical fragments
            // (与该好用, gram 0.0) and the corrected
            // sentence is plainly the intended text
            // (应该好用, gram 0.637) -- WeChat puts it
            // second, we showed it nowhere. When gram
            // evidence is strong in absolute terms and
            // clearly beats every clean beam sentence in
            // the top 5, the best corrected sentence
            // moves to second place. Index 0 (exact or
            // best clean) never moves, fuzzy whole words
            // are not eligible (ne/dmha/gltb behaviour
            // untouched), and without gram data nothing
            // changes. Offline sweep (219 clean 3+
            // syllable samples, 129 injected typos,
            // gram >= 0.4 and lead >= 0.3): typo
            // recovery top3 65 -> 80, top5 70 -> 82,
            // clean top1/top5 unchanged, corrected-in-
            // clean-top3 9 -> 15.
            if !gram.isEmpty {
                let eligible = head.indices.filter {
                    head[$0].source == .corrected
                        && head[$0].consumed == snapshot.count
                        && $0 < gram.count
                }
                if let best = eligible.max(by: {
                    gram[$0] < gram[$1]
                }), gram[best] >= Self.correctionGramFloor,
                   order.filter({ $0 == head[best].text }).count == 1,
                   let at = order.firstIndex(of: head[best].text),
                   at >= 3 {
                    let cleanGram = order.prefix(5).compactMap {
                        text -> Double? in
                        guard let slot = head.firstIndex(where: {
                            $0.text == text
                                && $0.source == .beamClean
                        }), slot < gram.count else { return nil }
                        return gram[slot]
                    }.max() ?? 0
                    if gram[best] - cleanGram
                        >= Self.correctionGramLead {
                        order.remove(at: at)
                        order.insert(head[best].text,
                                     at: min(1, order.count))
                    }
                }
            }
            // Beam-over-exact promotion. Exact whole words
            // lead the engine list unconditionally, and the
            // rerank blend cannot overturn them: exact
            // scores are raw frequencies (~6100) while beam
            // scores carry boundary costs (~-6500), a
            // 12000-point scale gap no model verdict can
            // cross at weight 200 (bfdidamoxy: exact
            // 阵地打模型 e6100 m-32.3 stayed first over
            // beam 本地大模型 e-6485 m-21.1, gram 0.40 vs
            // 0.88). Normalising by segments was measured
            // and rejected offline (top1 171->86: it refunds
            // the anti-fragmentation boundary cost). Instead
            // the same evidence gate as correction
            // promotion: when the best clean beam sentence
            // beats the leading exact word on BOTH gram
            // (>=0.4, lead >=0.3) and model logp (lead
            // >=3 nats), it takes first place. A real exact
            // whole word (记不住) has gram and model on its
            // side and is never displaced; a learned phrase
            // pin (score >= 100000) and pinned words are
            // exempt. Without gram or model data nothing
            // changes.
            if !gram.isEmpty, let topText = order.first,
               let topSlot = head.firstIndex(where: {
                   $0.text == topText
               }), head[topSlot].source == .exact,
               // Scope: long-phrase exact tail garbage
               // only. A 2-char exact whole word is a
               // real word; beam fragments must win it
               // through the flip gate, not around it
               // (liyn: 里因 over 李因, gate said no).
               topText.count >= 3,
               head[topSlot].score < 100_000,
               !pinned.contains(topText),
               topSlot < gram.count,
               let topModel = effectiveScores[topSlot] {
                let beamSlots = head.indices.filter {
                    head[$0].source == .beamClean
                        && head[$0].consumed == snapshot.count
                        && $0 < gram.count
                        && effectiveScores[$0] != nil
                }
                if let best = beamSlots.max(by: {
                    gram[$0] < gram[$1]
                }), gram[best] >= Self.correctionGramFloor,
                   gram[best] - gram[topSlot]
                       >= Self.correctionGramLead,
                   let beamModel = effectiveScores[best],
                   beamModel - topModel >= 3.0,
                   let at = order.firstIndex(
                       of: head[best].text), at > 0 {
                    order.remove(at: at)
                    order.insert(head[best].text, at: 0)
                }
            }
            // Pins hold first place (2026-12-20 user
            // decision: a word taught by repeated picks
            // is what space commits), keeping their
            // relative reranked order as one block.
            // Coverage discipline: a partial-coverage
            // pin never jumps over the best
            // full-coverage exact / clean candidate --
            // typing a whole phrase must not surface a
            // single char first.
            let bestFullAt = order.firstIndex { text in
                head.first(where: { $0.text == text })
                    .map {
                        $0.consumed == snapshot.count
                            && !$0.source.isCorrection
                    } ?? false
            }
            // Move as one block in reranked order.
            let movable = order.filter {
                pinned.contains($0)
            }
            if !movable.isEmpty {
                let partial = movable.contains { word in
                    (head.first(where: { $0.text == word })?
                        .consumed ?? snapshot.count)
                        < snapshot.count
                }
                let bestFull = bestFullAt.map { order[$0] }
                order.removeAll { movable.contains($0) }
                var target = 0
                if partial, let bestFull,
                   let at = order.firstIndex(of: bestFull) {
                    target = at + 1
                }
                order.insert(contentsOf: movable,
                             at: min(target, order.count))
            }
            // Final-order coverage discipline (see
            // CoverageDiscipline): rerank slot
            // reordering ranks within consumed groups,
            // so a partial group holding head slots can
            // still surface single chars over the whole
            // phrase; the applied order passes the same
            // guarantee as the engine list.
            var byText: [String: Candidate] = [:]
            for c in head
            where byText[c.text] == nil {
                byText[c.text] = c
            }
            order = CandidatePipeline.finalize(
                order, bufferCount: snapshot.count) {
                byText[$0]
            }
            // Diagnostics formatting (16 lines, per-line
            // filter/reduce) used to run on the main
            // thread before the reorder landed -- pure
            // landing latency for a log nobody watches
            // live. Build it off-main after landing.
            let detailOrder = order
            DispatchQueue.global(qos: .utility).async {
                PerfLog.recordRerankDetail(
                    Self.rerankDetailText(
                        buffer: snapshot, context: context,
                        meta: meta, head: head,
                        scores: effectiveScores,
                        gramScores: gram, boosts: boosts,
                        pinned: pinned, order: detailOrder,
                        changed: detailOrder
                            != head.map(\.text)))
            }
            guard order != head.map(\.text) else {
                PerfLog.recordSegRerank(
                    buffer: snapshot, top: order,
                    applied: false)
                return
            }
            // Land immediately: the 60ms strip-defer
            // window turned a fast rerank into a visible
            // two-step (engine order, pause, reorder).
            // Only a finger currently down on the strip
            // defers, so the target does not move under
            // the touch; the deferred timer then applies
            // the pending order.
            if self.pendingTouchDownCount > 0,
               !self.candidateExpanded {
                self.pendingRerank = (snapshot, order)
                self.scheduleDeferredStripRefresh()
            } else {
                let applied = self.applyRerankOrder(order)
                PerfLog.recordSegRerank(
                    buffer: snapshot, top: order,
                    applied: applied)
                self.refreshTopBar()
            }
        }
        GramModel.shared.score(
            context: context,
            candidates: head.map(\.text)
        ) { scores in
            gramScores = scores
            if let modelResult {
                applyRerank(modelResult.0, modelResult.1)
            }
        }
        if thermalSkip {
            modelResult = (nil, "thermal")
            if gramScores != nil {
                applyRerank(nil, "thermal")
            }
        } else {
            VimeMLReranker.shared.score(
                context: context,
                candidates: head.map(\.text)
            ) { scores, meta in
                modelResult = (scores, meta)
                if gramScores != nil {
                    applyRerank(scores, meta)
                }
            }
        }
    }

    /// Blend points a rank 11-16 candidate must beat the
    /// weakest top-10 incumbent of its rerank group by to be
    /// promoted into the top 10 (see runRerank). 300 is 1.5
    /// log units at the current weight of 200: a clear model
    /// preference, not a near-tie. Revisit if the lane
    /// weights below are fitted away from 200, since the
    /// margin is in blend points, not nats.
    private static let rerankPromotionMargin = 300.0

    /// Model weight per lane in the rerank blend
    /// (blend = engine score + weight * logp). Split so a
    /// replay set can fit exact words separately from beam
    /// sentences and correction guesses: exact scores are
    /// raw frequencies, beam scores are compressed by the
    /// boundary cost, so one weight need not suit both.
    /// All three are 200 -- the long-standing single weight
    /// -- until that fitting exists; do not tune them by
    /// feel. Note the cross-lane effect when they diverge:
    /// logp is negative, so a larger exact weight also
    /// pushes exact candidates down against beam sentences
    /// at equal logp, not only spreads exact candidates
    /// among themselves. The fitting has to account for
    /// that, which is exactly why the values stay equal
    /// until measured.
    private static let rerankExactWeight = 200.0
    /// Extra exact-lane weight above the base 200,
    /// applied to logp centred on the group's exact
    /// mean (see blend): 200 + 234 = 434 = 1000/ln(10),
    /// the dictionary score's log-prior slope.
    private static let rerankExactExtraWeight = 234.0
    /// Minimum context length (chars) for the exact
    /// extra term: below a clause the model score is
    /// still mostly prior (see blend).
    private static let rerankExactExtraMinContext = 6
    private static let rerankBeamWeight = 200.0
    private static let rerankCorrectionWeight = 200.0

    /// Gram collocation weight in the rerank blend
    /// (blend += weight * gramScore, gramScore in [0, 2]).
    /// Conservative first value: the verified error-case
    /// gaps are 0.31-0.50 gram units, so 300 contributes
    /// roughly 100-150 blend points -- enough to break
    /// near-ties the engine and model leave, not enough to
    /// overturn a clear frequency verdict alone. Fit it on
    /// the replay set (the gram-weight sweep in
    /// tools/replay_rerank.py over the g= field) once
    /// enough device logs accumulate; do not tune by feel.
    private static let rerankGramWeight = 300.0

    /// Gram floor and lead for promoting a corrected
    /// sentence to second place (see runRerank). Measured
    /// offline, not by feel: 0.4/0.3 was the knee where
    /// typo recovery rose sharply with clean top1/top5
    /// unchanged; looser (0.3/0.2) cost a clean top5 hit,
    /// stricter (0.5/0.4) gave back a third of the gain.
    private static let correctionGramFloor = 0.4
    private static let correctionGramLead = 0.3

    private static func rerankWeight(
        for source: Candidate.Source
    ) -> Double {
        switch source {
        case .exact, .cloudDict: return rerankExactWeight
        case .beamClean: return rerankBeamWeight
        case .fuzzy, .corrected: return rerankCorrectionWeight
        }
    }

    /// The last sentence of `text`, for rerank conditioning:
    /// everything after the final sentence boundary
    /// (。！？；… ! ? ; or a newline; no ASCII period, which
    /// is as often a decimal or abbreviation as a sentence
    /// end in mixed typing). A context ending at a boundary
    /// keeps the boundary (plus any closing quotes after
    /// it), so the model still sees a sentence is starting
    /// instead of conditioning on nothing or on a lone
    /// quote. The 64-character cap is the same keepContext
    /// cap as before; the cut only shrinks. Commas and 、
    /// are clause breaks, not sentence boundaries, and stay.
    private static func lastSentenceContext(
        _ text: String
    ) -> String {
        let boundaries: Set<Character> = ["。", "！", "？",
                                          "；", "…", "\n",
                                          "!", "?", ";"]
        guard let at = text.lastIndex(where: {
            boundaries.contains($0)
        }) else { return keepContext(text) }
        let tail = text[text.index(after: at)...]
        let closers: Set<Character> = ["”", "’", "\"", "'",
                                       "）", ")", "】", "]",
                                       "」", "』", " "]
        if tail.allSatisfy({ closers.contains($0) }) {
            return keepContext(String(text[at...]))
        }
        return keepContext(String(tail))
    }

    /// Diagnostics text for PerfLog (no behaviour): one header
    /// line plus one line per head candidate with its rank before
    /// and after, engine score, model logp and source.
    private static func rerankDetailText(
        buffer: String, context: String, meta: String,
        head: [Candidate], scores: [Double?],
        gramScores: [Double],
        boosts: [String: Int], pinned: [String],
        order: [String], changed: Bool
    ) -> String {
        let tail = String(context.suffix(24))
            .replacingOccurrences(of: "\n", with: "\\n")
        var header = "\(buffer) changed=\(changed)"
        header += " ctx[\(context.count)]=\"\(tail)\" \(meta)"
        if !pinned.isEmpty {
            header += " pin=" + pinned.joined(separator: ",")
        }
        var lines: [String] = [header]
        for (index, candidate) in head.enumerated() {
            let source: String
            if candidate.score >= 100_000 {
                source = "phrase"
            } else {
                switch candidate.source {
                case .exact: source = "exact"
                case .beamClean: source = "beam"
                case .fuzzy: source = "fuzzy"
                case .corrected: source = "corr"
                case .cloudDict: source = "cloudDict"
                }
            }
            let after = (order.firstIndex(of: candidate.text) ?? -1) + 1
            var line = "  b\(index + 1)>a\(after) \(candidate.text)"
            line += " c\(candidate.consumed) \(source)"
            line += " e=\(candidate.score)"
            if index < scores.count, let logp = scores[index] {
                let gramTerm = index < gramScores.count
                    ? rerankGramWeight * gramScores[index] : 0
                // bl must be the blend that actually
                // ordered the strip (CandidatePipeline
                // .rerankBlend, bounded logp included):
                // raw-logp bl made clipped outliers
                // look decisive and flipped exact
                // words look like they won on a lower
                // blend (dazi 沓子 bl=547 over 大字
                // 641).
                let beamPriorFactor = context.isEmpty
                    && candidate.source == .beamClean
                    ? 0.5 : 1.0
                // Group = same consumed + correction
                // lane, as in runRerank; median/mean
                // over that group's scored slots.
                let group = head.indices.filter {
                    head[$0].consumed == candidate.consumed
                        && head[$0].source.isCorrection
                            == candidate.source.isCorrection
                        && $0 < scores.count
                        && scores[$0] != nil
                }
                let groupLogps = group.compactMap {
                    scores[$0]
                }.sorted()
                let median = groupLogps.isEmpty ? 0
                    : groupLogps[groupLogps.count / 2]
                let exactLogps = group.filter {
                    head[$0].source == .exact
                        || head[$0].source == .cloudDict
                }.compactMap { scores[$0] }
                let exactMean = exactLogps.isEmpty ? 0
                    : exactLogps.reduce(0, +)
                        / Double(exactLogps.count)
                let blendValue = CandidatePipeline
                    .rerankBlend(
                        engineScore: candidate.score,
                        logp: logp,
                        groupMedian: median,
                        weight: rerankWeight(
                            for: candidate.source),
                        beamPriorFactor: beamPriorFactor,
                        exactLike: candidate.source
                            == .exact
                            || candidate.source
                                == .cloudDict,
                        contextCount: context.count,
                        exactMeanLogp: exactMean,
                        gramTerm: gramTerm,
                        boost: boosts[candidate.text]
                            ?? 0)
                line += String(format: " m=%.2f bl=%.0f",
                               logp, blendValue)
            } else {
                line += " m=-"
            }
            if index < gramScores.count {
                line += String(format: " g=%.2f",
                               gramScores[index])
            }
            if let boost = boosts[candidate.text], boost > 0 {
                line += " L=\(boost)"
            }
            if candidate.lowEvidence {
                line += " le=1"
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// Apply a stored rerank order if it still matches the
    /// buffer. Returns whether the list changed.
    @discardableResult
    func applyPendingRerank() -> Bool {
        guard let pending = pendingRerank else { return false }
        pendingRerank = nil
        guard viewTreeBuilt, isOnScreen,
              pending.buffer == buffer,
              candidatesBuffer == buffer else {
            PerfLog.recordSegRerank(
                buffer: pending.buffer, top: pending.order,
                applied: false)
            return false
        }
        let applied = applyRerankOrder(pending.order)
        PerfLog.recordSegRerank(
            buffer: pending.buffer, top: pending.order,
            applied: applied)
        return applied
    }

    /// Reorder candidates to match `order` (the scored
    /// head's texts, reranked). Candidates the order does
    /// not name -- cloud/LLM words inserted after scoring,
    /// and the tail beyond the scored head -- keep their
    /// exact current index; only the slots the named
    /// candidates occupy are refilled, in `order` sequence.
    /// The old leftover-to-tail merge sank a just-inserted
    /// cloud/LLM word from the head to the end of the full
    /// list whenever a pending rerank applied after it.
    /// Nothing is dropped or duplicated, however the list
    /// changed since scoring: an order text no longer in
    /// the list is skipped, a list text the order never
    /// named stays put. Duplicate texts are matched by
    /// occurrence count.
    @discardableResult
    private func applyRerankOrder(_ order: [String]) -> Bool {
        var orderCount: [String: Int] = [:]
        for text in order { orderCount[text, default: 0] += 1 }
        // Which current slots the order covers: the first
        // `orderCount[text]` occurrences of each text.
        var seenCount: [String: Int] = [:]
        var covered: [Bool] = []
        covered.reserveCapacity(candidates.count)
        var byText: [String: [Candidate]] = [:]
        for candidate in candidates {
            let occurrence = seenCount[candidate.text,
                                       default: 0]
            seenCount[candidate.text] = occurrence + 1
            let isCovered = occurrence
                < (orderCount[candidate.text] ?? 0)
            covered.append(isCovered)
            if isCovered {
                byText[candidate.text, default: []]
                    .append(candidate)
            }
        }
        // Fill sequence: `order`, minus texts whose covered
        // candidates have since left the list.
        var fillCount = byText.mapValues(\.count)
        var fill: [String] = []
        for text in order where (fillCount[text] ?? 0) > 0 {
            fill.append(text)
            fillCount[text, default: 0] -= 1
        }
        var fillIndex = 0
        var reordered: [Candidate] = []
        reordered.reserveCapacity(candidates.count)
        for (index, candidate) in candidates.enumerated() {
            if covered[index], fillIndex < fill.count,
               var queue = byText[fill[fillIndex]],
               !queue.isEmpty {
                byText[fill[fillIndex]] = Array(queue.dropFirst())
                fillIndex += 1
                reordered.append(queue.removeFirst())
            } else {
                reordered.append(candidate)
            }
        }
        guard reordered.count == candidates.count,
              reordered.map(\.text) != candidates.map(\.text)
        else { return false }
        if let oldTop = candidates.first?.text,
           let newTop = reordered.first?.text,
           oldTop != newTop,
           (candidates.first?.score ?? 0) < 100_000,
           (reordered.first?.score ?? 0) < 100_000,
           !newTop.hasPrefix(oldTop), !oldTop.hasPrefix(newTop) {
            rerankCarry = (buffer, newTop, oldTop, Date())
        }
        // A kept-position word can still be a
        // full-coverage row behind a partial (or the
        // reverse); the applied list passes the same
        // stable partition, which preserves position
        // within each coverage tier.
        candidates = CandidatePipeline.finalize(
            reordered, bufferCount: buffer.count)
        return true
    }

    /// Re-apply the last top-changing rerank to a fresh engine
    /// list while the buffer only grew from the reranked one:
    /// move the first candidate starting with the winner ahead
    /// of the first starting with the loser (same consumed
    /// length and lane only, head 10). Ranking only; the next
    /// rerank result replaces it as before.
    func applyRerankCarry() {
        guard let carry = rerankCarry else { return }
        guard buffer.hasPrefix(carry.buffer),
              Date().timeIntervalSince(carry.at) < 15 else {
            rerankCarry = nil
            return
        }
        let limit = min(candidates.count, 10)
        guard let loserAt = candidates[..<limit].firstIndex(where: {
                  $0.text.hasPrefix(carry.loser) }),
              let winnerAt = candidates[..<limit].firstIndex(where: {
                  $0.text.hasPrefix(carry.winner) }),
              winnerAt > loserAt,
              candidates[winnerAt].consumed
                  == candidates[loserAt].consumed,
              candidates[winnerAt].source.isCorrection
                  == candidates[loserAt].source.isCorrection
        else { return }
        let moved = candidates.remove(at: winnerAt)
        candidates.insert(moved, at: loserAt)
    }

    /// Long buffers: ask the model for the most likely sentence and
    /// put it first when it returns (dictionary alone cannot know
    /// phrases like 白日依山尽).
    /// LLMConfig.load reads two defaults suites; cache briefly so
    /// per-keystroke paths do not pay that on every letter.
    func currentLLMConfig() -> LLMConfig {
        if let cache = llmConfigCache,
           Date().timeIntervalSince(cache.at) < 5 {
            return cache.config
        }
        let config = LLMConfig.load()
        llmConfigCache = (Date(), config)
        return config
    }

    /// Reading admission for a cloud LLM sentence:
    /// every character must read as the buffer
    /// syllable at its position (QuanpinEngine.
    /// sentenceAligns), otherwise the sentence is
    /// not inserted at full coverage over the local
    /// candidates. Checked at every insertion site,
    /// cached or fresh.
    func llmSentenceAdmissible(
        _ sentence: String, for snapshot: String
    ) -> Bool {
        if isQuanpin {
            return QuanpinEngine.shared.sentenceAligns(
                sentence, buffer: snapshot)
        }
        let (pinyin, boundaries) =
            PinyinDisplay.decode(snapshot)
        return QuanpinEngine.shared.sentenceAligns(
            sentence, buffer: pinyin,
            boundaries: boundaries.map(\.0))
    }

    /// Insert a cached LLM sentence at index 1 without touching
    /// the strip. Returns whether it inserted. The fast-type
    /// timer calls this, then merges cloud, then rebuilds once:
    /// refreshing alone would show the unmerged list.
    func insertPendingLLMSentence() -> Bool {
        let snapshot = buffer
        guard snapshot.count >= 8,
              isQuanpin || snapshot.count % 2 == 0,
              let cached = llmSentenceCache[snapshot],
              llmSentenceAdmissible(cached, for: snapshot),
              !candidates.contains(where: { $0.text == cached })
        else { return false }
        candidates.insert(
            Candidate(text: cached, consumed: snapshot.count,
                      score: candidates.first?.score ?? 0),
            at: min(1, candidates.count))
        candidates = CandidatePipeline.finalize(
            candidates, bufferCount: snapshot.count)
        return true
    }

    /// If a sentence was cached while a finger was down, insert it
    /// now that the strip is idle. No-op if the buffer changed or
    /// the sentence is already showing.
    func surfacePendingLLMSentence() {
        if insertPendingLLMSentence() { refreshTopBar() }
    }

    func requestLLMSentence() {
        sentenceTask?.cancel()
        let snapshot = buffer
        // Shuangpin buffers are code pairs (even length);
        // quanpin buffers are pinyin letters, any length
        // once long enough to be a sentence.
        guard snapshot.count >= 8,
              isQuanpin || snapshot.count % 2 == 0 else { return }
        if let cached = llmSentenceCache[snapshot],
           llmSentenceAdmissible(cached, for: snapshot),
           !candidates.contains(where: { $0.text == cached }) {
            // Window: leave it cached. The shared timer inserts
            // it (option b) so a space mid-burst still commits
            // the local first candidate, not this sentence.
            if shouldDeferStripRefresh {
                scheduleDeferredStripRefresh()
                return
            }
            candidates.insert(
                Candidate(text: cached, consumed: snapshot.count,
                          score: candidates.first?.score ?? 0),
                at: min(1, candidates.count))
            candidates = CandidatePipeline.finalize(
                candidates, bufferCount: snapshot.count)
            refreshTopBar()
            return
        }
        let config = currentLLMConfig()
        guard config.enabled else { return }
        // Teardown (and clearLLMSuggestions) bump
        // llmGeneration and cancel sentenceTask, but a
        // task already past its sleep / inside the
        // network call may not observe cancellation;
        // without a generation check its sentence
        // landed after a teardown + reappear on the
        // same retained buffer, resurrecting a lane
        // teardown had invalidated (the reappear
        // re-request is the one that may land).
        let generation = llmGeneration
        sentenceTask = Task { [weak self] in
            // 350ms: long enough to skip mid-typing buffers, short
            // enough that the sentence lands while still composing.
            let debounceMs: UInt64 = [350, 900, 1800][self?.heatTier ?? 0]
            try? await Task.sleep(
                nanoseconds: debounceMs * 1_000_000)
            guard !Task.isCancelled else { return }
            let pinyin = self?.isQuanpin == true
                ? QuanpinEngine.shared.preview(for: snapshot)
                : PinyinDisplay.fullPinyin(for: snapshot)
            guard let sentence = try? await LLMClient.sentence(
                pinyin: pinyin, config: config),
                  !sentence.isEmpty else { return }
            await MainActor.run {
                guard let self,
                      generation == self.llmGeneration,
                      self.viewTreeBuilt,
                      self.isOnScreen,
                      self.buffer == snapshot,
                      self.llmSentenceAdmissible(
                          sentence, for: snapshot),
                      !self.candidates.contains(where: { $0.text == sentence })
                else { return }
                self.llmSentenceCache[snapshot] = sentence
                // Already cached. Inside the fast-type window leave
                // it there: the shared timer inserts and rebuilds
                // once the user pauses. Inserting now would make a
                // space mid-burst commit this sentence.
                if self.shouldDeferStripRefresh {
                    self.scheduleDeferredStripRefresh()
                    return
                }
                self.candidates.insert(
                    Candidate(text: sentence, consumed: snapshot.count,
                              score: self.candidates.first?.score ?? 0),
                    at: min(1, self.candidates.count))
                self.candidates = CandidatePipeline.finalize(
                    self.candidates, bufferCount: snapshot.count)
                self.refreshTopBar()
            }
        }
    }

    /// Preview of the composing buffer (see PinyinDisplay.preview):
    /// syllables separated by spaces. English is shown only when the
    /// candidates say so, so the preview agrees with the strip:
    /// - an IOS-9 mixed candidate (Chinese word + English word) covering the whole buffer
    ///   -> Chinese prefix + space + the English tail ("hen nice");
    /// - the whole buffer is an English word-list word (>= 3 letters)
    ///   and either has an odd length or no pure-Chinese candidate
    ///   covers it -> the word as in the list ("hello", "man").
    /// Read-only over candidates; ranking is untouched.
    private func composingPreview() -> String {
        let chars = Array(buffer)
        let full = chars.count
        for candidate in candidates where candidate.consumed == full
            && Self.isMixedChineseEnglish(candidate.text) {
            let tail = String(candidate.text.reversed()
                .prefix { $0.isASCII && $0.isLetter }.reversed())
            if tail.count >= 3, tail.count < full {
                if isQuanpin {
                    return QuanpinEngine.shared.preview(
                        for: String(
                            chars.dropLast(tail.count)))
                        + " " + tail
                }
                return PinyinDisplay.preview(
                    for: buffer, englishTailLetters: tail.count,
                    englishTail: tail)
            }
        }
        if full >= 3,
           let english = EnglishWordList.shared
               .wholeBufferEnglish(buffer) {
            let oddLength = full % 2 == 1
            let fullChinese = candidates.contains { candidate in
                candidate.consumed == full
                    && !candidate.text.isEmpty
                    && candidate.text.allSatisfy {
                        Self.isHan($0) && !$0.isASCII
                    }
            }
            if oddLength || !fullChinese {
                return english
            }
        }
        return isQuanpin
            ? QuanpinEngine.shared.preview(for: buffer)
            : PinyinDisplay.preview(for: buffer)
    }

    /// Show the composing preview (composingPreview()) in our own label
    /// at the top of the keyboard, WeChat style. Nothing is sent to the
    /// host while composing; commits are plain insertText.
    func updateComposingPreview() {
        // A landing after teardown must not touch the
        // dismantled skeleton views (see tearDownViewTree).
        guard viewTreeBuilt else { return }
        if buffer.isEmpty {
            if !previewLabel.isHidden { previewLabel.isHidden = true }
            return
        }
        let display = composingPreview()
        if previewLabel.text != display { previewLabel.text = display }
        if previewLabel.isHidden { previewLabel.isHidden = false }
        // The container/toolbar swap lives in refreshTopBar, which
        // fast typing now defers: without this the pinyin preview
        // itself waited for the deferred rebuild to become visible.
        if candidateContainer.isHidden { candidateContainer.isHidden = false }
        if !toolbarStack.isHidden { toolbarStack.isHidden = true }
    }

    /// Commit the buffer as typed letters.
    func insertRawLetters() {
        suppressHostContextCheck = true
        textDocumentProxy.insertText(autoSpaced(buffer))
        suppressHostContextCheck = false
        buffer = ""
        composingHostContext = nil
        resetComposingPicks()
        refreshCandidates()
        refreshTopBar()
    }

    func insertRawBuffer() {
        suppressHostContextCheck = true
        textDocumentProxy.insertText(autoSpaced(
            isQuanpin ? buffer
                      : PinyinDisplay.fullPinyin(for: buffer)))
        suppressHostContextCheck = false
        buffer = ""
        composingHostContext = nil
        resetComposingPicks()
        refreshCandidates()
    }

    func resetComposingPicks() {
        composingPickCode = ""
        composingPickText = ""
        composingPickCount = 0
    }

    func selectCandidate(_ candidate: Candidate) {
        let inserted = autoSpaced(Self.spacedBoundaries(candidate.text))
        suppressHostContextCheck = true
        textDocumentProxy.insertText(inserted)
        suppressHostContextCheck = false
        contextHint = lastAutoSpaceContext.map {
            Self.keepContext($0 + inserted)
        }
        if let contextHint { cachedContextBefore = contextHint }
        defer { contextHint = nil }
        // A mixed pick (很nice) is remembered only as a personal phrase
        // for its code; it must not feed Chinese word, sentence or
        // pair frequencies.
        let mixed = Self.isMixedChineseEnglish(candidate.text)
        let pickedCode = String(buffer.prefix(
            min(candidate.consumed, buffer.count)))
        if isQuanpin {
            if !mixed {
                QuanpinEngine.shared.learn(
                    code: pickedCode, word: candidate.text)
                // Association bigrams are hanzi pairs in
                // the shared Engine store; quanpin commits
                // teach them exactly like shuangpin ones.
                Engine.shared.learnSentence(candidate.text)
                Engine.shared.learnBigram(
                    previous: lastCommittedWord,
                    next: candidate.text)
            }
        } else {
            Engine.shared.learnSelection(
                code: pickedCode, text: candidate.text,
                previousWord: lastCommittedWord, mixed: mixed)
            if !mixed {
                // Double-write: the ranking engine
                // learns under the decoded pinyin it
                // ranked; Engine's store keeps code /
                // context / bigram / phrase learning.
                QuanpinEngine.shared.learn(
                    code: PinyinDisplay.decode(
                        pickedCode).pinyin,
                    word: candidate.text)
            }
        }
        // Learning just changed ranking inputs; the flush guard
        // must not treat the pre-learning list as current.
        candidatesBuffer = nil
        lastCommittedWord = candidate.text
        composingPickCode += pickedCode
        composingPickText += candidate.text
        composingPickCount += 1
        buffer = String(buffer.dropFirst(candidate.consumed))
        // Partial pick: the composition continues in the
        // same field at the new cursor; recapture. Full
        // pick: composition over, fingerprint dies.
        if buffer.isEmpty {
            composingHostContext = nil
        } else {
            captureComposingHostContext()
        }
        if !buffer.isEmpty {
            expandResetPending = true
            // Partial pick: compute the remaining buffer's
            // candidates asynchronously instead of flushing on
            // the main thread. candidatesBuffer stays nil, so
            // tapping the stale list still flushes first via
            // selectCandidateTapped.
            updateComposingPreview()
            scheduleCandidateRefresh()
            requestLLMSentence()
            return
        }
        refreshCandidates()
        if buffer.isEmpty {
            // The composition is finished. If it took several
            // partial picks to assemble, remember the whole
            // hand-made word under the full code that was typed
            // (bibi -> 屄屄), not just each fragment.
            if composingPickCount > 1 {
                if isQuanpin {
                    QuanpinEngine.shared.learn(
                        code: composingPickCode,
                        word: composingPickText)
                } else {
                    Engine.shared.learnPhrase(
                        code: composingPickCode,
                        text: composingPickText)
                    QuanpinEngine.shared.learn(
                        code: PinyinDisplay.decode(
                            composingPickCode).pinyin,
                        word: composingPickText)
                }
            }
            resetComposingPicks()
            showLocalAssociations()
            scheduleAssociations()
            // Commit ends the typing burst without going
            // through scheduleCandidateRefresh, so idle
            // arena relief was never armed after a pick;
            // and continuous use never reaches the 4s
            // idle gate, so sweep at this boundary too.
            scheduleIdleArenaRelief()
            scheduleCommitArenaRelief()
        }
    }

}
