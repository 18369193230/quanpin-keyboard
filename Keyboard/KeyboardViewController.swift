import Darwin
import UIKit

/// Candidate strip button with a replaceable tap handler, so strip
/// buttons can be pooled and reused instead of allocating up to 20
/// UIButtons + gesture recognizers on every keystroke.
private final class CandidateButton: UIButton {
    var onTap: (() -> Void)?
    /// Word whose personal frequency a long press resets. Nil for
    /// punctuation/calc/paste buttons sharing the strip.
    var resetWord: String?
    /// Expand-grid pooled buttons only: the width
    /// constraint created on first use, whose constant
    /// is updated on reuse. Adding a fresh width/height
    /// pair per rebuild (the old code, on fresh buttons)
    /// would accumulate constraints on a pooled button.
    var expandWidthConstraint: NSLayoutConstraint?
    /// Set when long-press reset fired, so the expanded grid's
    /// touchUpInside action does not also select the word on release.
    var didLongPressReset = false
    /// Set when a strip drag ends so the touch-up that ends the
    /// drag does not also select the candidate under the finger.
    static var suppressTapUntil: Date?
    /// When the suppression was set (strip drag end). Only the
    /// touch that performed the drag (began before this) is
    /// suppressed; a fresh deliberate tap right after a flick
    /// must not be swallowed for 0.25s (候选点击不灵敏).
    static var suppressTapSetAt: Date?
    private var touchStart: CGPoint?
    private var touchStartAt: Date?
    private var touchStartTimestamp: TimeInterval?
    private var touchCancelled = false
    /// Handler captured at touch-down: a deferred candidate
    /// refresh between down and up rebuilds the pooled buttons
    /// (new title/tag/frame under the finger), and firing the
    /// then-current handler selected a different word or, when
    /// the rebuild hid/moved the button, nothing at all.
    private var tapHandlerAtBegan: (() -> Void)?
    // Custom touch handling, NOT touchDown (1.0.39: sliding the
    // strip touched a word and committed it instantly, strip
    // could not slide) and NOT touchUpInside (cancelled by
    // micro-movement / strip pan / deferred rebuild, insensitive).
    // Record on down, cancel if the finger moves >14pt in window
    // coordinates (strip pan moves content under the finger, so
    // button-local coordinates would lie), fire on up. A quick
    // light tap fires; a slide never does.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Super keeps UIControl tracking alive: expanded-grid
        // buttons select via .touchUpInside actions, which never
        // fire if the override swallows the touch sequence.
        super.touchesBegan(touches, with: event)
        didLongPressReset = false
        touchStart = touches.first?.location(in: nil)
        touchStartAt = Date()
        touchStartTimestamp = touches.first?.timestamp
        touchCancelled = false
        tapHandlerAtBegan = onTap
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let start = touchStart,
              let now = touches.first?.location(in: nil) else { return }
        if hypot(now.x - start.x, now.y - start.y) > 14 {
            touchCancelled = true
        }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        defer {
            touchStart = nil; touchStartAt = nil; tapHandlerAtBegan = nil
        }
        guard !touchCancelled,
              let start = touchStart,
              let now = touches.first?.location(in: nil),
              hypot(now.x - start.x, now.y - start.y) <= 14,
              // Long-press reset (0.5s hold) must not also commit.
              let at = touchStartAt,
              let beganTimestamp = touchStartTimestamp,
              let endedTimestamp = touches.first?.timestamp,
              endedTimestamp - beganTimestamp < 0.49,
              // Suppress only the drag's own touch (began before
              // the drag ended), never a fresh tap after a flick.
              !(CandidateButton.suppressTapSetAt.map { at <= $0 } ?? false)
                || (CandidateButton.suppressTapUntil
                    .map { Date() >= $0 } ?? true)
        else { return }
        (tapHandlerAtBegan ?? onTap)?()
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        touchStart = nil
        touchStartAt = nil
        tapHandlerAtBegan = nil
        touchCancelled = true
    }
    override init(frame: CGRect) {
        super.init(frame: frame)
        PerfLog.liveCandidateButtons += 1
        // Same touch contract as letter keys: a candidate touch
        // still down must never block the next touch (expand zone
        // included) from being delivered.
        isExclusiveTouch = false
        isMultipleTouchEnabled = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { PerfLog.liveCandidateButtons -= 1 }
}

/// Candidate strip scroll view. Two jobs, both invisible:
/// 1) A 1% black background (set in setup) so blank strip pixels
///    receive touches at all (fully transparent pixels in a keyboard
///    extension are passed to the host app, see expandTouchOverlay).
/// 2) Touches in the 2pt gaps BETWEEN two visible candidates go to
///    the nearer one (split at the gap midline). Blank space before
///    the first or after the last candidate stays with the scroll
///    view: it can scroll, never commits.
private final class CandidateStripScrollView: UIScrollView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit === self else { return hit }
        let buttons = subviews
            .compactMap { $0 as? CandidateButton }
            .filter { !$0.isHidden && $0.alpha > 0.01 }
            .sorted { $0.frame.minX < $1.frame.minX }
        for (left, right) in zip(buttons, buttons.dropFirst()) {
            guard point.x >= left.frame.maxX,
                  point.x < right.frame.minX else { continue }
            let midline = (left.frame.maxX + right.frame.minX) / 2
            return point.x < midline ? left : right
        }
        return hit
    }
}

/// Expand zone marker: transparent 56x54 block at the keyboard's
/// top-right (WeChat width, user-set). It no longer handles touches
/// itself: relying on this view winning hit-testing kept failing on
/// device (any covering view / stale layering stole the tap, only
/// the chevron itself seemed tappable). Instead a gesture
/// recognizer on the ROOT view fires for any touch-down inside
/// this frame (delegate filters by rect + visibility), so hit-test
/// order cannot defeat the zone. Hidden whenever candidates <= 6.
private final class ExpandTouchOverlay: UIView {}

/// Fires on touch-down, not touch-up: expand must feel instant.
private final class TouchDownGestureRecognizer: UIGestureRecognizer {
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .recognized
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {}
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {}
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .cancelled
    }
}




final class KeyboardViewController: UIInputViewController {
    private enum Panel { case letters, numbers, symbols, emoji, clipboard, settings }
    private enum DeletedUnit {
        case bufferLetter(Character)
        /// Whole composition cleared by swipe-up on delete,
        /// with the partial-pick accumulation it belonged to,
        /// so swipe back down restores both.
        case bufferText(String, pickCode: String,
                        pickText: String, pickCount: Int)
        case calcChar(Character)
        case text(String)
    }

    private var panel: Panel = .letters
    private var chineseMode = true
    private var shiftOn = false
    private var capsLock = false
    private var lastShiftTap: Date?
    private var buffer = "" {
        didSet { bufferEditGeneration &+= 1 }
    }
    /// Bumped on every buffer mutation, so a press can tell
    /// whether rollover input changed the composition after it
    /// fired (even if the text later returns to the same value).
    private var bufferEditGeneration = 0
    /// Picks made within the current composition, accumulated so a
    /// word assembled by hand from partial picks (bibi -> pick 屄
    /// for bi, then 屄 for the remaining bi) is remembered as a
    /// whole: each pick alone only teaches bi -> 屄, and bibi
    /// would never offer 屄屄 next time.
    private var composingPickCode = ""
    private var composingPickText = ""
    private var composingPickCount = 0
    private var candidates: [Candidate] = []

    /// Quanpin （拼音， full pinyin) vs shuangpin, from the
    /// host app's 输入方式 setting. Cached Settings read;
    /// refreshed on keyboard appear. Shuangpin paths below
    /// are untouched when this is false.
    private var isQuanpin: Bool {
        Settings.inputMode == "quanpin"
    }
    private var letterKeyButtons: [KeyButton] = []

    /// Final-order coverage discipline, the one place
    /// both modes' display order passes through
    /// (engine list, expand full set, rerank order):
    /// the best full-coverage clean candidate (exact /
    /// clean beam covering the whole buffer) never
    /// sits behind a partial-coverage candidate.
    /// Lane-local discipline was not enough -- device
    /// order still surfaced single chars over the
    /// whole phrase through learning boost in the
    /// engine list and rerank slot reordering, neither
    /// of which a pin/merge rule can see. Only that
    /// one guarantee, no full partition: partials
    /// ahead of the anchor move to just behind it
    /// (segment-commit picks stay visible, beam
    /// garbage full-coverage rows gain nothing), and
    /// correction full-coverage rows ahead of the
    /// anchor keep their relative order against it
    /// (correction reaching the head must not
    /// regress). Raw/mixed English, cloud and learned
    /// phrase pins are not anchors -- their deliberate
    /// second-place / pin placement is preserved as
    /// other-full rows between anchor and partials.
    private static func coverageDisciplined<T>(
        _ list: [T], bufferCount: Int,
        candidate: (T) -> Candidate?
    ) -> [T] {
        func isAnchor(_ item: T) -> Bool {
            guard let c = candidate(item) else {
                return false
            }
            return c.consumed == bufferCount
                && (c.source == .exact
                    || c.source == .beamClean)
                && c.score < 100_000
                && !c.text.contains(where: {
                    $0.isASCII && $0.isLetter
                })
        }
        guard let anchorAt = list.firstIndex(
            where: isAnchor), anchorAt > 0 else {
            return list
        }
        let prefix = list[..<anchorAt]
        let partials = prefix.filter {
            (candidate($0)?.consumed ?? bufferCount)
                < bufferCount
        }
        guard !partials.isEmpty else { return list }
        let corrections = prefix.filter {
            guard let c = candidate($0) else {
                return false
            }
            return c.consumed >= bufferCount
                && c.source.isCorrection
        }
        let otherFull = prefix.filter {
            guard let c = candidate($0) else {
                return true
            }
            return c.consumed >= bufferCount
                && !c.source.isCorrection
        }
        return corrections + [list[anchorAt]]
            + otherFull + partials
            + Array(list[(anchorAt + 1)...])
    }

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
    private func engineCandidates(
        for buffer: String, previousWord: String,
        quanpin: Bool? = nil
    ) -> [Candidate] {
        let ranked = (quanpin ?? isQuanpin)
            ? QuanpinEngine.shared.candidates(
                for: buffer, previousWord: previousWord)
            : shuangpinCandidates(
                for: buffer, previousWord: previousWord,
                fullSet: false)
        return Self.coverageDisciplined(
            ranked, bufferCount: buffer.count) { $0 }
    }

    private func engineFullCandidates(
        for buffer: String, previousWord: String,
        quanpin: Bool? = nil
    ) -> [Candidate] {
        let ranked = (quanpin ?? isQuanpin)
            ? QuanpinEngine.shared.fullCandidates(
                for: buffer, previousWord: previousWord)
            : shuangpinCandidates(
                for: buffer, previousWord: previousWord,
                fullSet: true)
        return Self.coverageDisciplined(
            ranked, bufferCount: buffer.count) { $0 }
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
        let common = EnglishWordList.commonEnglish
            .contains(buffer)
        if (common || result.isEmpty),
           !result.contains(where: {
               $0.text == buffer
                   && $0.consumed == buffer.count
           }) {
            result.insert(
                Candidate(text: buffer,
                          consumed: buffer.count,
                          score: 0),
                at: common ? min(1, result.count)
                           : result.count)
        }
        let mixed = shuangpinMixedCandidates(buffer)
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
        _ buffer: String
    ) -> [Candidate] {
        let chars = Array(buffer)
        guard chars.count >= 5,
              !EnglishWordList.commonEnglish
                  .contains(buffer)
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

    private var engineGeneration: Int {
        // One engine both modes; the mode offset stays
        // so a mode switch invalidates candidate lists
        // computed under the other buffer reading.
        (isQuanpin ? 1_000_000 : 0)
            + QuanpinEngine.shared.generation
    }
    /// Buffer (and dictionary generation) the current candidate
    /// list was computed for. Search is asynchronous, so after a
    /// fast keystroke the strip can briefly show the previous
    /// buffer's list; taps and flush check this before trusting
    /// the list.
    private var candidatesBuffer: String?
    private var candidatesDictGeneration = -1
    /// Expression typed on the number pad, mirrored from the text field
    /// so the candidate bar can offer "1+1=2" and "2".
    private var calcBuffer = ""
    /// Large-model next-word suggestions shown after a word is committed.
    private var assocSuggestions: [String] = []
    private var lastCommittedWord = ""
    private var llmMarkedWords: Set<String> = []
    /// On-device VimeML phrase suggestions, marked with a
    /// blue diamond in the strip (cloud/LLM uses a green
    /// sparkle) so generation quality is visible at a
    /// glance while validating.
    private var modelMarkedWords: Set<String> = []
    private var modelAssocGeneration = 0
    // Same HalfEvictingCache mechanism as the engine
    // caches: the old dictionary cliff-cleared at 61
    // entries (alloc/free churn + cold association).
    private var modelAssocCache = HalfEvictingCache<String, [String]>(
        limit: 60, byteLimit: 65_536)
    /// Learned-bigram head of the association bar; model
    /// phrases insert behind these, ahead of dictionary
    /// collocations and fillers.
    private var assocLearnedCount = 0
    private var llmTask: Task<Void, Never>?
    private var sentenceTask: Task<Void, Never>?
    /// Cloud-dictionary candidates for `cloudDictBuffer`, kept apart from the
    /// local list so a local refresh landing after the cloud
    /// response re-merges instead of wiping the cloud-dictionary words.
    private var cloudDictTask: Task<Void, Never>?
    /// Cacheless session for cloud candidates: responses are
    /// per-buffer and never reusable; URLSession.shared's
    /// URLCache accumulated them for the process lifetime.
    private static let cloudDictSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()
    private var cloudDictGeneration = 0
    private var cloudDictBuffer: String?
    /// Mode the stored cloud candidates were fetched for;
    /// the same buffer string means different words in the
    /// other mode, so a mode switch must not re-merge them.
    private var cloudDictQuanpin = false
    private var cloudDictCandidates: [Candidate] = []
    /// After a failed lookup, stay quiet briefly instead of
    /// retrying on every keystroke against a dead network.
    private var cloudDictRetryAfter = Date.distantPast
    /// Local-model rerank state: generation drops stale results,
    /// pending order waits out the fast-type window like cloud
    /// and LLM extras.
    private var rerankGeneration = 0
private var rerankWork: DispatchWorkItem?
    private var lastRerankAt = Date.distantPast
    private var lastModelAssocAt = Date.distantPast
    private var modelAssocWork: DispatchWorkItem?
    private var lastLLMPredictionAt = Date.distantPast
    private var lastClipboardPollAt = Date.distantPast

    /// Heat tiers (2026-12-15, phone hot while typing):
    /// fair already throttles -- waiting for serious meant
    /// sustained inference + radio kept it at fair forever.
    /// Nothing is cut: every lane still runs, just less
    /// often. Low Power Mode counts as fair.
    private var heatTier: Int {
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical: return 2
        case .fair: return 1
        default:
            return ProcessInfo.processInfo.isLowPowerModeEnabled
                ? 1 : 0
        }
    }
    private var lastRerankSignature = ""
    private var pendingRerank: (buffer: String, order: [String])?
    /// Last applied rerank that changed the top: winner text
    /// over the engine's former top. Carried onto the next
    /// keystrokes' engine lists (buffer extends this one)
    /// until the next rerank lands, so 大模型 does not flip
    /// back to 打模型 for one keystroke.
    private var rerankCarry: (buffer: String, winner: String,
                              loser: String, at: Date)?
    private var expandTapRecognizer: TouchDownGestureRecognizer?
    private var llmGeneration = 0
    // HalfEvictingCache, as modelAssocCache: bare
    // dicts cliff-cleared at 61 (llmCache deleted its
    // just-inserted entry crossing the cap).
    private var llmCache = HalfEvictingCache<String, [String]>(
        limit: 60, byteLimit: 65_536)
    private var llmSentenceCache =
        HalfEvictingCache<String, String>(
            limit: 60, byteLimit: 65_536,
            costOf: { 48 + $0.utf8.count })
    private var deleteRestoreStack: [DeletedUnit] = []
    private var clipboardTimer: Timer?
    /// UIPasteboard.changedNotification observer, live only
    /// while the keyboard is on screen.
    private var pasteboardObserver: NSObjectProtocol?
    private var pendingPaste: String?
    private var lastPasteboardCount: Int {
        get { UserDefaults.standard.integer(forKey: "last_pasteboard_count") }
        set { UserDefaults.standard.set(newValue, forKey: "last_pasteboard_count") }
    }
    private var punctuationBarVisible = false
    private var candidateExpanded = false
    private var expandSingleOnly = false
    private var expandFilterConsumed = 0  // 0 = all
    private var expandSignature = ""
    /// Lazy grid materialisation continuation: cells
    /// beyond the initial budget are built only when
    /// the user scrolls toward them (see
    /// refreshExpandOverlay). Cleared on close,
    /// teardown and every rebuild.
    private var expandPendingBuild: (() -> Void)?
    private var expandPendingSignature = ""
    /// Full set prepared on candidateQueue while the grid
    /// is open, keyed by filter buffer + previous word.
    /// refreshExpandOverlay used to compute it
    /// synchronously on the main thread (and wait on the
    /// engine lock behind the next key's compute) --
    /// inside strip timing, a 20-50ms spike cohort.
    private var expandFullCacheKey = ""
    private var expandFullCache: [Candidate] = []
    /// Full-set key an async prepare is already running
    /// for, so refreshExpandOverlay does not queue the
    /// same compute on every rebuild while it is in
    /// flight. Main-thread only.
    private var expandFullInFlightKey = ""

    /// Set when a candidate pick leaves a remaining buffer:
    /// the expanded grid then shows a new list for the rest,
    /// which starts at the top instead of keeping the scroll
    /// position of the previous list.
    private var expandResetPending = false
    /// Filter state at the last grid rebuild, to tell a filter/tab
    /// switch (scroll back to top: a different list) apart from a
    /// buffer edit while expanded (keep the scroll position).
    private var expandLastFilterConsumed = 0
    private var expandLastSingleOnly = false
    private var resetPopupButton: UIButton?
    private var resetPopupWord: String?
    private var pendingTouchDownCount = 0
    private var candidateRefreshScheduled = false
    /// Last letter or delete. A landing within the window, or
    /// while a finger is still down, stores candidates but does
    /// not rebuild the strip. Estimate of key spacing, not a
    /// measurement: double-pinyin is two keys a character, and
    /// ~200 characters a minute is about 150ms between keys.
    /// 140ms is that order of magnitude.
    private static let stripDeferWindow: TimeInterval = 0.06
    private var lastKeyAt = Date.distantPast
    /// Host-context fingerprint (before + after) captured
    /// when a composition starts and after each partial
    /// pick. The buffer is internal state with no marked
    /// text in the host, so nothing tied it to the field
    /// it was composed in: dismiss the keyboard (or tap
    /// another field/app) with shiwo composing, and the
    /// same controller resurfaced the composition over
    /// the new field's text (device: host "mkmk", preview
    /// "shi wo"). A fingerprint mismatch on appear /
    /// textDidChange drops the composition instead of
    /// committing it into the wrong field. Nil =
    /// unknown (host hides context): never drop on a
    /// guess. Same field, same cursor: fingerprint
    /// matches and the composition restores as before.
    private var composingHostContext: String?
    /// Our own insertText during a pick fires
    /// textDidChange with the new context before the
    /// fingerprint is recaptured; suppress the check
    /// across our own mutations.
    private var suppressHostContextCheck = false
    private var stripRefreshTimer: Timer?
    private var idleReliefWork: DispatchWorkItem?
    private var lastIdleRelief = Date.distantPast
    /// Candidate search runs here. The main thread only updates
    /// the buffer and the preview. Generation drops a result that
    /// a newer keystroke has already superseded.
    private let candidateQueue = DispatchQueue(
        label: "shuangpin.candidates", qos: .userInteractive,
        autoreleaseFrequency: .workItem)
    private let candidateStateLock = NSLock()
    private var candidateGeneration = 0
    private var heightConstraint: NSLayoutConstraint?
    private var maxHeightConstraint: NSLayoutConstraint?
    private var contentTopConstraint: NSLayoutConstraint?
    private var settingsButton: UIButton?
    private var lastSpaceTapAt: Date?
    private var cursorDragLast: CGPoint = .zero
    private var cursorDragRemainderX: CGFloat = 0
    private var cursorDragRemainderY: CGFloat = 0
    /// Host context read ONCE when a cursor drag begins, plus
    /// the net offset applied so far in this drag. Reading
    /// documentContextBefore/AfterInput on every step was a
    /// cross-process fetch per step; in long documents the
    /// steps landed unevenly, which read as the cursor
    /// jumping. The cached characters (before + after, cursor
    /// at cursorDragBeforeCount + cursorDragAppliedOffset)
    /// also drive vertical line movement: the host gives no
    /// line layout, so lines are computed from newline
    /// characters in this cache. Premise: during one drag the
    /// host text only changes by our own adjustTextPosition
    /// (no marked text ever lives in the host; the composing
    /// preview is drawn locally), and drag-begin commits the
    /// buffer before the read. Another finger typing mid-drag
    /// would stale the cache -- movement could then over/
    /// undershoot by that much; the cache is dropped at drag
    /// end either way. Hosts may also truncate the context
    /// they return, so line movement is bounded by what the
    /// host chose to share.
    private var cursorDragText: [Character]?
    private var cursorDragBeforeCount: Int?
    private var cursorDragAfterCount: Int?
    private var cursorDragAppliedOffset = 0
    private var gapPanActive = false
    private var gapPanBeganAt: Date?
    private var gapPanIgnored = false
    private var hapticIntensity: Double = Settings.hapticIntensity
    /// dictionaryOverlayLoaded observer token, removed in
    /// deinit so a recreated controller does not leave a
    /// dead observer behind per keyboard appearance.
    private var overlayObserver: NSObjectProtocol?
    private var lastSliderFeedbackAt = Date.distantPast

    private let topBar = UIView()
    private let toolbarStack = UIStackView()
    private let candidateContainer = UIView()
    /// Composing pinyin preview, small text at the top-left of the
    /// candidate area (inside the strip's 54pt, no extra height). It
    /// is drawn here and never sent to the host as marked text.
    private let previewLabel = UILabel()
    private let numberPunctuationStack = UIStackView()
    private var emojiReturnPanel: Panel = .letters
    private let candidateScroll = CandidateStripScrollView()
    private let expandButton = UIButton(type: .system)
    private let expandTouchOverlay = ExpandTouchOverlay()
    private let clearAssocButton = UIButton(type: .system)
    private let expandOverlay = UIView()
    private let expandScroll = UIScrollView()
    private let expandStack = UIStackView()
    private let expandCodeLabel = UILabel()
    private let expandSegment = UISegmentedControl(items: ["词频", "单字"])
    private let expandSidebar = UIScrollView()
    private let contentView = UIView()
    private let leavesView = FallingLeavesView()
    /// Background image + dim overlay, bottom of the
    /// tree under every key. Exactly one decoded image
    /// (<=900px, KeyboardBackground), released on
    /// teardown / memory pressure / clear; no cache.
    private let backgroundImageView = UIImageView()
    private let backgroundDimView = UIView()
    private var appearanceSignature = ""
    /// Cached custom colours (settings change only):
    /// primary = composing pinyin + first candidate,
    /// candidate = remaining candidate/assoc text.
    /// Defaults keep system green / label.
    private var primaryTextColor: UIColor = .systemGreen
    private var candidateTextColor: UIColor = .label
    private let catView = CatPawView()
    private let flashLabel = UILabel()

    private weak var shiftButton: KeyButton?
    private weak var toggleButton: KeyButton?
    private weak var spaceButton: KeyButton?
    private weak var returnButton: KeyButton?
    private weak var clipboardPanel: ClipboardPanelView?
    /// F3 panel reuse: letters/numbers are built once per
    /// VC and hidden/shown on switch instead of rebuilding
    /// ~33 glass keys (plus layers/backing stores) every
    /// time -- panelBuild delta accumulated ~0.4MB per
    /// switch on device and the arena kept the peak.
    /// Heavy panels (symbols/emoji/clipboard/settings)
    /// are still built fresh and released on close.
    private var lettersPanel: UIView?
    private var numbersPanel: UIView?
    private var heavyPanelView: UIView?
    /// Weak refs belonging to the cached panels, restored
    /// on reuse: building another panel overwrites
    /// shift/toggle/space/returnButton, so without this
    /// updateReturnKeyTitle/updateToggleTitles would
    /// write to the wrong (or a dead) panel's keys.
    private weak var lettersShiftButton: KeyButton?
    private weak var lettersToggleButton: KeyButton?
    private weak var lettersSpaceButton: KeyButton?
    private weak var lettersReturnButton: KeyButton?
    private weak var numbersReturnButton: KeyButton?
    private var stripButtons: [CandidateButton] = []
    /// Expand-grid pools. Every grid rebuild (each
    /// keystroke while expanded, each filter/tab tap)
    /// used to allocate a fresh CandidateButton + long-
    /// press recognizer per candidate (up to ~200 with
    /// prefix partials), fresh row stacks, separators
    /// and sidebar buttons, then free the previous set
    /// -- the largest repeated alloc/free cycle on the
    /// typing path, interleaved with resident model /
    /// dictionary allocations. Pools are retained only
    /// while the view tree lives: tearDownViewTree and
    /// a full memory trim (grid closed) drop them, so a
    /// retained idle controller holds none of this.
    private var expandButtonPool: [CandidateButton] = []
    private var expandRowPool: [UIStackView] = []
    private var expandSeparatorPool: [UIView] = []
    private var expandSidebarPool: [UIButton] = []
    private var expandButtonCursor = 0
    private var expandRowCursor = 0
    private var expandSeparatorCursor = 0
    private var expandSidebarCursor = 0
    private var stripPanStartOffset: CGFloat = 0
    private weak var numberSymbolScroll: UIScrollView?
    private var symbolPanStartOffset: CGFloat = 0
    private var symbolTapSuppressUntil = Date.distantPast
    private var stripPanDragging = false
    private var stripPanStartTranslationX: CGFloat = 0
    private var stripPanMomentumUntil = Date.distantPast
    private var expandPanStartOffset: CGFloat = 0
    private var expandPanDragging = false
    private var expandPanMomentumUntil = Date.distantPast
    private var stripWidthCache =
        HalfEvictingCache<String, CGFloat>(
            limit: 600, byteLimit: 131_072,
            costOf: { _ in 16 })
    /// Cloud-dict attributed titles by text+style: strip
    /// rebuilds are per keystroke and re-allocating the
    /// attributed string + invalidating the button title
    /// for every cloud candidate every rebuild was pure
    /// main-thread churn (the marker image itself is
    /// already a process-wide static).
    private var cloudTitleCache =
        HalfEvictingCache<String, NSAttributedString>(
            limit: 128, byteLimit: 262_144,
            costOf: { 96 + $0.length * 2 })
    private var countedLive = false
    /// View-tree teardown state (1.1.13 device log:
    /// live vc=36 keys=1188 mem=112MB -- the system
    /// retains one controller per host-app input
    /// session and deinit rarely runs, so each retained
    /// VC must shed its view tree on disappear and
    /// rebuild it on appear; closures are all weak and
    /// timers/observers already cleaned, there is no
    /// retain cycle to break). The `let` skeleton views
    /// below survive teardown empty; everything with a
    /// subtree (panels, keys, strip buttons, toolbar
    /// and expand children) is released.
    private var viewTreeBuilt = false
    private var isOnScreen = false
    /// Actions on the two persistent `let` controls
    /// (clearAssocButton, expandSegment) install once;
    /// setupTopBar re-runs on every rebuild and
    /// UIAction has no remove-all API.
    private var persistentActionsInstalled = false
    /// Weak registry of every live controller, so a
    /// memory-pressure event can tear down idle
    /// (off-screen) controllers' view trees, not just
    /// the one that received the event.
    private struct WeakController {
        weak var vc: KeyboardViewController?
    }
    private static var controllerRegistry: [WeakController] = []
    private var memoryPressureSource:
        DispatchSourceMemoryPressure?
    private var stripTrailingToExpand: NSLayoutConstraint?
    private var stripTrailingToClear: NSLayoutConstraint?
    private var stripTrailingToEdge: NSLayoutConstraint?
    private var stripSignature = ""
    private var lastVisibleSignature = ""
    private var stripResetWork: DispatchWorkItem?
    private var chevronDownImage: UIImage?
    private var chevronUpImage: UIImage?
    private var calcCacheKey: String?
    private var calcCacheValue: [String] = []
    private var llmConfigCache: (at: Date, config: LLMConfig)?

    /// Every per-controller cache, registered once;
    /// reclaim walks the registry (hand lists missed
    /// modelAssoc/settingsLogo/cachedContext).
    /// Trim == clear here; expand pools stay manual
    /// (view-tree objects, open-grid guard).
    private lazy var cacheRegistry: CacheRegistry = {
        let registry = CacheRegistry()
        registry.register("modelAssoc", owner: self,
            \.modelAssocCache, groups: ["trim"], trimIsClear: true)
        registry.register("llm", owner: self,
            \.llmCache, groups: ["trim"], trimIsClear: true)
        registry.register("llmSentence", owner: self,
            \.llmSentenceCache, groups: ["trim"], trimIsClear: true)
        registry.register("stripWidth", owner: self,
            \.stripWidthCache, groups: ["trim"], trimIsClear: true)
        registry.register("cloudTitle", owner: self,
            \.cloudTitleCache, groups: ["trim"], trimIsClear: true)
        registry.register("expandFull", groups: ["expandFull"],
            clear: { [weak self] in
                self?.expandFullCache = []
                self?.expandFullCacheKey = "" },
            stats: { [weak self] in
                let cache = self?.expandFullCache ?? []
                return (cache.count, cache.reduce(0) {
                    $0 + 48 + $1.text.utf8.count }) })
        registry.register("calc",
            clear: { [weak self] in
                self?.calcCacheKey = nil
                self?.calcCacheValue = [] },
            stats: { [weak self] in
                (self?.calcCacheValue.count ?? 0,
                 (self?.calcCacheValue ?? []).reduce(0) {
                     $0 + 48 + $1.utf8.count }) })
        registry.register("llmConfig",
            clear: { [weak self] in self?.llmConfigCache = nil },
            stats: { [weak self] in
                (self?.llmConfigCache == nil ? 0 : 1, 256) })
        registry.register("settingsLogo",
            clear: { Self.settingsLogoCache = [:] },
            stats: { (Self.settingsLogoCache.count,
                      Self.settingsLogoCache.count * 16_384) })
        registry.register("cachedContext",
            clear: { [weak self] in self?.cachedContextBefore = nil },
            stats: { [weak self] in
                let context = self?.cachedContextBefore
                return (context == nil ? 0 : 1,
                        context?.utf8.count ?? 0) })
        // Cursor-drag host-context cache: drag-scoped,
        // but a drag interrupted by hide left the
        // whole host context resident on a retained
        // idle controller (teardown walked only the
        // registry, and this was in no list).
        registry.register("cursorDrag",
            clear: { [weak self] in
                self?.cursorDragText = nil
                self?.cursorDragBeforeCount = nil
                self?.cursorDragAfterCount = nil },
            stats: { [weak self] in
                let text = self?.cursorDragText
                return (text == nil ? 0 : 1,
                        (text?.count ?? 0) * 16) })
        return registry
    }()

    // Liquid Glass style: translucent material backdrop, glass keys.
    private var backgroundColor: UIColor {
        UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 0.04, alpha: 0.38)
            : UIColor(white: 0.94, alpha: 0.45) }
    }
    private var keyColor: UIColor {
        UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.10)
            : UIColor(white: 1, alpha: 0.96) }
    }
    private var functionKeyColor: UIColor {
        UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.09)
            : UIColor(white: 0.72, alpha: 0.85) }
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        let loadBeforeMB = PerfLog.footprintMB()
        super.viewDidLoad()
        countedLive = true
        PerfLog.liveControllers += 1
        Self.controllerRegistry.removeAll { $0.vc == nil }
        Self.controllerRegistry.append(WeakController(vc: self))
        startMemoryPressureMonitor()
        // No view tree here: the system pre-creates
        // controllers that may never appear (live:
        // vc=7 keys=231 in 1.1.14 — viewDidLoad built
        // trees teardown could never reach). Only the
        // height constraints go on the root view now,
        // so sizing is right before first appear;
        // buildViewTreeIfNeeded runs in viewWillAppear.
        installHeightConstraintsIfNeeded()
        // Engine loads the addon overlay asynchronously at init;
        // candidates already shown were computed without it.
        // Recompute the current buffer when it lands instead of
        // waiting for the next keystroke/flush/tap (the
        // dictionaryGeneration bump alone does not refresh the
        // strip).
        overlayObserver = NotificationCenter.default.addObserver(
            forName: .dictionaryOverlayLoaded, object: nil,
            queue: .main) { [weak self] _ in
            guard let self, self.viewTreeBuilt,
                  !self.buffer.isEmpty else { return }
            self.scheduleCandidateRefresh()
        }
        PerfLog.recordLifecycle("viewDidLoad")
        PerfLog.recordStageDelta("vcLoad",
                                 beforeMB: loadBeforeMB)
    }

    /// Height constraints on the root view, installed
    /// in viewDidLoad (pre-created controllers still
    /// size correctly) and refreshed on each build.
    private func installHeightConstraintsIfNeeded() {
        let savedHeight = Settings.keyboardHeight
        let clamped = savedHeight > 0 ? min(max(savedHeight, 260), 360) : 302
        if let heightConstraint, let maxHeightConstraint {
            heightConstraint.constant = clamped
            maxHeightConstraint.constant = clamped
        } else {
            let height = view.heightAnchor.constraint(equalToConstant: clamped)
            heightConstraint = height
            height.priority = UILayoutPriority(999)
            height.isActive = true
            // Hard cap: panels' intrinsic heights must never stretch the
            // keyboard past the user's chosen height.
            let cap = view.heightAnchor.constraint(
                lessThanOrEqualToConstant: clamped)
            cap.priority = .required
            cap.isActive = true
            maxHeightConstraint = cap
        }
    }

    /// Idempotent view-tree build: viewWillAppear
    /// only (never viewDidLoad — pre-created
    /// controllers may never appear), then every
    /// viewWillAppear after a teardown.
    /// Restores the panel the controller was left on
    /// (restoring skips showPanel's commit/clear side
    /// effects, so a retained buffer survives).
    private func buildViewTreeIfNeeded() {
        guard !viewTreeBuilt else { return }
        viewTreeBuilt = true
        view.backgroundColor = UIColor(white: 0, alpha: 0.01)
        view.isMultipleTouchEnabled = true
        installHeightConstraintsIfNeeded()
        backgroundImageView.contentMode = .scaleAspectFill
        backgroundImageView.clipsToBounds = true
        backgroundImageView.isUserInteractionEnabled = false
        backgroundImageView.isHidden =
            backgroundImageView.image == nil
        backgroundDimView.isUserInteractionEnabled = false
        backgroundDimView.isHidden = backgroundImageView.isHidden
        for backdrop in [backgroundImageView, backgroundDimView] {
            backdrop.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(backdrop)
            NSLayoutConstraint.activate([
                backdrop.topAnchor.constraint(equalTo: view.topAnchor),
                backdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
        }
        leavesView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(leavesView)
        NSLayoutConstraint.activate([
            leavesView.topAnchor.constraint(equalTo: view.topAnchor),
            leavesView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            leavesView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            leavesView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        setupTopBar()
        setupContent()
        let gapPan = UIPanGestureRecognizer(
            target: self, action: #selector(gapPanned(_:)))
        gapPan.cancelsTouchesInView = false
        gapPan.delaysTouchesBegan = false
        gapPan.delaysTouchesEnded = false
        gapPan.delegate = self
        view.addGestureRecognizer(gapPan)
        setupOverlays()
        showPanel(panel, restoring: true)
        refreshTopBar()
        // Cat paw-pat overlay above the keys, below the
        // expanded-candidate grid and flash label. Never
        // intercepts touches (isUserInteractionEnabled
        // is false in CatPawView).
        catView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(catView)
        NSLayoutConstraint.activate([
            catView.topAnchor.constraint(equalTo: view.topAnchor),
            catView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            catView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            catView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        view.bringSubviewToFront(expandOverlay)
        view.bringSubviewToFront(flashLabel)
    }

    /// Shed the whole view tree while off-screen (see
    /// viewTreeBuilt note). Lightweight state (buffer,
    /// candidates, panel, shift, learning) stays on
    /// the controller; the next appear rebuilds.
    /// Main-thread only (lifecycle / pressure source
    /// on .main).
    private func tearDownViewTree() {
        guard viewTreeBuilt, viewIfLoaded != nil else { return }
        viewTreeBuilt = false
        candidateExpanded = false
        expandSignature = ""
        expandPendingBuild = nil
        expandPendingSignature = ""
        // Per-controller caches die with the tree: the
        // system retains ~5 controllers (live vc=5 in
        // the 2026-12-15 log) and each kept its strip
        // widths / cloud titles / LLM caches resident
        // off-screen, pinning arena pages no sweep on
        // the active controller could return. One
        // registry walk -- the hand list missed
        // modelAssocCache here once, and the settings
        // logo / cached context in every list.
        cacheRegistry.clearAll()
        stripRefreshTimer?.invalidate()
        stripRefreshTimer = nil
        rerankWork?.cancel()
        rerankWork = nil
        stripResetWork?.cancel()
        stripResetWork = nil
        idleReliefWork?.cancel()
        idleReliefWork = nil
        stripSignature = ""
        lastVisibleSignature = ""
        dismissResetPopup()
        leavesView.stop()
        releaseBackgroundImage()
        leavesView.subviews.forEach { $0.removeFromSuperview() }
        catView.stop()
        if KeyButton.onAnyKeyPressOwner == ObjectIdentifier(self) {
            KeyButton.onAnyKeyPress = nil
            KeyButton.onAnyKeyPressOwner = nil
        }
        // Panels and their keys (the bulk: ~33 glass
        // keys per cached panel).
        lettersPanel?.removeFromSuperview()
        lettersPanel = nil
        numbersPanel?.removeFromSuperview()
        numbersPanel = nil
        heavyPanelView?.removeFromSuperview()
        heavyPanelView = nil
        shiftButton = nil
        toggleButton = nil
        spaceButton = nil
        returnButton = nil
        lettersShiftButton = nil
        lettersToggleButton = nil
        lettersSpaceButton = nil
        lettersReturnButton = nil
        numbersReturnButton = nil
        clipboardPanel = nil
        numberSymbolScroll = nil
        settingsButton = nil
        // Candidate strip buttons and expand grid.
        stripButtons.forEach { $0.removeFromSuperview() }
        stripButtons = []
        // The strong letter-key array was the one
        // reference teardown missed: every retained
        // idle controller kept 26 glass keys (labels,
        // popup, constraints) alive off-screen, pinning
        // arena pages (keys 111-137 at vc 4-5).
        letterKeyButtons = []
        expandStack.arrangedSubviews.forEach {
            $0.removeFromSuperview()
        }
        expandSidebar.subviews.forEach { $0.removeFromSuperview() }
        // Expand pools die with the tree (see pool note):
        // a retained controller must not keep ~200 pooled
        // candidate buttons alive off-screen.
        expandButtonPool = []
        expandRowPool = []
        expandSeparatorPool = []
        expandSidebarPool = []
        // Toolbar / punctuation children (recreated by
        // setupTopBar on rebuild).
        toolbarStack.arrangedSubviews.forEach {
            $0.removeFromSuperview()
        }
        numberPunctuationStack.arrangedSubviews.forEach {
            $0.removeFromSuperview()
        }
        // Gestures re-added on rebuild (strip pan,
        // expand pan/tap, gap pan); removing all also
        // drops any recognizer a panel left on root.
        candidateScroll.gestureRecognizers?.forEach {
            candidateScroll.removeGestureRecognizer($0)
        }
        expandScroll.gestureRecognizers?.forEach {
            expandScroll.removeGestureRecognizer($0)
        }
        view.gestureRecognizers?.forEach {
            view.removeGestureRecognizer($0)
        }
        expandTapRecognizer = nil
        // Empty the persistent skeleton containers and
        // detach everything from the root view. The
        // `let` views themselves stay, subtree-free.
        candidateScroll.subviews.forEach { $0.removeFromSuperview() }
        candidateContainer.subviews.forEach { $0.removeFromSuperview() }
        expandOverlay.subviews.forEach { $0.removeFromSuperview() }
        topBar.subviews.forEach { $0.removeFromSuperview() }
        contentView.subviews.forEach { $0.removeFromSuperview() }
        view.subviews.forEach { $0.removeFromSuperview() }
        chevronDownImage = nil
        chevronUpImage = nil
        stripTrailingToExpand = nil
        stripTrailingToClear = nil
        stripTrailingToEdge = nil
        contentTopConstraint = nil
    }

    deinit {
        memoryPressureSource?.cancel()
        // A controller deiniting without a final disappear
        // left its 0.5s clipboard timer in the runloop
        // forever (weak capture, empty ticks) plus the
        // pasteboard observer and pending strip work.
        clipboardTimer?.invalidate()
        stripRefreshTimer?.invalidate()
        rerankWork?.cancel()
        stripResetWork?.cancel()
        if let pasteboardObserver {
            NotificationCenter.default.removeObserver(
                pasteboardObserver)
        }
        // Leak fix: live: counters showed a full view tree
        // (cached letters+numbers keys, strip buttons, last
        // panel) surviving after this controller deinit.
        // The root view outlives the controller (held
        // outside this code), and everything under it
        // stayed with it. Detach the subtree and the
        // gesture recognizers (their target is this
        // controller) so only the empty root can remain.
        if let root = viewIfLoaded {
            let detach = {
                root.gestureRecognizers?.forEach {
                    root.removeGestureRecognizer($0)
                }
                root.subviews.forEach { $0.removeFromSuperview() }
            }
            // Return the detached tree's arena pages:
            // teardown on disappear already relieves, but
            // a controller deiniting without a final
            // disappear (or after it) left its freed tree
            // sitting in the arena.
            if Thread.isMainThread {
                detach()
                ArenaRelief.boundary()
            } else {
                DispatchQueue.main.async {
                    detach()
                    ArenaRelief.boundary()
                }
            }
        }
        if countedLive { PerfLog.liveControllers -= 1 }
        if let overlayObserver {
            NotificationCenter.default.removeObserver(
                overlayObserver)
        }
        PerfLog.controllerDeinitCount += 1
        PerfLog.recordLifecycle("deinit")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isOnScreen = true
        // Composition retained across hide restores only
        // into the same field/cursor it was composed in.
        validateComposingHostContext()
        // App-switch stacking: the system retains one
        // controller per host session, and the previous
        // host's viewWillDisappear may not have run (or
        // its tree may still be draining) when this
        // controller appears -- two glass trees plus the
        // resident model stack (2026-12-15 log after
        // switching apps and typing: peak 81.8MB,
        // iosurface 31.1MB). Only one keyboard is ever
        // on screen, so shed every other controller's
        // tree before building this one; they rebuild
        // on their next appear.
        var shedOther = false
        for entry in Self.controllerRegistry {
            guard let vc = entry.vc, vc !== self,
                  vc.viewTreeBuilt else { continue }
            vc.isOnScreen = false
            vc.tearDownViewTree()
            shedOther = true
        }
        if shedOther {
            ArenaRelief.boundary()
        }
        // Rebuild after an off-screen teardown before
        // anything below touches views (leaves, paste
        // check, return-key title).
        buildViewTreeIfNeeded()
        // A touch lost across hide/panel switch must not leave the
        // touch-down count stuck > 0.
        pendingTouchDownCount = 0
        // Settings now live in the host app; pick up changes
        // made there. Cached reads only after this point.
        Settings.refresh()
        hapticIntensity = Settings.hapticIntensity
        // Turning local rerank off in the host app must
        // free the model: the gear panel's old
        // onLocalRerankChanged -> release() went away when
        // settings moved to the app, so a disabled model
        // stayed resident until a memory warning.
        if !Settings.localRerank {
            VimeMLReranker.shared.release()
        }
        // The host app installs dictionaries/model into the
        // shared container; pick up changes made there.
        // Both checks are cheap suite reads when nothing
        // changed and never run on the per-key path.
        if Engine.shared.reloadIfDictionaryChanged(),
           !buffer.isEmpty {
            scheduleCandidateRefresh()
        }
        // Merged engine: one QuanpinEngine ranks both
        // modes (shuangpin decodes to pinyin first), so
        // there is no inactive engine to release on a
        // mode switch -- its caches and learning are
        // the live ones in either mode. Both dictionary
        // reload checks run every appear: Engine's
        // substrate (association/bigram/frequency, the
        // shared DictionaryDB connection) and the
        // ranking engine's generation.
        if QuanpinEngine.shared
            .reloadIfDictionaryChanged(),
           !buffer.isEmpty {
            scheduleCandidateRefresh()
        }
        letterKeyButtons = letterKeyButtons.filter {
            $0.superview != nil
        }
        for key in letterKeyButtons {
            key.setHintHidden(isQuanpin)
        }
        updateToggleTitles()
        VimeMLReranker.shared.reloadIfModelChanged()
        // Tier prewarm behind the lazy path's gates
        // (localRerank + Full Access here, avail inside):
        // first rerank/association no longer pays the
        // serial score+prefix+step load. Tight memory
        // skips prewarm and lazy-loads as before.
        VimeMLReranker.shared.prewarmTier(
            hasFullAccess: hasFullAccess)
        GramModel.shared.reloadIfChanged()
        // Readahead the gram table before the first
        // keystroke's beam probes fault its pages one
        // by one (1.1.25 expand p95 50ms cold).
        GramModel.shared.prewarm()
        // User approved deleting legacy container backups;
        // deleteLegacyFiles refuses until dicts/model/
        // learning all exist in the shared container.
        DispatchQueue.global(qos: .utility).async {
            SharedContainer.deleteLegacyFiles()
        }
        runPendingRequests()
        applyLeavesSetting()
        applyCatSetting()
        applyAppearanceSetting()
        hapticGenerator.prepare()
        // Clipboard history is NOT decoded on appear (it was
        // resident for the process lifetime and every capture
        // re-encoded it whole). Captures journal-append; the
        // history decodes when the panel opens and is dropped
        // when it closes. Here we only notice host-app
        // compaction/clear of the shared file.
        ClipboardStore.shared.checkExternalRevision()
        ClipboardStore.shared.captureIfChanged(hasFullAccess: hasFullAccess)
        checkPendingPaste()
        clipboardTimer?.invalidate()
        // 0.5s instead of 3.0s: a copy made while the keyboard
        // is open otherwise waited up to 3s (tolerance added
        // ~10%). Each tick only compares changeCount unless
        // the pasteboard actually changed.
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Heat: poll less often when warm (notification
            // path below stays instant). 0.5s tick kept so
            // cooling down restores the fast poll by itself.
            let interval = [0.5, 2.0, 5.0][self.heatTier]
            guard Date().timeIntervalSince(
                self.lastClipboardPollAt) >= interval else { return }
            self.lastClipboardPollAt = Date()
            self.pollClipboard()
        }
        // Near-instant path when the system delivers the
        // notification inside the extension; the timer above
        // stays as the fallback.
        if pasteboardObserver == nil {
            pasteboardObserver = NotificationCenter.default.addObserver(
                forName: UIPasteboard.changedNotification,
                object: nil, queue: .main) { [weak self] _ in
                self?.pollClipboard()
            }
        }
        updateReturnKeyTitle()
        PerfLog.recordLifecycle("viewWillAppear")
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        trimMemory(full: true)
    }

    /// Memory-pressure events can arrive before UIKit's
    /// warning (and while hidden); route them into the
    /// same trim as the warning / hide paths.
    private func startMemoryPressureMonitor() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            self?.trimMemory(full: true)
        }
        source.resume()
        memoryPressureSource = source
    }

    /// Single reclaim entry (F2): memory warning, memory
    /// pressure, and keyboard hide all land here instead
    /// of three diverging cleanup lists. full = warning /
    /// pressure (drop model + all engine caches); hide
    /// keeps the warm half + loaded model for reappear.
    private func trimMemory(full: Bool) {
        // A delayed model prewarm must not fire
        // off-screen (hide) or under pressure; the
        // next appear re-arms it. Loaded-model
        // residency rules below are unchanged.
        VimeMLReranker.shared.cancelPendingPrewarm()
        // Background image is pure decoration: first
        // thing dropped under pressure, reloaded on
        // next appear via the signature reset.
        releaseBackgroundImage()
        cacheRegistry.clear(group: "trim")
        llmTask?.cancel()
        sentenceTask?.cancel()
        cloudDictTask?.cancel()
        cloudDictTask = nil
        cloudDictCandidates = []
        cloudDictBuffer = nil
        GramModel.shared.trimFragmentCache(full: full)
        if full { FallingLeavesView.clearImageCache() }
        if full {
            Engine.shared.clearCaches()
            QuanpinEngine.shared.clearCaches()
            // Pressure release: no immediate reload (its
            // load peak would land while memory is short).
            VimeMLReranker.shared.release(cooldown: 60)
            // Cached numbers panel is the one reclaimable
            // panel under real pressure; letters stays
            // (it is the panel typing returns to). Rebuilt
            // on next 123 tap.
            if panel != .numbers {
                numbersPanel?.removeFromSuperview()
                numbersPanel = nil
                numbersReturnButton = nil
            }
            // Idle expand pools are reclaimable under
            // pressure; an open grid keeps its buttons.
            // Rebuilt (re-pooled) on next expansion.
            if !candidateExpanded {
                cacheRegistry.clear(group: "expandFull")
                expandButtonPool = []
                expandRowPool = []
                expandSeparatorPool = []
                expandSidebarPool = []
            }
            // Retained idle controllers (other host
            // apps' sessions) hold whole view trees;
            // pressure is exactly when to shed them.
            // The on-screen controller is untouched.
            Self.controllerRegistry.removeAll { $0.vc == nil }
            for entry in Self.controllerRegistry {
                guard let vc = entry.vc, vc !== self,
                      !vc.isOnScreen else { continue }
                vc.tearDownViewTree()
            }
        } else {
            Engine.shared.trimCaches()
            QuanpinEngine.shared.trimCaches()
            VimeMLReranker.shared.trimPrefill()
            trimExpandPoolsToQuota()
        }
        if !full || panel != .clipboard {
            ClipboardStore.shared.unload()
        }
        ArenaRelief.boundary()
    }

    /// Occupancy line for PerfLog, published by the gear
    /// panel before copying. Byte estimates are UTF-8 of
    /// keys+values; these caches are capped at 61 entries
    /// each, so anything beyond a few KB here means the
    /// cap logic broke, not normal growth.
    /// Expand pools are reuse, not a warehouse: a
    /// full-set grid (yi: 155 cells) grows the pool to
    /// its peak and it then sits resident (device
    /// candBtn 149 / views 640 after one expansion).
    /// Cap what stays pooled (MEMORY-MANAGEMENT.md
    /// quota) on hide AND on expand close, not just
    /// hide; the next expansion re-pools on demand.
    /// One pool-quota mechanism for every caller
    /// (hide/close keep 96 buttons warm; the arena
    /// sweep keeps a strip-sized 32 -- the sweep
    /// used to hand-roll its own button-only cap and
    /// never trimmed row/separator/sidebar pools).
    private func trimExpandPoolsToQuota(
        buttonCap: Int = 96
    ) {
        guard !candidateExpanded else { return }
        if expandButtonPool.count > buttonCap {
            expandButtonPool.removeLast(
                expandButtonPool.count - buttonCap)
        }
        if expandRowPool.count > 32 {
            expandRowPool.removeLast(
                expandRowPool.count - 32)
        }
        if expandSeparatorPool.count > 32 {
            expandSeparatorPool.removeLast(
                expandSeparatorPool.count - 32)
        }
        if expandSidebarPool.count > 16 {
            expandSidebarPool.removeLast(
                expandSidebarPool.count - 16)
        }
    }

    func publishSubsystemStats() {
        PerfLog.currentViewCount = viewCount(view)
        let cloudBytes = cloudDictCandidates.reduce(0) {
            $0 + $1.text.utf8.count
        }
        PerfLog.subsystemLine =
            "subsys: llm \(llmCache.count)/\(llmCache.totalCost / 1024)KB"
            + " sentence \(llmSentenceCache.count)/\(llmSentenceCache.totalCost / 1024)KB"
            + " cloud \(cloudDictCandidates.count)/\(cloudBytes / 1024)KB"
            + " stripWidth \(stripWidthCache.count)"
            + " model \(VimeMLReranker.shared.debugState)"
            + " urlCacheMem \(URLCache.shared.currentMemoryUsage / 1024)KB"
    }

    override func viewWillDisappear(_ animated: Bool) {
        // Insurance for a slider drag interrupted by hiding
        // the keyboard without a touch-up: persist the
        // in-memory intensity if it never got committed.
        if abs(hapticIntensity - Settings.hapticIntensity) > 0.001 {
            Settings.hapticIntensity = hapticIntensity
        }
        leavesView.stop()
        catView.stop()
        Engine.shared.flushLearning()
        QuanpinEngine.shared.flushLearning()
        // Unified reclaim (see trimMemory): llm/sentence/
        // cloud caches + tasks, strip widths, engine warm
        // trim, prefill+zero KV, clipboard unload, arena.
        trimMemory(full: false)
        pendingPaste = nil
        dismissResetPopup()
        super.viewWillDisappear(animated)
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        if let pasteboardObserver {
            NotificationCenter.default.removeObserver(
                pasteboardObserver)
            self.pasteboardObserver = nil
        }
        // The system may retain this controller for the
        // host app's next session instead of deiniting
        // it; shed the view tree now, rebuild on the
        // next appear. Done last so every cleanup
        // above still sees the built tree.
        isOnScreen = false
        tearDownViewTree()
        ArenaRelief.boundary()
        // Recorded so a footprint spike at the next
        // controller's viewDidLoad can be attributed
        // (disappear teardown vs allocation between
        // controllers); without it the ring jumped
        // appear -> next load with no boundary.
        PerfLog.recordLifecycle("viewWillDisappear")
    }

    /// Same work the clipboard timer tick did before.
    private func pollClipboard() {
        ClipboardStore.shared.captureIfChanged(hasFullAccess: hasFullAccess)
        checkPendingPaste()
        if panel == .clipboard {
            clipboardPanel?.hasFullAccess = hasFullAccess
            clipboardPanel?.reload()
        }
    }

    private func hostContextFingerprint() -> String? {
        guard let before = textDocumentProxy
                .documentContextBeforeInput,
              let after = textDocumentProxy
                .documentContextAfterInput
        else { return nil }
        return before + "\u{1}" + after
    }

    private func captureComposingHostContext() {
        composingHostContext = hostContextFingerprint()
    }

    /// Drop a composition whose host field/cursor is no
    /// longer the one it was composed in. Never commits:
    /// inserting the pick into a different field is the
    /// failure this prevents.
    private func validateComposingHostContext() {
        guard !buffer.isEmpty,
              let expected = composingHostContext,
              let now = hostContextFingerprint(),
              now != expected
        else { return }
        buffer = ""
        resetComposingPicks()
        candidates = []
        candidatesBuffer = nil
        candidateExpanded = false
        expandFilterConsumed = 0
        composingHostContext = nil
        assocSuggestions = []
        llmMarkedWords = []
        modelMarkedWords = []
        assocLearnedCount = 0
        lastCommittedWord = ""
        if viewTreeBuilt {
            updateComposingPreview()
            refreshTopBar()
        }
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        // Cursor may have moved; the cached context is stale.
        cachedContextBefore = nil
        if !suppressHostContextCheck {
            validateComposingHostContext()
        }
        // Every host text change is typing activity for
        // idle-relief purposes and arms the sweep: relief
        // used to arm only from the Chinese candidate
        // path, panel switches and picks, so an English/
        // digits/punctuation session (or a session ending
        // in host deletes) never swept and the arena sat
        // at its peak. Arm-once + lastKeyAt gate inside
        // scheduleIdleArenaRelief keeps this off the
        // typing path (one nil check per change).
        lastKeyAt = Date()
        scheduleIdleArenaRelief()
        // Message sent / field cleared: the association bar
        // belongs to the text that was there. Without this
        // it kept showing continuations of a sent sentence
        // over an empty input (device: after sending
        // "...不能是一个东西啊" the bar still offered
        // 到底/显/彼此间的距离◆/间隔的距离). Our own commits
        // leave non-empty context, so they never trip this.
        if buffer.isEmpty, !assocSuggestions.isEmpty,
           (textDocumentProxy.documentContextBeforeInput
                ?? "").isEmpty {
            assocSuggestions = []
            llmMarkedWords = []
            modelMarkedWords = []
            assocLearnedCount = 0
            lastCommittedWord = ""
            invalidateLLMPrediction()
            if viewTreeBuilt { refreshTopBar() }
        }
        // May fire before first appear (tree not built);
        // returnButton is nil then, title set on appear.
        guard viewTreeBuilt else { return }
        updateReturnKeyTitle()
    }

    // MARK: - Top bar

    private func setupTopBar() {
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 54)
        ])

        toolbarStack.axis = .horizontal
        toolbarStack.spacing = 10
        toolbarStack.alignment = .center
        toolbarStack.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(toolbarStack)
        NSLayoutConstraint.activate([
            toolbarStack.topAnchor.constraint(equalTo: topBar.topAnchor),
            toolbarStack.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            toolbarStack.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 16),
            toolbarStack.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -16)
        ])

        let emoji = toolbarButton(systemImage: "face.smiling.inverse") { [weak self] in
            self?.emojiReturnPanel = .letters
            self?.showPanel(.emoji)
        }
        let clipboard = toolbarButton(systemImage: "list.clipboard") { [weak self] in
            guard let self else { return }
            ClipboardStore.shared.captureIfChanged(hasFullAccess: self.hasFullAccess, force: true)
            self.showPanel(.clipboard)
        }
        let settings = toolbarButton(systemImage: "gearshape", size: 33.6) { [weak self] in
            guard let self else { return }
            self.showPanel(self.panel == .settings ? .letters : .settings)
        }
        // Settings entry is our own logo in a circle, like WeChat's.
        settingsButton = settings
        settings.layer.cornerRadius = 16.8
        updateSettingsLogo()
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let dismiss = toolbarButton(systemImage: "chevron.down") { [weak self] in
            guard let self else { return }
            self.commitBuffer()
            self.dismissKeyboard()
        }
        let correct = toolbarButton(systemImage: "wand.and.sparkles") {
            [weak self] in self?.correctTypedText()
        }
        [settings, spacer, correct, emoji, clipboard, dismiss].forEach {
            toolbarStack.addArrangedSubview($0)
        }

        candidateScroll.showsHorizontalScrollIndicator = false
        candidateScroll.backgroundColor = UIColor(white: 0, alpha: 0.01)
        candidateScroll.showsVerticalScrollIndicator = false
        candidateScroll.delaysContentTouches = false
        candidateScroll.canCancelContentTouches = true
        candidateScroll.alwaysBounceHorizontal = true
        candidateScroll.alwaysBounceVertical = false
        candidateScroll.isScrollEnabled = true
        // Deterministic strip scrolling: the scroll view's own pan
        // repeatedly lost to the candidate buttons / long-press /
        // ancestor gap pan on device, so sliding did nothing. Drive
        // contentOffset from our own pan recognizer instead and
        // disable the built-in pan so they cannot fight.
        candidateScroll.panGestureRecognizer.isEnabled = false
        let stripPan = UIPanGestureRecognizer(
            target: self, action: #selector(stripPanned(_:)))
        stripPan.cancelsTouchesInView = false
        stripPan.delaysTouchesBegan = false
        stripPan.delaysTouchesEnded = false
        stripPan.delegate = self
        candidateScroll.addGestureRecognizer(stripPan)
        // Manual constraints, no UIStackView: stack distribution
        // against a scroll view's intrinsic size left the strip
        // frame ambiguous. Scroll fills everything left of the
        // 56pt expand button; no blank gap on the right.
        candidateContainer.translatesAutoresizingMaskIntoConstraints = false
        candidateScroll.translatesAutoresizingMaskIntoConstraints = false
        expandButton.translatesAutoresizingMaskIntoConstraints = false
        clearAssocButton.translatesAutoresizingMaskIntoConstraints = false
        candidateContainer.addSubview(candidateScroll)
        candidateContainer.addSubview(expandButton)
        candidateContainer.addSubview(clearAssocButton)
        let expandConfig = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        expandButton.setImage(
            UIImage(systemName: "chevron.down", withConfiguration: expandConfig),
            for: .normal)
        expandButton.tintColor = .secondaryLabel
        expandButton.contentHorizontalAlignment = .center
        expandButton.contentEdgeInsets = .zero
        // Chevron is display-only (15pt, unchanged): touch handling
        // lives on expandTouchOverlay below, a transparent block
        // pinned to the top bar itself, so the tappable area cannot
        // shrink with the strip's constraint state.
        expandButton.isUserInteractionEnabled = false
        let clearConfig = UIImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        clearAssocButton.setImage(
            UIImage(systemName: "xmark.circle.fill", withConfiguration: clearConfig),
            for: .normal)
        clearAssocButton.tintColor = .tertiaryLabel
        clearAssocButton.isHidden = true
        if !persistentActionsInstalled {
            clearAssocButton.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                if self.pendingPaste != nil {
                    self.pendingPaste = nil
                    self.refreshTopBar()
                } else {
                    self.clearLLMSuggestions()
                }
            }, for: .touchUpInside)
        }
        candidateContainer.bringSubviewToFront(expandButton)
        topBar.addSubview(candidateContainer)
        stripTrailingToExpand = candidateScroll.trailingAnchor.constraint(
            equalTo: expandButton.leadingAnchor, constant: -4)
        stripTrailingToClear = candidateScroll.trailingAnchor.constraint(
            equalTo: clearAssocButton.leadingAnchor, constant: -4)
        stripTrailingToEdge = candidateScroll.trailingAnchor.constraint(
            equalTo: candidateContainer.trailingAnchor)
        NSLayoutConstraint.activate([
            candidateContainer.topAnchor.constraint(equalTo: topBar.topAnchor),
            candidateContainer.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            candidateContainer.leadingAnchor.constraint(
                equalTo: topBar.leadingAnchor, constant: 12),
            candidateContainer.trailingAnchor.constraint(
                equalTo: topBar.trailingAnchor),
            candidateScroll.topAnchor.constraint(
                equalTo: candidateContainer.topAnchor),
            candidateScroll.bottomAnchor.constraint(
                equalTo: candidateContainer.bottomAnchor),
            candidateScroll.leadingAnchor.constraint(
                equalTo: candidateContainer.leadingAnchor),
            stripTrailingToExpand!,
            expandButton.topAnchor.constraint(
                equalTo: candidateContainer.topAnchor),
            expandButton.bottomAnchor.constraint(
                equalTo: candidateContainer.bottomAnchor),
            expandButton.trailingAnchor.constraint(
                equalTo: candidateContainer.trailingAnchor),
            expandButton.widthAnchor.constraint(equalToConstant: 56),
            clearAssocButton.topAnchor.constraint(
                equalTo: candidateContainer.topAnchor),
            clearAssocButton.bottomAnchor.constraint(
                equalTo: candidateContainer.bottomAnchor),
            clearAssocButton.trailingAnchor.constraint(
                equalTo: candidateContainer.trailingAnchor),
            clearAssocButton.widthAnchor.constraint(equalToConstant: 48)
        ])

        // Pinyin preview: small, top-left of the candidate area, above
        // the 20pt candidate text (which starts ~11pt below the top).
        // Never takes touches; hidden when nothing is composing.
        previewLabel.font = .systemFont(ofSize: 13, weight: .medium)
        previewLabel.textColor = primaryTextColor
        previewLabel.lineBreakMode = .byTruncatingHead
        previewLabel.isUserInteractionEnabled = false
        previewLabel.isHidden = true
        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        candidateContainer.addSubview(previewLabel)
        NSLayoutConstraint.activate([
            previewLabel.topAnchor.constraint(
                equalTo: candidateContainer.topAnchor),
            previewLabel.leadingAnchor.constraint(
                equalTo: candidateContainer.leadingAnchor, constant: 12),
            previewLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: candidateContainer.trailingAnchor,
                constant: -60)
        ])

        // Transparent expand zone marker: right 56pt of the top
        // bar, full height, above the candidate strip. Its frame
        // depends only on topBar, never on strip trailing
        // constraints. Starts hidden; refreshExpandOverlay shows it
        // only when candidates > 6.
        // Not fully transparent: the block's only drawn pixels used to
        // be the 15pt chevron, so only touches exactly on it registered
        // on device. 1% black is invisible but makes the whole 56x54
        // block a real touch target.
        expandTouchOverlay.backgroundColor = UIColor(white: 0, alpha: 0.01)
        expandTouchOverlay.isHidden = true
        expandTouchOverlay.isUserInteractionEnabled = true
        expandTouchOverlay.isExclusiveTouch = false
        expandTouchOverlay.isMultipleTouchEnabled = true
        expandTouchOverlay.translatesAutoresizingMaskIntoConstraints = false
        // Root-view recognizer, delegate-filtered to the expand
        // rect: receives the touch no matter which subview wins
        // hit-testing there. cancelsTouchesInView so a candidate
        // button underneath cannot also commit on touch-up.
        let expandTap = TouchDownGestureRecognizer(
            target: self, action: #selector(expandZoneTapped))
        expandTap.cancelsTouchesInView = true
        expandTap.delaysTouchesBegan = false
        expandTap.delaysTouchesEnded = false
        expandTap.delegate = self
        expandTapRecognizer = expandTap
        view.addGestureRecognizer(expandTap)
        // View-level, not topBar subview: topBar subview order /
        // hidden state kept defeating this zone on device. Pinned
        // to the keyboard view's top-right 56x54, brought to front
        // on every refresh while visible.
        view.addSubview(expandTouchOverlay)
        NSLayoutConstraint.activate([
            expandTouchOverlay.topAnchor.constraint(
                equalTo: view.topAnchor),
            expandTouchOverlay.heightAnchor.constraint(equalToConstant: 54),
            expandTouchOverlay.trailingAnchor.constraint(
                equalTo: view.trailingAnchor),
            expandTouchOverlay.widthAnchor.constraint(equalToConstant: 56)
        ])

        // WeChat number-pad punctuation bar: replaces the toolbar
        // while the nine-grid pad is up and nothing is composing.
        // Calculator candidates take the same slot when they appear
        // (refreshTopBar toggles), so calculation still works.
        numberPunctuationStack.axis = .horizontal
        numberPunctuationStack.spacing = 0
        numberPunctuationStack.alignment = .fill
        numberPunctuationStack.isHidden = true
        numberPunctuationStack.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(numberPunctuationStack)
        let punctMarks = ["。", "？", "！", "…", ".", "、", "“", "”"]
        var firstPunctButton: UIButton?
        for mark in punctMarks {
            let button = UIButton(type: .system)
            button.setTitle(mark, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 20)
            button.tintColor = KeyStyle.keyColor ?? .label
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.feedback()
                self.commitBuffer()
                self.pendingPaste = nil
                // Insert exactly the tapped mark: the bar has both
                // quote halves as separate keys, so no pair completion.
                self.textDocumentProxy.insertText(mark)
                self.refreshTopBar()
            }, for: .touchUpInside)
            numberPunctuationStack.addArrangedSubview(button)
            if let firstPunctButton {
                button.widthAnchor.constraint(
                    equalTo: firstPunctButton.widthAnchor).isActive = true
            } else {
                firstPunctButton = button
            }
        }
        let dismissPunct = UIButton(type: .system)
        dismissPunct.setTitle("×", for: .normal)
        dismissPunct.titleLabel?.font = .systemFont(ofSize: 24)
        dismissPunct.tintColor = .secondaryLabel
        dismissPunct.widthAnchor.constraint(equalToConstant: 52).isActive = true
        dismissPunct.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.feedback()
            self.commitBuffer()
            self.dismissKeyboard()
        }, for: .touchUpInside)
        numberPunctuationStack.addArrangedSubview(dismissPunct)
        NSLayoutConstraint.activate([
            numberPunctuationStack.topAnchor.constraint(
                equalTo: topBar.topAnchor),
            numberPunctuationStack.bottomAnchor.constraint(
                equalTo: topBar.bottomAnchor),
            numberPunctuationStack.leadingAnchor.constraint(
                equalTo: topBar.leadingAnchor, constant: 6),
            numberPunctuationStack.trailingAnchor.constraint(
                equalTo: topBar.trailingAnchor)
        ])

        // Nearly opaque: the expanded grid must hide the keys under it.
        expandOverlay.backgroundColor = UIColor {
            $0.userInterfaceStyle == .dark
                ? UIColor(white: 0.12, alpha: 1)
                : UIColor(white: 0.96, alpha: 1)
        }
        expandOverlay.isHidden = true
        expandOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(expandOverlay)
        NSLayoutConstraint.activate([
            expandOverlay.topAnchor.constraint(equalTo: topBar.topAnchor),
            expandOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            expandOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            expandOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        expandCodeLabel.font = .systemFont(ofSize: 15)
        expandCodeLabel.textColor = .secondaryLabel
        expandCodeLabel.lineBreakMode = .byTruncatingTail
        expandCodeLabel.translatesAutoresizingMaskIntoConstraints = false
        expandOverlay.addSubview(expandCodeLabel)
        // Restore (not reset) on rebuild: the segment
        // control itself survives teardown.
        expandSegment.selectedSegmentIndex = expandSingleOnly ? 1 : 0
        expandSegment.translatesAutoresizingMaskIntoConstraints = false
        if !persistentActionsInstalled {
            expandSegment.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.expandSingleOnly = self.expandSegment.selectedSegmentIndex == 1
                self.refreshTopBar()
            }, for: .valueChanged)
            persistentActionsInstalled = true
        }
        expandOverlay.addSubview(expandSegment)
        let collapse = UIButton(type: .system)
        collapse.setImage(UIImage(systemName: "chevron.up"), for: .normal)
        collapse.tintColor = .secondaryLabel
        collapse.backgroundColor = UIColor(white: 0, alpha: 0.01)
        collapse.translatesAutoresizingMaskIntoConstraints = false
        collapse.addAction(UIAction { [weak self] _ in
            self?.candidateExpanded = false
            self?.trimExpandPoolsToQuota()
            self?.refreshTopBar()
        }, for: .touchUpInside)
        expandOverlay.addSubview(collapse)
        NSLayoutConstraint.activate([
            collapse.trailingAnchor.constraint(
                equalTo: expandOverlay.trailingAnchor),
            collapse.topAnchor.constraint(
                equalTo: expandOverlay.topAnchor),
            collapse.widthAnchor.constraint(equalToConstant: 80),
            collapse.heightAnchor.constraint(equalToConstant: 42)
        ])
        let expandDelete = UIButton(type: .system)
        expandDelete.setTitle("⌫", for: .normal)
        expandDelete.titleLabel?.font = .systemFont(ofSize: 22)
        expandDelete.setTitleColor(.label, for: .normal)
        expandDelete.backgroundColor = UIColor.systemGray4
        expandDelete.translatesAutoresizingMaskIntoConstraints = false
        expandDelete.addAction(UIAction { [weak self] _ in
            _ = self?.deleteStep()
        }, for: .touchUpInside)
        expandOverlay.addSubview(expandDelete)
        NSLayoutConstraint.activate([
            expandCodeLabel.leadingAnchor.constraint(
                equalTo: expandOverlay.leadingAnchor, constant: 12),
            expandCodeLabel.topAnchor.constraint(
                equalTo: expandOverlay.topAnchor, constant: 4),
            expandCodeLabel.trailingAnchor.constraint(equalTo: expandOverlay.trailingAnchor, constant: -90),
            expandSegment.centerXAnchor.constraint(
                equalTo: expandOverlay.centerXAnchor),
            expandSegment.topAnchor.constraint(
                equalTo: expandOverlay.topAnchor, constant: 28),
            expandSegment.widthAnchor.constraint(equalToConstant: 180),
            expandDelete.trailingAnchor.constraint(
                equalTo: expandOverlay.trailingAnchor),
            expandDelete.bottomAnchor.constraint(
                equalTo: expandOverlay.bottomAnchor),
            expandDelete.widthAnchor.constraint(equalToConstant: 72),
            expandDelete.heightAnchor.constraint(equalToConstant: 50)
        ])
        // Scrollable sidebar: with many syllables the items exceed
        // the overlay height, and a fixed-height stack squeezed the
        // bottom items into each other. Buttons are laid out by
        // frame below with an explicit contentSize instead.
        expandSidebar.backgroundColor = UIColor.systemGray5
        expandSidebar.showsVerticalScrollIndicator = false
        expandSidebar.showsHorizontalScrollIndicator = false
        expandSidebar.canCancelContentTouches = true
        expandSidebar.delaysContentTouches = false
        expandSidebar.translatesAutoresizingMaskIntoConstraints = false
        expandOverlay.addSubview(expandSidebar)
        NSLayoutConstraint.activate([
            expandSidebar.leadingAnchor.constraint(
                equalTo: expandOverlay.leadingAnchor),
            expandSidebar.topAnchor.constraint(
                equalTo: expandOverlay.topAnchor, constant: 72),
            expandSidebar.bottomAnchor.constraint(
                equalTo: expandOverlay.bottomAnchor),
            expandSidebar.widthAnchor.constraint(equalToConstant: 64)
        ])
        expandScroll.showsVerticalScrollIndicator = true
        // Same contract as the horizontal candidate strip:
        // touches reach candidates immediately (no delay), and
        // scrolling cancels the candidate touch.
        expandScroll.canCancelContentTouches = true
        expandScroll.delaysContentTouches = false
        // Exactly like the horizontal strip: the system scroll
        // pan never wins against CandidateButton touches, so it
        // is disabled and a custom pan drives contentOffset 1:1
        // without cancelling candidate touches. Tap vs scroll is
        // decided by the button's >14pt movement guard plus
        // drag-touch suppression on pan end.
        expandScroll.panGestureRecognizer.isEnabled = false
        let expandPan = UIPanGestureRecognizer(
            target: self, action: #selector(expandPanned(_:)))
        expandPan.cancelsTouchesInView = false
        expandPan.delaysTouchesBegan = false
        expandPan.delaysTouchesEnded = false
        expandPan.delegate = self
        expandScroll.addGestureRecognizer(expandPan)
        expandScroll.translatesAutoresizingMaskIntoConstraints = false
        expandOverlay.addSubview(expandScroll)
        NSLayoutConstraint.activate([
            expandScroll.topAnchor.constraint(
                equalTo: expandOverlay.topAnchor, constant: 72),
            expandScroll.bottomAnchor.constraint(
                equalTo: expandOverlay.bottomAnchor, constant: -50),
            expandScroll.leadingAnchor.constraint(
                equalTo: expandOverlay.leadingAnchor, constant: 64),
            expandScroll.trailingAnchor.constraint(equalTo: expandOverlay.trailingAnchor)
        ])
        expandStack.axis = .vertical
        expandStack.spacing = 0
        expandStack.alignment = .leading
        expandStack.translatesAutoresizingMaskIntoConstraints = false
        expandScroll.addSubview(expandStack)
        NSLayoutConstraint.activate([
            expandStack.topAnchor.constraint(
                equalTo: expandScroll.contentLayoutGuide.topAnchor, constant: 6),
            expandStack.bottomAnchor.constraint(
                equalTo: expandScroll.contentLayoutGuide.bottomAnchor, constant: -6),
            expandStack.leadingAnchor.constraint(
                equalTo: expandScroll.contentLayoutGuide.leadingAnchor),
            expandStack.trailingAnchor.constraint(
                equalTo: expandScroll.contentLayoutGuide.trailingAnchor),
            expandStack.widthAnchor.constraint(
                equalTo: expandScroll.frameLayoutGuide.widthAnchor)
        ])
    }



    /// Expand/collapse from the root recognizer. The chevron was
    /// visible when the finger landed, so that tap is intent:
    /// flush deferred candidates for the grid, but do NOT re-check
    /// count > 6 afterwards -- the old guard swallowed the tap
    /// whenever the flush recomputed to <= 6 (stale chevron),
    /// which read as "expand zone hard to tap".
    @objc private func expandZoneTapped() {
        guard !buffer.isEmpty else { return }
        flushCandidateRefresh()
        guard !buffer.isEmpty, !candidates.isEmpty else { return }
        feedback()
        candidateExpanded.toggle()
        expandFilterConsumed = 0
        refreshTopBar()
    }


    // MARK: - Expand-grid pools (see expandButtonPool)

    @objc private func expandSidebarTapped(_ sender: UIButton) {
        expandFilterConsumed = sender.tag
        refreshTopBar()
    }

    /// Prepare the expanded grid's full set off the main
    /// thread (first open / filter switch). Typing while
    /// expanded already prepares it in
    /// scheduleCandidateRefresh; this covers the paths
    /// where no keystroke lands to trigger that. On
    /// landing, rebuild only if the grid is still open
    /// on the same key -- a stale prepare just fills the
    /// cache for backspace/reopen.
    private func prepareExpandFullAsync(
        key: String, filterBuffer: String
    ) {
        guard expandFullInFlightKey != key else { return }
        expandFullInFlightKey = key
        let previousWord = lastCommittedWord
        let quanpin = isQuanpin
        candidateQueue.async { [weak self] in
            guard let self else { return }
            let fullT0 = CFAbsoluteTimeGetCurrent()
            let full = self.engineFullCandidates(
                for: filterBuffer,
                previousWord: previousWord,
                quanpin: quanpin)
            PerfLog.recordStage(
                quanpin ? "full-qp" : "full-sp", fullT0)
            DispatchQueue.main.async {
                if self.expandFullInFlightKey == key {
                    self.expandFullInFlightKey = ""
                }
                self.expandFullCacheKey = key
                self.expandFullCache = full
                // Rebuild only when the grid still wants
                // exactly this set; the key embeds filter
                // buffer, previous word and dictionary
                // generation, so a match means current.
                let currentFilter = self.expandFilterConsumed == 0
                    ? self.buffer
                    : String(self.buffer.prefix(
                        self.expandFilterConsumed))
                let currentKey = currentFilter + "\u{1}"
                    + self.lastCommittedWord + "\u{1}"
                    + "\(self.engineGeneration)"
                if self.candidateExpanded, currentKey == key {
                    self.refreshTopBar()
                }
            }
        }
    }

    private func nextExpandSidebarButton() -> UIButton {
        if expandSidebarCursor < expandSidebarPool.count {
            let button = expandSidebarPool[expandSidebarCursor]
            expandSidebarCursor += 1
            return button
        }
        let button = UIButton(type: .system)
        button.titleLabel?.font = .systemFont(ofSize: 16)
        button.setTitleColor(.label, for: .normal)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        // Target-action with the consumed count in tag:
        // a fresh UIAction per rebuild would stack on a
        // pooled button (no remove-all API).
        button.addTarget(self,
                         action: #selector(expandSidebarTapped(_:)),
                         for: .touchUpInside)
        expandSidebarPool.append(button)
        expandSidebarCursor += 1
        return button
    }

    private func nextExpandRow() -> UIStackView {
        if expandRowCursor < expandRowPool.count {
            let row = expandRowPool[expandRowCursor]
            expandRowCursor += 1
            return row
        }
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 0
        row.alignment = .center
        expandRowPool.append(row)
        expandRowCursor += 1
        return row
    }

    private func nextExpandSeparator(
        gridWidth: CGFloat) -> UIView {
        let separator: UIView
        if expandSeparatorCursor < expandSeparatorPool.count {
            separator = expandSeparatorPool[expandSeparatorCursor]
            // Width tracks the grid (rotation); replace
            // the old width constraint instead of stacking
            // a new one on the pooled view each rebuild.
            separator.constraints
                .filter { $0.firstAttribute == .width }
                .forEach { $0.isActive = false }
        } else {
            separator = UIView()
            separator.backgroundColor = UIColor.separator
            separator.heightAnchor.constraint(
                equalToConstant: 0.5).isActive = true
            expandSeparatorPool.append(separator)
        }
        expandSeparatorCursor += 1
        separator.widthAnchor.constraint(
            equalToConstant: gridWidth).isActive = true
        return separator
    }

    private func nextExpandButton() -> CandidateButton {
        if expandButtonCursor < expandButtonPool.count {
            let button = expandButtonPool[expandButtonCursor]
            expandButtonCursor += 1
            return button
        }
        let button = makeCandidateButton()
        button.heightAnchor.constraint(
            equalToConstant: 50).isActive = true
        expandButtonPool.append(button)
        expandButtonCursor += 1
        return button
    }

    /// Expanded candidate grid (下拉选词): all candidates laid out in
    /// rows over the keyboard area instead of one long horizontal strip.
    private func refreshExpandOverlay() {
        let show = candidateExpanded && !buffer.isEmpty && !candidates.isEmpty
        // Guard every assignment: this runs on each keystroke, and
        // re-setting hidden/alpha/image invalidates layout needlessly.
        if expandOverlay.isHidden == show { expandOverlay.isHidden = !show }
        // Expanded grid replaces the candidate strip; otherwise its
        // first row duplicates the strip above it.
        let stripAlpha: CGFloat = show ? 0 : 1
        if candidateScroll.alpha != stripAlpha {
            candidateScroll.alpha = stripAlpha
        }
        if candidateScroll.isUserInteractionEnabled == show {
            candidateScroll.isUserInteractionEnabled = !show
        }
        let expandHidden = buffer.isEmpty || candidates.count <= 6
        if expandButton.isHidden != expandHidden {
            expandButton.isHidden = expandHidden
        }
        // Touch overlay mirrors chevron visibility: candidates <= 6
        // (or no composition) means hidden, so it intercepts
        // nothing; when shown it is brought to the very front of
        // the top bar, above strip/toolbar/punctuation bar.
        if expandTouchOverlay.isHidden != expandHidden {
            expandTouchOverlay.isHidden = expandHidden
        }
        if !expandHidden, view.subviews.last !== expandTouchOverlay {
            view.bringSubviewToFront(expandTouchOverlay)
        }
        let clearHidden = !(buffer.isEmpty && calcCandidates.isEmpty
                            && (!assocSuggestions.isEmpty
                                || pendingPaste != nil))
        if clearAssocButton.isHidden != clearHidden {
            clearAssocButton.isHidden = clearHidden
        }
        // Strip fills all width left of the visible right button
        // (expand 56pt, or clear 48pt, or the edge when neither).
        // Deactivate the old trailing constraint BEFORE activating
        // the new one: activating first creates a transient
        // unsatisfiable set and Auto Layout may break the expand
        // button's 56pt width instead (zone shrank to the chevron,
        // "first time big, then small"). All required priority --
        // 999 trailing constraints (1.0.35) left the scroll width
        // ambiguous and typing froze.
        let wantExpand = !expandHidden
        let wantClear = expandHidden && !clearHidden
        let wantEdge = !wantExpand && !wantClear
        if stripTrailingToExpand?.isActive == true, !wantExpand {
            stripTrailingToExpand?.isActive = false
        }
        if stripTrailingToClear?.isActive == true, !wantClear {
            stripTrailingToClear?.isActive = false
        }
        if stripTrailingToEdge?.isActive == true, !wantEdge {
            stripTrailingToEdge?.isActive = false
        }
        if wantExpand, stripTrailingToExpand?.isActive != true {
            stripTrailingToExpand?.isActive = true
        }
        if wantClear, stripTrailingToClear?.isActive != true {
            stripTrailingToClear?.isActive = true
        }
        if wantEdge, stripTrailingToEdge?.isActive != true {
            stripTrailingToEdge?.isActive = true
        }
        if chevronDownImage == nil {
            let config = UIImage.SymbolConfiguration(
                pointSize: 15, weight: .semibold)
            chevronDownImage = UIImage(systemName: "chevron.down",
                                       withConfiguration: config)
            chevronUpImage = UIImage(systemName: "chevron.up",
                                     withConfiguration: config)
        }
        let chevron = candidateExpanded ? chevronUpImage : chevronDownImage
        if expandButton.currentImage !== chevron {
            expandButton.setImage(chevron, for: .normal)
        }
        // Full-page panels (emoji/clipboard) also hide the top bar;
        // refreshTopBar must not resurrect it over them.
        let topHidden = show || panel == .emoji || panel == .clipboard
        if topBar.isHidden != topHidden { topBar.isHidden = topHidden }
        // Leaves also pause under heavy panels
        // (settings/clipboard/emoji/symbols): nothing
        // animates or recomposites glass unseen there.
        leavesView.setPaused(
            show || !(panel == .letters
                      || panel == .numbers))
        // Expanded grid must be frontmost on EVERY refresh, not
        // only when the signature changes: the expand marker was
        // brought to front above, and leaving it over the collapse
        // button made layering depend on refresh history.
        if show { view.bringSubviewToFront(expandOverlay) }
        guard show else {
            // Closing used to only hide the overlay: the
            // full grid (yi: 155 buttons) stayed arranged
            // in the hidden stack, so the pool quota trim
            // removed buttons from the pool array while
            // the superview kept them resident. Empty the
            // tree on the show->hide transition (signature
            // non-empty marks it), then trim pools to
            // quota; reopening rebuilds from the pools.
            expandPendingBuild = nil
            expandPendingSignature = ""
            if !expandSignature.isEmpty {
                for arranged in expandStack.arrangedSubviews {
                    (arranged as? UIStackView)?.arrangedSubviews
                        .forEach { $0.removeFromSuperview() }
                    arranged.removeFromSuperview()
                }
                expandSidebar.subviews.forEach {
                    $0.removeFromSuperview()
                }
                trimExpandPoolsToQuota()
                ArenaRelief.boundary()
            }
            expandSignature = ""
            return
        }
        // Rebuilding the whole grid on every keystroke was a major
        // source of lag; only rebuild when something actually changed.
        // expandFullCacheKey in the signature: when the
        // async full set lands for the same buffer, the
        // grid must rebuild from the interim head set to
        // the full set even though buffer/candidates did
        // not change.
        let signature = "\(buffer)|\(expandSingleOnly)|\(expandFilterConsumed)|\(candidates.count)|\(candidates.first?.text ?? "")|\(expandFullCacheKey)"
        guard signature != expandSignature else { return }
        // Scroll policy for the rebuild below: a fresh expansion
        // (signature was cleared while hidden), a syllable-filter
        // change or a 词频/单字 tab switch shows a different list,
        // so it starts at the top. A buffer edit while expanded
        // (typing/deleting with the grid open) keeps the position
        // the user scrolled to, clamped to the new content --
        // resetting on every keystroke threw them back to row one.
        let resetExpandScroll = expandSignature.isEmpty
            || expandFilterConsumed != expandLastFilterConsumed
            || expandSingleOnly != expandLastSingleOnly
            || expandResetPending
        expandResetPending = false
        let previousExpandOffsetY = expandScroll.contentOffset.y
        expandSignature = signature
        expandLastFilterConsumed = expandFilterConsumed
        expandLastSingleOnly = expandSingleOnly
        view.bringSubviewToFront(expandOverlay)
        // Header like WeChat: code on the left (ni'hk), 词频/单字 tabs.
        var pairs: [String] = []
        if isQuanpin {
            // Same segmentation as the composing preview
            // (ni'hao, r'sh for jianpin initial units).
            pairs = [QuanpinEngine.shared
                .preview(for: buffer)
                .replacingOccurrences(of: " ", with: "'")]
        } else {
            var rest = buffer
            while rest.count >= 2 {
                pairs.append(String(rest.prefix(2)))
                rest = String(rest.dropFirst(2))
            }
            if !rest.isEmpty { pairs.append(rest) }
        }
        expandCodeLabel.text = pairs.joined(separator: "'")
        // Empty old rows before reuse so pooled buttons
        // are never still arranged in a previous row when
        // handed out again; rows/separators/buttons all
        // stay in their pools.
        for arranged in expandStack.arrangedSubviews {
            (arranged as? UIStackView)?.arrangedSubviews
                .forEach { $0.removeFromSuperview() }
            arranged.removeFromSuperview()
        }
        expandButtonCursor = 0
        expandRowCursor = 0
        expandSeparatorCursor = 0
        expandSidebarCursor = 0
        // Left sidebar: 全部 + one entry per syllable; tapping a syllable
        // filters to candidates covering up to that syllable.
        expandSidebar.subviews.forEach { $0.removeFromSuperview() }
        // Jianpin buffers do not segment into syllables,
        // so segmentBoundaries is empty. Sidebar entries
        // are cumulative typed prefixes (r/rs/rsh,
        // y/yh/yhl): each title is exactly the filter
        // scope it selects, and every initial-unit parse
        // boundary (r|sh and r|s|h) has an entry. Bare
        // per-letter titles (r/s/h) mislabelled the
        // consumed-2/3 filters.
        let boundaries: [(title: String, consumed: Int)]
        if isQuanpin {
            let segmented = QuanpinEngine.shared
                .segmentBoundaries(for: buffer)
            boundaries = segmented.isEmpty
                ? buffer.enumerated().map {
                    (title: String(buffer.prefix(
                        $0.offset + 1)),
                     consumed: $0.offset + 1)
                }
                : segmented
        } else {
            boundaries = []
        }
        let syllables = isQuanpin
            ? boundaries.map(\.title)
            : pairs.map { PinyinDisplay.fullPinyin(for: $0) }
        let sidebarItems = ["全部"] + syllables
        let sidebarItemHeight: CGFloat = 42
        for (itemIndex, title) in sidebarItems.enumerated() {
            let consumed = isQuanpin
                ? (itemIndex == 0 ? 0
                   : boundaries[itemIndex - 1].consumed)
                : itemIndex * 2
            let button = nextExpandSidebarButton()
            button.setTitle(title, for: .normal)
            button.tag = consumed
            button.backgroundColor = expandFilterConsumed == consumed
                ? UIColor.systemGray4
                : UIColor(white: 0, alpha: 0.01)
            button.frame = CGRect(
                x: 0, y: CGFloat(itemIndex) * sidebarItemHeight,
                width: 64, height: sidebarItemHeight)
            expandSidebar.addSubview(button)
        }
        expandSidebar.contentSize = CGSize(
            width: 64,
            height: CGFloat(sidebarItems.count) * sidebarItemHeight)
        // Keep the scroll position across rebuilds (e.g. after
        // tapping a syllable filter), clamped to the new content.
        let maxSidebarOffset = max(
            0, expandSidebar.contentSize.height
                - expandSidebar.bounds.height)
        if expandSidebar.contentOffset.y > maxSidebarOffset {
            expandSidebar.contentOffset.y = maxSidebarOffset
        }
        // A syllable filter queries that prefix directly, so it always
        // has words even when the full buffer is odd-length.
        // The panel is the only tail consumer, so it asks
        // for the full set here (engine-cached; typing with
        // the panel open reuses it on backspace). The strip
        // list in `candidates` is the head set and must not
        // be scrolled as if it were the whole lane -- that
        // is how yi lost 乙. Filtered prefixes likewise.
        let filterBuffer = expandFilterConsumed == 0
            ? buffer
            : String(buffer.prefix(expandFilterConsumed))
        let fullKey = filterBuffer + "\u{1}" + lastCommittedWord
            + "\u{1}\(engineGeneration)"
        var baseCandidates: [Candidate]
        if expandFullCacheKey == fullKey {
            baseCandidates = expandFullCache
        } else {
            // First open / filter switch used to compute
            // the full set synchronously here, on the main
            // thread, inside strip timing: a single 27ms
            // strip-expand spike on device (1.1.27 log)
            // while every prepared rebuild was ~1ms. Show
            // what is already known now -- the head set
            // for the unfiltered grid (its first 20 rows
            // are the full set's first 20), the previous
            // full set filtered to the prefix for a filter
            // switch -- and prepare the real full set on
            // candidateQueue; it lands in the cache and
            // rebuilds the grid if the key is still
            // current. The panel never blocks on compute
            // or on the engine lock.
            baseCandidates = expandFilterConsumed == 0
                ? candidates
                : expandFullCache.filter {
                    $0.consumed <= expandFilterConsumed
                }
            prepareExpandFullAsync(
                key: fullKey, filterBuffer: filterBuffer)
        }
        // Same cloud merge as the strip (unfiltered grid
        // only): the full set is engine-only, so without
        // this the yellow-cloud words vanished from the
        // grid the moment the async full set landed.
        if expandFilterConsumed == 0 {
            mergeCloudDictCandidates(into: &baseCandidates)
        }
        // One candidate order, two generation depths: the
        // head set's first 20 rows are the full set's first
        // 20, the strip renders those, this panel scrolls
        // the full set. No second query patches the
        // list here any more -- the old prefixPartialCandidates
        // append (and singleCharacters for the 单字 tab) were
        // separate sources with separate caps, and the patch
        // skipped single-syllable buffers, so yi lost 105 of
        // its 135 characters in this panel. The 单字 tab is a
        // filter over the same set: first-unit singles of
        // the filtered buffer. Shuangpin unit = one code
        // pair (consumed 2, or 1 for a one-letter buffer);
        // quanpin unit = first syllable, whose length
        // varies (a=1, yi=2, zhang=5) -- the old hardcoded
        // 2 selected the wrong set for most quanpin
        // buffers, and buffer.count ignored the sidebar
        // filter.
        let singleConsumed = isQuanpin
            ? (QuanpinEngine.shared.segmentBoundaries(
                for: filterBuffer).first?.consumed ?? 1)
            : (filterBuffer.count == 1 ? 1 : 2)
        let shown = expandSingleOnly
            ? baseCandidates
                .filter {
                    $0.text.count == 1
                        && $0.consumed == singleConsumed
                }
                .enumerated().map { ($0.offset, $0.element) }
            : baseCandidates.enumerated().map { ($0.offset, $0.element) }
        // WeChat-style variable cell widths at a fixed 20pt font:
        // long candidates take a wider cell instead of shrinking.
        // Cell width is the measured text width plus moderate
        // padding (not rounded up to column multiples, which made
        // a six-character candidate take over half the row and
        // wrap alone). Cells are packed greedily and wrap to the
        // next row only when they genuinely do not fit.
        let gridWidth = max(view.bounds.width - 64, 200)
        var currentRow: UIStackView?
        var usedWidth: CGFloat = 0
        var rowCount = 0
        func flushRow() {
            guard let row = currentRow else { return }
            rowCount += 1
            self.expandStack.addArrangedSubview(row)
            self.expandStack.addArrangedSubview(
                self.nextExpandSeparator(gridWidth: gridWidth))
            currentRow = nil
            usedWidth = 0
        }
        // Build the grid in chunks of 30 cells (60 made
        // the synchronous first chunk the strip max,
        // 27.70ms in the 1.0.5 log, strip max ==
        // strip-expand max; ~25 cells are visible, the
        // rest of the 120 budget lands over the next
        // runloops): a full
        // rebuild (yi: 135+ cells, style + constraints +
        // stack arrange each) in one main-thread pass was
        // the strip-expand 22.8ms single spike on device
        // (1.1.29 log) while prepared rebuilds of small
        // grids sat at ~1ms. Materialisation is also
        // lazy: only the first budget of cells is built
        // up front (enough for the visible rows plus
        // the restored scroll offset); the rest are
        // built when the user scrolls toward them
        // (expandPendingBuild, driven from the pan
        // handler). Building every cell of a 300-400
        // candidate full set on open -- buttons, layers
        // and gesture recognisers the user may never
        // scroll to -- was the candBtn 312 / iosurface
        // cohort in the 2026-12-15 log: pool quota only
        // trimmed after close, so open-state allocation
        // scaled with candidate count, not viewport.
        // Allocation now scales with viewed content;
        // the pool remains the reuse mechanism and the
        // quota trim on close/hide/sweep is unchanged.
        expandPendingBuild = nil
        expandPendingSignature = ""
        if resetExpandScroll {
            expandScroll.setContentOffset(.zero,
                                          animated: false)
        }
        var cellBudget = resetExpandScroll
            ? 120
            : max(120,
                  Int(previousExpandOffsetY / 50.5) * 6 + 120)
        var shownIndex = 0
        var buildExpandChunk: (() -> Void)!
        buildExpandChunk = { [weak self] in
        guard let self else { return }
        let chunkEnd = min(shown.count, shownIndex + 30)
        while shownIndex < chunkEnd {
            let (offset, candidate) = shown[shownIndex]
            shownIndex += 1
            let semibold = offset == 0 && !expandSingleOnly
            let font = semibold ? Self.stripFontSemibold
                : Self.stripFont
            // Reuse the strip width cache (title+weight):
            // measuring every grid cell uncached on each
            // rebuild was a main-thread spike cohort.
            let textWidth = cachedTitleWidth(
                candidate.text, semibold: semibold) - 24
            // 14pt padding each side; a small minimum keeps
            // single-character cells comfortably tappable.
            let cellWidth = min(
                gridWidth, max(52, ceil(textWidth) + 28
                    + (candidate.source == .cloudDict
                        ? 14 : 0)))
            if currentRow != nil, usedWidth + cellWidth > gridWidth {
                flushRow()
            }
            if currentRow == nil {
                currentRow = nextExpandRow()
            }
            // Pooled button, reconfigured in full: every
            // property a previous grid cell mutated
            // (title, font, color, insets, shrink, reset
            // word, long-press flag, handler below) is
            // reset here so reuse cannot leak stale state.
            // Touch contract (14pt / 0.49s / suppressTap /
            // 1% fill) is untouched.
            let button = nextExpandButton()
            styleStripButton(button, title: candidate.text,
                             green: false, semibold: false,
                             keepAttributed:
                                candidate.source == .cloudDict)
            button.resetWord = candidate.text
            button.didLongPressReset = false
            // Whole cell must be a real touch surface, not just
            // the glyphs: invisible 1% fill over the full cell,
            // no visible border.
            button.backgroundColor = UIColor(white: 0, alpha: 0.01)
            button.contentEdgeInsets = UIEdgeInsets(
                top: 11, left: 2, bottom: 11, right: 2)
            button.titleLabel?.font = font
            // No font shrinking: the cell is wide enough. Only a
            // candidate wider than the whole row may shrink to fit.
            button.titleLabel?.adjustsFontSizeToFitWidth =
                textWidth > gridWidth - 28
            if offset == 0, !expandSingleOnly {
                button.setTitleColor(primaryTextColor, for: .normal)
            }
            if candidate.source == .cloudDict {
                let attributed = cloudDictAttributedTitle(
                    candidate.text, font: font,
                    color: offset == 0 && !expandSingleOnly
                        ? primaryTextColor : candidateTextColor)
                if button.currentAttributedTitle !== attributed {
                    button.setAttributedTitle(attributed,
                                              for: .normal)
                }
            }
            // Same touch contract as the strip: tap a cell,
            // select exactly that cell's candidate. No
            // post-scroll guard swallowing the first tap.
            // Weak button: a strong capture here formed a retain
            // cycle (button -> onTap -> button), so every grid
            // rebuild leaked the whole page of buttons and their
            // gesture recognizers. The tap fires from the button's
            // own touchesEnded, so it is alive when this runs.
            button.onTap = { [weak self, weak button] in
                guard let self, let button, !button.didLongPressReset
                else { return }
                self.feedback()
                // Filtered/single-char grids are computed
                // synchronously for a buffer prefix; only the
                // unfiltered grid shares the async strip list.
                if self.expandFilterConsumed == 0,
                   !self.expandSingleOnly {
                    self.selectCandidateTapped(candidate, index: offset)
                } else {
                    self.selectCandidate(candidate)
                }
            }
            if let width = button.expandWidthConstraint {
                width.constant = cellWidth
            } else {
                let width = button.widthAnchor.constraint(
                    equalToConstant: cellWidth)
                width.isActive = true
                button.expandWidthConstraint = width
            }
            // Height constraint installed once at pool
            // creation (nextExpandButton).
            currentRow?.addArrangedSubview(button)
            usedWidth += cellWidth
        }
        if shownIndex < shown.count {
            if shownIndex < cellBudget {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.candidateExpanded,
                          self.expandSignature == signature
                    else { return }
                    buildExpandChunk()
                }
            } else {
                // Pause: flush the partial row so the
                // stack is valid, and park the
                // continuation for the scroll handler.
                flushRow()
                self.expandPendingSignature = signature
                self.expandPendingBuild = { [weak self] in
                    guard let self, self.candidateExpanded,
                          self.expandSignature == signature
                    else { return }
                    cellBudget += 120
                    buildExpandChunk()
                }
            }
            return
        }
        self.expandPendingBuild = nil
        self.expandPendingSignature = ""
        flushRow()
        if resetExpandScroll {
            expandScroll.setContentOffset(.zero, animated: false)
        } else if expandScroll.bounds.height > 1 {
            // Rows are 50pt + 0.5pt separator, stack padded 6pt
            // top/bottom (see setupOverlays constraints). Clamp
            // arithmetically instead of forcing a layout pass just
            // to read the new contentSize. Skip while bounds are
            // still zero so a not-yet-laid-out grid does not keep
            // a stale offset that later shows blank space.
            if Date() < expandPanMomentumUntil {
                expandScroll.layer.removeAllAnimations()
                expandPanMomentumUntil = .distantPast
            }
            let contentHeight = CGFloat(rowCount) * 50.5 + 12
            let maxOffsetY = max(
                0, contentHeight - expandScroll.bounds.height)
            let offsetY = min(max(previousExpandOffsetY, 0), maxOffsetY)
            if expandScroll.contentOffset.y != offsetY {
                expandScroll.setContentOffset(
                    CGPoint(x: 0, y: offsetY), animated: false)
            }
        }
        }
        buildExpandChunk()
    }

    /// Flat monochrome toolbar icon (SF Symbol), no emoji.
    /// Rendered settings logo per appearance, cached
    /// process-wide: setupTopBar re-runs on every view-
    /// tree rebuild (each appear after teardown) and
    /// re-rendering allocated a renderer + bitmap each
    /// time for an identical 33.6pt image.
    private static var settingsLogoCache: [Bool: UIImage] = [:]

    private func updateSettingsLogo() {
        guard let settingsButton else { return }
        let dark = traitCollection.userInterfaceStyle == .dark
        if let cached = Self.settingsLogoCache[dark] {
            settingsButton.setImage(cached, for: .normal)
            settingsButton.imageView?.contentMode = .scaleAspectFill
            settingsButton.clipsToBounds = true
            settingsButton.imageEdgeInsets = .zero
            return
        }
        if let raw = UIImage(named: dark ? "logo-dark" : "logo-light") {
            let size = CGSize(width: 33.6, height: 33.6)
            let image = UIGraphicsImageRenderer(size: size).image { context in
                // Logo sits inside the circle with padding, WeChat style,
                // clipped round so its square background does not show.
                let rect = CGRect(x: 6, y: 6, width: 21.6, height: 21.6)
                context.cgContext.addEllipse(in: rect)
                context.cgContext.clip()
                raw.draw(in: rect)
            }
            let rendered = image.withRenderingMode(.alwaysOriginal)
            Self.settingsLogoCache[dark] = rendered
            settingsButton.setImage(rendered, for: .normal)
            settingsButton.imageView?.contentMode = .scaleAspectFill
            settingsButton.clipsToBounds = true
            settingsButton.imageEdgeInsets = .zero
        }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        guard viewTreeBuilt else { return }
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            updateSettingsLogo()
        }
    }

    private func toolbarButton(systemImage: String, size: CGFloat = 31.2,
                               action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        let config = UIImage.SymbolConfiguration(pointSize: 11.2, weight: .regular)
        button.setImage(UIImage(systemName: systemImage, withConfiguration: config),
                        for: .normal)
        button.tintColor = KeyStyle.keyColor ?? .label
        // Circular glass buttons, WeChat toolbar style.
        button.backgroundColor = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.14)
            : UIColor(white: 1, alpha: 0.55) }
        button.layer.cornerRadius = size / 2
        button.layer.borderWidth = 0.5
        button.layer.borderColor = UIColor(white: 1, alpha: 0.18).cgColor
        button.widthAnchor.constraint(equalToConstant: size).isActive = true
        button.heightAnchor.constraint(equalToConstant: size).isActive = true
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    private var calcCandidates: [String] {
        // Evaluated several times per top-bar refresh; cache by input.
        if calcCacheKey == calcBuffer { return calcCacheValue }
        let value = computeCalcCandidates()
        calcCacheKey = calcBuffer
        calcCacheValue = value
        return value
    }

    private func computeCalcCandidates() -> [String] {
        let expression = calcBuffer.hasSuffix("=")
            ? String(calcBuffer.dropLast()) : calcBuffer
        let operators: Set<Character> = ["+", "-", "×", "÷", "%", "*", "/"]
        guard expression.contains(where: { operators.contains($0) }),
              let last = expression.last, last.isNumber || last == ")",
              let value = Calculator.evaluate(expression)
        else { return [] }
        let result = Calculator.format(value)
        return ["\(expression)=\(result)", result]
    }

    private func checkPendingPaste() {
        let count = UIPasteboard.general.changeCount
        guard count != lastPasteboardCount else { return }
        lastPasteboardCount = count
        guard hasFullAccess,
              let text = UIPasteboard.general.string,
              !text.isEmpty,
              !LLMConfig.isExportedConfig(text) else { return }
        pendingPaste = text
        refreshTopBar()
    }

    private func refreshTopBar() {
        registerCatPatHook()
        let perfT0 = CFAbsoluteTimeGetCurrent()
        defer { PerfLog.record(&PerfLog.strip, perfT0) }
        if buffer.isEmpty {
            lastVisibleSignature = ""
            candidateExpanded = false
            if !previewLabel.isHidden { previewLabel.isHidden = true }
        }
        // Only expanded refreshes are strip-expand
        // samples: recording every top-bar refresh
        // diluted the stage with ~0ms closed samples
        // and hid how often the grid actually rebuilds.
        let expandT0 = CFAbsoluteTimeGetCurrent()
        let wasExpanded = candidateExpanded
        refreshExpandOverlay()
        if wasExpanded {
            PerfLog.recordStage("strip-expand", expandT0)
        }
        // Expanded grid covers the strip; don't rebuild hidden buttons.
        if candidateExpanded, !buffer.isEmpty, !candidates.isEmpty { return }
        let composing = !buffer.isEmpty || !calcCandidates.isEmpty
            || !assocSuggestions.isEmpty || pendingPaste != nil
        let toolbarHidden = composing || punctuationBarVisible
            || panel == .numbers
        let punctHidden = !(panel == .numbers && !composing
                            && !punctuationBarVisible)
        if numberPunctuationStack.isHidden != punctHidden {
            numberPunctuationStack.isHidden = punctHidden
        }
        if toolbarStack.isHidden != toolbarHidden {
            toolbarStack.isHidden = toolbarHidden
        }
        let containerHidden = !composing && !punctuationBarVisible
        if candidateContainer.isHidden != containerHidden {
            candidateContainer.isHidden = containerHidden
        }
        if punctuationBarVisible {
            let marks = ["。", "？", "！", "、", "；", "：", "…", "—",
                         "《", "》", "「", "」", "（", "）"]
            setStrip(count: marks.count) { button, index in
                styleStripButton(button, title: marks[index],
                                 green: false, semibold: false)
                button.tag = index
                button.onTap = { [weak self] in
                    guard let self else { return }
                    self.punctuationBarVisible = false
                    self.commitBuffer()
                    self.insertPairedSymbol(marks[index])
                    self.refreshTopBar()
                }
            }
            return
        }
        guard composing else {
            setStrip(count: 0) { _, _ in }
            return
        }
        if buffer.isEmpty, let paste = pendingPaste {
            // Display only a truncated preview at the normal
            // candidate font size; the tap handler below still
            // inserts the complete pasteboard text.
            let displayTitle = truncatedPasteTitle(paste)
            setStrip(count: 1) { button, _ in
                styleStripButton(button, title: displayTitle,
                                 green: true, semibold: false,
                                 shrinkToFit: false)
                button.tag = 0
                button.onTap = { [weak self] in
                    guard let self else { return }
                    self.feedback()
                    self.pendingPaste = nil
                    self.textDocumentProxy.insertText(paste)
                    self.refreshTopBar()
                }
            }
            return
        }
        if buffer.isEmpty, calcCandidates.isEmpty, !assocSuggestions.isEmpty {
            setStrip(count: assocSuggestions.count) { button, index in
                let title = assocSuggestions[index]
                if modelMarkedWords.contains(title) {
                    // Blue diamond: on-device model phrase,
                    // distinct from the cloud/LLM sparkle.
                    if button.currentTitle != title {
                        button.setTitle(title, for: .normal)
                    }
                    if button.currentAttributedTitle?.string
                        != title + "◆" {
                        let text = NSMutableAttributedString(
                            string: title,
                            attributes: [.font: UIFont.systemFont(ofSize: 20),
                                         .foregroundColor: candidateTextColor])
                        text.append(NSAttributedString(
                            string: "◆",
                            attributes: [.font: UIFont.systemFont(ofSize: 9),
                                         .foregroundColor: UIColor.systemBlue,
                                         .baselineOffset: 8]))
                        button.setAttributedTitle(text, for: .normal)
                    }
                } else if llmMarkedWords.contains(title) {
                    // Small sparkle marker for large-model suggestions.
                    if button.currentTitle != title {
                        button.setTitle(title, for: .normal)
                    }
                    if button.currentAttributedTitle?.string != title + "✦" {
                        let text = NSMutableAttributedString(
                            string: title,
                            attributes: [.font: UIFont.systemFont(ofSize: 20),
                                         .foregroundColor: candidateTextColor])
                        text.append(NSAttributedString(
                            string: "✦",
                            attributes: [.font: UIFont.systemFont(ofSize: 10),
                                         .foregroundColor: UIColor.systemGreen,
                                         .baselineOffset: 8]))
                        button.setAttributedTitle(text, for: .normal)
                    }
                } else {
                    styleStripButton(button, title: title,
                                     green: false, semibold: false)
                }
                button.tag = index
                button.onTap = { [weak self] in
                    guard let self else { return }
                    self.feedback()
                    self.selectAssoc(title)
                }
            }
            return
        }
        if buffer.isEmpty, !calcCandidates.isEmpty {
            setStrip(count: calcCandidates.count) { button, index in
                let title = calcCandidates[index]
                styleStripButton(button, title: title,
                                 green: index == 0, semibold: index == 0)
                button.tag = index
                button.onTap = { [weak self] in
                    guard let self else { return }
                    self.feedback()
                    self.selectCalcCandidate(title)
                }
            }
            return
        }
        if !QuanpinEngine.shared.hasDictionary {
            setStrip(count: 1) { button, _ in
                styleStripButton(button, title: "未导入词库，点此去设置导入",
                                 green: true, semibold: false)
                button.tag = 0
                button.onTap = { [weak self] in
                    self?.showPanel(.settings)
                }
            }
            return
        }
        // Rerank/cloud/LLM refreshes often land with the same
        // visible candidates; rebuilding 20 buttons then is pure
        // main-thread cost (strip p95 spike source). Same text +
        // consumed = same tap behaviour, skip the rebuild.
        let visibleSignature = candidates.prefix(20)
            .map { "\($0.text)\u{2}\($0.consumed)\u{2}\($0.source)" }
            .joined(separator: "\u{1}")
        if visibleSignature == lastVisibleSignature,
           !candidateScroll.isHidden {
            return
        }
        lastVisibleSignature = visibleSignature
        setStrip(count: min(candidates.count, 20)) { button, index in
            let candidate = candidates[index]
            styleStripButton(button, title: candidate.text,
                             green: index == 0, semibold: index == 0,
                             keepAttributed:
                                candidate.source == .cloudDict)
            if candidate.source == .cloudDict {
                let attributed = cloudDictAttributedTitle(
                    candidate.text,
                    font: index == 0
                        ? Self.stripFontSemibold
                        : Self.stripFont,
                    color: index == 0
                        ? primaryTextColor : candidateTextColor)
                if button.currentAttributedTitle !== attributed {
                    button.setAttributedTitle(attributed,
                                              for: .normal)
                }
            }
            button.resetWord = candidate.text
            button.tag = index
            // Capture the candidate value, not button.tag: a
            // deferred refresh between touch-down and up reassigns
            // pooled buttons, and reading the then-current tag
            // selected whatever word landed there instead.
            button.onTap = { [weak self] in
                guard let self else { return }
                self.feedback()
                self.selectCandidateTapped(candidate, index: index)
            }
        }
    }

    /// One-line preview for the paste candidate, truncated with an
    /// ellipsis to the strip's visible width at the normal 20pt
    /// candidate font. Never shrinks the font to squeeze a long
    /// link into the bar; insertion uses the untruncated text.
    private func truncatedPasteTitle(_ paste: String) -> String {
        // Normalize only a bounded prefix: the old version
        // split and re-joined the WHOLE paste (an array of
        // every word plus a second full string) and then
        // binary-searched widths over full-length prefixes,
        // so a multi-MB paste cost several times its size
        // on every top-bar refresh. The strip shows at most
        // a few dozen characters; 200 normalized characters
        // is far past any strip width at 20pt. The full
        // text is untouched and still inserts whole.
        var normalized = ""
        normalized.reserveCapacity(208)
        var pendingSpace = false
        var hasMore = false
        for character in paste {
            if character.isWhitespace {
                pendingSpace = !normalized.isEmpty
                continue
            }
            if normalized.count >= 200 {
                hasMore = true
                break
            }
            if pendingSpace {
                normalized.append(" ")
                pendingSpace = false
            }
            normalized.append(character)
        }
        let stripWidth = candidateScroll.bounds.width > 0
            ? candidateScroll.bounds.width : 340
        // Candidate buttons have 12pt content insets on each side.
        let maxTextWidth = max(80, stripWidth - 24)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.stripFont
        ]
        func width(of text: String) -> CGFloat {
            (text as NSString).size(withAttributes: attributes).width
        }
        if !hasMore, width(of: normalized) <= maxTextWidth {
            return normalized
        }
        let ellipsis = "…"
        var low = 0
        var high = normalized.count
        while low < high {
            let mid = (low + high + 1) / 2
            let prefix = String(normalized.prefix(mid))
            if width(of: prefix + ellipsis) <= maxTextWidth {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return String(normalized.prefix(low)) + ellipsis
    }

    /// Candidate strip buttons live permanently in the stack and are
    /// updated in place: tearing down and re-adding up to 20 arranged
    /// subviews (plus re-measuring every title) on each keystroke was
    /// a steady main-thread and layout cost.
    private func setStrip(count: Int,
                          configure: (CandidateButton, Int) -> Void) {
        while stripButtons.count < count {
            let button = makeCandidateButton()
            stripButtons.append(button)
            candidateScroll.addSubview(button)
        }
        // Manual frame layout with an explicit contentSize: the
        // scrollable width is exactly the sum of the buttons'
        // intrinsic widths, never left to Auto Layout to guess.
        var x: CGFloat = 0
        for (index, button) in stripButtons.enumerated() {
            if index < count {
                button.resetWord = nil
                configure(button, index)
                if button.isHidden { button.isHidden = false }
                // Intrinsic-width measurement for up to 20 buttons on
                // every keystroke is main-thread work in the touch
                // path; candidate titles repeat, so cache by title.
                // Measure the title text directly, not
                // intrinsicContentSize: the latter runs the
                // button's full layout on every new title, and
                // strip refresh spikes measured 22ms p95.
                // Width is text + 12pt insets each side.
                let title = button.currentAttributedTitle?.string
                    ?? button.currentTitle ?? ""
                let semibold = button.titleLabel?.font
                    == Self.stripFontSemibold
                var width = cachedTitleWidth(
                    title, semibold: semibold)
                // A single item (paste candidate) fits the visible
                // width; its title is pre-truncated with an ellipsis
                // at the normal font size instead of shrinking.
                // Long sentence candidates are capped per button.
                if count == 1, candidateScroll.bounds.width > 0 {
                    width = min(width, candidateScroll.bounds.width)
                } else {
                    width = min(width, 500)
                }
                let frame = CGRect(x: x, y: 0, width: width, height: 54)
                if button.frame != frame { button.frame = frame }
                x += width + 2
            } else {
                if !button.isHidden { button.isHidden = true }
                // Drop the tap closure (the paste candidate's
                // captures the whole pasteboard string) and
                // the long-press word, so a hidden pooled
                // button retains neither. Gesture, hit area
                // and thresholds are untouched.
                button.onTap = nil
                button.resetWord = nil
            }
        }
        let contentWidth = count > 0 ? x - 2 : 0
        let contentSize = CGSize(width: contentWidth, height: 54)
        if candidateScroll.contentSize != contentSize {
            candidateScroll.contentSize = contentSize
        }
        // Reset to the first candidate only when the strip content
        // actually changed (new buffer), never on a same-content
        // refresh (LLM streaming, pasteboard timer) and never while
        // the user is sliding the strip: resetting on every refresh
        // snapped the strip back and read as "cannot slide".
        let signature = stripButtons.prefix(count)
            .map { $0.currentAttributedTitle?.string
                ?? $0.currentTitle ?? "" }
            .joined(separator: "\u{1}")
        if signature != stripSignature {
            stripSignature = signature
            stripResetWork?.cancel()
            stripResetWork = nil
            if candidateScroll.contentOffset != .zero {
                if !stripPanDragging,
                   Date() >= stripPanMomentumUntil,
                   !candidateScroll.isDragging,
                   !candidateScroll.isDecelerating {
                    candidateScroll.setContentOffset(.zero,
                                                   animated: false)
                } else {
                    // Content changed while the strip was still
                    // sliding (e.g. flick far, tap a candidate,
                    // remaining buffer gets fresh candidates):
                    // the reset must not be dropped just because
                    // momentum is running, or the new list stays
                    // scrolled to the old position. Defer it to
                    // when momentum ends; a new pan cancels it.
                    let delay = max(
                        0.05,
                        stripPanMomentumUntil.timeIntervalSinceNow)
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, !self.stripPanDragging
                        else { return }
                        self.candidateScroll.layer
                            .removeAllAnimations()
                        self.candidateScroll.setContentOffset(
                            .zero, animated: false)
                    }
                    stripResetWork = work
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + delay, execute: work)
                }
            }
        }
    }

    private static let stripFont = UIFont.systemFont(ofSize: 20)
    private static let stripFontSemibold =
        UIFont.systemFont(ofSize: 20, weight: .semibold)

    /// Only touch properties that actually changed, so unchanged
    /// buttons keep their measured intrinsic size.
    private func styleStripButton(_ button: CandidateButton, title: String,
                                  green: Bool, semibold: Bool,
                                  shrinkToFit: Bool = true,
                                  keepAttributed: Bool = false) {
        if !keepAttributed, button.currentAttributedTitle != nil {
            button.setAttributedTitle(nil, for: .normal)
        }
        if button.currentTitle != title {
            button.setTitle(title, for: .normal)
        }
        let font = semibold ? Self.stripFontSemibold : Self.stripFont
        if button.titleLabel?.font != font {
            button.titleLabel?.font = font
        }
        let color: UIColor = green ? primaryTextColor : candidateTextColor
        if button.titleColor(for: .normal) != color {
            button.setTitleColor(color, for: .normal)
        }
        // Font shrinking measurement only for long titles. The
        // paste preview opts out: it is truncated with an ellipsis
        // and must stay at the normal candidate font size. Reset
        // both properties on every call because buttons are pooled.
        let shrink = shrinkToFit && title.count > 8
        if button.titleLabel?.adjustsFontSizeToFitWidth != shrink {
            button.titleLabel?.adjustsFontSizeToFitWidth = shrink
        }
        let lineBreakMode: NSLineBreakMode = shrinkToFit
            ? .byClipping : .byTruncatingTail
        if button.titleLabel?.lineBreakMode != lineBreakMode {
            button.titleLabel?.lineBreakMode = lineBreakMode
        }
    }

    /// Yellow cloud marker for cloud-dictionary
    /// candidates (云端词库候选), as a small superscript
    /// SF Symbol attachment after the word. Distinct
    /// from cloud LLM association (green star) and
    /// local model association (blue diamond). The
    /// attachment is ~13pt wide, so the button grows by
    /// that much and the word itself never shrinks or
    /// shifts; touch handling is the button's own and
    /// unchanged. Cached: strip rebuilds are per
    /// keystroke and must not re-render the symbol.
    private static let cloudDictMarker: NSAttributedString = {
        let config = UIImage.SymbolConfiguration(
            pointSize: 10, weight: .semibold)
        let image = UIImage(systemName: "cloud.fill",
                            withConfiguration: config)?
            .withTintColor(.systemYellow,
                           renderingMode: .alwaysOriginal)
        let attachment = NSTextAttachment()
        attachment.image = image
        if let image {
            attachment.bounds = CGRect(
                x: 0, y: 7, width: image.size.width,
                height: image.size.height)
        }
        return NSAttributedString(attachment: attachment)
    }()

    /// Cached strip/expand title width (text + 24):
    /// both rebuild paths measured and capped the same
    /// cache with duplicated code before.
    private func cachedTitleWidth(
        _ title: String, semibold: Bool) -> CGFloat {
        let key = title + (semibold ? "\u{2}b" : "\u{2}r")
        if let cached = stripWidthCache[key] { return cached }
        let font = semibold ? Self.stripFontSemibold
            : Self.stripFont
        let width = ceil((title as NSString).size(
            withAttributes: [.font: font]).width) + 24
        stripWidthCache[key] = width
        return width
    }

    private func cloudDictAttributedTitle(
        _ title: String, font: UIFont, color: UIColor
    ) -> NSAttributedString {
        let key = title + (font == Self.stripFontSemibold
            ? "\u{2}b" : "\u{2}r")
            + "\u{2}" + (KeyboardColorHex.hex(color) ?? "sys")
        if let cached = cloudTitleCache[key] { return cached }
        let text = NSMutableAttributedString(
            string: title,
            attributes: [.font: font,
                         .foregroundColor: color])
        text.append(Self.cloudDictMarker)
        cloudTitleCache[key] = text
        return text
    }

    private func makeCandidateButton() -> CandidateButton {
        let button = CandidateButton(frame: .zero)
        let longPress = UILongPressGestureRecognizer(
            target: self, action: #selector(candidateLongPressed(_:)))
        longPress.delaysTouchesEnded = false
        // Default cancelsTouchesInView=true would cancel the
        // candidate's own touch when the hold recognises; the
        // <0.49s duration guard already prevents commit-on-reset.
        longPress.cancelsTouchesInView = false
        // Never hold the touch back from the strip's scroll pan:
        // sliding past allowableMovement fails the long press and
        // the pan takes over; a stationary hold still resets.
        longPress.delaysTouchesBegan = false
        longPress.allowableMovement = 10
        longPress.minimumPressDuration = 1.0
        button.addGestureRecognizer(longPress)
        button.titleLabel?.font = Self.stripFont
        button.setTitleColor(.label, for: .normal)
        button.contentEdgeInsets = UIEdgeInsets(
            top: 15, left: 12, bottom: 9, right: 12)
        // Never let the stack squeeze buttons to fit the frame:
        // intrinsic widths must overflow into scrollable content.
        button.setContentCompressionResistancePriority(
            .required, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.titleLabel?.minimumScaleFactor = 0.55
        button.titleLabel?.lineBreakMode = .byClipping
        return button
    }

    /// Replace the typed expression in the text field with the candidate.
    private func selectCalcCandidate(_ title: String) {
        for _ in calcBuffer { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(title)
        calcBuffer = ""
        refreshTopBar()
    }

    // MARK: - Content / panels

    private func setupContent() {
        contentView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(contentView)
        contentTopConstraint = contentView.topAnchor.constraint(
            equalTo: topBar.bottomAnchor)
        NSLayoutConstraint.activate([
            contentTopConstraint!,
            contentView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    private func setupOverlays() {
        flashLabel.font = .systemFont(ofSize: 15, weight: .medium)
        flashLabel.textColor = .white
        flashLabel.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        flashLabel.layer.cornerRadius = 8
        flashLabel.layer.masksToBounds = true
        flashLabel.textAlignment = .center
        flashLabel.isHidden = true
        view.addSubview(flashLabel)
    }

    private func flash(_ message: String) {
        flashLabel.text = message
        flashLabel.sizeToFit()
        let width = flashLabel.bounds.width + 28
        flashLabel.frame = CGRect(x: (view.bounds.width - width) / 2, y: 52, width: width, height: 34)
        flashLabel.isHidden = false
        flashLabel.alpha = 1
        UIView.animate(withDuration: 0.3, delay: 1.1, options: []) {
            self.flashLabel.alpha = 0
        } completion: { _ in
            self.flashLabel.isHidden = true
        }
    }

    private func viewCount(_ root: UIView) -> Int {
        1 + root.subviews.reduce(0) { $0 + viewCount($1) }
    }

    private func resetKeyTransients(in root: UIView) {
        for sub in root.subviews {
            if let key = sub as? KeyButton {
                key.resetTransientState()
            } else if let key = sub as? DeleteKey {
                key.resetTransientState()
            } else {
                resetKeyTransients(in: sub)
            }
        }
    }

    private func showPanel(_ newPanel: Panel,
                           restoring: Bool = false) {
        // Footprint snapshot only: recursively counting
        // views twice per switch (and a pressure-relief
        // sweep after every switch) put diagnostic cost on
        // the panel-switch hot path. View count is taken
        // once when the log is copied; arena return happens
        // on hide / memory warning / clipboard close
        // (ClipboardStore.unload), not per switch.
        let panelBeforeMB = PerfLog.footprintMB()
        PerfLog.recordPanel("\(panel)->\(newPanel)",
                            phase: "before")
        // Panel close baseline: footprint before leaving
        // a non-letters panel for letters, compared with
        // next-runloop after in the async snapshot below.
        let closingPanel = panel != .letters
            && newPanel == .letters ? "\(panel)" : nil
        let closingMemBefore = closingPanel == nil
            ? 0 : PerfLog.footprintMB()
        let closingClipboard = panel == .clipboard
            && newPanel != .clipboard
        // Leaving any heavy panel frees its whole tree
        // below (symbols/emoji/settings/clipboard are
        // built fresh per open). Only clipboard used to
        // return those arena pages; the others sat in
        // the arena as fragmentation. Heavy-panel closes
        // are not the typing hot path (letters<->numbers
        // still never sweeps), so relieve on all of them
        // in the next-runloop snapshot below.
        let closingHeavy = heavyPanelView != nil
            && panel != newPanel
        if closingClipboard {
            ClipboardStore.shared.unload()
        }
        // Restoring after teardown is not a user panel
        // switch: keep buffer/LLM state as it was.
        if !restoring, newPanel != .letters { clearLLMSuggestions() }
        if !restoring, newPanel != .letters {
            commitBuffer(clearCalc: newPanel != .numbers && newPanel != .symbols)
        }
        panel = newPanel
        // Clipboard replaces the whole keyboard, WeChat style: no
        // toolbar above it and no bottom bar below.
        let fullPage = newPanel == .clipboard || newPanel == .emoji
        topBar.isHidden = fullPage
        // Full-page panels sit at the very top, giving the content the
        // 54pt the toolbar used to take.
        contentTopConstraint?.constant = fullPage ? -54 : 0
        // F3: cached letters/numbers stay in the tree
        // hidden (isHidden also drops them from hit
        // testing); the previous heavy panel is released.
        // Hiding (not removing) skips willMove(toWindow:),
        // so run the keys' leave-window cleanup (long-press
        // timer, popup, options, delete repeat) here.
        if newPanel != .letters, let letters = lettersPanel,
           letters.superview != nil {
            resetKeyTransients(in: letters)
        }
        if newPanel != .numbers, let numbers = numbersPanel,
           numbers.superview != nil {
            resetKeyTransients(in: numbers)
        }
        // Detach (not isHidden) the panel being left: a
        // hidden glass tree keeps its IOSurface backdrop
        // resident (letters+numbers both cached = 61
        // glass surfaces, iosurface 12.7MB long-session).
        // The view objects stay cached for reuse, so
        // switching back is a re-attach, not a rebuild;
        // constraints to contentView are dropped by
        // removeFromSuperview and re-added below.
        if newPanel != .letters {
            lettersPanel?.removeFromSuperview()
        }
        if newPanel != .numbers {
            numbersPanel?.removeFromSuperview()
        }
        heavyPanelView?.removeFromSuperview()
        heavyPanelView = nil
        // Closing a heavy panel: return its arena pages
        // BEFORE the incoming panel attaches and its
        // glass surfaces allocate. Relief used to run in
        // the next-runloop snapshot, after letters had
        // re-attached on top of the settings tree's
        // still-resident pages -- settings->letters
        // transient peak 54.6MB on device (1.1.29 log)
        // while steady mem was 32.4. Panel switches are
        // not the typing hot path; one synchronous sweep
        // here is cheaper than the peak it removes.
        // Opening a heavy panel likewise sweeps the
        // detached letters/numbers pages before the
        // heavy tree builds over them.
        if closingHeavy
            || (newPanel != .letters && newPanel != .numbers) {
            ArenaRelief.boundary()
        }
        let built: UIView
        switch newPanel {
        case .letters:
            if let cached = lettersPanel {
                built = cached
                shiftButton = lettersShiftButton
                toggleButton = lettersToggleButton
                spaceButton = lettersSpaceButton
                returnButton = lettersReturnButton
                // Shift state may have changed while the
                // panel was hidden (auto-cap, drag undo).
                shiftButton?.setTitle(
                    capsLock ? "\u{2B06}"
                        : (shiftOn ? "\u{21EA}" : "\u{21E7}"))
            } else {
                built = buildLetters()
                lettersPanel = built
                lettersShiftButton = shiftButton
                lettersToggleButton = toggleButton
                lettersSpaceButton = spaceButton
                lettersReturnButton = returnButton
            }
        case .numbers:
            if let cached = numbersPanel {
                built = cached
                returnButton = numbersReturnButton
            } else {
                built = buildNumbers()
                numbersPanel = built
                numbersReturnButton = returnButton
            }
        case .symbols:
            built = makeSymbolPanel()
            heavyPanelView = built
        case .emoji:
            built = makeEmojiPanel()
            heavyPanelView = built
        case .clipboard:
            built = makeClipboardPanel()
            heavyPanelView = built
        case .settings:
            built = makeSettingsPanel()
            heavyPanelView = built
        }
        // Heavy panels (settings/emoji/clipboard/symbols)
        // sit over letters+numbers trees whose glass
        // surfaces stay resident hidden (settings scene
        // mem +3.3MB on device). Numbers is the
        // reclaimable one (letters is the typing home);
        // it rebuilds on the next 123 tap, same as the
        // pressure-full path.
        // (Numbers used to be nilled here; detach above
        // already releases its glass surfaces while the
        // cached tree makes the next 123 tap instant.)
        built.isHidden = false
        if built.superview == nil {
            built.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(built)
            NSLayoutConstraint.activate([
                built.topAnchor.constraint(equalTo: contentView.topAnchor),
                built.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
                built.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                built.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
            ])
        }
        updateReturnKeyTitle()
        updateToggleTitles()
        refreshTopBar()
        refreshCatVisibility()
        // Idle relief was only scheduled from the typing
        // path (scheduleCandidateRefresh): a session that
        // ends in panel switches / commits never swept,
        // so allocated sat at the session peak (frag
        // 53-70 on device). Schedule here too; it still
        // fires only after 4s with no key press,
        // at most once per 30s, cancelled by typing.
        scheduleIdleArenaRelief()
        // Snapshot after the old panel is out of the tree;
        // next runloop so its deallocation has landed.
        // Closing a heavy panel drops its tree (and, for
        // clipboard, the decoded history), so it returns
        // the arena pages; letters<->numbers switches,
        // which only hide/show cached panels, do not.
        let label = "\(newPanel)"
        DispatchQueue.main.async {
            if closingHeavy {
                ArenaRelief.boundary()
            }
            PerfLog.recordPanel(label, phase: "after")
            PerfLog.recordStageDelta(
                "panelBuild", beforeMB: panelBeforeMB)
            if let closingPanel {
                let afterMB = PerfLog.footprintMB()
                // Settled sample: CA surface release for
                // the closed panel and letters' surface
                // re-attach both land after the next
                // runloop; only the +0.6s value can tell
                // a close leak from surface churn.
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 0.6
                ) {
                    PerfLog.recordPanelClose(
                        from: closingPanel,
                        beforeMB: closingMemBefore,
                        afterMB: afterMB,
                        delayedMB: PerfLog.footprintMB())
                }
            }
        }
    }

    private func rowStack(_ views: [UIView], spacing: CGFloat = 5) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .horizontal
        stack.spacing = spacing
        stack.distribution = .fill
        return stack
    }

    private func verticalStack(_ rows: [UIView], spacing: CGFloat = 10) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.spacing = spacing
        stack.distribution = .fillEqually
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 4, left: 6, bottom: 6, right: 6)
        return stack
    }

    /// Natural-code final （韵母） shown under each main letter as a hint.
    private static let finalHints: [String: String] = [
        "Q": "iu", "W": "ia/ua", "E": "ei", "R": "uan", "T": "üe",
        "Y": "ing/uai", "U": "sh", "I": "ch", "O": "uo", "P": "un",
        "A": "a", "S": "ong", "D": "uang", "F": "en", "G": "eng",
        "H": "ang", "J": "an", "K": "ao", "L": "ai",
        "Z": "ei", "X": "ie", "C": "iao", "V": "ui", "B": "ou",
        "N": "in", "M": "ian"
    ]

    private func letterKey(_ letter: String, alternate: String?) -> KeyButton {
        let key = KeyButton(title: letter, alternate: alternate,
                            hint: Self.finalHints[letter])
        key.setHintHidden(isQuanpin)
        letterKeyButtons.append(key)
        key.keyBackground = keyColor
        key.setTitleColor(KeyStyle.keyColor ?? .label)
        key.onTap = { [weak self] in
            guard let self else { return }
            // Touch-down counts immediately (WeChat/system style).
            self.pendingTouchDownCount += 1
            self.letterTapped(letter)
        }
        key.longPressOptions = alternate.map { [letter, $0, letter.lowercased()] }
            ?? [letter, letter.lowercased()]
        key.onPickOption = { [weak self] option in
            guard let self else { return }
            self.feedback()
            self.commitBuffer()
            if option.count == 1, option.first!.isLetter {
                self.textDocumentProxy.insertText(self.autoSpaced(option))
            } else {
                self.insertPairedSymbol(option)
            }
            self.refreshTopBar()
        }
        key.onTouchUp = { [weak self] in
            guard let self else { return }
            self.pendingTouchDownCount = max(0, self.pendingTouchDownCount - 1)
            self.updateComposingPreview()
            if self.pendingTouchDownCount == 0 {
                // Gap between two fast keys has count 0. Cloud
                // and LLM must not rebuild the strip here either:
                // they go through the same window as local
                // landings. Outside the window, surface now.
                if self.shouldDeferStripRefresh {
                    self.mergeCloudDictCandidates(refresh: false)
                    self.scheduleDeferredStripRefresh()
                } else {
                    self.surfacePendingLLMSentence()
                    self.mergeCloudDictCandidates()
                    if self.applyPendingRerank() {
                        self.refreshTopBar()
                    }
                }
            }
        }
        key.firesOnTouchDown = true
        key.repeatsOnExtraTouch = true
        key.onUndoTouchDown = { [weak self] in
            guard let self else { return }
            self.pendingTouchDownCount = max(0, self.pendingTouchDownCount - 1)
            if self.chineseMode, !self.shiftOn, !self.capsLock {
                // Only undo if this letter is still last; if later
                // letters already landed, deleting would eat one of them.
                if self.buffer.last == letter.lowercased().first {
                    self.buffer.removeLast()
                    self.refreshCandidates()
                }
            } else {
                let before = (self.textDocumentProxy
                    .documentContextBeforeInput ?? "").lowercased()
                if before.hasSuffix(letter.lowercased()) {
                    self.textDocumentProxy.deleteBackward()
                    // The letter brought an auto space: undo both.
                    if self.lastLetterAutoSpaced,
                       before.hasSuffix(" " + letter.lowercased()) {
                        self.textDocumentProxy.deleteBackward()
                    }
                    self.lastLetterAutoSpaced = false
                }
            }
        }
        attachCursorDrag(to: key)
        if let alternate {
            key.onAlternate = { [weak self] in
                guard let self else { return }
                self.feedback()
                self.commitBuffer()
                if alternate.count == 1, let digit = alternate.first,
                   digit.isASCII, digit.isNumber {
                    self.textDocumentProxy.insertText(
                        self.autoSpaced(alternate))
                } else {
                    self.insertPairedSymbol(alternate)
                }
            }
        }
        return key
    }

    /// Function keys default to touch-up; callers opt into
    /// touch-down per key (Shift/123/toggle/返回) where rollover
    /// order matters and the action is undoable or a panel
    /// switch. Return deliberately stays touch-up (send +
    /// long-press newline cannot be undone).
    private func functionKey(_ title: String, fontSize: CGFloat = 17,
                             action: @escaping () -> Void) -> KeyButton {
        let key = KeyButton(title: title, fontSize: fontSize)
        key.keyBackground = functionKeyColor
        key.setTitleColor(KeyStyle.keyColor ?? .label)
        key.onTap = { [weak self] in
            self?.feedback()
            action()
        }
        attachCursorDrag(to: key)
        return key
    }

    private func makeDeleteKey() -> DeleteKey {
        let key = DeleteKey()
        key.keyBackground = functionKeyColor
        key.onDeleteStep = { [weak self] in self?.deleteStep() }
        key.onTapHaptic = { [weak self] in self?.feedback() }
        key.onRestoreStep = { [weak self] _ in self?.restoreStep() }
        key.onTouchEnded = { [weak self] in
            self?.deleteRestoreStack = []
        }
        key.onDeleteParagraph = { [weak self] in
            guard let self else { return nil }
            // Swipe up clears the composition first: while
            // candidates are showing, the uncommitted buffer
            // is what the user means to throw away, not the
            // committed text behind it. Only an empty buffer
            // lets the swipe reach the paragraph. The touch
            // already deleted one buffer letter on touch-down
            // (maybe the last one), so buffer letters deleted
            // during this same hold count as composition too
            // and are merged back for swipe-down restore.
            var cleared = self.buffer
            var heldLetters: [Character] = []
            while let last = self.deleteRestoreStack.last,
                  case .bufferLetter(let letter) = last {
                heldLetters.append(letter)
                self.deleteRestoreStack.removeLast()
            }
            if !cleared.isEmpty || !heldLetters.isEmpty {
                cleared += String(heldLetters)
                self.deleteRestoreStack.append(.bufferText(
                    cleared,
                    pickCode: self.composingPickCode,
                    pickText: self.composingPickText,
                    pickCount: self.composingPickCount))
                self.buffer = ""
                self.composingHostContext = nil
                self.resetComposingPicks()
                self.refreshCandidates()
                return cleared
            }
            guard let before = self.textDocumentProxy
                    .documentContextBeforeInput, !before.isEmpty else { return nil }
            let paragraph: String
            if let newline = before.lastIndex(of: "\n") {
                paragraph = String(before[before.index(after: newline)...])
            } else {
                paragraph = before
            }
            guard !paragraph.isEmpty else { return nil }
            for _ in paragraph { self.textDocumentProxy.deleteBackward() }
            return paragraph
        }
        return key
    }

    /// Read the host context once for a new cursor drag.
    /// Call AFTER commitBuffer, so the text includes the just
    /// committed candidate and the cursor sits after it.
    private func beginCursorDragCache() {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        cursorDragText = Array(before + after)
        cursorDragBeforeCount = before.count
        cursorDragAfterCount = after.count
        cursorDragAppliedOffset = 0
    }

    private func endCursorDragCache() {
        cursorDragText = nil
        cursorDragBeforeCount = nil
        cursorDragAfterCount = nil
        cursorDragAppliedOffset = 0
    }

    /// Sliding on any key except delete moves the cursor, no prompt shown.
    /// `shouldCommitBuffer` lets the space key refuse the drag-begin
    /// commit when rollover input changed the composition after
    /// its touch-down firing (see configureSpaceKey).
    private func attachCursorDrag(
        to key: KeyButton,
        shouldCommitBuffer: @escaping () -> Bool = { true }
    ) {
        key.onDragBegan = { [weak self] in
            guard let self else { return }
            if shouldCommitBuffer() { self.commitBuffer() }
            self.cursorDragLast = .zero
            self.cursorDragRemainderX = 0
            self.cursorDragRemainderY = 0
            self.beginCursorDragCache()
        }
        key.onDragChanged = { [weak self] translation in
            self?.cursorDragged(translation)
        }
        key.onDragEnded = { [weak self] in
            self?.endCursorDragCache()
        }
        key.onDragArmed = { }
    }

    /// Space fires on touch-down like letter keys: with touch-up
    /// firing, a rollover letter landing before the space finger
    /// lifted joined the buffer first and the space then selected
    /// a candidate for the wrong code. If the press turns into a
    /// cursor drag, onUndoTouchDown reverts the branches that a
    /// drag never used to commit (see spaceTapped).
    private func configureSpaceKey(_ space: KeyButton) {
        space.firesOnTouchDown = true
        var undoTouchDown: (() -> Void)?
        var commitTouchDown: (() -> Void)?
        // Composition state right after this press fired. If
        // rollover input changes it before the press turns into
        // a cursor drag, drag-begin must not commit that new
        // buffer/calculation as a side effect of sliding.
        var stateAfterTouchDown: (bufferGeneration: Int, calc: String)?
        space.onTap = { [weak self] in
            guard let self else { return }
            let result = self.spaceTapped()
            undoTouchDown = result.undo
            commitTouchDown = result.commit
            stateAfterTouchDown = (self.bufferEditGeneration,
                                   self.calcBuffer)
        }
        space.onTouchUp = {
            // The press stood (not reclassified as a drag):
            // deferred side effects (association bigram learning)
            // may now land.
            let commit = commitTouchDown
            commitTouchDown = nil
            undoTouchDown = nil
            stateAfterTouchDown = nil
            commit?()
        }
        space.onUndoTouchDown = { [weak self] in
            // Reclassified as a drag: drop deferred learning and
            // invalidate any LLM prediction scheduled by the
            // press, even when the undo's own guards fall through
            // (rollover input already landed) -- its streamed
            // words must not refill the restored association bar.
            commitTouchDown = nil
            self?.invalidateLLMPrediction()
            undoTouchDown?()
            undoTouchDown = nil
        }
        attachCursorDrag(to: space) { [weak self] in
            guard let self, let state = stateAfterTouchDown
            else { return true }
            return self.bufferEditGeneration == state.bufferGeneration
                && self.calcBuffer == state.calc
        }
    }

    private func makeSpaceKey(title: String) -> KeyButton {
        let space = KeyButton(title: title, fontSize: 15)
        space.keyBackground = keyColor
        space.setTitleColor(KeyStyle.keyColor?.withAlphaComponent(0.65) ?? .secondaryLabel)
        configureSpaceKey(space)
        spaceButton = space
        return space
    }

    /// Strip position for a pan translation: 1:1 with the finger,
    /// light rubber-banding past either end.
    private func applyStripPanOffset(translationX: CGFloat) {
        let maxOffset = max(
            0, candidateScroll.contentSize.width
                - candidateScroll.bounds.width)
        var offset = stripPanStartOffset
            - (translationX - stripPanStartTranslationX)
        // Light rubber-banding past either end.
        if offset < 0 { offset *= 0.35 }
        if offset > maxOffset {
            offset = maxOffset + (offset - maxOffset) * 0.35
        }
        candidateScroll.contentOffset = CGPoint(x: offset, y: 0)
    }

    /// Manual candidate-strip pan: drives contentOffset directly.
    @objc private func stripPanned(_ recognizer: UIPanGestureRecognizer) {
        // Measure translation/velocity in topBar, NOT candidateScroll:
        // a scroll view's bounds origin is its contentOffset, so
        // translation measured inside it shrinks as the offset grows
        // and the strip followed the finger at half speed
        // ("跟不住"). topBar does not scroll, so mapping is 1:1.
        let translation = recognizer.translation(in: topBar)
        switch recognizer.state {
        case .began:
            stripResetWork?.cancel()
            stripResetWork = nil
            // Grabbing the strip mid-momentum: freeze it where it
            // visually is instead of jumping to the animation target.
            if Date() < stripPanMomentumUntil,
               let presentation = candidateScroll.layer.presentation() {
                candidateScroll.contentOffset = CGPoint(
                    x: presentation.bounds.origin.x, y: 0)
                candidateScroll.layer.removeAllAnimations()
            }
            stripPanMomentumUntil = .distantPast
            stripPanStartOffset = candidateScroll.contentOffset.x
            // No dead zone: anchor translation at the touch point
            // (0), not at a 6pt/direction threshold crossing. The
            // old guard made the strip sit still for the first 6pt
            // and then start moving, which read as slide delay.
            stripPanStartTranslationX = 0
            stripPanDragging = true
            // Follow the finger from the moment the pan is
            // recognized, instead of waiting for the first .changed.
            // Only moves contentOffset; tap suppression is still
            // decided on .ended exactly as before.
            applyStripPanOffset(translationX: translation.x)
        case .changed:
            applyStripPanOffset(translationX: translation.x)
        case .ended, .cancelled, .failed:
            // Same contract as the expand grid: micro-jitter is a
            // tap, not a drag. Only a clear slide suppresses the
            // release, and only briefly.
            if stripPanDragging, abs(translation.x) > 10 {
                CandidateButton.suppressTapSetAt = Date()
                CandidateButton.suppressTapUntil =
                    Date().addingTimeInterval(0.18)
                let maxOffset = max(
                    0, candidateScroll.contentSize.width
                        - candidateScroll.bounds.width)
                // Project like UIScrollView normal deceleration
                // (0.998/ms integrates to ~0.5s of travel); the old
                // 0.18 factor stopped the strip far short of a flick.
                let velocity = recognizer.velocity(in: topBar).x
                let current = candidateScroll.contentOffset.x
                let target = min(
                    max(current - velocity * 0.42, 0), maxOffset)
                if target != current {
                    let duration = min(
                        max(abs(target - current)
                            / max(abs(velocity), 1) * 1.6, 0.25), 0.9)
                    stripPanMomentumUntil =
                        Date().addingTimeInterval(duration)
                    UIView.animate(
                        withDuration: duration, delay: 0,
                        options: [.curveEaseOut, .allowUserInteraction]
                    ) {
                        self.candidateScroll.contentOffset =
                            CGPoint(x: target, y: 0)
                    } completion: { _ in
                        CandidateButton.suppressTapUntil = nil
                        CandidateButton.suppressTapSetAt = nil
                    }
                }
            }
            stripPanDragging = false
        default:
            break
        }
    }


    /// Expanded-grid pan, copied from the strip: measure in the
    /// non-scrolling overlay so mapping is 1:1, drive
    /// contentOffset directly, momentum on flick, and suppress
    /// only the drag's own touch from selecting on release.
    @objc private func expandPanned(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: expandOverlay)
        switch recognizer.state {
        case .began:
            if Date() < expandPanMomentumUntil,
               let presentation = expandScroll.layer.presentation() {
                expandScroll.contentOffset = CGPoint(
                    x: 0, y: presentation.bounds.origin.y)
                expandScroll.layer.removeAllAnimations()
            }
            expandPanMomentumUntil = .distantPast
            expandPanStartOffset = expandScroll.contentOffset.y
            expandPanDragging = true
            applyExpandPanOffset(translationY: translation.y)
        case .changed:
            applyExpandPanOffset(translationY: translation.y)
        case .ended, .cancelled, .failed:
            // Only treat as a real drag (and suppress the release tap)
            // after a clear movement. Micro-jitter on a tap must not
            // swallow the selection.
            if expandPanDragging, abs(translation.y) > 10 {
                CandidateButton.suppressTapSetAt = Date()
                CandidateButton.suppressTapUntil =
                    Date().addingTimeInterval(0.18)
                let maxOffset = max(
                    0, expandScroll.contentSize.height
                        - expandScroll.bounds.height)
                let velocity = recognizer.velocity(in: expandOverlay).y
                let current = expandScroll.contentOffset.y
                let target = min(
                    max(current - velocity * 0.42, 0), maxOffset)
                if target != current {
                    let duration = min(
                        max(abs(target - current)
                            / max(abs(velocity), 1) * 1.6, 0.25), 0.9)
                    expandPanMomentumUntil =
                        Date().addingTimeInterval(duration)
                    UIView.animate(
                        withDuration: duration, delay: 0,
                        options: [.curveEaseOut, .allowUserInteraction]
                    ) {
                        self.expandScroll.contentOffset =
                            CGPoint(x: 0, y: target)
                    } completion: { _ in
                        // Momentum finished: a fresh tap must not be
                        // suppressed by the drag that already ended.
                        CandidateButton.suppressTapUntil = nil
                        CandidateButton.suppressTapSetAt = nil
                    }
                }
            }
            expandPanDragging = false
        default:
            break
        }
    }

    private func applyExpandPanOffset(translationY: CGFloat) {
        let maxOffset = max(
            0, expandScroll.contentSize.height
                - expandScroll.bounds.height)
        let target = expandPanStartOffset - translationY
        // Rubber-band past the ends like the strip.
        let clamped: CGFloat
        if target < 0 {
            clamped = target * 0.35
        } else if target > maxOffset {
            clamped = maxOffset + (target - maxOffset) * 0.35
        } else {
            clamped = target
        }
        expandScroll.contentOffset = CGPoint(x: 0, y: clamped)
        buildExpandCellsIfNearBottom()
    }

    /// Drive lazy grid materialisation from scrolling:
    /// when the offset approaches the built content's
    /// bottom, build the next budget of cells (at most
    /// two chunks per pan event, bounding main-thread
    /// work per gesture frame).
    private func buildExpandCellsIfNearBottom() {
        guard candidateExpanded,
              expandPendingBuild != nil,
              expandPendingSignature == expandSignature
        else { return }
        let nearBottom = expandScroll.contentOffset.y
            + expandScroll.bounds.height * 1.5
            >= expandScroll.contentSize.height
        guard nearBottom else { return }
        for _ in 0..<2 {
            guard let pending = expandPendingBuild else {
                break
            }
            expandPendingBuild = nil
            pending()
            if expandScroll.contentOffset.y
                + expandScroll.bounds.height * 1.5
                < expandScroll.contentSize.height {
                break
            }
        }
    }

    /// Pan starting in the gaps between keys (keys handle their own drag;
    /// the delete key is excluded).
    @objc private func symbolColumnPanned(
        _ recognizer: UIPanGestureRecognizer
    ) {
        guard let scroll = numberSymbolScroll else { return }
        let maxOffset = max(
            0, scroll.contentSize.height - scroll.bounds.height)
        switch recognizer.state {
        case .began:
            symbolPanStartOffset = scroll.contentOffset.y
            symbolTapSuppressUntil = Date().addingTimeInterval(0.3)
        case .changed:
            // Same coordinate trap as the candidate strip: measure
            // in the non-scrolling superview or following is half
            // speed. (scroll.superview is the number-pad container.)
            let target = symbolPanStartOffset
                - recognizer.translation(in: scroll.superview ?? view).y
            // Rubber-band past either end.
            let clamped: CGFloat
            if target < 0 {
                clamped = target * 0.35
            } else if target > maxOffset {
                clamped = maxOffset + (target - maxOffset) * 0.35
            } else {
                clamped = target
            }
            scroll.contentOffset.y = clamped
            symbolTapSuppressUntil = Date().addingTimeInterval(0.3)
        case .ended, .cancelled, .failed:
            symbolTapSuppressUntil = Date().addingTimeInterval(0.25)
            let velocity = recognizer.velocity(
                in: scroll.superview ?? view).y
            var target = scroll.contentOffset.y - velocity * 0.12
            target = min(max(target, 0), maxOffset)
            UIView.animate(withDuration: 0.25, delay: 0,
                           options: [.curveEaseOut]) {
                scroll.contentOffset.y = target
            }
        default:
            break
        }
    }

    @objc private func gapPanned(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            gapPanActive = false
            gapPanBeganAt = Date()
            let point = recognizer.location(in: view)
            let hit = view.hitTest(point, with: nil)
            gapPanIgnored = !(panel == .letters || panel == .numbers)
                || point.y < topBar.frame.maxY
                || hit is KeyButton
                || hit is DeleteKey
        case .changed:
            guard !gapPanIgnored else { return }
            let translation = recognizer.translation(in: view)
            if !gapPanActive {
                // Short 90ms + 6pt gate: gaps have no key action
                // to protect, so this arms faster than key drags.
                guard let beganAt = gapPanBeganAt,
                      Date().timeIntervalSince(beganAt) >= 0.09,
                      hypot(translation.x, translation.y) > 6 else { return }
                gapPanActive = true
                commitBuffer()
                cursorDragLast = translation
                cursorDragRemainderX = 0
                cursorDragRemainderY = 0
                beginCursorDragCache()
                feedback(scale: 0.6)
                return
            }
            cursorDragged(translation)
        case .ended, .cancelled, .failed:
            gapPanActive = false
            gapPanIgnored = false
            endCursorDragCache()
        default:
            break
        }
    }

    /// One vertical step moves one line. 24pt is a deliberate
    /// travel (about a host text line height), well above the
    /// 14pt horizontal character step, so a mostly-horizontal
    /// slide with a slight diagonal cannot hop lines.
    private static let cursorLineStep: CGFloat = 24
    /// Approximation for paragraphs with no newline: the host
    /// gives no line layout, so a long paragraph's wrapped
    /// visual lines are approximated at 20 characters per line
    /// (roughly a phone-width line of body text). Exact for
    /// newline-separated lines shorter than this; in wide or
    /// narrow hosts a wrapped line may land a few characters
    /// off the visual column. Without this, vertical movement
    /// in a long single paragraph -- the common chat case --
    /// would do nothing at all.
    private static let cursorApproxCharsPerLine = 20

    private func cursorDragged(_ translation: CGPoint) {
        let rawDX = translation.x - cursorDragLast.x
        let rawDY = translation.y - cursorDragLast.y
        cursorDragLast = translation
        // Dominant axis wins per movement event; the minor
        // axis is discarded, not accumulated. Accumulating
        // both let a diagonal horizontal slide build up
        // vertical travel and then hop a line mid-slide --
        // the historical "cursor jumps while sliding" bug.
        // A deliberate vertical slide (|dy| >= |dx|) moves
        // lines; a deliberate horizontal slide moves
        // characters; neither leaks into the other.
        var charDelta = 0
        if abs(rawDY) >= abs(rawDX) {
            let dy = rawDY + cursorDragRemainderY
            let stepsY = Int(dy / Self.cursorLineStep)
            cursorDragRemainderY =
                dy - CGFloat(stepsY) * Self.cursorLineStep
            if stepsY != 0 {
                if cursorDragText == nil { beginCursorDragCache() }
                charDelta = verticalCharDelta(lines: stepsY)
            }
        } else {
            let dx = rawDX + cursorDragRemainderX
            let stepsX = Int(dx / 14)
            cursorDragRemainderX = dx - CGFloat(stepsX) * 14
            charDelta = stepsX
        }
        guard charDelta != 0 else { return }
        // Clamp to the text actually around the cursor: overshooting
        // the start can wrap the cursor back to the end in some hosts.
        // Counts come from the drag-begin cache (see
        // cursorDragText); the net applied offset is clamped
        // arithmetically, no host reads per step. Horizontal
        // and vertical movement share this clamp.
        if cursorDragBeforeCount == nil {
            beginCursorDragCache()
        }
        let before = cursorDragBeforeCount ?? 0
        let after = cursorDragAfterCount ?? 0
        let target = min(
            max(cursorDragAppliedOffset + charDelta, -before), after)
        let delta = target - cursorDragAppliedOffset
        if delta != 0 {
            cursorDragAppliedOffset = target
            textDocumentProxy.adjustTextPosition(
                byCharacterOffset: delta)
        }
    }

    /// Character offset for moving `lines` lines from the
    /// current drag position (negative = up), keeping the
    /// column where the target line is long enough. Computed
    /// on the drag-begin cache; the cursor index is
    /// beforeCount + appliedOffset. Paragraphs are split on
    /// "\n"; a paragraph longer than the approximated line
    /// length is treated as wrapped visual rows (see
    /// cursorApproxCharsPerLine).
    private func verticalCharDelta(lines: Int) -> Int {
        guard let text = cursorDragText,
              let before = cursorDragBeforeCount else { return 0 }
        let perLine = Self.cursorApproxCharsPerLine
        var index = min(max(before + cursorDragAppliedOffset, 0),
                        text.count)
        let start = index
        // Paragraph bounds around an index: [start, end) with
        // the newline itself belonging to neither paragraph.
        func paragraphBounds(_ i: Int) -> (start: Int, end: Int) {
            var s = i
            while s > 0, text[s - 1] != "\n" { s -= 1 }
            var e = i
            while e < text.count, text[e] != "\n" { e += 1 }
            return (s, e)
        }
        var remaining = lines
        while remaining != 0 {
            let bounds = paragraphBounds(index)
            let length = bounds.end - bounds.start
            let column = index - bounds.start
            // Cursor exactly at the end of a full approximated
            // line belongs to that line's last row, not to a
            // phantom next row at column 0.
            let atFullLineEnd = column > 0 && column == length
                && column % perLine == 0
            let row = atFullLineEnd
                ? column / perLine - 1 : column / perLine
            let visualColumn = atFullLineEnd
                ? perLine : column % perLine
            if remaining < 0 {
                if row > 0 {
                    // Wrapped row above, same paragraph.
                    index = bounds.start + (row - 1) * perLine
                        + min(visualColumn, perLine)
                } else if bounds.start > 0 {
                    // Last visual row of the previous paragraph.
                    let prev = paragraphBounds(bounds.start - 1)
                    let prevLength = prev.end - prev.start
                    let prevRows = max(
                        1, (prevLength + perLine - 1) / perLine)
                    let lastRowLength =
                        prevLength - (prevRows - 1) * perLine
                    index = prev.start + (prevRows - 1) * perLine
                        + min(visualColumn, lastRowLength)
                } else {
                    break // Already on the first line.
                }
                remaining += 1
            } else {
                let rows = max(1, (length + perLine - 1) / perLine)
                if row < rows - 1 {
                    // Wrapped row below, same paragraph; the
                    // last row may be shorter than a full line.
                    let nextRowLength = min(
                        perLine, length - (row + 1) * perLine)
                    index = bounds.start + (row + 1) * perLine
                        + min(visualColumn, nextRowLength)
                } else if bounds.end < text.count {
                    // First visual row of the next paragraph.
                    let next = paragraphBounds(bounds.end + 1)
                    let nextLength = next.end - next.start
                    index = next.start
                        + min(visualColumn, min(perLine, nextLength))
                } else {
                    break // Already on the last line.
                }
                remaining -= 1
            }
        }
        return index - start
    }

    private func buildBottomRow(leftTitle: String, leftAction: @escaping () -> Void) -> UIStackView {
        let left = functionKey(leftTitle) { leftAction() }
        // Panel switch on touch-down, like letter keys, so a
        // rollover digit cannot land before the switch. The key
        // leaves the window with the rebuild, so cursor drag can
        // no longer start from it (same trade-off as system
        // keyboards); no undo is possible or needed.
        left.firesOnTouchDown = true
        left.widthAnchor.constraint(equalToConstant: 72).isActive = true

        let comma = KeyButton(title: "，", alternate: "。", fontSize: 20)
        comma.keyBackground = keyColor
        comma.setTitleColor(KeyStyle.keyColor ?? .label)
        comma.widthAnchor.constraint(equalToConstant: 46).isActive = true
        // Touch-down like letter keys (rollover order). The
        // commitBuffer pick stands if the press is reclassified
        // (drag-begin commits anyway, as before); only the comma
        // itself is taken back, so swipe-up still yields 。 and
        // long-press still opens the punctuation bar comma-free.
        comma.firesOnTouchDown = true
        var commaUndo: (() -> Void)?
        comma.onTap = { [weak self] in
            guard let self else { return }
            self.feedback()
            self.commitBuffer()
            let inserted = self.chineseMode ? "，" : ","
            self.textDocumentProxy.insertText(inserted)
            commaUndo = { [weak self] in
                guard let self,
                      (self.textDocumentProxy
                        .documentContextBeforeInput ?? "")
                        .hasSuffix(inserted) else { return }
                self.textDocumentProxy.deleteBackward()
            }
        }
        comma.onUndoTouchDown = {
            commaUndo?()
            commaUndo = nil
        }
        comma.onAlternate = { [weak self] in
            guard let self else { return }
            self.feedback()
            self.commitBuffer()
            self.textDocumentProxy.insertText("。")
        }
        comma.onLongPress = { [weak self] in
            self?.punctuationBarVisible = true
            self?.refreshTopBar()
        }
        attachCursorDrag(to: comma)

        let space = makeSpaceKey(
            title: chineseMode ? (isQuanpin ? "拼音" : "双拼")
                               : "English")

        let toggle = functionKey(
            chineseMode ? (isQuanpin ? "拼" : "双") : "英",
            fontSize: 16) { [weak self] in
            guard let self else { return }
            self.commitBuffer()
            self.chineseMode.toggle()
            self.updateToggleTitles()
        }
        // Touch-down (rollover order); a cursor drag toggles the
        // mode back -- the commitBuffer pick stands, as drag-begin
        // committed it before this change too.
        toggle.firesOnTouchDown = true
        var toggleUndo: (() -> Void)?
        let toggleTap = toggle.onTap
        toggle.onTap = { [weak self] in
            guard let self else { return }
            let modeBefore = self.chineseMode
            toggleTap?()
            let modeAfter = self.chineseMode
            toggleUndo = { [weak self] in
                guard let self, self.chineseMode == modeAfter
                else { return }
                self.chineseMode = modeBefore
                self.updateToggleTitles()
            }
        }
        toggle.onUndoTouchDown = {
            toggleUndo?()
            toggleUndo = nil
        }
        toggle.widthAnchor.constraint(equalToConstant: 52).isActive = true
        toggleButton = toggle

        // Return stays touch-UP on purpose: it sends, which
        // cannot be undone, and long-press is newline -- firing
        // on touch-down would send before the hold could ever
        // be recognised. Rollover order matters least here.
        let returnKey = functionKey("发送", fontSize: 17) { [weak self] in
            self?.returnTapped()
        }
        returnKey.onLongPress = { [weak self] in self?.newlineTapped() }
        returnKey.widthAnchor.constraint(equalToConstant: 84).isActive = true
        returnButton = returnKey

        return rowStack([left, comma, space, toggle, returnKey])
    }

    private func buildLetters() -> UIView {
        let row1Letters = Array("QWERTYUIOP").map { String($0) }
        let row1Alternates = Array("1234567890").map { String($0) }
        let row1 = rowStack(zip(row1Letters, row1Alternates).map { letterKey($0.0, alternate: $0.1) })
        row1.distribution = .fillEqually

        let row2Letters = Array("ASDFGHJKL").map { String($0) }
        let row2Alternates = ["-", "/", ":", ";", "(", ")", "~", "“", "”"]
        let leftSpacer = UIView()
        leftSpacer.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let rightSpacer = UIView()
        rightSpacer.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let row2 = rowStack([leftSpacer]
            + zip(row2Letters, row2Alternates).map { letterKey($0.0, alternate: $0.1) }
            + [rightSpacer])
        // Letter keys share width equally between the spacers.
        let row2Keys = row2.arrangedSubviews.dropFirst().dropLast()
        if let first = row2Keys.first {
            row2Keys.dropFirst().forEach {
                $0.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
            }
        }

        let shift = functionKey(capsLock ? "⬆" : (shiftOn ? "⇪" : "⇧"), fontSize: 20) { [weak self] in
            self?.shiftTapped()
        }
        // Touch-down so Shift+letter rollover cannot produce a
        // lowercase letter before the shift finger lifts. A
        // cursor drag restores the pre-press shift state (only
        // if nothing consumed/changed it in between).
        shift.firesOnTouchDown = true
        var shiftUndo: (() -> Void)?
        let shiftTap = shift.onTap
        shift.onTap = { [weak self] in
            guard let self else { return }
            let before = (self.shiftOn, self.capsLock, self.lastShiftTap)
            shiftTap?()
            let after = (self.shiftOn, self.capsLock)
            shiftUndo = { [weak self] in
                guard let self,
                      self.shiftOn == after.0,
                      self.capsLock == after.1 else { return }
                self.shiftOn = before.0
                self.capsLock = before.1
                self.lastShiftTap = before.2
                self.shiftButton?.setTitle(
                    self.capsLock ? "⬆" : (self.shiftOn ? "⇪" : "⇧"))
            }
        }
        shift.onUndoTouchDown = {
            shiftUndo?()
            shiftUndo = nil
        }
        shift.widthAnchor.constraint(equalToConstant: 52).isActive = true
        shiftButton = shift
        let row3Letters = Array("ZXCVBNM").map { String($0) }
        let row3Alternates = ["@", "#", "¥", "、", "？", "！", "…"]
        let deleteKey = makeDeleteKey()
        deleteKey.widthAnchor.constraint(equalToConstant: 52).isActive = true
        let row3 = rowStack([shift]
            + zip(row3Letters, row3Alternates).map { letterKey($0.0, alternate: $0.1) }
            + [deleteKey])
        let row3Keys = row3.arrangedSubviews.dropFirst().dropLast()
        if let first = row3Keys.first {
            row3Keys.dropFirst().forEach {
                $0.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
            }
        }

        let bottom = buildBottomRow(leftTitle: "123") { [weak self] in
            guard let self else { return }
            self.commitBuffer()
            self.showPanel(.numbers)
        }
        return verticalStack([row1, row2, row3, bottom])
    }

    /// Number pad in the WeChat nine-grid layout: scrollable gray
    /// symbol column (@ % - + / x ÷ = ...) on the left over a fixed
    /// transparent back key, white 1-9 and
    /// 符号/0/. in the middle, gray delete/空格/emoji/换行 on the
    /// right. The punctuation bar lives in the top bar (setupTopBar).
    private func buildNumbers() -> UIView {
        func padKey(_ title: String, function: Bool = false,
                    alternate: String? = nil, fontSize: CGFloat? = nil,
                    action: @escaping () -> Void) -> KeyButton {
            let key = KeyButton(title: title, alternate: alternate,
                                fontSize: fontSize ?? (function ? 17 : 24))
            key.keyBackground = function ? functionKeyColor : keyColor
            key.setTitleColor(KeyStyle.keyColor ?? .label)
            key.onTap = { [weak self] in
                self?.feedback()
                action()
            }
            if let alternate {
                key.onAlternate = { [weak self] in
                    guard let self else { return }
                    self.feedback()
                    self.appendCalc(alternate)
                }
            }
            attachCursorDrag(to: key)
            return key
        }
        func insertKey(_ text: String, alternate: String? = nil,
                       function: Bool = false,
                       fontSize: CGFloat? = nil) -> KeyButton {
            let key = padKey(text, function: function,
                             alternate: alternate, fontSize: fontSize) {
                [weak self] in self?.appendCalc(text)
            }
            // Digits/operators fire on touch-down like letter keys:
            // waiting for touchesEnded made the nine-grid pad feel
            // laggy next to the letter keyboard. Swipe-up alternate
            // (+ -> x, - -> ÷) and cursor drag undo the touch-down
            // insert first, same contract as letter keys.
            key.firesOnTouchDown = true
            key.repeatsOnExtraTouch = true
            key.onUndoTouchDown = { [weak self] in
                guard let self, self.calcBuffer.hasSuffix(text),
                      (self.textDocumentProxy.documentContextBeforeInput
                        ?? "").hasSuffix(text) else { return }
                self.calcBuffer.removeLast(text.count)
                self.textDocumentProxy.deleteBackward()
                self.refreshTopBar()
            }
            return key
        }
        // Left gray column: a vertically scrollable symbol strip
        // (WeChat style) spanning the first three digit rows, with
        // the transparent back key fixed below it. More symbols (/ x ÷ =
        // etc.) sit below @ % - + and are reached by scrolling.
        let symbolScroll = UIScrollView()
        symbolScroll.showsVerticalScrollIndicator = false
        symbolScroll.showsHorizontalScrollIndicator = false
        // Scrolling must win over a tap: cancel the key touch once
        // the strip starts moving so symbols are not inserted while
        // scrolling. Taps still register on touch-up.
        symbolScroll.canCancelContentTouches = true
        symbolScroll.delaysContentTouches = false
        // The scroll view's own pan never won against the key
        // touches on device (same failure as the candidate strip),
        // so drive contentOffset with our own pan recognizer.
        symbolScroll.panGestureRecognizer.isEnabled = false
        let symbolPan = UIPanGestureRecognizer(
            target: self, action: #selector(symbolColumnPanned(_:)))
        symbolPan.maximumNumberOfTouches = 1
        symbolPan.cancelsTouchesInView = true
        symbolPan.delegate = self
        symbolScroll.addGestureRecognizer(symbolPan)
        numberSymbolScroll = symbolScroll
        let leftSymbols = ["@", "%", "-", "+", "×", "÷", "=",
                           "(", ")", "#", "*"]
        let symbolHeight: CGFloat = 44
        for (index, symbol) in leftSymbols.enumerated() {
            let key: KeyButton
            if symbol == "@" {
                key = padKey("@", function: true, fontSize: 20) {
                    [weak self] in
                    guard let self else { return }
                    self.commitBuffer()
                    self.pendingPaste = nil
                    self.textDocumentProxy.insertText("@")
                    self.refreshTopBar()
                }
            } else {
                // Calculator input path, same as before for % - +;
                // / x ÷ = and friends join it so expressions typed
                // from this column still produce calc candidates.
                key = insertKey(symbol, function: true, fontSize: 20)
            }
            // In a scrollable column a key must not fire on
            // touch-down (that would insert before the scroll can
            // cancel it) and must not start cursor sliding.
            key.firesOnTouchDown = false
            key.onUndoTouchDown = nil
            let symbolTap = key.onTap
            key.onTap = { [weak self] in
                guard let self, Date() >= self.symbolTapSuppressUntil
                else { return }
                symbolTap?()
            }
            key.onDragBegan = nil
            key.onDragChanged = nil
            key.onDragEnded = nil
            key.onDragArmed = nil
            key.layer.cornerRadius = 6
            key.frame = CGRect(
                x: 0, y: CGFloat(index) * (symbolHeight + 1),
                width: 68, height: symbolHeight)
            symbolScroll.addSubview(key)
        }
        symbolScroll.contentSize = CGSize(
            width: 68,
            height: CGFloat(leftSymbols.count) * (symbolHeight + 1) - 1)
        let backKey = KeyButton(title: "←", fontSize: 22)
        backKey.keyBackground = .clear
        backKey.solidBackground = false
        backKey.highlightedBackground = UIColor(white: 0.5, alpha: 0.18)
        backKey.setTitleColor(KeyStyle.keyColor ?? .label)
        backKey.onTap = { [weak self] in
            self?.feedback()
            self?.showPanel(.letters)
        }
        // Panel switch on touch-down, same as 123 (see there).
        backKey.firesOnTouchDown = true
        attachCursorDrag(to: backKey)
        let leftStack = UIStackView(arrangedSubviews: [symbolScroll, backKey])
        leftStack.axis = .vertical
        leftStack.spacing = 6
        leftStack.distribution = .fill
        leftStack.widthAnchor.constraint(equalToConstant: 68).isActive = true
        // Middle white digits.
        let symbolKey = padKey("符号", fontSize: 17) { [weak self] in
            self?.showPanel(.symbols)
        }
        symbolKey.firesOnTouchDown = true
        let middleRows: [[UIView]] = [
            ["1", "2", "3"].map { insertKey($0) },
            ["4", "5", "6"].map { insertKey($0) },
            ["7", "8", "9"].map { insertKey($0) },
            [symbolKey, insertKey("0"), insertKey(".")]
        ]
        let middleRowStacks = middleRows.map { row -> UIStackView in
            let stack = rowStack(row, spacing: 6)
            stack.distribution = .fillEqually
            return stack
        }
        let middleStack = UIStackView(arrangedSubviews: middleRowStacks)
        middleStack.axis = .vertical
        middleStack.spacing = 6
        middleStack.distribution = .fillEqually
        // Right gray column.
        let deleteKey = makeDeleteKey()
        let spaceKey = KeyButton(title: "空格", fontSize: 17)
        spaceKey.keyBackground = functionKeyColor
        spaceKey.setTitleColor(KeyStyle.keyColor ?? .label)
        // Same touch-down + drag-undo contract as the letter
        // space key; spaceTapped does its own haptic and commits
        // a pending calculation candidate first.
        configureSpaceKey(spaceKey)
        let emojiKey = padKey("☺︎", function: true, fontSize: 24) {
            [weak self] in
            self?.emojiReturnPanel = .numbers
            self?.showPanel(.emoji)
        }
        emojiKey.firesOnTouchDown = true
        // Return stays touch-up: send/newline cannot be undone
        // and long-press is newline (see letter return key).
        let returnKey = padKey("换行", function: true, fontSize: 17) {
            [weak self] in self?.returnTapped()
        }
        returnKey.onLongPress = { [weak self] in self?.newlineTapped() }
        returnButton = returnKey
        let rightStack = UIStackView(
            arrangedSubviews: [deleteKey, spaceKey, emojiKey, returnKey])
        rightStack.axis = .vertical
        rightStack.spacing = 6
        rightStack.distribution = .fillEqually
        rightStack.widthAnchor.constraint(equalToConstant: 68).isActive = true
        let outer = UIStackView(
            arrangedSubviews: [leftStack, middleStack, rightStack])
        outer.axis = .horizontal
        outer.spacing = 6
        outer.distribution = .fill
        outer.alignment = .fill
        outer.isLayoutMarginsRelativeArrangement = true
        outer.layoutMargins = UIEdgeInsets(
            top: 4, left: 6, bottom: 6, right: 6)
        // Symbol strip ends where the 7-9 row ends; the back
        // key lines up with the 符号/0/. row.
        NSLayoutConstraint.activate([
            symbolScroll.bottomAnchor.constraint(
                equalTo: middleRowStacks[2].bottomAnchor),
            backKey.topAnchor.constraint(
                equalTo: middleRowStacks[3].topAnchor)
        ])
        return outer
    }

    private func makeEmojiPanel() -> UIView {
        let panelView = EmojiPanelView()
        panelView.onBack = { [weak self] in
            guard let self else { return }
            self.showPanel(self.emojiReturnPanel)
        }
        panelView.onDelete = { [weak self] in _ = self?.deleteStep() }
        panelView.onPick = { [weak self] emoji in
            guard let self else { return }
            self.feedback()
            self.commitBuffer()
            self.textDocumentProxy.insertText(emoji)
        }
        return panelView
    }

    private func makeClipboardPanel() -> UIView {
        let panelView = ClipboardPanelView()
        panelView.hasFullAccess = hasFullAccess
        panelView.onPick = { [weak self] text in
            guard let self else { return }
            self.commitBuffer()
            self.textDocumentProxy.insertText(text)
            // No ClipboardStore.add here: picking an existing
            // entry must not move it to the top of the history.
        }
        panelView.onPickWord = { [weak self] text in
            guard let self else { return }
            self.commitBuffer()
            self.textDocumentProxy.insertText(text)
        }
        panelView.onBack = { [weak self] in self?.showPanel(.letters) }
        clipboardPanel = panelView
        panelView.reload()
        ClipboardStore.shared.loadIfNeeded { [weak self] in
            guard let self, self.panel == .clipboard else { return }
            self.clipboardPanel?.hasFullAccess = self.hasFullAccess
            self.clipboardPanel?.reload()
        }
        return panelView
    }

    private func makeSymbolPanel() -> UIView {
        let panelView = SymbolPanelView()
        panelView.onPick = { [weak self] symbol in
            guard let self else { return }
            self.feedback()
            self.commitBuffer(clearCalc: false)
            self.insertPairedSymbol(symbol)
            if !self.calcBuffer.isEmpty, symbol.count == 1,
               "+-×÷%().0123456789".contains(symbol) {
                self.calcBuffer += symbol
                self.refreshTopBar()
            } else {
                self.calcBuffer = ""
                self.refreshTopBar()
            }
        }
        panelView.onBack = { [weak self] in self?.showPanel(.letters) }
        panelView.onNumbers = { [weak self] in self?.showPanel(.numbers) }
        panelView.onDelete = { [weak self] in _ = self?.deleteStep() }
        return panelView
    }

    /// Register the cat pat hook. Idempotent and
    /// self-healing: the hook is a single static slot
    /// shared by every retained controller, so another
    /// controller appearing/disappearing can steal or
    /// clear it while this one stays on screen -- then
    /// no press ever woke the cat and it sat ducked on
    /// the O/P keys with faded arms (user 2026-12-15).
    /// Re-asserted from refreshTopBar (typing path)
    /// whenever the slot is not ours.
    private func registerCatPatHook() {
        guard Settings.catPaw, isOnScreen else { return }
        if KeyButton.onAnyKeyPressOwner
            == ObjectIdentifier(self),
           KeyButton.onAnyKeyPress != nil {
            return
        }
        KeyButton.onAnyKeyPressOwner = ObjectIdentifier(self)
        KeyButton.onAnyKeyPress = { [weak self] key in
            guard let self, self.isOnScreen,
                  self.panel == .letters
                    || self.panel == .numbers,
                  self.expandOverlay.isHidden
            else { return }
            let frame = key.convert(key.bounds, to: self.view)
            self.catView.pat(keyFrame: frame)
        }
    }

    private func applyCatSetting() {
        if Settings.catPaw {
            catView.start(style: .saved)
            registerCatPatHook()
        } else {
            catView.stop()
            if KeyButton.onAnyKeyPressOwner
                == ObjectIdentifier(self) {
                KeyButton.onAnyKeyPress = nil
                KeyButton.onAnyKeyPressOwner = nil
            }
        }
        refreshCatVisibility()
    }

    /// The cat only perches over the typing panels; heavy
    /// panels (settings/clipboard/emoji/symbols) hide it.
    private func refreshCatVisibility() {
        catView.isHidden = !Settings.catPaw
            || !(panel == .letters || panel == .numbers)
    }

    private func applyLeavesSetting() {
        leavesView.setStyle(.saved)
        if Settings.fallingLeaves {
            leavesView.start()
        } else {
            leavesView.stop()
        }
    }

    /// Drop the decoded background image and restore
    /// default glass parameters. Idempotent; the next
    /// applyAppearanceSetting reloads if still enabled.
    private func releaseBackgroundImage() {
        backgroundImageView.image = nil
        backgroundImageView.isHidden = true
        backgroundDimView.isHidden = true
        appearanceSignature = ""
        if KeyStyle.backgroundActive {
            KeyStyle.backgroundActive = false
            applyKeyStyleToTree()
        }
    }

    private func applyKeyStyleToTree() {
        // Never force-load the view from a memory
        // pressure callback on a pre-created controller.
        guard viewTreeBuilt else { return }
        func walk(_ view: UIView) {
            if let key = view as? KeyButton {
                key.applyStyle()
            } else if let key = view as? DeleteKey {
                key.applyStyle()
            }
            for subview in view.subviews { walk(subview) }
        }
        walk(view)
    }

    /// Custom colours + background image, applied on
    /// appear when the settings signature changed.
    /// Colour objects are parsed once here and cached;
    /// per-key paths only read the cached UIColors.
    /// Clearing the image in the host app lands here
    /// as enabled=false / file gone: image released,
    /// glass restored to default parameters.
    private func applyAppearanceSetting() {
        let stamp: String
        if let url = KeyboardBackground.fileURL,
           let attrs = try? FileManager.default
               .attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber,
           let modified = attrs[.modificationDate] as? Date {
            stamp = "\(size.intValue)-\(modified.timeIntervalSince1970)"
        } else {
            stamp = "none"
        }
        let signature = [
            Settings.colorPrimaryHex ?? "-",
            Settings.colorCandidateHex ?? "-",
            Settings.colorKeyHex ?? "-",
            Settings.keyboardBackgroundEnabled ? "bg" : "nobg",
            String(Settings.keyboardBackgroundDim),
            stamp,
        ].joined(separator: "|")
        guard signature != appearanceSignature else { return }
        appearanceSignature = signature
        primaryTextColor = KeyboardColorHex.color(
            Settings.colorPrimaryHex) ?? .systemGreen
        candidateTextColor = KeyboardColorHex.color(
            Settings.colorCandidateHex) ?? .label
        KeyStyle.keyColor = KeyboardColorHex.color(
            Settings.colorKeyHex)
        previewLabel.textColor = primaryTextColor
        cloudTitleCache.removeAll()
        let showBackground = Settings.keyboardBackgroundEnabled
            && KeyboardBackground.exists
        if showBackground {
            // One decode, replacing any previous image;
            // the old bitmap is released with the swap.
            backgroundImageView.image =
                KeyboardBackground.loadImage()
        } else {
            backgroundImageView.image = nil
        }
        let active = backgroundImageView.image != nil
        backgroundImageView.isHidden = !active
        backgroundDimView.isHidden = !active
        backgroundDimView.backgroundColor = UIColor(
            white: 0, alpha: CGFloat(
                Settings.keyboardBackgroundDim))
        KeyStyle.backgroundActive = active
        applyKeyStyleToTree()
        // Candidate colours may have changed under an
        // unchanged visible list; force one rebuild.
        lastVisibleSignature = ""
        stripSignature = ""
        refreshTopBar()
    }

    /// Requests the host app queued in shared settings:
    /// dictionary files and the model live in this
    /// container, so the app only sets flags and the
    /// keyboard executes them on appear.
    private func runPendingRequests() {
        if Settings.pendingModelDownload {
            Settings.pendingModelDownload = false
            // Fresh state arrives via completion; reading
            // `state` here would see the previous value.
            VimeMLReranker.shared.refreshState { fresh in
                if fresh == .notDownloaded
                    || fresh == .updateAvailable {
                    VimeMLReranker.shared.downloadModel()
                }
            }
        }
        let bulk = Settings.pendingBulkImport
        if !bulk.isEmpty {
            Settings.pendingBulkImport = []
            ClipboardStore.shared.addMany(bulk)
        }
        guard Settings.pendingDictionaryUpdate, hasFullAccess
        else { return }
        Settings.pendingDictionaryUpdate = false
        Engine.shared.fetchCatalog { result in
            guard case .success(let dictionaries) = result
            else { return }
            let needsBase = !Engine.shared.hasDictionary
            var pending: [CloudDictionary] = []
            if needsBase, let base = dictionaries.first(
                where: { !$0.isAddon }) {
                pending.append(base)
            } else {
                pending += dictionaries.filter {
                    !$0.isAddon
                        && Engine.shared.importedVersion($0) != nil
                        && Engine.shared.importedVersion($0) != $0.version
                }
            }
            pending += dictionaries.filter {
                $0.isAddon
                    && Engine.shared.importedVersion($0) != $0.version
            }
            func step(_ index: Int) {
                guard index < pending.count else { return }
                if pending[index].isAddon,
                   !Engine.shared.hasDictionary {
                    step(index + 1)
                    return
                }
                Engine.shared.importDictionary(pending[index]) { _ in
                    step(index + 1)
                }
            }
            step(0)
        }
    }

    private func makeSettingsPanel() -> UIView {
        let panelView = SettingsPanelView(intensity: hapticIntensity, hasFullAccess: hasFullAccess)
        panelView.onCopyPerfLog = { [weak self] in
            // Copy-click footprint stamp: separates the
            // panel's own residency from the diagnose
            // transient it triggers (diagnoseLine).
            PerfLog.diagnoseLine = String(
                format: "diagnose: copyClick mem=%.1fMB",
                PerfLog.footprintMB())
            self?.publishSubsystemStats()
            VimeMLReranker.shared.diagnoseOnDemand()
        }
        panelView.onIntensityChanged = { [weak self] value in
            guard let self else { return }
            // In-memory only while dragging; the suite write
            // happens on touch-up (onIntensityCommitted).
            // Preview vibration throttled: valueChanged fires
            // per frame and each impact+prepare is work the
            // drag does not need at 60Hz.
            self.hapticIntensity = value
            let now = Date()
            if now.timeIntervalSince(self.lastSliderFeedbackAt)
                >= 0.04 {
                self.lastSliderFeedbackAt = now
                self.feedback()
            }
        }
        panelView.onIntensityCommitted = { [weak self] value in
            guard let self else { return }
            self.hapticIntensity = value
            Settings.hapticIntensity = value
            self.feedback()
        }
        panelView.onHeightChanged = { [weak self] value in
            let clamped = min(max(value, 260), 360)
            self?.heightConstraint?.constant = clamped
            self?.maxHeightConstraint?.constant = clamped
        }
        return panelView
    }

    /// Insert a symbol, auto-completing paired symbols: typing the
    /// left half inserts both halves with the cursor in the middle.
    private func insertPairedSymbol(_ symbol: String) {
        let closing: [String: String] = [
            "\"": "\"", "'": "'", "“": "”", "‘": "’",
            "《": "》", "「": "」", "『": "』", "（": "）",
            "(": ")", "[": "]", "{": "}", "<": ">",
            "【": "】", "〈": "〉", "〔": "〕", "〖": "〗",
            "［": "］", "｛": "｝"]
        if let right = closing[symbol] {
            textDocumentProxy.insertText(symbol + right)
            textDocumentProxy.adjustTextPosition(byCharacterOffset: -1)
            return
        }
        textDocumentProxy.insertText(symbol)
        let pairs = ["（）", "【】", "《》", "〈〉", "「」", "『』",
                     "〔〕", "〖〗", "［］", "｛｝", "()", "[]", "{}",
                     "<>", "\"\"", "''", "“”", "‘’"]
        if pairs.contains(symbol) {
            textDocumentProxy.adjustTextPosition(byCharacterOffset: -1)
        }
    }

    // MARK: - Input actions

    /// Haptic feedback only, no keyboard sound. Intensity is adjustable
    /// in the settings panel; 0 turns it off. Needs Full Access on iOS.
    /// One prepared rigid generator reused for every key press:
    /// creating a generator per tap adds latency, which reads as a
    /// soft membrane instead of a solid key.
    private let hapticGenerator = UIImpactFeedbackGenerator(style: .rigid)

    private func feedback(scale: Double = 1) {
        guard hasFullAccess, hapticIntensity > 0.01 else { return }
        hapticGenerator.impactOccurred(
            intensity: CGFloat(min(1, hapticIntensity * scale)))
        hapticGenerator.prepare()
    }

    private func letterTapped(_ letter: String) {
        let perfT0 = CFAbsoluteTimeGetCurrent()
        defer { PerfLog.record(&PerfLog.key, perfT0) }
        pendingPaste = nil
        feedback()
        calcBuffer = ""
        clearLLMSuggestions(refresh: false)
        if chineseMode && !shiftOn && !capsLock {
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
        }
    }

    private func shiftTapped() {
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
    private func appendCalc(_ text: String) {
        commitBuffer(clearCalc: false)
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
    private func spaceTapped()
        -> (undo: (() -> Void)?, commit: (() -> Void)?) {
        flushCandidateRefresh()
        feedback()
        if buffer.isEmpty, let first = assocSuggestions.first {
            // Space commits the first association word; a literal space
            // only comes after the association bar is cleared (the x).
            let assocBefore = assocSuggestions
            let llmMarkedBefore = llmMarkedWords
            let modelMarkedBefore = modelMarkedWords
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
                self.modelMarkedWords = modelMarkedBefore
                self.lastCommittedWord = lastWordBefore
                self.refreshTopBar()
            }
            return (undo, result.commitLearning)
        } else if buffer.isEmpty, let first = calcCandidates.first {
            let expression = calcBuffer
            selectCalcCandidate(first)
            let undo: () -> Void = { [weak self] in
                guard let self, self.buffer.isEmpty,
                      self.calcBuffer.isEmpty,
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
            refreshTopBar()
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
                self.refreshTopBar()
            }
            return (undo, nil)
        }
    }

    /// Tap is send: commit the best candidate, then return. In a
    /// send/search field the host treats the return as send.
    private func returnTapped() {
        flushCandidateRefresh()
        if !buffer.isEmpty {
            // Return while composing commits the raw letters (nihk).
            insertRawLetters()
            return
        }
        commitBuffer()
        calcBuffer = ""
        clearLLMSuggestions()
        textDocumentProxy.insertText("\n")
        refreshTopBar()
    }

    /// Long press is newline.
    private func newlineTapped() {
        feedback()
        if !buffer.isEmpty {
            insertRawLetters()
            return
        }
        commitBuffer()
        calcBuffer = ""
        textDocumentProxy.insertText("\n")
        refreshTopBar()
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
    private var shouldDeferStripRefresh: Bool {
        if candidateExpanded { return false }
        if pendingTouchDownCount > 0 { return true }
        return Date().timeIntervalSince(lastKeyAt) < Self.stripDeferWindow
    }

    /// One refresh after the window. Rescheduled by every
    /// deferred landing, so a burst collapses to a single
    /// rebuild. Surfaces a cached LLM sentence and merges cloud
    /// words first: those were stored without a strip rebuild,
    /// and refreshing alone would show the unmerged list.
    private func scheduleDeferredStripRefresh() {
        stripRefreshTimer?.invalidate()
        stripRefreshTimer = Timer.scheduledTimer(
            withTimeInterval: Self.stripDeferWindow, repeats: false
        ) { [weak self] _ in
            guard let self else { return }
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
    private func scheduleIdleArenaRelief() {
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
            self.performArenaRelief(releaseScratch: true)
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
        releaseScratch: Bool = false
    ) {
        lastIdleRelief = Date()
        // Expand pool is reuse, not residence: at sweep
        // time keep only a strip-sized warm set (device
        // candBtn 108 in the mem 55.3 log, pool quota 96
        // plus strip). Next expansion re-pools on demand,
        // chunked, so no typing-path cost. Same quota
        // mechanism as hide/close, tighter button cap;
        // expand-full list clears through the registry.
        if !candidateExpanded {
            trimExpandPoolsToQuota(buttonCap: 32)
            cacheRegistry.clear(group: "expandFull")
        }
        // Idle sweep only (never the commit sweep,
        // which lands right before the next
        // association decode): release the phrase
        // scratch pool through the same trimPrefill
        // mechanism hide uses, then counted relief
        // after the pages are free. The pool was
        // the largest on-screen transient resident
        // (~7MB) and pinned arena pages through
        // every relief in long sessions.
        if releaseScratch {
            VimeMLReranker.shared.trimPhraseScratch {
                ArenaRelief.boundary(counted: true)
            }
        } else {
            ArenaRelief.boundary(counted: true)
        }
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
    private func scheduleCommitArenaRelief() {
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

    private func scheduleCandidateRefresh() {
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
        let expandedSnapshot = candidateExpanded
        let filterSnapshot = expandFilterConsumed
        candidateRefreshScheduled = true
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
            let dictGeneration = (quanpinSnapshot
                ? 1_000_000 : 0)
                + QuanpinEngine.shared.generation
            let perfT0 = CFAbsoluteTimeGetCurrent()
            let result = self.engineCandidates(
                for: snapshot, previousWord: previousWord,
                quanpin: quanpinSnapshot)
            PerfLog.recordCompute(
                perfT0, bufferCount: snapshot.count,
                quanpin: quanpinSnapshot)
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
                    quanpin: quanpinSnapshot)
                PerfLog.recordStage(
                    quanpinSnapshot ? "full-qp" : "full-sp",
                    fullT0)
            }
            DispatchQueue.main.async {
                self.candidateStateLock.lock()
                let still = self.candidateGeneration
                self.candidateStateLock.unlock()
                guard still == generation, self.buffer == snapshot else { return }
                self.candidateRefreshScheduled = false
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
            }
        }
    }

    /// Space and return need the candidates for the buffer as it
    /// is right now. Compute on this thread and invalidate any
    /// search already queued, so a late result cannot overwrite
    /// the list this commit just used. Always rebuilds the strip:
    /// the caller is committing or tapping, not mid-burst.
    private func flushCandidateRefresh() {
        let perfT0 = CFAbsoluteTimeGetCurrent()
        defer { PerfLog.record(&PerfLog.flush, perfT0) }
        candidateStateLock.lock()
        candidateGeneration &+= 1
        candidateStateLock.unlock()
        candidateRefreshScheduled = false
        dismissResetPopup()
        // Already showing this buffer's result against the
        // current dictionary: recomputing on the main thread
        // (and waiting on the engine lock) is pure hitch, and
        // select paths flush constantly.
        if candidatesBuffer == buffer,
           candidatesDictGeneration == engineGeneration {
            mergeCloudDictCandidates(refresh: false)
            updateComposingPreview()
            refreshTopBar()
            return
        }
        candidates = engineCandidates(
            for: buffer, previousWord: lastCommittedWord)
        applyRerankCarry()
        candidatesBuffer = buffer
        candidatesDictGeneration = engineGeneration
        mergeCloudDictCandidates(refresh: false)
        updateComposingPreview()
        refreshTopBar()
    }

    /// Tap on the strip / unfiltered grid. If the list still
    /// belongs to a previous buffer (async search not landed),
    /// flush first and pick the same position in the fresh
    /// list instead of committing a stale word under the
    /// wrong code.
    private func selectCandidateTapped(_ candidate: Candidate,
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

    private func refreshCandidates() {
        flushCandidateRefresh()
        requestLLMSentence()
        requestCloudDictCandidates()
    }

    // MARK: - Cloud dictionary candidates (云端词库候选;
    // not cloud LLM association, which is the green star)

    private var cloudDictCandidatesEnabled: Bool {
        // The endpoint indexes both keys: mode=shuangpin
        // matches the natural code, mode=quanpin matches
        // concatenated pinyin and the initials (jianpin)
        // key. Only the typed buffer and the mode are sent.
        Settings.cloudCandidates
    }

    /// Debounced cloud lookup for the current buffer. Local
    /// candidates never wait on this: the response merges into
    /// the list when it lands, and any failure is silent.
    /// Only the pinyin code itself is sent.
    private func requestCloudDictCandidates() {
        cloudDictTask?.cancel()
        cloudDictGeneration &+= 1
        let generation = cloudDictGeneration
        let snapshot = buffer
        let quanpin = isQuanpin
        // Stored cloud words stay valid while the buffer
        // extends their snapshot: they become partial
        // candidates for the longer buffer instead of
        // vanishing the moment typing continues (the
        // 2026-12-16 device log merged 2 cloud words the
        // user never saw -- continuous typing cleared
        // them before the strip could show them).
        if cloudDictQuanpin != quanpin
            || !(cloudDictBuffer.map {
                snapshot.hasPrefix($0)
            } ?? false) {
            cloudDictBuffer = nil
            cloudDictCandidates = []
        }
        // Single syllables are fully covered locally; the cloud
        // only earns its latency on words and phrases. Network
        // in a keyboard extension needs Full Access.
        guard cloudDictCandidatesEnabled, hasFullAccess,
              Date() >= cloudDictRetryAfter,
              // Shuangpin: two syllables. Quanpin: three
              // letters is already a three-char jianpin word.
              snapshot.count >= (quanpin ? 3 : 4),
              snapshot.count <= 40,
              snapshot.allSatisfy({ $0.isLowercase && $0.isASCII })
        else {
            // Diagnostic: a long-enough buffer that never
            // reaches the request (disabled setting, no
            // full access, retry suppression) must be
            // visible in the log, not silent.
            if snapshot.count >= (quanpin ? 3 : 4) {
                PerfLog.recordCounter("cloudSkip")
                PerfLog.cloudLine =
                    "cloudDict: skip q=\(snapshot) "
                    + "enabled=\(cloudDictCandidatesEnabled) "
                    + "fullAccess=\(hasFullAccess) "
                    + "retryWait="
                    + "\(Date() < cloudDictRetryAfter)"
            }
            return
        }
        if cloudDictBuffer == snapshot {
            mergeCloudDictCandidates()
            return
        }
        cloudDictTask = Task { [weak self] in
            // 120ms debounce: a pause is the trigger, not a
            // wait. The user pays traffic for these words;
            // at 400ms continuous typing never paused long
            // enough at a word-length buffer for the cloud
            // to surface at all. Heat still stretches it.
            let debounceMs: UInt64 = [120, 600, 1200][self?.heatTier ?? 0]
            try? await Task.sleep(
                nanoseconds: debounceMs * 1_000_000)
            // A newer buffer cancels this task; the generation
            // and buffer are re-checked on the main actor when
            // the response lands.
            guard !Task.isCancelled, let self else { return }
            // Segment queries for long buffers: the whole
            // sentence code exact-matches nothing in the
            // cloud dictionary (device log: q=hdypiull
            // returned=0), so also query the word-length
            // prefixes -- their exact words merge as
            // partial candidates. At most two extra
            // requests, same endpoint and privacy shape
            // (code prefixes only, never context text;
            // context scoring stays on-device in rerank).
            var queries = [snapshot]
            if quanpin {
                if snapshot.count > 8 {
                    queries.append(
                        String(snapshot.prefix(8)))
                }
            } else {
                for length in [6, 4]
                where snapshot.count > length {
                    queries.append(
                        String(snapshot.prefix(length)))
                }
            }
            func makeRequest(_ query: String) -> URLRequest? {
                var components = URLComponents(
                    string: "https://jtcdm.xyz/shuangpin/cloud")!
                components.queryItems = [
                    URLQueryItem(name: "q", value: query),
                    URLQueryItem(name: "limit", value: "20"),
                    URLQueryItem(name: "mode",
                                 value: quanpin ? "quanpin"
                                                : "shuangpin")
                ]
                guard let url = components.url else {
                    return nil
                }
                var request = URLRequest(url: url)
                request.timeoutInterval = 2.5
                return request
            }
            guard makeRequest(snapshot) != nil
            else { return }
            // 2.5s, not 0.8s: the debounce already gates
            // request rate, and a cold TLS handshake plus
            // a slow radio leg routinely eats 0.8s whole
            // (2026-12-16: yellow cloud never appeared in
            // either mode; server-side lookup is ~1ms, the
            // budget died in transit and every failure
            // also armed the 5s retry suppression).
            // Stale responses are dropped by generation,
            // so a longer budget cannot merge late words
            // into a newer buffer.
            struct CloudWord: Decodable {
                let word: String
                let score: Int
                let consumed: Int
            }
            PerfLog.recordCounter("cloudReq")
            let fetchT0 = CFAbsoluteTimeGetCurrent()
            // (query, word) pairs: a segment word's consumed
            // is its own query length, so it lands as a
            // partial candidate of the full buffer.
            var fetched: [(String, CloudWord)] = []
            do {
                for query in queries {
                    guard let segmentRequest =
                        makeRequest(query) else { continue }
                    let (data, response) = try await Self
                        .cloudDictSession
                        .data(for: segmentRequest)
                    let status = (response
                        as? HTTPURLResponse)?
                        .statusCode ?? -1
                    guard status == 200 else {
                        throw URLError(.badServerResponse)
                    }
                    let decoded = try JSONDecoder().decode(
                        [CloudWord].self, from: data)
                    fetched += decoded.map { (query, $0) }
                }
            } catch {
                // A cancelled task is a newer buffer, not a
                // failure: it must not arm retry suppression
                // or pollute the failure counters.
                guard !Task.isCancelled else { return }
                PerfLog.recordCounter("cloudFail")
                PerfLog.cloudLine = String(
                    format: "cloudDict: fail q=%@ mode=%@ "
                        + "ms=%.0f err=%@",
                    snapshot, quanpin ? "quanpin" : "shuangpin",
                    (CFAbsoluteTimeGetCurrent() - fetchT0)
                        * 1000,
                    String(describing: error))
                await MainActor.run {
                    if generation == self.cloudDictGeneration {
                        self.cloudDictRetryAfter =
                            Date().addingTimeInterval(5)
                    }
                }
                return
            }
            PerfLog.recordCounter("cloudOK")
            let fetchMs = (CFAbsoluteTimeGetCurrent()
                - fetchT0) * 1000
            await MainActor.run {
                // The buffer may have grown during the
                // fetch; the words are still valid partial
                // candidates for the extended buffer.
                guard generation == self.cloudDictGeneration,
                      self.buffer.hasPrefix(snapshot),
                      self.isQuanpin == quanpin else { return }
                self.cloudDictBuffer = snapshot
                self.cloudDictQuanpin = quanpin
                // Exact matches only: long-word prefix
                // completions from the server (条码标签 for
                // tc'ma) are dropped, same as the local lane.
                var seenWords = MergeTable<String, Bool>(
                    policy: .firstWins)
                self.cloudDictCandidates =
                    fetched.compactMap { query, item in
                    guard !item.word.isEmpty,
                          item.consumed <= query.count,
                          seenWords.offer(item.word, true)
                    else { return nil }
                    return Candidate(
                        text: item.word,
                        consumed: min(max(item.consumed, 1),
                                      query.count),
                        score: item.score,
                        source: .cloudDict)
                }
                PerfLog.cloudLine = String(
                    format: "cloudDict: ok q=%@ mode=%@ "
                        + "ms=%.0f returned=%d kept=%d words=%@",
                    snapshot,
                    quanpin ? "quanpin" : "shuangpin",
                    fetchMs, fetched.count,
                    self.cloudDictCandidates.count,
                    self.cloudDictCandidates
                        .prefix(5).map(\.text)
                        .joined(separator: "/"))
                self.mergeCloudDictCandidates()
            }
        }
    }

    /// Cloud quality gate, before any position claim.
    /// Cloud scores share the local log-frequency scale,
    /// but 98% of cloud rows sit at the 3800 floor (no
    /// frequency evidence): offline audit of 400 sampled
    /// two-syllable codes found floor words are mostly
    /// junk next to a local exact word, while score>=4500
    /// words carry real frequency. So: a strong cloud
    /// word (score>=4500) always earns the head; a floor
    /// word merges only into a coverage gap (no local
    /// exact candidate for its consumed length) or as a
    /// 3+ character exact word, where an exact cloud hit
    /// is itself evidence. Quality first -- only then
    /// does position get aggressive.
    private static func cloudWordPassesGate(
        _ cloud: Candidate, localExactConsumed: Set<Int>,
        localFullConsumed: Set<Int>
    ) -> Bool {
        if cloud.score >= 4500 { return true }
        // Floor word (no frequency evidence): only a
        // real coverage gap earns it a slot. The gap
        // test must not key on exact source alone --
        // merged-engine lists carry the full reading
        // as beam/phrase too, and a floor word slipped
        // past the exact-only test into the rerank
        // head next to a strong local word
        // (1.0.13 device: floor cloud word at b13
        // beside the exact top choice).
        if !localExactConsumed.contains(cloud.consumed),
           !localFullConsumed.contains(cloud.consumed) {
            return true
        }
        return cloud.text.count >= 3 && cloud.score >= 3800
            && !localFullConsumed.contains(cloud.consumed)
    }

    /// Merge stored cloud words into a candidate list:
    /// quality-gated, then straight into the visible
    /// head (index 1, or index 0 when a full-consumed
    /// strong cloud word outscores the local first
    /// choice on the shared scale). Never duplicates a
    /// word the list already shows (a local word keeps
    /// its local identity; the marker means the cloud
    /// supplied it). Shared by the strip list and the
    /// expanded grid so the marker and position agree
    /// on every presentation path. Returns merged count.
    @discardableResult
    private func mergeCloudDictCandidates(
        into list: inout [Candidate]
    ) -> Int {
        guard cloudDictQuanpin == isQuanpin,
              let stored = cloudDictBuffer,
              buffer.hasPrefix(stored),
              !cloudDictCandidates.isEmpty
        else { return 0 }
        var seen = MergeTable<String, Bool>(
            policy: .firstWins)
        var localExactConsumed = Set<Int>()
        var localFullConsumed = Set<Int>()
        for candidate in list {
            seen.offer(candidate.text, true)
            if candidate.source == .exact {
                localExactConsumed.insert(candidate.consumed)
            }
            if candidate.source != .cloudDict,
               candidate.consumed == buffer.count {
                localFullConsumed.insert(candidate.consumed)
            }
        }
        let gated = cloudDictCandidates
            .filter {
                Self.cloudWordPassesGate(
                    $0,
                    localExactConsumed: localExactConsumed,
                    localFullConsumed: localFullConsumed)
            }
            .sorted { $0.score > $1.score }
        var insertAt = min(1, list.count)
        // Coverage discipline: a partial-coverage
        // cloud word merges below the best
        // full-coverage exact / clean local candidate,
        // never above it.
        if gated.first.map({ $0.consumed < buffer.count })
            == true,
           let fullAt = list.firstIndex(where: {
               $0.consumed == buffer.count
                   && !$0.source.isCorrection
           }), fullAt >= insertAt {
            insertAt = fullAt + 1
        }
        if let best = gated.first,
           best.consumed == buffer.count,
           best.score >= 4500,
           let top = list.first,
           top.source == .exact,
           best.score > top.score {
            insertAt = 0
        }
        var merged = 0
        for cloud in gated {
            guard merged < 3,
                  seen.offer(cloud.text, true) else { continue }
            list.insert(cloud, at: insertAt)
            insertAt += 1
            merged += 1
        }
        return merged
    }

    /// Strip-list merge with refresh handling.
    /// Idempotent: safe to call after every local refresh.
    private func mergeCloudDictCandidates(refresh: Bool = true) {
        guard candidatesBuffer == buffer else { return }
        let merged = mergeCloudDictCandidates(into: &candidates)
        guard merged > 0 else { return }
        PerfLog.recordCounter("cloudMerged", by: merged)
        // refresh:false callers rebuild or schedule themselves
        // (local landing, flush, the timer); scheduling here too
        // left a stray timer that rebuilt the strip after commit.
        if shouldDeferStripRefresh {
            if refresh { scheduleDeferredStripRefresh() }
        } else if refresh {
            refreshTopBar()
        }
    }

    // MARK: - Local model rerank

    private var localRerankEnabled: Bool {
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
    private func requestRerank() {
        // Debounce: model inference is ~20ms of CPU competing
        // with candidate computation on every keystroke, and
        // its result is discarded when the next key lands
        // first. Only score once typing pauses briefly.
        rerankWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.runRerank()
        }
        rerankWork = work
        // 120ms debounce kept (responsiveness), plus an 800ms
        // minimum interval between inferences: sustained
        // typing otherwise ran the model dozens of times a
        // minute, heating the phone into thermal throttling
        // -- the lag users felt while per-key timings looked
        // fine. Within the interval only the latest buffer's
        // work item survives (cancel above).
        let sinceLast = Date().timeIntervalSince(lastRerankAt)
        // Heat: fair stretches the minimum interval to 2s
        // (serious already skips inference in runRerank).
        let minInterval = [0.8, 2.0, 2.0][heatTier]
        let debounce = [0.12, 0.25, 0.25][heatTier]
        let delay = max(debounce, minInterval - sinceLast)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay,
                                      execute: work)
    }

    private func runRerank() {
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
        // code are pinned into the top 3 after reranking: the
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
        let applyRerank = { [weak self] (
            scores: [Double?]?, meta: String
        ) in
            guard let self, generation == self.rerankGeneration,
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
            var order = self.candidates.map(\.text)
            let scoredSlots = head.indices.filter {
                effectiveScores[$0] != nil || !gram.isEmpty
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
                // Model override for beam sentences: past a
                // 2-nat deficit to the best beam sentence of the
                // group, each further nat costs another beam
                // weight, so a clear model verdict outweighs a
                // context-free learned codeBoost (uejiyivs:
                // 涉及一种 boost 2400 vs 设计一种 1600 won by 83
                // while the model preferred 设计一种 by 3.6
                // nats). Key-based, so the sort order stays a
                // strict weak ordering. Exact words, learned
                // phrases and correction lanes are not
                // touched; pins below still apply.
                let beamBest = slots.filter {
                    head[$0].source == .beamClean
                }.compactMap { effectiveScores[$0] }.max()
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
                func blend(_ slot: Int) -> Double {
                    let model = effectiveScores[slot] ?? 0
                    var key = model
                        * Self.rerankWeight(for: head[slot].source)
                        + Double(head[slot].score)
                    if head[slot].source == .exact
                        || head[slot].source == .cloudDict {
                        key += Self.rerankExactExtraWeight
                            * (model - exactMeanLogp)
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
                    if head[slot].source == .beamClean,
                       let beamBest {
                        key -= Self.rerankBeamWeight
                            * max(0, beamBest - model
                                - Self.rerankOverrideMargin)
                    }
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
                // below may still pull a tail candidate into
                // the top 3: strong personal learning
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
                let rankedTop = topMembers.sorted {
                    blend($0) > blend($1)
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
            // Pin learned words into the top 3, keeping their
            // relative reranked order. Coverage
            // discipline: a partial-coverage pin never
            // jumps over the best full-coverage exact /
            // clean candidate -- typing a whole phrase
            // must not surface a single char first.
            let bestFullAt = order.firstIndex { text in
                head.first(where: { $0.text == text })
                    .map {
                        $0.consumed == snapshot.count
                            && !$0.source.isCorrection
                    } ?? false
            }
            for word in pinned.reversed() {
                guard let at = order.firstIndex(of: word),
                      at >= 3 else { continue }
                let pinConsumed = head.first(
                    where: { $0.text == word })?.consumed
                    ?? snapshot.count
                var target = 2
                if pinConsumed < snapshot.count,
                   let bestFullAt, bestFullAt >= target {
                    target = bestFullAt + 1
                }
                guard at > target else { continue }
                order.remove(at: at)
                order.insert(word, at: target)
            }
            // Final-order coverage discipline (see
            // coverageDisciplined): rerank slot
            // reordering ranks within consumed groups,
            // so a partial group holding head slots can
            // still surface single chars over the whole
            // phrase; the applied order passes the same
            // guarantee as the engine list.
            var byText: [String: Candidate] = [:]
            for c in self.candidates
            where byText[c.text] == nil {
                byText[c.text] = c
            }
            order = Self.coverageDisciplined(
                order, bufferCount: snapshot.count) {
                byText[$0]
            }
            PerfLog.recordRerankDetail(Self.rerankDetailText(
                buffer: snapshot, context: context, meta: meta,
                head: head, scores: effectiveScores,
                gramScores: gram, boosts: boosts,
                pinned: pinned, order: order,
                changed: order != self.candidates.map(\.text)))
            guard order != self.candidates.map(\.text) else {
                PerfLog.recordSegRerank(
                    buffer: snapshot, top: order,
                    applied: false)
                return
            }
            if self.shouldDeferStripRefresh {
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

    /// Model logp lead (nats) a beam sentence may trail the best
    /// beam sentence of its rerank group before the extra model
    /// weight applies (see runRerank).
    private static let rerankOverrideMargin = 2.0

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
                // Same override as runRerank: best beam sentence
                // logp among the same consumed length.
                var penalty = 0.0
                if candidate.source == .beamClean {
                    let best = head.indices.filter {
                        head[$0].source == .beamClean
                            && head[$0].consumed == candidate.consumed
                            && $0 < scores.count
                    }.compactMap { scores[$0] }.max() ?? logp
                    penalty = rerankBeamWeight * max(0, best - logp
                        - rerankOverrideMargin)
                }
                let gramTerm = index < gramScores.count
                    ? rerankGramWeight * gramScores[index] : 0
                line += String(format: " m=%.2f bl=%.0f", logp,
                               logp * rerankWeight(
                                   for: candidate.source)
                                   + Double(candidate.score)
                                   + gramTerm
                                   - penalty)
                if penalty > 0 {
                    line += String(format: " ov=-%.0f", penalty)
                }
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
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// Apply a stored rerank order if it still matches the
    /// buffer. Returns whether the list changed.
    @discardableResult
    private func applyPendingRerank() -> Bool {
        guard let pending = pendingRerank else { return false }
        pendingRerank = nil
        guard pending.buffer == buffer,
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

    /// Reorder candidates to match `order` (candidate texts).
    /// Candidates not named keep their relative order at the
    /// tail; nothing is dropped or duplicated.
    @discardableResult
    private func applyRerankOrder(_ order: [String]) -> Bool {
        var byText: [String: [Candidate]] = [:]
        for candidate in candidates {
            byText[candidate.text, default: []].append(candidate)
        }
        var reordered: [Candidate] = []
        for text in order {
            if var queue = byText[text], !queue.isEmpty {
                reordered.append(queue.removeFirst())
                byText[text] = queue
            }
        }
        for candidate in candidates
        where byText[candidate.text]?.isEmpty == false {
            // Leftovers (list changed since scoring): keep them
            // after the reranked head, in their current order.
            if let at = byText[candidate.text]?
                .firstIndex(where: {
                    $0.consumed == candidate.consumed
                        && $0.score == candidate.score
                }) {
                byText[candidate.text]?.remove(at: at)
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
        candidates = reordered
        return true
    }

    /// Re-apply the last top-changing rerank to a fresh engine
    /// list while the buffer only grew from the reranked one:
    /// move the first candidate starting with the winner ahead
    /// of the first starting with the loser (same consumed
    /// length and lane only, head 10). Ranking only; the next
    /// rerank result replaces it as before.
    private func applyRerankCarry() {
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
    private func currentLLMConfig() -> LLMConfig {
        if let cache = llmConfigCache,
           Date().timeIntervalSince(cache.at) < 5 {
            return cache.config
        }
        let config = LLMConfig.load()
        llmConfigCache = (Date(), config)
        return config
    }

    /// Insert a cached LLM sentence at index 1 without touching
    /// the strip. Returns whether it inserted. The fast-type
    /// timer calls this, then merges cloud, then rebuilds once:
    /// refreshing alone would show the unmerged list.
    private func insertPendingLLMSentence() -> Bool {
        let snapshot = buffer
        guard snapshot.count >= 8,
              isQuanpin || snapshot.count % 2 == 0,
              let cached = llmSentenceCache[snapshot],
              !candidates.contains(where: { $0.text == cached })
        else { return false }
        candidates.insert(
            Candidate(text: cached, consumed: snapshot.count,
                      score: candidates.first?.score ?? 0),
            at: min(1, candidates.count))
        return true
    }

    /// If a sentence was cached while a finger was down, insert it
    /// now that the strip is idle. No-op if the buffer changed or
    /// the sentence is already showing.
    private func surfacePendingLLMSentence() {
        if insertPendingLLMSentence() { refreshTopBar() }
    }

    private func requestLLMSentence() {
        sentenceTask?.cancel()
        let snapshot = buffer
        // Shuangpin buffers are code pairs (even length);
        // quanpin buffers are pinyin letters, any length
        // once long enough to be a sentence.
        guard snapshot.count >= 8,
              isQuanpin || snapshot.count % 2 == 0 else { return }
        if let cached = llmSentenceCache[snapshot],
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
            refreshTopBar()
            return
        }
        let config = currentLLMConfig()
        guard config.enabled else { return }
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
                guard let self, self.buffer == snapshot,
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
           let english = EnglishWordList.shared.lookup(buffer.lowercased()) {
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
    private func updateComposingPreview() {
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
    private func insertRawLetters() {
        suppressHostContextCheck = true
        textDocumentProxy.insertText(autoSpaced(buffer))
        suppressHostContextCheck = false
        buffer = ""
        composingHostContext = nil
        resetComposingPicks()
        refreshCandidates()
        refreshTopBar()
    }

    private func insertRawBuffer() {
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

    private func resetComposingPicks() {
        composingPickCode = ""
        composingPickText = ""
        composingPickCount = 0
    }

    private func selectCandidate(_ candidate: Candidate) {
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

    // MARK: - Auto spacing between Chinese and English / digits

    /// Context tail (text before the cursor) ending with the auto
    /// space inserted last, to recognise the user deleting it.
    private var autoSpaceTail: String?
    /// Context tail right after the user deleted an auto space. While
    /// the text before the cursor is exactly this, no auto space is
    /// added there again; typing on, deleting more or moving the
    /// cursor changes the context and ends it.
    private var autoSpaceSuppressedTail: String?
    /// The last English-mode letter came with an auto space.
    private var lastLetterAutoSpaced = false

    private static func isHan(_ character: Character) -> Bool {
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
    private static func spacedBoundaries(_ text: String) -> String {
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
    private static func keepContext(_ text: String) -> String {
        String(text.suffix(64))
    }

    /// The context autoSpaced worked from for the text it was just
    /// asked about (nil when it did not need one). Only meaningful
    /// right after that call.
    private var lastAutoSpaceContext: String?
    /// Text before the cursor right after our own insert, known
    /// without asking the host again. Set only while selectCandidate /
    /// selectAssoc run, so the read in scheduleLLMPrediction reuses it:
    /// at most one host read per commit.
    private var contextHint: String?
    /// Last known text before the cursor, refreshed whenever
    /// committedContextBefore() reads the host and after our
    /// own inserts. Rerank prefers this over a host read.
    private var cachedContextBefore: String?

    /// Text before the cursor (the last 64 characters). No marked text
    /// is ever in the host, so this is simply what the host reports.
    private func committedContextBefore() -> String {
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
    private func autoSpaced(_ text: String) -> String {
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

    private static func isMixedChineseEnglish(_ text: String) -> Bool {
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
    private func selectAssoc(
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
    private func showLocalAssociations() {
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
    private func invalidateLLMPrediction() {
        modelAssocWork?.cancel()
        modelAssocWork = nil
        llmGeneration += 1
        llmTask?.cancel()
        llmTask = nil
        modelAssocGeneration += 1
    }

    private func clearLLMSuggestions(refresh: Bool = true) {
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
    private func scheduleAssociations() {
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

    private func scheduleLLMPrediction() {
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
    private func commitBuffer(clearCalc: Bool = true) {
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

    private func deleteStep() -> String? {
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

    private func restoreStep() {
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

    private func updateToggleTitles() {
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
    private func correctTypedText() {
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

    private func updateReturnKeyTitle() {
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

extension KeyboardViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        // Expand tap wins outright; strip/gap pans must not also
        // run for a touch that expanded the grid.
        gestureRecognizer !== expandTapRecognizer
            && other !== expandTapRecognizer
    }

    /// The gap pan must never see touches that land on keys: a pan
    /// recognizer on an ancestor can delay or cancel the keys'
    /// touchesEnded, which froze key highlights and dropped letters
    /// during fast typing.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        if gestureRecognizer === expandTapRecognizer {
            // Only inside the visible expand zone (56x54 top-right).
            // Marker hidden (candidates <= 6 / no composition)
            // means no interception at all.
            guard !expandTouchOverlay.isHidden,
                  !buffer.isEmpty else { return false }
            return expandTouchOverlay.frame.contains(
                touch.location(in: view))
        }
        // The strip's own pan lives on candidateScroll; let it see
        // touches on the candidate buttons it must slide.
        if gestureRecognizer.view === candidateScroll { return true }
        if gestureRecognizer.view === expandScroll { return true }
        // The number pad's symbol column pan likewise lives on its
        // scroll view and must see touches on the symbol keys.
        if gestureRecognizer.view === numberSymbolScroll { return true }
        // Panels (clipboard etc.) own their gestures; the cursor pan
        // must not compete with swipe actions there.
        guard panel == .letters || panel == .numbers else { return false }
        let point = touch.location(in: view)
        // Candidate areas scroll on their own: never treat a drag
        // there as cursor sliding.
        if !expandOverlay.isHidden,
           expandOverlay.frame.contains(point) { return false }
        let stripFrame = candidateScroll.convert(
            candidateScroll.bounds, to: view)
        if stripFrame.contains(point)
            || topBar.frame.contains(point) { return false }
        let hit = view.hitTest(point, with: nil)
        return !(hit is KeyButton) && !(hit is DeleteKey)
            && !(hit is UIButton)
    }
}


extension KeyboardViewController {
    /// Long press (1s) only reveals a "重置词频" button above the
    /// candidate; the reset itself happens when that button is tapped.
    @objc func candidateLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began,
              let button = gesture.view as? CandidateButton,
              let word = button.resetWord else { return }
        button.didLongPressReset = true
        feedback(scale: 1.5)
        showResetPopup(for: word, above: button)
    }

    private func showResetPopup(for word: String, above candidate: UIButton) {
        dismissResetPopup()
        resetPopupWord = word
        let popup = UIButton(type: .system)
        popup.setTitle("重置词频", for: .normal)
        popup.setTitleColor(.white, for: .normal)
        popup.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        popup.backgroundColor = UIColor.black.withAlphaComponent(0.82)
        popup.layer.cornerRadius = 15
        popup.layer.shadowColor = UIColor.black.cgColor
        popup.layer.shadowOpacity = 0.25
        popup.layer.shadowRadius = 6
        popup.layer.shadowOffset = CGSize(width: 0, height: 2)
        popup.addAction(UIAction { [weak self] _ in
            self?.confirmResetPopup()
        }, for: .touchUpInside)
        let candidateFrame = candidate.convert(candidate.bounds, to: view)
        let width: CGFloat = 96
        let height: CGFloat = 30
        let x = min(max(candidateFrame.midX - width / 2, 4),
                    max(view.bounds.width - width - 4, 4))
        // Strip candidates sit at the keyboard's top edge, so there is
        // no room above them: overlap the top of the candidate bar.
        // Expanded-grid candidates get the button truly above them.
        let y = candidateFrame.minY >= height + 8
            ? candidateFrame.minY - height - 4 : 6
        popup.frame = CGRect(x: x, y: y, width: width, height: height)
        view.addSubview(popup)
        view.bringSubviewToFront(popup)
        resetPopupButton = popup
    }

    private func confirmResetPopup() {
        guard let word = resetPopupWord else {
            dismissResetPopup()
            return
        }
        dismissResetPopup()
        // Double-clear: the word may carry learning
        // in either store (double-written picks).
        QuanpinEngine.shared.resetFrequency(word)
        Engine.shared.resetFrequency(word)
        feedback(scale: 1.5)
        flash("已重置「\(word)」词频")
        // Force the expanded grid to rebuild even if its signature
        // (count + first word) happens to stay the same.
        expandSignature = ""
        refreshCandidates()
    }

    private func dismissResetPopup() {
        resetPopupButton?.removeFromSuperview()
        resetPopupButton = nil
        resetPopupWord = nil
    }
}
