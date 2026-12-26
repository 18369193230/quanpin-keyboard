import Darwin
import UIKit

extension KeyboardViewController {

    /// Candidate generation routed by input mode to
    /// the one librime fork (ENGINE-DESIGN §3):
    /// quanpin buffer to the quanpin schema,
    /// shuangpin code as typed to the ziranma schema
    /// (correction is key-level in the syllable
    /// graph, so no decode-to-pinyin and no separate
    /// code-correction lane). English/mixed and
    /// learned phrases merge here, on the raw buffer,
    /// priced on the same nat scale. Mode is a
    /// parameter, not re-read from Settings inside
    /// the async search: the buffer snapshot and the
    /// mode that interprets it must be captured
    /// together on the main thread.
    func engineCandidates(
        for buffer: String, previousWord: String,
        quanpin: Bool? = nil
    ) -> [Candidate] {
        CandidatePipeline.finalize(
            rankedCandidates(
                for: buffer,
                previousWord: previousWord,
                quanpin: quanpin ?? isQuanpin,
                fullSet: false),
            bufferCount: buffer.count)
    }

    func engineFullCandidates(
        for buffer: String, previousWord: String,
        quanpin: Bool? = nil
    ) -> [Candidate] {
        CandidatePipeline.finalize(
            rankedCandidates(
                for: buffer,
                previousWord: previousWord,
                quanpin: quanpin ?? isQuanpin,
                fullSet: true),
            bufferCount: buffer.count)
    }

    private func rankedCandidates(
        for buffer: String, previousWord: String,
        quanpin: Bool, fullSet: Bool
    ) -> [Candidate] {
        var result = RimeBridge.shared.candidates(
            for: buffer, previousWord: previousWord,
            quanpin: quanpin, fullSet: fullSet)
        // Pin judgement reads the retained learning
        // tables (ENGINE-DESIGN §5), not the userdb:
        // a word picked >= 3 times under this exact
        // code hard-pins in rerank. Shuangpin codes
        // key the tables; quanpin buffers do not, so
        // quanpin pins ride the learned-phrase lane
        // below instead.
        if !quanpin {
            for i in result.indices
            where result[i].consumed <= buffer.count {
                let code = String(buffer.prefix(
                    result[i].consumed))
                if Engine.shared.pinCount(
                    code: code, text: result[i].text)
                    >= 3 {
                    result[i].learnPinned = true
                }
            }
        }
        // English/mixed by score (root cure R4):
        // raw English carries its calibrated score
        // (3500 points, lowEvidence), mixed carries
        // the Chinese prefix score; both insert where
        // the score lands, no index claim. The raw
        // buffer fallback keeps candidates non-empty
        // when the engine has no reading at all.
        let english = RimeBridge.admittedEnglish(buffer)
        if (english != nil || result.isEmpty),
           !result.contains(where: {
               $0.text == (english ?? buffer)
                   && $0.consumed == buffer.count
           }) {
            insertByScore(
                Candidate(
                    text: english ?? buffer,
                    consumed: buffer.count, score: 3500,
                    source: .english,
                    lowEvidence: true),
                into: &result)
        }
        for cand in mixedCandidates(
            buffer, quanpin: quanpin,
            wholeEnglish: english != nil,
            ranked: result)
        where !result.contains(where: {
            $0.text == cand.text
        }) {
            insertByScore(cand, into: &result)
        }
        // Learned phrases last so a strong personal
        // phrase (including a learned mixed pick)
        // leads the whole list, as the old front lane
        // pinned it. The engine cannot invent them;
        // pin/phrase judgement stays on the existing
        // learning table (ENGINE-DESIGN §5).
        let syllableCount = quanpin
            ? max(1, result.first(where: {
                $0.consumed == buffer.count
            })?.intendedCode
                .split(separator: " ").count ?? 1)
            : (buffer.count + 1) / 2
        for phrase in Engine.shared
            .learnedPhrases(for: buffer).prefix(3)
            .reversed() {
            // Coverage discipline: a learned text the
            // engine already ranks as a partial-
            // coverage candidate keeps its engine
            // position -- the phrase pin must not lift
            // partial coverage over the full-coverage
            // word the user typed whole. A phrase
            // shorter than the code's syllable count
            // is a partial pick, not a full-code
            // phrase, and must not be manufactured
            // into consumed=bufferCount.
            guard CandidatePipeline.phrasePinAllowed(
                text: phrase.text,
                syllableCount: syllableCount)
            else { continue }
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
            var cand = Candidate(
                text: phrase.text,
                consumed: buffer.count,
                score: result.first?.score ?? 0,
                source: .learnedPhrase)
            cand.intendedCode = buffer
            result.insert(
                cand,
                at: phrase.effective >= 2
                    ? 0 : min(2, result.count))
        }
        return result
    }

    private func insertByScore(
        _ cand: Candidate, into list: inout [Candidate]
    ) {
        let at = list.firstIndex {
            $0.score < cand.score
        } ?? list.count
        list.insert(cand, at: at)
    }

    /// hfnice -> 很nice (shuangpin) / hennice ->
    /// 很nice (quanpin): even split into a Chinese
    /// prefix and an exact English word-list tail
    /// (>= 3 letters, no completion). The prefix
    /// word is the engine's best exact full-coverage
    /// reading of the prefix; the word list is
    /// checked before any engine query. At most 2,
    /// best prefix score first. Quanpin: a whole-
    /// buffer exact Chinese reading suppresses the
    /// split guess (whole-buffer evidence wins).
    private func mixedCandidates(
        _ buffer: String, quanpin: Bool,
        wholeEnglish: Bool, ranked: [Candidate]
    ) -> [Candidate] {
        let chars = Array(buffer)
        guard chars.count >= 5, !wholeEnglish
        else { return [] }
        if quanpin, ranked.contains(where: {
            $0.consumed == chars.count
                && $0.source == .rimeExact
                && !$0.text.contains(where: {
                    $0.isASCII && $0.isLetter
                })
        }) {
            return []
        }
        var found: [Candidate] = []
        let splits = quanpin
            ? Array(2...min(12, chars.count - 3))
            : [2, 4, 6].filter { chars.count - $0 >= 3 }
        for split in splits {
            guard let english = EnglishWordList.shared
                .lookup(String(chars[split...]))
            else { continue }
            let prefix = String(chars[..<split])
            let best = RimeBridge.shared.candidates(
                for: prefix, quanpin: quanpin,
                fullSet: false)
                .first {
                    $0.consumed == split
                        && $0.source == .rimeExact
                        && !$0.text.contains(where: {
                            $0.isASCII && $0.isLetter
                        })
                }
            if let best {
                var cand = Candidate(
                    text: best.text + english,
                    consumed: chars.count,
                    logScore: best.logScore,
                    source: .english)
                cand.intendedCode = best.intendedCode
                found.append(cand)
            }
        }
        found.sort { $0.score > $1.score }
        return Array(found.prefix(2))
    }
}
