import Darwin
import UIKit

extension KeyboardViewController {

    /// Candidate generation routed by input mode. Gram
    /// collocation, local-model rerank/association and
    /// cloud LLM association/sentence are wired into
    /// both modes (they score hanzi/context, not codes);
    /// cloud-dictionary candidates take a mode parameter
    /// (the endpoint indexes code and pinyin/initials).
    /// Mode is a parameter, not re-read from Settings
    /// inside the async search: the buffer snapshot and
    /// the mode that interprets it must be captured
    /// together on the main thread. Re-reading isQuanpin
    /// on candidateQueue meant a mode switch landing
    /// between keystroke and search ran the other engine
    /// over this buffer (and filled its caches) -- one
    /// of the ways qp caches showed data in a session
    /// the user experienced as shuangpin.
    func engineCandidates(
        for buffer: String, previousWord: String,
        quanpin: Bool? = nil
    ) -> [Candidate] {
        let ranked = (quanpin ?? isQuanpin)
            ? QuanpinEngine.shared.candidates(
                for: buffer, previousWord: previousWord)
            : shuangpinCandidates(
                for: buffer, previousWord: previousWord,
                fullSet: false)
        return CandidatePipeline.finalize(
            ranked, bufferCount: buffer.count)
    }

    func engineFullCandidates(
        for buffer: String, previousWord: String,
        quanpin: Bool? = nil
    ) -> [Candidate] {
        let ranked = (quanpin ?? isQuanpin)
            ? QuanpinEngine.shared.fullCandidates(
                for: buffer, previousWord: previousWord)
            : shuangpinCandidates(
                for: buffer, previousWord: previousWord,
                fullSet: true)
        return CandidatePipeline.finalize(
            ranked, bufferCount: buffer.count)
    }

    /// Merged engine, shuangpin side: decode the code
    /// buffer to pinyin (PinyinDisplay.decodePair via
    /// decode), rank with the one QuanpinEngine, map
    /// consumed back to code offsets. English mixed
    /// input runs on the raw code buffer, not the
    /// decoded pinyin (hfnice -> 很nice: hf is the
    /// Chinese prefix code, nice the English tail);
    /// the quanpin engine's own English lane on the
    /// decoded buffer would read hen+nice and is
    /// stripped here (ASCII-bearing texts) before the
    /// raw-buffer lanes re-add it with code consumed.
    /// Learned personal phrases for the exact code
    /// surface over the ranking (the engine cannot
    /// invent them); a strong phrase (effective >= 2,
    /// the old front-lane pin grade) leads, weak ones
    /// sit after the top two, as the old lane placed
    /// them.
    private func shuangpinCandidates(
        for buffer: String, previousWord: String,
        fullSet: Bool
    ) -> [Candidate] {
        let (pinyin, boundaries) =
            PinyinDisplay.decode(buffer)
        // Known syllable boundaries are evidence for
        // the one engine: DP states/edges only at
        // syllable edges, no letter-position
        // enumeration over the decoded string.
        let offsets = boundaries.map(\.0)
        let ranked = fullSet
            ? QuanpinEngine.shared.fullCandidates(
                for: pinyin, previousWord: previousWord,
                boundaries: offsets)
            : QuanpinEngine.shared.candidates(
                for: pinyin, previousWord: previousWord,
                boundaries: offsets)
        var seen = Set<String>()
        var result: [Candidate] = []
        for candidate in ranked
        where !candidate.text.contains(where: {
            $0.isASCII && $0.isLetter
        }) {
            let consumed = PinyinDisplay.codeOffset(
                forPinyinConsumed: candidate.consumed,
                boundaries: boundaries,
                bufferCount: buffer.count)
            let key = candidate.text + "\u{1}\(consumed)"
            if seen.insert(key).inserted {
                result.append(Candidate(
                    text: candidate.text,
                    consumed: consumed,
                    score: candidate.score,
                    source: candidate.source))
            }
        }
        // English mixed input, Engine's position rules
        // on the raw buffer: common-English raw letters
        // second (or last when nothing Chinese
        // matched), then Chinese+English mixed second,
        // pushing raw to third. Space still commits
        // the Chinese first candidate.
        // Code-space correction lane: evidence gate
        // on best full-coverage exact score (not
        // list head, which may be a single char or
        // beam composition); priced below best
        // exact so it never steals top-1 by price,
        // gram/rerank evidence promotes it.
        let bestExact = result.filter {
            $0.source == .exact
                && $0.consumed == buffer.count
        }.map(\.score).max() ?? 0
        if buffer.count % 2 == 1 {
            PerfLog.recordCounters([("codeCorrOddSkip", 1)])
        } else if bestExact >= 5200 {
            PerfLog.recordCounters([("codeCorrGateSkip", 1)])
        } else {
            var merged = 0, inHead = 0, top1 = 0
            for (word, rawScore) in QuanpinEngine.shared
                .codeCorrectionWords(codeBuffer: buffer) {
                let score = min(rawScore, bestExact > 0
                    ? bestExact - 200 : rawScore)
                // Dedup upgrade: word already present
                // as beam/partial gets replaced by the
                // full-coverage corrected reading at
                // its priced position, not skipped.
                result.removeAll {
                    $0.text == word
                        && $0.source != .exact
                }
                if result.contains(where: {
                    $0.text == word
                }) { continue }
                let candidate = Candidate(
                    text: word, consumed: buffer.count,
                    score: score, source: .corrected)
                let at = result.firstIndex {
                    $0.score < score
                } ?? result.count
                result.insert(candidate, at: at)
                merged += 1
                if at < 16 { inHead += 1 }
                if at == 0 { top1 += 1 }
            }
            PerfLog.recordCounters([
                ("codeCorrRun", 1),
                ("codeCorrMerged", merged),
                ("codeCorrInHead16", inHead),
                ("codeCorrTop1", top1),
            ])
        }
        // No full-coverage reading (vmuiih -> only
        // 子): surface the best prefix reading so
        // segment commit stays reachable instead of
        // collapsing to a single character.
        if buffer.count >= 6,
           !result.contains(where: {
               $0.consumed == buffer.count
           }) {
            let prefix = String(buffer.dropLast(2))
            let prefixCands = shuangpinCandidates(
                for: prefix,
                previousWord: previousWord,
                fullSet: false)
            for cand in prefixCands.prefix(3)
            where !result.contains(where: {
                $0.text == cand.text
                    && $0.consumed == cand.consumed
            }) {
                result.insert(cand, at: min(1, result.count))
            }
        }
        let english = EnglishWordList.shared
            .wholeBufferEnglish(buffer)
        if (english != nil || result.isEmpty),
           !result.contains(where: {
               $0.text == (english ?? buffer)
                   && $0.consumed == buffer.count
           }) {
            result.insert(
                Candidate(text: english ?? buffer,
                          consumed: buffer.count,
                          score: (result.first?.score
                              ?? 4000) - 1),
                at: english != nil
                    ? min(1, result.count)
                    : result.count)
        }
        let mixed = shuangpinMixedCandidates(
            buffer, wholeEnglish: english != nil)
            .filter { candidate in
                !result.contains {
                    $0.text == candidate.text
                }
            }
        if !mixed.isEmpty {
            result.insert(contentsOf: mixed,
                          at: min(1, result.count))
        }
        // Learned phrases last so a strong personal
        // phrase (including a learned mixed pick)
        // leads the whole list, as the old front lane
        // pinned it.
        for phrase in Engine.shared
            .learnedPhrases(for: buffer).prefix(3)
            .reversed() {
            // Coverage discipline: a learned text the
            // engine already ranks as a partial-coverage
            // candidate (single char / prefix word under
            // this code, e.g. legacy phrase rows learned
            // under the full buffer) keeps its engine
            // position -- the phrase pin must not lift
            // partial coverage over the full-coverage
            // word the user typed whole. A phrase the
            // engine does not rank at all is a personal
            // full-code phrase and pins as before.
            if let existing = result.first(where: {
                $0.text == phrase.text
            }), existing.consumed < buffer.count,
               result.contains(where: {
                   $0.consumed == buffer.count
                       && !$0.source.isCorrection
               }) {
                continue
            }
            result.removeAll { $0.text == phrase.text }
            result.insert(
                Candidate(text: phrase.text,
                          consumed: buffer.count,
                          score: result.first?.score ?? 0),
                at: phrase.effective >= 2
                    ? 0 : min(2, result.count))
        }
        return result
    }

    /// hfnice -> 很nice on the raw code buffer: even
    /// split into a 1-3 syllable Chinese prefix code
    /// and an exact English word-list tail (>= 3
    /// letters, no completion). The prefix word is
    /// the quanpin engine's best exact full-coverage
    /// reading of the decoded prefix. At most 2, best
    /// prefix score first; the word list is checked
    /// before any engine query, as in Engine's old
    /// mixedCandidates.
    private func shuangpinMixedCandidates(
        _ buffer: String, wholeEnglish: Bool
    ) -> [Candidate] {
        let chars = Array(buffer)
        guard chars.count >= 5, !wholeEnglish
        else { return [] }
        var found: [Candidate] = []
        var split = 2
        while split <= 6, chars.count - split >= 3 {
            if let english = EnglishWordList.shared
                .lookup(String(chars[split...])) {
                let (pinyin, bounds) =
                    PinyinDisplay.decode(
                        String(chars[..<split]))
                let best = QuanpinEngine.shared
                    .candidates(
                        for: pinyin,
                        boundaries: bounds.map(\.0))
                    .first {
                        $0.consumed == pinyin.count
                            && $0.source == .exact
                            && !$0.text.contains(where: {
                                $0.isASCII && $0.isLetter
                            })
                    }
                if let best {
                    found.append(Candidate(
                        text: best.text + english,
                        consumed: chars.count,
                        score: best.score))
                }
            }
            split += 2
        }
        found.sort { $0.score > $1.score }
        return Array(found.prefix(2))
    }

}
