import Darwin
import UIKit

extension KeyboardViewController {
    // MARK: - Input actions

    func feedback(scale: Double = 1) {
        guard hasFullAccess else { return }
        // Key sound: the user's independent
        // choice, resolved against the theme's
        // declaration only in "theme" mode.
        ThemeSound.play(spec: ThemeSoundSpec.resolved(
            choice: Settings.keySoundChoice,
            theme: KeyStyle.palette?.sound,
            volumeScale: Settings.keySoundVolume))
        guard hapticIntensity > 0.01 else { return }
        hapticGenerator.impactOccurred(
            intensity: CGFloat(min(1, hapticIntensity * scale)))
        hapticGenerator.prepare()
    }

    func letterTapped(_ letter: String) {
        let perfT0 = CFAbsoluteTimeGetCurrent()
        defer { PerfLog.record(&PerfLog.key, perfT0) }
        pendingPaste = nil
        feedback()
        calcBuffer = ""
        clearLLMSuggestions(refresh: false)
        // Nine-grid digit keys compose regardless
        // of a shift state left over from English.
        if chineseMode
            && (!shiftOn && !capsLock || isNineGrid) {
            // A fresh composition must not inherit picks from an
            // abandoned one (partial pick, then the rest deleted).
            if buffer.isEmpty {
                resetComposingPicks()
                captureComposingHostContext()
            }
            if buffer.count < 36 {
                buffer += letter.lowercased()
                lastKeyAt = Date()
                scheduleCandidateRefresh()
            } else {
                // Silent truncate felt like a dropped key. Tell the user.
                flash("已达最长输入")
            }
        } else {
            commitBuffer()
            var autoCap = false
            if !chineseMode {
                let before = textDocumentProxy.documentContextBeforeInput ?? ""
                let trimmed = before.trimmingCharacters(in: .whitespaces)
                autoCap = trimmed.isEmpty
                    || trimmed.hasSuffix(".") || trimmed.hasSuffix("!")
                    || trimmed.hasSuffix("?") || trimmed.hasSuffix("\n")
            }
            let text = (shiftOn || capsLock || autoCap)
                ? letter : letter.lowercased()
            let spaced = autoSpaced(text)
            lastLetterAutoSpaced = spaced != text
            lastKeyAt = Date()
            scheduleIdleArenaRelief()
            textDocumentProxy.insertText(spaced)
            if shiftOn && !capsLock {
                shiftOn = false
                shiftButton?.setTitle("⇧")
            }
            updateEnglishSuggestions()
        }
    }

    /// Recompute English completions from the partial
    /// word before the cursor. Direct-insert typing is
    /// unchanged; this only drives the strip. Any
    /// non-letter before the cursor (space, punctuation,
    /// Han) means no partial word and no strip.
    func updateEnglishSuggestions() {
        guard !chineseMode, panel == .letters,
              buffer.isEmpty else {
            // Chinese paths call this too (delete, space
            // undo): only touch the strip when English
            // completions were actually showing.
            if !englishSuggestions.isEmpty {
                englishSuggestions = []
                englishPrefix = ""
                refreshTopBar()
            }
            return
        }
        let before = textDocumentProxy
            .documentContextBeforeInput ?? ""
        var prefix = ""
        for character in before.reversed() {
            guard character.isASCII, character.isLetter,
                  prefix.count < 32 else { break }
            prefix.insert(character, at: prefix.startIndex)
        }
        // A longer run is not a completable word:
        // replacing only its last 32 letters would
        // corrupt it, so offer nothing.
        if prefix.count == 32,
           let earlier = before.dropLast(32).last,
           earlier.isASCII, earlier.isLetter {
            prefix = ""
        }
        englishPrefix = prefix
        // Chinese association must not resurface
        // under English typing once completions
        // clear (space/punctuation).
        if !assocSuggestions.isEmpty {
            assocSuggestions = []
        }
        englishSuggestions = prefix.isEmpty ? []
            : EnglishWordList.shared
                .completions(prefix: prefix)
                .map {
                    EnglishWordList.cased(
                        $0, typedPrefix: prefix,
                        capsLock: capsLock)
                }
        refreshTopBar()
    }

    /// Pick a completion: replace the partial word and
    /// add a trailing space (system/WeChat habit),
    /// unless the following text already starts with
    /// space, punctuation or a letter (mid-word cursor).
    func selectEnglishSuggestion(_ title: String) {
        let before = textDocumentProxy
            .documentContextBeforeInput ?? ""
        guard !englishPrefix.isEmpty,
              before.hasSuffix(englishPrefix) else {
            englishSuggestions = []
            englishPrefix = ""
            refreshTopBar()
            return
        }
        for _ in englishPrefix {
            textDocumentProxy.deleteBackward()
        }
        let after = textDocumentProxy
            .documentContextAfterInput ?? ""
        let needsSpace = after.first.map {
            !$0.isWhitespace && !$0.isPunctuation
                && !($0.isASCII && $0.isLetter)
        } ?? true
        textDocumentProxy.insertText(
            title + (needsSpace ? " " : ""))
        englishSuggestions = []
        englishPrefix = ""
        lastKeyAt = Date()
        refreshTopBar()
    }

    func shiftTapped() {
        let now = Date()
        if let last = lastShiftTap, now.timeIntervalSince(last) < 0.35 {
            capsLock.toggle()
            shiftOn = false
        } else {
            if capsLock {
                capsLock = false
            } else {
                shiftOn.toggle()
            }
        }
        lastShiftTap = now
        shiftButton?.setTitle(capsLock ? "⬆" : (shiftOn ? "⇪" : "⇧"))
    }

    /// Type a digit/operator into the text field and mirror it for
    /// candidate-bar calculation.
    func appendCalc(_ text: String) {
        commitBuffer(clearCalc: false)
        let operators: Set<Character> = [
            "+", "-", "×", "÷", "%", "*", "/"]
        if calcBuffer.contains("="),
           !(text.count == 1
             && text.first.map(operators.contains)
                 == true) {
            // A selected "expr=result" title sits in
            // the field. Continuing with an operator
            // keeps the whole title and appends to
            // it ("1365+1365=2730+365"); the earlier
            // expression is never deleted. Anything
            // else starts a fresh calculation and
            // leaves the title as field text.
            calcBuffer = ""
        } else if calcBuffer.isEmpty,
                  text.count == 1,
                  let ch = text.first,
                  operators.contains(ch),
                  let seed = Calculator
                      .trailingExpression(
                          in: textDocumentProxy
                              .documentContextBeforeInput
                              ?? "") {
            // A number/expression already in the
            // input box is the left operand.
            calcBuffer = seed
        }
        textDocumentProxy.insertText(autoSpaced(text))
        calcBuffer += text
        // Pure digit entry with no calculation result and no strip
        // currently shown needs no top-bar rebuild per key.
        if !calcCandidates.isEmpty || !candidateContainer.isHidden {
            refreshTopBar()
        }
    }

    /// Space fires on touch-down (rollover order vs letter keys),
    /// so a press that turns into a cursor drag must be undoable.
    /// Returns the undo for the branches where a drag previously
    /// did NOT commit anything (association pick, calc pick,
    /// literal space): those revert to the pre-press state.
    /// A composing candidate/raw pick returns no undo -- it stands,
    /// because drag-begin commits the buffer anyway (the old
    /// touch-up behaviour was commit-then-slide), and undoing
    /// only to re-select would double-count the learning.
    /// `commit` carries side effects that must wait until the
    /// press is confirmed not to be a drag (association bigram
    /// learning: Engine has no unlearn, so learning on
    /// touch-down would pollute it on every space-drag).
    func spaceTapped()
        -> (undo: (() -> Void)?, commit: (() -> Void)?) {
        // Space commits candidates.first below: a cloud
        // word merged by this flush must not become that
        // first pick unseen (see flushCandidateRefresh).
        flushCandidateRefresh(protectTopFromCloudMerge: true)
        feedback()
        if buffer.isEmpty, let first = assocSuggestions.first {
            // Space commits the first association word; a literal space
            // only comes after the association bar is cleared (the x).
            let assocBefore = assocSuggestions
            let llmMarkedBefore = llmMarkedWords
            let lastWordBefore = lastCommittedWord
            let result = selectAssoc(first, deferLearning: true)
            let inserted = result.inserted
            let undo: () -> Void = { [weak self] in
                guard let self, self.buffer.isEmpty,
                      (self.textDocumentProxy
                        .documentContextBeforeInput ?? "")
                        .hasSuffix(inserted) else { return }
                for _ in inserted {
                    self.textDocumentProxy.deleteBackward()
                }
                self.assocSuggestions = assocBefore
                self.llmMarkedWords = llmMarkedBefore
                self.lastCommittedWord = lastWordBefore
                self.refreshTopBar()
            }
            return (undo, result.commitLearning)
        } else if buffer.isEmpty, let first = calcCandidates.first {
            let expression = calcBuffer
            selectCalcCandidate(first)
            let undo: () -> Void = { [weak self] in
                guard let self, self.buffer.isEmpty,
                      self.calcBuffer == first,
                      (self.textDocumentProxy
                        .documentContextBeforeInput ?? "")
                        .hasSuffix(first) else { return }
                for _ in first {
                    self.textDocumentProxy.deleteBackward()
                }
                self.textDocumentProxy.insertText(expression)
                self.calcBuffer = expression
                self.refreshTopBar()
            }
            return (undo, nil)
        } else if !buffer.isEmpty {
            if let first = candidates.first {
                selectCandidate(first)
            } else {
                insertRawBuffer()
            }
            return (nil, nil)
        } else {
            let calcBefore = calcBuffer
            let lastTapBefore = lastSpaceTapAt
            calcBuffer = ""
            let now = Date()
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            let inserted: String
            let deleted: String
            if let last = lastSpaceTapAt, now.timeIntervalSince(last) < 0.35,
               before.hasSuffix(" ") {
                // Double-space inserts a period, WeChat/system style.
                textDocumentProxy.deleteBackward()
                inserted = chineseMode ? "。" : ". "
                deleted = " "
                textDocumentProxy.insertText(inserted)
                lastSpaceTapAt = nil
            } else {
                inserted = " "
                deleted = ""
                textDocumentProxy.insertText(inserted)
                lastSpaceTapAt = now
            }
            updateEnglishSuggestions()
            let undo: () -> Void = { [weak self] in
                guard let self, self.buffer.isEmpty,
                      (self.textDocumentProxy
                        .documentContextBeforeInput ?? "")
                        .hasSuffix(inserted) else { return }
                for _ in inserted {
                    self.textDocumentProxy.deleteBackward()
                }
                if !deleted.isEmpty {
                    self.textDocumentProxy.insertText(deleted)
                }
                self.calcBuffer = calcBefore
                self.lastSpaceTapAt = lastTapBefore
                self.updateEnglishSuggestions()
            }
            return (undo, nil)
        }
    }

    /// Tap is send: commit the best candidate, then return. In a
    /// send/search field the host treats the return as send.
    func returnTapped() {
        flushCandidateRefresh(protectTopFromCloudMerge: true)
        if !buffer.isEmpty {
            // Return while composing commits the raw letters (nihk).
            insertRawLetters()
            return
        }
        commitBuffer()
        calcBuffer = ""
        clearLLMSuggestions(refresh: false)
        textDocumentProxy.insertText("\n")
        updateEnglishSuggestions()
    }

    /// Long press is newline.
    func newlineTapped() {
        feedback()
        if !buffer.isEmpty {
            insertRawLetters()
            return
        }
        commitBuffer()
        calcBuffer = ""
        textDocumentProxy.insertText("\n")
        updateEnglishSuggestions()
    }

    /// Candidate computation used to run synchronously inside
    /// touchesBegan, so every key-down paid engine + layout
    /// before the next touch could be processed (不跟手,
    /// occasional dropped-feeling letters at speed). The letter
    /// itself lands in buffer immediately and the preview
    /// follows; the search runs on candidateQueue and only the
    /// latest generation's result is applied. Space/return/
    /// commit flush first; a tap on a stale list flushes too
    /// (selectCandidateTapped).
    /// True while a finger is down, or within the window of the
    /// last letter or delete. The window covers the gap between
    /// keys where the count is briefly zero. Never while the
    /// expanded grid is open: the grid must track the buffer.
    var shouldDeferStripRefresh: Bool {
        if candidateExpanded { return false }
        if pendingTouchDownCount > 0 { return true }
        return Date().timeIntervalSince(lastKeyAt) < Self.stripDeferWindow
    }

    /// One refresh after the window. Rescheduled by every
    /// deferred landing, so a burst collapses to a single
    /// rebuild. Surfaces a cached LLM sentence and merges cloud
    /// words first: those were stored without a strip rebuild,
    /// and refreshing alone would show the unmerged list.
    func scheduleDeferredStripRefresh() {
        stripRefreshTimer?.invalidate()
        stripRefreshTimer = Timer.scheduledTimer(
            withTimeInterval: Self.stripDeferWindow, repeats: false
        ) { [weak self] _ in
            guard let self, self.viewTreeBuilt,
                  self.isOnScreen else { return }
            if self.shouldDeferStripRefresh {
                self.scheduleDeferredStripRefresh()
                return
            }
            _ = self.insertPendingLLMSentence()
            self.mergeCloudDictCandidates(refresh: false)
            self.applyPendingRerank()
            self.refreshTopBar()
        }
    }

    /// Long sessions without a hide never returned arena
    /// pages: relief only ran on hide/pressure/heavy-panel
    /// close, so allocated stayed at the session peak
    /// (104MB allocated vs 27MB in use, frag 77). After
    /// typing settles with an empty buffer, hand pages
    /// back at most once per 30s; the next keystroke
    /// cancels the pending sweep, so it never lands in
    /// the typing path.
    func scheduleIdleArenaRelief() {
        // Arm once, never cancel-and-reschedule per
        // keystroke: scheduleCandidateRefresh calls this
        // on every key, so the old cancel+4s pattern meant
        // a long continuous session (2026-12-15 log:
        // mem 47.8, frag 70.9, allocated 96 vs inUse 25)
        // never reached the sweep, and a fire that found
        // a non-empty buffer or the 30s throttle dropped
        // the sweep entirely instead of re-arming.
        guard idleReliefWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.idleReliefWork = nil
            let now = Date()
            let idleFor = now.timeIntervalSince(self.lastKeyAt)
            // No buffer-empty gate: long-sentence typing
            // pauses to think with a non-empty buffer, and
            // that was exactly when the sweep never ran
            // (2026-12-15 long-use log mem 41.7/frag 73
            // after the arm-once fix). 4s with no key is
            // idle enough; relief does not touch the
            // buffer or candidates.
            if idleFor < 4 {
                self.scheduleIdleArenaRelief()
                return
            }
            let sinceRelief = now.timeIntervalSince(
                self.lastIdleRelief)
            if sinceRelief < 8 {
                self.scheduleIdleArenaRelief()
                return
            }
            self.performArenaRelief(idle: true)
        }
        idleReliefWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 4, execute: work)
    }

    /// One sweep: hand arena pages back and cap the
    /// expand pool. It deliberately does NOT trim the
    /// engine/strip/cloud/gram caches any more: the
    /// 8s sentence-boundary sweep halving every cache
    /// and the next keys refilling them was itself an
    /// alloc/free churn generator scattering live
    /// buckets through the arena (2026-12-15 long-use
    /// log mem 57.0/peak 61.7/frag 75.1 with the caches
    /// themselves under 1MB -- trim/refill cycles, not
    /// cache size, were the problem). Cache trims stay
    /// on hide/pressure (trimMemory), where the refill
    /// cost is paid once per appearance, and every
    /// cache remains byte/count bounded by quota.
    /// Main-thread, throttled by callers to once/8s.
    private func performArenaRelief(
        idle: Bool = false
    ) {
        lastIdleRelief = Date()
        // Idle sweep also drops prefill KV (was
        // hide-only; async, pages return by next
        // sweep). Commit sweeps keep the prefix.
        if idle {
            VimeMLReranker.shared.trimPrefill()
        }
        // One pool quota everywhere (hide/close/sweep
        // all keep 96): the sweep's tighter 32 cap
        // freed buttons the next expansion re-pooled,
        // and release/re-pool churn is exactly what
        // the 1.0.27 allocsteps priced -- every
        // subsystem boundary stepped allocated +4.0
        // (one malloc segment) while inUse rose with
        // first-touch resident pools. Expand-full
        // list still clears through the registry.
        if !candidateExpanded {
            trimExpandPoolsToQuota()
            cacheRegistry.clear(group: "expandFull")
        }
        ArenaRelief.boundary(counted: true)
        // Stamp after relief, like every other boundary:
        // before it, the step priced all drift since the
        // last stamp as sweep allocation.
        PerfLog.recordAllocStep("sweep")
    }

    /// Sentence-boundary sweep (2026-12-15 long-use log
    /// mem 46.0/peak 56.8/frag 69.6, allocated 96.1 --
    /// the same plateau as before the idle fixes): in
    /// continuous chat use the pauses between bursts
    /// are under the 4s idle gate, so the idle sweep
    /// still never lands and the arena sits at its
    /// peak. A commit that empties the buffer is the
    /// natural boundary: sweep on the next runloop
    /// (never in the key path), at most once per 30s.
    func scheduleCommitArenaRelief() {
        // 8s, not 30s: at 30s a continuous chat burst
        // re-grows the arena to its peak between sweeps
        // and every log sample lands on the peak (mem
        // 55.3/peak 59, allocated 108 vs inUse 36.6).
        // Sentence boundaries are frequent and the sweep
        // is next-runloop, off the key path.
        guard Date().timeIntervalSince(lastIdleRelief)
            >= 8 else { return }
        // Drain candidateQueue first: relief while a
        // compute is in flight cannot return pages its
        // transients still pin.
        candidateQueue.async { [weak self] in
            DispatchQueue.main.async {
                guard let self,
                      Date().timeIntervalSince(
                          self.lastIdleRelief) >= 8
                else { return }
                self.performArenaRelief()
            }
        }
    }

    func scheduleCandidateRefresh() {
        scheduleIdleArenaRelief()
        requestCloudDictCandidates()
        candidateStateLock.lock()
        candidateGeneration &+= 1
        let generation = candidateGeneration
        candidateStateLock.unlock()
        let snapshot = buffer
        // Captured here, on the main thread, with the buffer:
        // the search below runs on candidateQueue and must
        // not read controller state from there. Context
        // learning keys on this word (Engine.candidates).
        let previousWord = lastCommittedWord
        let quanpinSnapshot = isQuanpin
        let nineSnapshot = isNineGrid
        let expandedSnapshot = candidateExpanded
        let filterSnapshot = expandFilterConsumed
        // Preview follows the buffer immediately. Candidates
        // catch up when this generation's search finishes.
        updateComposingPreview()
        candidateQueue.async { [weak self] in
            guard let self else { return }
            self.candidateStateLock.lock()
            let current = self.candidateGeneration
            self.candidateStateLock.unlock()
            guard current == generation else { return }
            // Capture the dictionary generation the search runs
            // against, before computing. Reading it when the
            // result lands would label an old-dictionary result
            // as current if a swap happened in between, and the
            // flush guard would then skip recomputing.
            let dictGeneration = (nineSnapshot
                ? 2_000_000
                : quanpinSnapshot ? 1_000_000 : 0)
                + LibimeBridge.shared.generation
            let perfT0 = CFAbsoluteTimeGetCurrent()
            let result = self.engineCandidates(
                for: snapshot, previousWord: previousWord,
                quanpin: quanpinSnapshot,
                nineGrid: nineSnapshot)
            PerfLog.recordCompute(
                perfT0, bufferCount: snapshot.count,
                quanpin: quanpinSnapshot,
                nineGrid: nineSnapshot)
            // Alloc-step boundary (compute/codeCorr/
            // expand): drift billed to its owner.
            PerfLog.recordAllocStep("compute")
            // Grid open: prepare the full set here, on the
            // candidate queue, so the main-thread grid
            // rebuild never computes it (or waits on the
            // engine lock) inside strip timing.
            var preparedFull: [Candidate]?
            var preparedFullKey = ""
            if expandedSnapshot {
                let filterBuffer = filterSnapshot == 0
                    ? snapshot
                    : String(snapshot.prefix(filterSnapshot))
                preparedFullKey = filterBuffer + "\u{1}"
                    + previousWord + "\u{1}"
                    + String(dictGeneration)
                let fullT0 = CFAbsoluteTimeGetCurrent()
                preparedFull = self.engineFullCandidates(
                    for: filterBuffer,
                    previousWord: previousWord,
                    quanpin: quanpinSnapshot,
                    nineGrid: nineSnapshot)
                PerfLog.recordStage(
                    nineSnapshot ? "full-ng"
                        : quanpinSnapshot
                            ? "full-qp" : "full-sp",
                    fullT0)
                PerfLog.recordAllocStep("expandFull")
            }
            DispatchQueue.main.async {
                self.candidateStateLock.lock()
                let still = self.candidateGeneration
                self.candidateStateLock.unlock()
                guard still == generation,
                      self.viewTreeBuilt, self.isOnScreen,
                      self.buffer == snapshot else { return }
                self.dismissResetPopup()
                self.candidates = result
                if let preparedFull {
                    self.expandFullCacheKey = preparedFullKey
                    self.expandFullCache = preparedFull
                }
                PerfLog.recordSeg(buffer: snapshot,
                                  top: result.map(\.text))
                self.applyRerankCarry()
                self.candidatesBuffer = snapshot
                self.candidatesDictGeneration = dictGeneration
                self.mergeCloudDictCandidates(refresh: false)
                self.updateComposingPreview()
                // Local candidates rebuild the strip on every
                // landing: deferring them left the strip stale
                // for the whole burst, which is unusable. Only
                // cloud/LLM extras defer to the timer.
                self.refreshTopBar()
                self.requestRerank()
                self.requestLLMSentence()
                self.requestCloudRerank()
            }
        }
    }

    /// Space and return need the candidates for the buffer as it
    /// is right now. Compute on this thread and invalidate any
    /// search already queued, so a late result cannot overwrite
    /// the list this commit just used. Always rebuilds the strip:
    /// the caller is committing or tapping, not mid-burst.
    /// `protectTopFromCloudMerge`: the commit path
    /// (space/return via commitBuffer) picks
    /// candidates.first immediately after flushing, so
    /// cloud words the user has not seen rendered must
    /// not sit above the local first choice -- space
    /// would commit an unseen word. Same defence as
    /// the LLM sentence, which only ever inserts at
    /// index 1. One merge inserts up to three cloud
    /// words, and a merge during the strip-defer
    /// window already put them in `candidates` without
    /// rendering them, so neither "demote only the
    /// first" nor "candidates.first before the flush
    /// was already cloud" is proof the user saw them:
    /// seen-ness is judged against the rendered strip
    /// (lastVisible, the exact list setStrip
    /// last drew; the open grid renders the candidate
    /// head instead). Cloud words that were rendered
    /// keep their place; other flush callers (tap
    /// re-pick by text, refresh) merge unprotected as
    /// before.
    func flushCandidateRefresh(
        protectTopFromCloudMerge: Bool = false
    ) {
        let perfT0 = CFAbsoluteTimeGetCurrent()
        defer { PerfLog.record(&PerfLog.flush, perfT0) }
        let mergeCloudForFlush = { [weak self] in
            guard let self else { return }
            // Rendered identities, captured before the
            // merge: text + consumed + source, the same
            // triple lastVisible entries carry.
            let rendered: Set<String> =
                self.candidateExpanded
                    && self.expandFilterConsumed == 0
                    && !self.expandSingleOnly
                ? Set(self.candidates.prefix(20).map {
                    "\($0.text)\u{2}\($0.consumed)"
                        + "\u{2}\($0.source)"
                })
                : Set(self.lastVisible.map {
                    "\($0.text)\u{2}\($0.consumed)"
                        + "\u{2}\($0.source)"
                })
            self.mergeCloudDictCandidates(refresh: false)
            guard protectTopFromCloudMerge,
                  let anchor = self.candidates.firstIndex(
                      where: { $0.source != .cloudDict })
            else { return }
            // Every unseen cloud word above the local
            // first choice demotes below it, in merge
            // order -- demoting only the first of up to
            // three left the second unseen cloud word
            // as the space pick. Unseen cloud words
            // already below the anchor stay put (moving
            // them up to just behind it would promote
            // them over candidates the user did see).
            var demoted: [Candidate] = []
            var kept: [Candidate] = []
            kept.reserveCapacity(self.candidates.count)
            for (index, candidate)
                in self.candidates.enumerated() {
                let identity = "\(candidate.text)"
                    + "\u{2}\(candidate.consumed)"
                    + "\u{2}\(candidate.source)"
                if index < anchor,
                   candidate.source == .cloudDict,
                   !rendered.contains(identity) {
                    demoted.append(candidate)
                } else {
                    kept.append(candidate)
                }
            }
            guard !demoted.isEmpty,
                  let keptAnchor = kept.firstIndex(
                      where: { $0.source != .cloudDict })
            else { return }
            kept.insert(contentsOf: demoted,
                        at: keptAnchor + 1)
            // Demotion can put a full-coverage cloud
            // word behind a partial local first choice;
            // the coverage invariant is finalize's to
            // restore, in the one place that owns it.
            self.candidates = CandidatePipeline.finalize(
                kept, bufferCount: self.buffer.count)
        }
        candidateStateLock.lock()
        candidateGeneration &+= 1
        candidateStateLock.unlock()
        dismissResetPopup()
        // Already showing this buffer's result against the
        // current dictionary: recomputing on the main thread
        // (and waiting on the engine lock) is pure hitch, and
        // select paths flush constantly.
        if candidatesBuffer == buffer,
           candidatesDictGeneration == engineGeneration {
            PerfLog.recordCounter("flushHit")
            mergeCloudForFlush()
            updateComposingPreview()
            refreshTopBar()
            return
        }
        PerfLog.recordCounter("flushMiss")
        candidates = engineCandidates(
            for: buffer, previousWord: lastCommittedWord)
        applyRerankCarry()
        candidatesBuffer = buffer
        candidatesDictGeneration = engineGeneration
        mergeCloudForFlush()
        updateComposingPreview()
        refreshTopBar()
    }

    /// Tap on the strip / unfiltered grid. If the list still
    /// belongs to a previous buffer (async search not landed),
    /// flush first and pick the same position in the fresh
    /// list instead of committing a stale word under the
    /// wrong code.
    func selectCandidateTapped(_ candidate: Candidate,
                                       index: Int) {
        guard candidatesBuffer != buffer
                || candidatesDictGeneration != engineGeneration
        else {
            selectCandidate(candidate)
            return
        }
        flushCandidateRefresh()
        // Only commit the word the user actually saw. If it is
        // gone from the fresh list, show the fresh list and let
        // them tap again instead of silently committing the
        // word that now sits at the same position.
        if let same = candidates.first(where: {
            $0.text == candidate.text
                && $0.consumed == candidate.consumed
        }) {
            selectCandidate(same)
        }
    }

    func refreshCandidates() {
        flushCandidateRefresh()
        requestLLMSentence()
        requestCloudRerank()
        requestCloudDictCandidates()
    }

}
