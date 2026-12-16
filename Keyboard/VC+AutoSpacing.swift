import Darwin
import UIKit

extension KeyboardViewController {
    // MARK: - Auto spacing between Chinese and English / digits


    static func isHan(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value
        else { return false }
        return (0x4E00...0x9FFF).contains(value)
            || (0x3400...0x4DBF).contains(value)
            || (0xF900...0xFAFF).contains(value)
            || (0x20000...0x3134F).contains(value)
    }

    private static func isLatinOrDigit(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber)
    }

    /// Chinese next to an ASCII letter or digit, either order.
    /// Whitespace, punctuation and everything else never qualify.
    private static func needsAutoSpace(_ left: Character,
                                       _ right: Character) -> Bool {
        (isHan(left) && isLatinOrDigit(right))
            || (isLatinOrDigit(left) && isHan(right))
    }

    /// 很nice -> 很 nice: spaces at the boundaries inside a candidate.
    static func spacedBoundaries(_ text: String) -> String {
        var result = ""
        var previous: Character?
        for character in text {
            if let previous, needsAutoSpace(previous, character) {
                result.append(" ")
            }
            result.append(character)
            previous = character
        }
        return result
    }

    private static func contextTail(_ text: String) -> String {
        String(text.suffix(24))
    }

    /// How much text before the cursor is kept: the scheduleLLMPrediction
    /// context is the last 64 characters, the spot comparison uses the
    /// last 24 of those.
    static func keepContext(_ text: String) -> String {
        String(text.suffix(64))
    }


    /// Text before the cursor (the last 64 characters). No marked text
    /// is ever in the host, so this is simply what the host reports.
    func committedContextBefore() -> String {
        let context = Self.keepContext(
            textDocumentProxy.documentContextBeforeInput ?? "")
        cachedContextBefore = context
        return context
    }

    /// The text to insert at the cursor: with a leading space when
    /// its first character and the one before the cursor form a
    /// Chinese / English-digit boundary, unless the user deleted the
    /// auto space at exactly this spot. Nothing at the start of the
    /// text or next to whitespace / punctuation.
    func autoSpaced(_ text: String) -> String {
        lastAutoSpaceContext = nil
        // Only a Chinese character, ASCII letter or digit can form a
        // boundary: anything else (punctuation, emoji, symbols) needs
        // no look at the host's context at all.
        guard let first = text.first,
              Self.isHan(first) || Self.isLatinOrDigit(first)
        else { return text }
        let before = committedContextBefore()
        lastAutoSpaceContext = before
        guard let previous = before.last,
              Self.needsAutoSpace(previous, first) else { return text }
        if Self.contextTail(before) == autoSpaceSuppressedTail {
            return text
        }
        autoSpaceSuppressedTail = nil
        autoSpaceTail = Self.contextTail(before + " ")
        return " " + text
    }

    /// Backspace is about to delete the auto space inserted last:
    /// remember the spot so it is not re-added there.
    private func noteAutoSpaceDeletion(_ before: String) {
        guard before.last == " ", let tail = autoSpaceTail,
              Self.contextTail(before) == tail else { return }
        autoSpaceTail = nil
        autoSpaceSuppressedTail = Self.contextTail(String(before.dropLast()))
    }

    static func isMixedChineseEnglish(_ text: String) -> Bool {
        text.contains { $0.isASCII && $0.isLetter }
            && text.unicodeScalars.contains {
                (0x4E00...0x9FFF).contains($0.value)
                    || (0x3400...0x4DBF).contains($0.value)
            }
    }

    /// `deferLearning` is for the space key's touch-down firing:
    /// the word lands immediately, but bigram learning waits in
    /// `commitLearning` until the press is confirmed not to be
    /// a cursor drag (Engine has no unlearn to roll it back).
    /// LLM prediction still schedules immediately; the space
    /// undo path invalidates its generation instead.
    @discardableResult
    func selectAssoc(
        _ title: String, deferLearning: Bool = false
    ) -> (inserted: String, commitLearning: (() -> Void)?) {
        let previous = lastCommittedWord
        lastCommittedWord = title
        let inserted = autoSpaced(title)
        textDocumentProxy.insertText(inserted)
        contextHint = lastAutoSpaceContext.map {
            Self.keepContext($0 + inserted)
        }
        defer { contextHint = nil }
        showLocalAssociations()
        scheduleAssociations()
        guard deferLearning else {
            Engine.shared.learnBigram(previous: previous, next: title)
            return (inserted, nil)
        }
        let commitLearning: () -> Void = { [weak self] in
            // Only learn if the pick still stands as the latest
            // committed word at the cursor: a rollover candidate
            // pick, a deletion or a cursor move in between means
            // this press no longer represents the final text
            // (the rollover pick already learned its own bigram
            // from this word). A host that hides its context
            // cannot prove deletion, so it still learns.
            guard let self, self.lastCommittedWord == title
            else { return }
            if let before = self.textDocumentProxy
                .documentContextBeforeInput,
               !before.hasSuffix(inserted) { return }
            Engine.shared.learnBigram(previous: previous, next: title)
        }
        return (inserted, commitLearning)
    }

    /// Local association is primary and instant; the large model only
    /// appends its predictions behind these when it eventually returns.
    func showLocalAssociations() {
        guard panel == .letters, chineseMode,
              buffer.isEmpty,
              !lastCommittedWord.isEmpty else { return }
        llmMarkedWords = []
        modelMarkedWords = []
        modelAssocGeneration += 1
        assocSuggestions = Array(Engine.shared.associations(after: lastCommittedWord).prefix(8))
        let learned = Engine.shared.learnedAssociations(
            after: lastCommittedWord)
        assocLearnedCount = assocSuggestions.prefix(
            while: { learned.contains($0) }).count
        refreshTopBar()
    }

    /// Invalidate any in-flight LLM prediction without touching
    /// the association bar itself (the space-drag undo restores
    /// a snapshot there; streamed words from the undone press
    /// must not land in it afterwards).
    func invalidateLLMPrediction() {
        modelAssocWork?.cancel()
        modelAssocWork = nil
        llmGeneration += 1
        llmTask?.cancel()
        llmTask = nil
        modelAssocGeneration += 1
    }

    func clearLLMSuggestions(refresh: Bool = true) {
        invalidateLLMPrediction()
        llmMarkedWords = []
        modelMarkedWords = []
        if !assocSuggestions.isEmpty {
            assocSuggestions = []
            if refresh { refreshTopBar() }
        }
    }

    /// Cloud/LLM words merge behind the learned-bigram
    /// head, ahead of model phrases and dictionary
    /// collocations, capped at 3 bar slots so streaming
    /// cloud words cannot push blue-diamond model
    /// phrases (also capped at 3) off the 8-slot bar.
    private func insertLLMWord(_ word: String) {
        // Models love echoing the last committed word back; the
        // prompt forbids it, this enforces it.
        guard word != lastCommittedWord else { return }
        // Unified association admission: cloud words
        // pass the same dictionary floor as model
        // phrases (or a learned-bigram hit), instead of
        // being the one ungated lane.
        guard Engine.shared.dictionaryWordScore(word)
            >= EngineConstants.associationFloor
            || assocSuggestions.contains(word) else { return }
        let alreadyShown = assocSuggestions.contains(word)
        let cloudShown = assocSuggestions.filter {
            llmMarkedWords.contains($0)
        }.count
        guard alreadyShown || cloudShown < 3 else { return }
        llmMarkedWords.insert(word)
        modelMarkedWords.remove(word)
        assocSuggestions.removeAll { $0 == word }
        let head = min(min(assocLearnedCount, 2),
                       assocSuggestions.count)
        let existing = assocSuggestions.dropFirst(head)
            .prefix(while: { llmMarkedWords.contains($0) })
            .count
        assocSuggestions.insert(word, at: head + existing)
        assocSuggestions = Array(assocSuggestions.prefix(8))
        llmMarkedWords.formIntersection(
            Set(assocSuggestions))
        modelMarkedWords.formIntersection(
            Set(assocSuggestions))
    }

    /// Association context: last 64 chars, cut at the
    /// last sentence break when the current sentence is
    /// substantial. Shared by model and LLM prediction.
    private func associationContext(limit: Int = 64) -> String? {
        guard panel == .letters, chineseMode, buffer.isEmpty,
              let before = contextHint
                ?? textDocumentProxy.documentContextBeforeInput,
              !before.isEmpty else { return nil }
        var context = String(before.suffix(limit))
        // Cut at the last sentence break once the
        // current sentence has a few chars: feeding the
        // previous sentence makes the phrase model
        // continue that topic instead of this one.
        // A very short tail (<6) still needs the prior
        // sentence for any signal at all.
        if let cut = context.lastIndex(where: {
            "。！？!?\n".contains($0)
        }) {
            let tail = String(context[context.index(after: cut)...])
            if tail.count >= 6 { context = tail }
        }
        context = context.trimmingCharacters(
            in: .whitespaces)
        // A completed sentence gets no model/LLM
        // continuation: predicting past 。！？ or a final
        // particle (啊/呀/呢/吧/吗/哦) produced unrelated
        // long fragments (彼此间的距离 after "...东西啊").
        // Learned-bigram association still shows; it is
        // the user's own habit, not a guess. A comma or
        // unfinished clause still predicts as before.
        if let last = context.last,
           "。！？!?…啊呀呢吧吗哦".contains(last) {
            return nil
        }
        return context.isEmpty ? nil : context
    }

    /// On-device model phrases (instant, offline,
    /// blue-diamond marked) and cloud/LLM prediction
    /// (green-star marked) run in parallel and merge
    /// into one bar; neither is the other's fallback.
    /// Model-only fallback hid cloud suggestions
    /// entirely whenever the model returned anything.
    func scheduleAssociations() {
        // Local model association reads only the last
        // 28 chars: recent context carries the signal,
        // and it keeps the phrase decode on the small
        // ANE tier (32 prefix slots). The 64-char
        // context forced the large tier, whose first
        // load is the 5-9s loadMs spike in device logs
        // and whose resident cost is ~9MB more -- for
        // association phrases that is pure overhead.
        // Cloud LLM prediction keeps the 64-char context
        // inside scheduleLLMPrediction.
        guard let context = associationContext(limit: 28)
        else { return }
        // Heat: local phrase decode is ~120ms of ANE/CPU
        // per commit. When warm, space decodes out; the
        // delayed re-run recomputes context, so a stale
        // context never decodes. Cached phrases and the
        // learned-bigram lane are unaffected.
        let assocInterval = [0.0, 2.5, 5.0][heatTier]
        let sinceAssoc = Date().timeIntervalSince(lastModelAssocAt)
        if assocInterval > 0, sinceAssoc < assocInterval,
           modelAssocCache[context] == nil {
            modelAssocWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.scheduleAssociations()
            }
            modelAssocWork = work
            DispatchQueue.main.asyncAfter(
                deadline: .now() + (assocInterval - sinceAssoc),
                execute: work)
            // Cloud prediction runs on the delayed re-run
            // too: one merged wakeup instead of two.
            return
        }
        modelAssocWork?.cancel()
        scheduleLLMPrediction()
        guard localRerankEnabled, hasFullAccess,
              ModelInstaller.hasStepModel else { return }
        if let cached = modelAssocCache[context] {
            if !cached.isEmpty {
                insertModelPhrases(cached)
                refreshTopBar()
            }
            return
        }
        modelAssocGeneration += 1
        let generation = modelAssocGeneration
        lastModelAssocAt = Date()
        VimeMLReranker.shared.predictPhrases(
            context: context
        ) { [weak self] phrases in
            guard let self,
                  generation == self.modelAssocGeneration,
                  self.buffer.isEmpty,
                  self.panel == .letters else { return }
            // Dictionary-word gate for model phrases: the
            // 20M decode still emits clause fragments that
            // pass the start/end filters (后身体 / 以后身体 /
            // 人的身体 / 后的反应 / 后人的心, 2026-12-14
            // device log) -- none is a dictionary entry.
            // A phrase the user can tap as a word is in the
            // dictionary (or learned, which arrives via the
            // bigram lane, not here); fragments are not.
            // All lengths now: two-char fragments kept
            // surfacing as debris in device phrase samples
            // while real two-char words are dictionary
            // entries anyway. Learned associations arrive
            // via the bigram lane, not this one, so nothing
            // personal is lost. The feature still runs and
            // shows whenever it produces a real word.
            let phrases = (phrases ?? []).filter {
                $0 != self.lastCommittedWord
                    && Engine.shared.dictionaryWordScore($0)
                        >= EngineConstants.associationFloor
            }
            self.modelAssocCache[context] = phrases
            if !phrases.isEmpty {
                self.insertModelPhrases(phrases)
                self.refreshTopBar()
            }
        }
    }

    /// Model phrases merge behind the learned-bigram
    /// head, ahead of dictionary collocations/fillers,
    /// deduped, bar capped at 8. At most 3 model
    /// phrases take bar slots: 20M-model output is a
    /// supplement, and five of them pushed every
    /// dictionary collocation off the bar even when
    /// the phrases were debris. Phrases the local
    /// lane already suggests keep their local slot
    /// instead of consuming a model slot.
    private func insertModelPhrases(_ phrases: [String]) {
        var merged: [String] = []
        // Cap the learned head's guaranteed slots at 2
        // so cloud (3) and model (3) words always have
        // room; extra learned words still fill the tail.
        let head = Array(assocSuggestions.prefix(
            min(assocLearnedCount, 2)))
        for word in head where !merged.contains(word) {
            merged.append(word)
        }
        // Cloud words already on the bar keep their
        // slots ahead of model phrases, so a late model
        // result cannot push green stars off the bar.
        for word in assocSuggestions
        where llmMarkedWords.contains(word)
            && !merged.contains(word) {
            merged.append(word)
        }
        var modelSlots = 0
        for word in phrases
        where !merged.contains(word)
            && !assocSuggestions.contains(word)
            && modelSlots < 3 {
            modelMarkedWords.insert(word)
            merged.append(word)
            modelSlots += 1
        }
        for word in assocSuggestions
        where !merged.contains(word) {
            merged.append(word)
        }
        assocSuggestions = Array(merged.prefix(8))
        modelMarkedWords.formIntersection(
            Set(assocSuggestions))
    }

    func scheduleLLMPrediction() {
        let config = currentLLMConfig()
        guard config.isReady,
              let context = associationContext()
        else { return }
        if let cached = llmCache[context] {
            for suggestion in cached { insertLLMWord(suggestion) }
            refreshTopBar()
            return
        }
        llmGeneration += 1
        let generation = llmGeneration
        llmTask?.cancel()
        llmTask = Task { [weak self] in
            // Heat: cloud prediction fired on every commit,
            // keeping the radio awake. Warm: debounce and
            // space requests out (streaming still lands
            // word by word once it starts).
            let tier = self?.heatTier ?? 0
            if tier > 0 {
                let spacing = [0.0, 3.0, 6.0][tier]
                let since = Date().timeIntervalSince(
                    self?.lastLLMPredictionAt ?? .distantPast)
                let wait = max(0.6, spacing - since)
                try? await Task.sleep(
                    nanoseconds: UInt64(wait * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            self.lastLLMPredictionAt = Date()
            let suggestions = (try? await LLMClient.predictStream(
                context: context, config: config) { [weak self] word in
                Task { @MainActor in
                    guard let self, generation == self.llmGeneration,
                          self.buffer.isEmpty, self.panel == .letters else { return }
                    self.insertLLMWord(word)
                    self.refreshTopBar()
                }
            }) ?? []
            await MainActor.run {
                guard generation == self.llmGeneration,
                      self.buffer.isEmpty, self.panel == .letters,
                      self.textDocumentProxy.documentContextBeforeInput?
                        .hasSuffix(context) == true else { return }
                self.llmCache[context] = suggestions
                for suggestion in suggestions {
                    self.insertLLMWord(suggestion)
                }
                self.refreshTopBar()
            }
        }
    }

    /// Commit any composing buffer (best candidate, or raw letters).
    func commitBuffer(clearCalc: Bool = true) {
        stripRefreshTimer?.invalidate()
        flushCandidateRefresh()
        if clearCalc { calcBuffer = "" }
        while !buffer.isEmpty {
            if let first = candidates.first {
                let before = buffer.count
                selectCandidate(first)
                if !buffer.isEmpty {
                    if buffer.count >= before {
                        // A candidate that consumed nothing
                        // must not loop forever re-picking
                        // itself; commit the rest raw.
                        insertRawBuffer()
                        break
                    }
                    // Partial pick: candidates still holds
                    // the pre-pick list (the async refresh
                    // has not landed), so looping on
                    // candidates.first re-picked the same
                    // word for the remaining buffer.
                    // Recompute synchronously for the
                    // remainder before the next pick.
                    flushCandidateRefresh()
                }
            } else {
                insertRawBuffer()
            }
        }
    }

    func deleteStep() -> String? {
        lastKeyAt = Date()
        scheduleIdleArenaRelief()
        // Restore stack only serves one delete-key hold (cleared on
        // touch end); cap it so a long hold cannot grow it forever.
        if deleteRestoreStack.count > 200 {
            deleteRestoreStack.removeFirst(
                deleteRestoreStack.count - 200)
        }
        // No haptic on delete (user request 2026-12-08).
        if !buffer.isEmpty {
            let letter = buffer.removeLast()
            if buffer.isEmpty { composingHostContext = nil }
            deleteRestoreStack.append(.bufferLetter(letter))
            // Same path as a letter key: buffer and preview
            // update now, the search runs on the background
            // queue, and a newer delete drops the in-flight
            // one by generation. The synchronous flush was the
            // half that still blocked rapid delete.
            lastKeyAt = Date()
            scheduleCandidateRefresh()
            return String(letter)
        }
        if let selected = textDocumentProxy.selectedText, !selected.isEmpty {
            calcBuffer = ""
            textDocumentProxy.deleteBackward()
            deleteRestoreStack.append(.text(selected))
            refreshTopBar()
            return selected
        }
        if let last = calcBuffer.last {
            calcBuffer.removeLast()
            textDocumentProxy.deleteBackward()
            deleteRestoreStack.append(.calcChar(last))
            refreshTopBar()
            return String(last)
        }
        clearLLMSuggestions()
        if let before = textDocumentProxy.documentContextBeforeInput,
           let last = before.last {
            noteAutoSpaceDeletion(before)
            textDocumentProxy.deleteBackward()
            deleteRestoreStack.append(.text(String(last)))
            return String(last)
        }
        // No context available (some apps hide it): delete anyway,
        // but this unit cannot be restored.
        textDocumentProxy.deleteBackward()
        return nil
    }

    func restoreStep() {
        guard let unit = deleteRestoreStack.popLast() else { return }
        switch unit {
        case .bufferLetter(let letter):
            if buffer.isEmpty { captureComposingHostContext() }
            buffer.append(letter)
            refreshCandidates()
        case .bufferText(let text, let pickCode,
                         let pickText, let pickCount):
            if buffer.isEmpty { captureComposingHostContext() }
            buffer.append(text)
            composingPickCode = pickCode
            composingPickText = pickText
            composingPickCount = pickCount
            refreshCandidates()
        case .calcChar(let character):
            textDocumentProxy.insertText(String(character))
            calcBuffer.append(character)
            refreshTopBar()
        case .text(let text):
            textDocumentProxy.insertText(text)
        }
    }

    func updateToggleTitles() {
        toggleButton?.setTitle(
            chineseMode ? (isQuanpin ? "拼" : "双") : "英")
        if panel == .letters || panel == .numbers {
            spaceButton?.setTitle(
                chineseMode ? (isQuanpin ? "拼音" : "双拼")
                            : "English")
        }
    }

    /// AI one-tap correction: send the text before the cursor to
    /// the configured model and replace it with the fixed version.
    func correctTypedText() {
        feedback()
        commitBuffer()
        let config = LLMConfig.load()
        guard config.enabled,
              let before = textDocumentProxy.documentContextBeforeInput,
              !before.isEmpty else { return }
        let original = String(before.suffix(300))
        Task { [weak self] in
            guard let fixed = try? await LLMClient.correct(
                text: original, config: config),
                  fixed != original else { return }
            await MainActor.run {
                guard let self,
                      self.textDocumentProxy.documentContextBeforeInput?
                        .hasSuffix(original) == true else { return }
                for _ in original { self.textDocumentProxy.deleteBackward() }
                self.textDocumentProxy.insertText(fixed)
            }
        }
    }

    func updateReturnKeyTitle() {
        let title: String
        switch textDocumentProxy.returnKeyType {
        case .send: title = "发送"
        case .go: title = "前往"
        case .search: title = "搜索"
        case .done: title = "完成"
        case .next: title = "下一项"
        case .join: title = "加入"
        case .route: title = "路线"
        case .continue: title = "继续"
        default: title = "换行"
        }
        returnButton?.setTitle(title)
    }
}
