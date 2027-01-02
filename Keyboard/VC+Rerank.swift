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
        // Thermal serious/critical skips the neural
        // model; engine order stands (the LM already
        // rides the engine ranking).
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
        let head = CandidatePipeline.rerankHead(candidates)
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
        // Pin/L ride the candidate (own consumed
        // key at pricing); no full-buffer re-lookup.
        let pinned = CandidatePipeline
            .pinnedTexts(head)
        // The LM rides the engine ranking; the old
        // GramModel term is retired so grammar is not
        // double-counted. Model scores are the only
        // rerank signal.
        let dispatchedAt = CFAbsoluteTimeGetCurrent()
        let applyRerank = { [weak self] (
            scores: [Double?]?, meta: String
        ) in
            // Landing latency (dispatch -> apply entry:
            // queue wait + inference + main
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
            guard scores != nil else {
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
                effectiveScores[$0] != nil
                && !head[$0].text.allSatisfy {
                    $0.isASCII
                }
            }
            // Blend per head slot, computed once in
            // the group loop below and handed to the
            // PerfLog detail as-is: detail used to
            // recompute it with its own group口径
            // (ASCII slots included, sorting excludes
            // them) and the two drifted. Slots that
            // never entered a group (ASCII, singleton,
            // unscored) stay nil and log no bl=.
            var blends = [Double?](
                repeating: nil, count: head.count)
            // One scale, no lane isolation (root
            // cure R5): candidates group only by
            // consumed length (model logp sums are
            // not comparable across lengths); exact,
            // beam and cloud rows compete in one
            // blend. No flip gate, no promotion
            // margin: blend order is the order.
            // Rerank is default-off since the
            // upstream-original switch (2026-12-27);
            // this path runs only if re-enabled.
            for consumed in Set(scoredSlots.map {
                head[$0].consumed
            }) {
                let slots = scoredSlots.filter {
                    head[$0].consumed == consumed
                }
                guard slots.count > 1 else { continue }
                let groupLogps = slots.compactMap {
                    effectiveScores[$0]
                }.sorted()
                let groupMedianLogp = groupLogps.isEmpty
                    ? 0
                    : groupLogps[groupLogps.count / 2]
                // learnInScore rides in nats; the
                // blend's boost term is points.
                let groupMeanBoost = slots.reduce(0.0) {
                    $0 + head[$1].learnInScore
                        * Candidate.pointsPerNat
                } / Double(slots.count)
                for slot in slots {
                    blends[slot] = CandidatePipeline
                        .rerankBlend(
                            engineScore: head[slot].score,
                            logp: effectiveScores[slot],
                            groupMedian: groupMedianLogp,
                            boost: head[slot].learnInScore
                                * Candidate.pointsPerNat,
                            groupMeanBoost: groupMeanBoost)
                }
                let ranked = slots.sorted {
                    (blends[$0] ?? 0) > (blends[$1] ?? 0)
                }
                for (slot, source) in zip(
                    slots.sorted(), ranked) {
                    order[slot] = head[source].text
                }
            }
            var byText: [String: Candidate] = [:]
            for c in head
            where byText[c.text] == nil {
                byText[c.text] = c
            }
            // Pins hold first place (2026-12-20 user
            // decision: a word taught by repeated picks
            // is what space commits), as one block;
            // see pinBlockOrder for the coverage rule.
            order = LibimeBridge.pinBlockOrder(
                order, pinned: pinned,
                bufferCount: snapshot.count) {
                byText[$0]?.consumed
            }
            // Final-order coverage discipline (see
            // CoverageDiscipline): rerank slot
            // reordering ranks within consumed groups,
            // so a partial group holding head slots can
            // still surface single chars over the whole
            // phrase; the applied order passes the same
            // guarantee as the engine list.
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
                        blends: blends,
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
        if thermalSkip {
            applyRerank(nil, "thermal")
        } else {
            VimeMLReranker.shared.score(
                context: context,
                candidates: head.map(\.text)
            ) { scores, meta in
                applyRerank(scores, meta)
            }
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
        blends: [Double?],
        pinned: [String],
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
                case .engineExact: source = "exact"
                case .engineSentence: source = "beam"
                case .cloudDict: source = "cloudDict"
                case .english: source = "english"
                case .calculator: source = "calc"
                case .learnedPhrase: source = "phrase"
                }
            }
            let after = (order.firstIndex(of: candidate.text) ?? -1) + 1
            var line = "  b\(index + 1)>a\(after) \(candidate.text)"
            line += " c\(candidate.consumed) \(source)"
            line += " e=\(candidate.score)"
            if index < scores.count,
               let logp = scores[index] {
                line += String(format: " m=%.2f", logp)
            } else {
                line += " m=-"
            }
            // bl is the blend ordering computed, not a
            // recomputation: raw-logp bl made clipped
            // outliers look decisive and flipped exact
            // words look like they won on a lower blend
            // (dazi 沓子 bl=547 over 大字 641).
            if index < blends.count,
               let blendValue = blends[index] {
                line += String(format: " bl=%.0f",
                               blendValue)
            }
            if candidate.learnInScore > 0 {
                line += String(
                    format: " L=%.0f",
                    candidate.learnInScore
                        * Candidate.pointsPerNat)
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
                  == candidates[loserAt].consumed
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
    /// syllable at its position (reverse lookup,
    /// schema-aware), otherwise the sentence
    /// is not inserted at full coverage over the
    /// local candidates. Checked at every insertion
    /// site, cached or fresh.
    func llmSentenceAdmissible(
        _ sentence: String, for snapshot: String
    ) -> Bool {
        LibimeBridge.shared.sentenceAligns(
            sentence, buffer: snapshot,
            quanpin: isQuanpin, nineGrid: isNineGrid)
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
            at: min(3, candidates.count))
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
                at: min(3, candidates.count))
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
        // Nine-grid: the LLM reads syllables, not
        // digits -- captured here on the main
        // thread, where candidates are consistent.
        let ninePinyin = isNineGrid
            ? composingPreview() : nil
        sentenceTask = Task { [weak self] in
            // 350ms: long enough to skip mid-typing buffers, short
            // enough that the sentence lands while still composing.
            let debounceMs: UInt64 = [350, 900, 1800][self?.heatTier ?? 0]
            try? await Task.sleep(
                nanoseconds: debounceMs * 1_000_000)
            guard !Task.isCancelled else { return }
            let pinyin = ninePinyin
                ?? (self?.isQuanpin == true
                    ? LibimeBridge.shared.preview(
                        for: snapshot, quanpin: true)
                    : PinyinDisplay.fullPinyin(
                        for: snapshot))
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
                    at: min(3, self.candidates.count))
                self.candidates = CandidatePipeline.finalize(
                    self.candidates, bufferCount: snapshot.count)
                self.refreshTopBar()
            }
        }
    }

    /// Cloud LLM candidate rerank (2026-12-29):
    /// pause-triggered, full input-box text as
    /// context, model only reorders the head.
    /// Highlighted/expanded/finger-down states
    /// are never touched; pin and personal words
    /// keep their slots (CandidatePipeline);
    /// any failure keeps the local order.
    func requestCloudRerank() {
        cloudRerankTask?.cancel()
        let snapshot = buffer
        guard snapshot.count >= 4, !candidateExpanded,
              pendingTouchDownCount == 0 else { return }
        let config = currentLLMConfig()
        guard config.isReady else { return }
        let head = Array(candidates.prefix(8))
        guard head.count > 1,
              head.contains(where: {
                  $0.consumed == snapshot.count
              }) else { return }
        let generation = llmGeneration
        cloudRerankTask = Task { [weak self] in
            // Pause trigger: only fire once typing
            // has settled, never per keystroke.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self
            else { return }
            // Host context and preview are read only
            // now, once typing settled and the task
            // survived: documentContext is a
            // synchronous XPC round trip to the host,
            // and reading it (twice) plus
            // composingPreview before the sleep put
            // that cost on every keystroke the 350ms
            // debounce then threw away. Both reads
            // belong on the main thread
            // (textDocumentProxy, candidates).
            let context = await MainActor.run {
                () -> (before: String, after: String,
                       pinyin: String)? in
                guard self.buffer == snapshot,
                      !self.shouldDeferStripRefresh,
                      !self.candidateExpanded,
                      self.pendingTouchDownCount == 0
                else { return nil }
                return (
                    String((self.textDocumentProxy
                        .documentContextBeforeInput ?? "")
                        .suffix(2000)),
                    String((self.textDocumentProxy
                        .documentContextAfterInput ?? "")
                        .prefix(2000)),
                    self.composingPreview())
            }
            guard !Task.isCancelled, let context
            else { return }
            guard let order = try? await LLMClient
                .rerankCandidates(
                    before: context.before,
                    after: context.after,
                    pinyin: context.pinyin,
                    candidates: head.map(\.text),
                    config: config) else { return }
            await MainActor.run {
                guard generation == self.llmGeneration,
                      self.viewTreeBuilt, self.isOnScreen,
                      self.buffer == snapshot,
                      !self.candidateExpanded,
                      self.pendingTouchDownCount == 0,
                      !self.shouldDeferStripRefresh,
                      Array(self.candidates.prefix(8))
                          .map(\.text) == head.map(\.text)
                else { return }
                self.candidates = CandidatePipeline
                    .cloudReranked(self.candidates,
                                   order: order)
                self.candidates = CandidatePipeline.finalize(
                    self.candidates,
                    bufferCount: snapshot.count)
                PerfLog.recordCounters(
                    [("cloudRerankLanded", 1)])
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
        if isNineGrid {
            // Digits preview as the reading the strip
            // is offering: the top full-coverage
            // candidate's syllables. Before candidates
            // land (or with no full reading) the digit
            // segments stand, never a guessed reading.
            if let top = candidates.first(where: {
                $0.consumed == full
                    && !$0.intendedCode.isEmpty
            }) {
                return top.intendedCode
            }
            return LibimeBridge.shared.preview(
                for: buffer, quanpin: true,
                nineGrid: true)
        }
        for candidate in candidates where candidate.consumed == full
            && Self.isMixedChineseEnglish(candidate.text) {
            let tail = String(candidate.text.reversed()
                .prefix { $0.isASCII && $0.isLetter }.reversed())
            if tail.count >= 3, tail.count < full {
                if isQuanpin {
                    return LibimeBridge.shared.preview(
                        for: String(
                            chars.dropLast(tail.count)),
                        quanpin: true)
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
            ? LibimeBridge.shared.preview(
                for: buffer, quanpin: true)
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
        // Nine-grid raw commit is the reading, not
        // the digits: top full-coverage syllables
        // joined, digits only when no reading exists.
        let raw = isNineGrid
            ? (candidates.first(where: {
                   $0.consumed == buffer.count
                       && !$0.intendedCode.isEmpty
               })?.intendedCode
                   .replacingOccurrences(of: " ",
                                         with: "")
               ?? buffer)
            : isQuanpin ? buffer
                        : PinyinDisplay.fullPinyin(
                              for: buffer)
        textDocumentProxy.insertText(autoSpaced(raw))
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
                LibimeBridge.shared.learn(
                    intendedCode: candidate.intendedCode
                        .isEmpty
                        ? pickedCode
                        : candidate.intendedCode,
                    text: candidate.text,
                    preceding: lastCommittedWord)
                // Association bigrams are hanzi pairs in
                // the shared Engine store; quanpin commits
                // teach them exactly like shuangpin ones.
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
                // learns under the intended syllables
                // (never the mistyped code); Engine's
                // store keeps code / context / bigram
                // / phrase learning.
                LibimeBridge.shared.learn(
                    intendedCode: candidate.intendedCode
                        .isEmpty
                        ? pickedCode
                        : candidate.intendedCode,
                    text: candidate.text,
                    preceding: lastCommittedWord)
            }
        }
        // Learning just changed ranking inputs; the flush guard
        // must not treat the pre-learning list as current.
        candidatesBuffer = nil
        LibimeBridge.shared.recordPersonal(candidate.text, committed: true)
        lastCommittedWord = candidate.text
        // Multi-pick accumulation keeps syllable
        // boundaries: the whole-word learn below
        // takes intendedCode as space-separated
        // syllables, so quanpin picks join their
        // intended codes with a space (xi + an
        // taught as "xian" made 西安 a one-syllable
        // word; nine-grid stripping the spaces had
        // the same defect, and digits would teach
        // nothing, so a nine-grid pick with no
        // reading contributes no segment).
        // Shuangpin is untouched: there the code is
        // the raw code-pair key learnPhrase looks
        // up by, and the shell resolves raw codes
        // for the libime learn.
        composingPickCode = LibimeBridge.appendPickCode(
            composingPickCode,
            segment: isQuanpin
                ? (candidate.intendedCode.isEmpty
                    ? (isNineGrid ? "" : pickedCode)
                    : candidate.intendedCode)
                : pickedCode,
            spaced: isQuanpin)
        composingPickText += candidate.text
        composingPickCount += 1
        buffer = String(buffer.dropFirst(candidate.consumed))
        // A separator right after the pick belonged
        // to the picked syllable boundary.
        if buffer.hasPrefix("'") {
            buffer = String(buffer.dropFirst())
        }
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
                    LibimeBridge.shared.learn(
                        intendedCode: composingPickCode,
                        text: composingPickText)
                } else {
                    Engine.shared.learnPhrase(
                        code: composingPickCode,
                        text: composingPickText)
                    LibimeBridge.shared.learn(
                        intendedCode: composingPickCode,
                        text: composingPickText)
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
