import Darwin
import UIKit

/// Candidate strip button with a replaceable tap handler, so strip
/// buttons can be pooled and reused instead of allocating up to 20
/// UIButtons + gesture recognizers on every keystroke.
final class CandidateButton: UIButton {
    var onTap: (() -> Void)?
    /// Word whose personal frequency a long press resets. Nil for
    /// punctuation/calc/paste buttons sharing the strip.
    var resetWord: String?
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
final class CandidateStripScrollView: UIScrollView {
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
final class ExpandTouchOverlay: UIView {}

/// Fires on touch-down, not touch-up: expand must feel instant.
final class TouchDownGestureRecognizer: UIGestureRecognizer {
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
    enum Panel { case letters, numbers, symbols, emoji, clipboard, settings }
    enum DeletedUnit {
        case bufferLetter(Character)
        /// Whole composition cleared by swipe-up on delete,
        /// with the partial-pick accumulation it belonged to,
        /// so swipe back down restores both.
        case bufferText(String, pickCode: String,
                        pickText: String, pickCount: Int)
        case calcChar(Character)
        case text(String)
    }

    var panel: Panel = .letters
    var chineseMode = true
    var shiftOn = false
    var capsLock = false
    var lastShiftTap: Date?
    var buffer = "" {
        didSet { bufferEditGeneration &+= 1 }
    }
    /// Bumped on every buffer mutation, so a press can tell
    /// whether rollover input changed the composition after it
    /// fired (even if the text later returns to the same value).
    var bufferEditGeneration = 0
    /// Picks made within the current composition, accumulated so a
    /// word assembled by hand from partial picks (bibi -> pick 屄
    /// for bi, then 屄 for the remaining bi) is remembered as a
    /// whole: each pick alone only teaches bi -> 屄, and bibi
    /// would never offer 屄屄 next time.
    var composingPickCode = ""
    var composingPickText = ""
    var composingPickCount = 0
    var candidates: [Candidate] = []

    /// Quanpin （拼音， full pinyin) vs shuangpin, from the
    /// host app's 输入方式 setting. Cached Settings read;
    /// refreshed on keyboard appear. Shuangpin paths below
    /// are untouched when this is false.
    var isQuanpin: Bool {
        Settings.inputMode == "quanpin"
    }
    /// Nine-grid （九宫格）: quanpin on the digit
    /// keypad, buffer is digits (+ apostrophe
    /// separator). Shuangpin never enters it.
    var isNineGrid: Bool {
        isQuanpin
            && Settings.quanpinLayout == "nine_grid"
    }
    var letterKeyButtons: [KeyButton] = []
    var engineGeneration: Int {
        // One engine both modes; the mode offset stays
        // so a mode switch invalidates candidate lists
        // computed under the other buffer reading.
        (isNineGrid ? 2_000_000
            : isQuanpin ? 1_000_000 : 0)
            + LibimeBridge.shared.generation
    }
    /// Buffer (and dictionary generation) the current candidate
    /// list was computed for. Search is asynchronous, so after a
    /// fast keystroke the strip can briefly show the previous
    /// buffer's list; taps and flush check this before trusting
    /// the list.
    var candidatesBuffer: String?
    var candidatesDictGeneration = -1
    /// Expression typed on the number pad, mirrored from the text field
    /// so the candidate bar can offer "1+1=2" and "2".
    var calcBuffer = ""
    /// Large-model next-word suggestions shown after a word is committed.
    var assocSuggestions: [String] = []
    /// English-mode completions for the partial word
    /// before the cursor (`englishPrefix`, as typed in
    /// the host). Separate from assocSuggestions: space
    /// must stay a literal space in English mode, never
    /// commit the first completion.
    var englishSuggestions: [String] = []
    var englishPrefix = ""
    var lastCommittedWord = ""
    var llmMarkedWords: Set<String> = []
    /// Learned-bigram head of the association bar; cloud
    /// words insert behind these, ahead of dictionary
    /// collocations.
    var assocLearnedCount = 0
    var llmTask: Task<Void, Never>?
    var sentenceTask: Task<Void, Never>?
    var cloudRerankTask: Task<Void, Never>?
    /// Cloud-dictionary candidates for `cloudDictBuffer`, kept apart from the
    /// local list so a local refresh landing after the cloud
    /// response re-merges instead of wiping the cloud-dictionary words.
    var cloudDictTask: Task<Void, Never>?
    /// Cacheless session for cloud candidates: responses are
    /// per-buffer and never reusable; URLSession.shared's
    /// URLCache accumulated them for the process lifetime.
    static let cloudDictSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()
    var cloudDictGeneration = 0
    /// Buffer snapshot of the in-flight cloud lookup, if
    /// any. A newer buffer that merely extends it must
    /// not cancel the lookup: the response lands as
    /// partial candidates for the longer buffer (the
    /// unconditional cancel made that landing path dead
    /// code -- 2026-12-18 log: 13 requests, 5 landed,
    /// 8 cancelled by the next keystroke).
    var cloudDictInFlightBuffer: String?
    var cloudDictInFlightQuanpin = false
    var cloudDictBuffer: String?
    /// Mode the stored cloud candidates were fetched for;
    /// the same buffer string means different words in the
    /// other mode, so a mode switch must not re-merge them.
    var cloudDictQuanpin = false
    var cloudDictCandidates: [Candidate] = []
    /// After a failed lookup, stay quiet briefly instead of
    /// retrying on every keystroke against a dead network.
    var cloudDictRetryAfter = Date.distantPast
    /// Local-model rerank state: generation drops stale results,
    /// pending order waits out the fast-type window like cloud
    /// and LLM extras.
    var rerankGeneration = 0
var rerankWork: DispatchWorkItem?
    var lastRerankAt = Date.distantPast
    var lastLLMPredictionAt = Date.distantPast
    var lastClipboardPollAt = Date.distantPast

    /// Heat tiers (2026-12-15, phone hot while typing):
    /// fair already throttles -- waiting for serious meant
    /// sustained inference + radio kept it at fair forever.
    /// Nothing is cut: every lane still runs, just less
    /// often. Low Power Mode counts as fair.
    var heatTier: Int {
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical: return 2
        case .fair: return 1
        default:
            return ProcessInfo.processInfo.isLowPowerModeEnabled
                ? 1 : 0
        }
    }
    var lastRerankSignature = ""
    var pendingRerank: (buffer: String, order: [String])?
    /// Last applied rerank that changed the top: winner text
    /// over the engine's former top. Carried onto the next
    /// keystrokes' engine lists (buffer extends this one)
    /// until the next rerank lands, so 大模型 does not flip
    /// back to 打模型 for one keystroke.
    var rerankCarry: (buffer: String, winner: String,
                              loser: String, at: Date)?
    var expandTapRecognizer: TouchDownGestureRecognizer?
    var clearTapRecognizer: TouchDownGestureRecognizer?
    var llmGeneration = 0
    // HalfEvictingCache, as modelAssocCache: bare
    // dicts cliff-cleared at 61 (llmCache deleted its
    // just-inserted entry crossing the cap).
    var llmCache = HalfEvictingCache<String, [String]>(
        limit: 60, byteLimit: 65_536)
    var llmSentenceCache =
        HalfEvictingCache<String, String>(
            limit: 60, byteLimit: 65_536,
            costOf: { 48 + $0.utf8.count })
    var deleteRestoreStack: [DeletedUnit] = []
    var clipboardTimer: Timer?
    /// UIPasteboard.changedNotification observer, live only
    /// while the keyboard is on screen.
    var pasteboardObserver: NSObjectProtocol?
    var pendingPaste: String?
    var lastPasteboardCount: Int {
        get { UserDefaults.standard.integer(forKey: "last_pasteboard_count") }
        set { UserDefaults.standard.set(newValue, forKey: "last_pasteboard_count") }
    }
    var punctuationBarVisible = false
    var candidateExpanded = false
    var expandSingleOnly = false
    var expandFilterConsumed = 0  // 0 = all
    /// Nine-grid sidebar syllable filter: which
    /// reading of the boundary at this index
    /// (wang vs yang vs zang for 9264); "" = any.
    var expandFilterSyllable = ""
    var expandFilterSyllableIndex = -1
    var expandLastFilterSyllable = ""
    var expandSignature = ""
    /// Lazy grid materialisation continuation: cells
    /// beyond the initial budget are built only when
    /// the user scrolls toward them (see
    /// refreshExpandOverlay). Cleared on close,
    /// teardown and every rebuild.
    var expandPendingBuild: (() -> Void)?
    var expandPendingSignature = ""
    /// Full set prepared on candidateQueue while the grid
    /// is open, keyed by filter buffer + previous word.
    /// refreshExpandOverlay used to compute it
    /// synchronously on the main thread (and wait on the
    /// engine lock behind the next key's compute) --
    /// inside strip timing, a 20-50ms spike cohort.
    var expandFullCacheKey = ""
    var expandFullCache: [Candidate] = []
    /// Full-set key an async prepare is already running
    /// for, so refreshExpandOverlay does not queue the
    /// same compute on every rebuild while it is in
    /// flight. Main-thread only.
    var expandFullInFlightKey = ""

    /// Set when a candidate pick leaves a remaining buffer:
    /// the expanded grid then shows a new list for the rest,
    /// which starts at the top instead of keeping the scroll
    /// position of the previous list.
    var expandResetPending = false
    /// Filter state at the last grid rebuild, to tell a filter/tab
    /// switch (scroll back to top: a different list) apart from a
    /// buffer edit while expanded (keep the scroll position).
    var expandLastFilterConsumed = 0
    var expandLastSingleOnly = false
    var resetPopupButton: UIButton?
    var resetPopupWord: String?
    var pendingTouchDownCount = 0
    /// Last letter or delete. A landing within the window, or
    /// while a finger is still down, stores candidates but does
    /// not rebuild the strip. Estimate of key spacing, not a
    /// measurement: double-pinyin is two keys a character, and
    /// ~200 characters a minute is about 150ms between keys.
    /// 140ms is that order of magnitude.
    static let stripDeferWindow: TimeInterval = 0.06
    var lastKeyAt = Date.distantPast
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
    var composingHostContext: String?
    /// Our own insertText during a pick fires
    /// textDidChange with the new context before the
    /// fingerprint is recaptured; suppress the check
    /// across our own mutations.
    var suppressHostContextCheck = false
    var stripRefreshTimer: Timer?
    var idleReliefWork: DispatchWorkItem?
    var lastIdleRelief = Date.distantPast
    /// Candidate search runs here. The main thread
    /// only updates the buffer and the preview.
    /// Generation drops a result a newer keystroke
    /// has superseded. Shared across controllers
    /// (the system retains ~7 VCs; one keyboard
    /// types at a time and the engine lock
    /// serialises compute anyway) and pinned to one
    /// dedicated thread, not a serial DispatchQueue:
    /// compute blocks on the engine lock / SQLite,
    /// GCD rotates workers under blocking, and each
    /// new worker grows its own malloc magazine
    /// segment relief cannot hand back -- the same
    /// disease rerank's SerialThreadExecutor cured.
    /// Call sites keep the .async shape.
    private static let sharedCandidateQueue =
        SerialThreadExecutor(
            name: "shuangpin.candidates",
            qualityOfService: .userInteractive)
    var candidateQueue: SerialThreadExecutor {
        Self.sharedCandidateQueue
    }
    let candidateStateLock = NSLock()
    var candidateGeneration = 0
    var heightConstraint: NSLayoutConstraint?
    var maxHeightConstraint: NSLayoutConstraint?
    var contentTopConstraint: NSLayoutConstraint?
    var settingsButton: UIButton?
    var lastSpaceTapAt: Date?
    var cursorDragLast: CGPoint = .zero
    var cursorDragRemainderX: CGFloat = 0
    var cursorDragRemainderY: CGFloat = 0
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
    var cursorDragText: [Character]?
    var cursorDragBeforeCount: Int?
    var cursorDragAfterCount: Int?
    var cursorDragAppliedOffset = 0
    var gapPanActive = false
    var gapPanBeganAt: Date?
    var gapPanIgnored = false
    var hapticIntensity: Double = Settings.hapticIntensity
    var lastSliderFeedbackAt = Date.distantPast

    let topBar = UIView()
    let toolbarStack = UIStackView()
    let candidateContainer = UIView()
    /// Composing pinyin preview, small text at the top-left of the
    /// candidate area (inside the strip's 54pt, no extra height). It
    /// is drawn here and never sent to the host as marked text.
    let previewLabel = UILabel()
    let numberPunctuationStack = UIStackView()
    var emojiReturnPanel: Panel = .letters
    let candidateScroll = CandidateStripScrollView()
    let expandButton = UIButton(type: .system)
    let expandTouchOverlay = ExpandTouchOverlay()
    /// Same view-level touch zone for the assoc
    /// clear x (48x54 top-right): the button's
    /// own frame/hit path intermittently ate
    /// taps on device (2027-01-02), exactly the
    /// failure the expand zone was built for.
    let clearTouchOverlay = ExpandTouchOverlay()
    let clearAssocButton = UIButton(type: .system)
    let expandOverlay = UIView()
    let expandScroll = UIScrollView()
    /// Manual-frame grid content (like the strip):
    /// pooled cells/separators live here permanently,
    /// hidden when unused; no stack arrange/detach.
    let expandStack = UIView()
    let expandCodeLabel = UILabel()
    let expandSegment = UISegmentedControl(items: ["词频", "单字"])
    let expandSidebar = UIScrollView()
    let contentView = UIView()
    let leavesView = FallingLeavesView()
    /// Last Christmas-scene pause state, so
    /// the per-keystroke expand refresh only
    /// walks the tree on an actual change.
    var christmasSnowPaused = false
    /// Background image + dim overlay, bottom of the
    /// tree under every key. Exactly one decoded image
    /// (<=900px, KeyboardBackground), released on
    /// teardown / memory pressure / clear; no cache.
    let backgroundImageView = UIImageView()
    let backgroundDimView = UIView()
    var appearanceSignature = ""
    /// Background-image identity alone (enabled + file
    /// stamp): dim/colour changes must not re-decode
    /// the bitmap (large-block churn interleaved with
    /// resident objects is arena-fragmentation feed).
    var backgroundImageSignature = ""
    /// Cached custom colours (settings change only):
    /// primary = composing pinyin + first candidate,
    /// candidate = remaining candidate/assoc text.
    /// Defaults keep system green / label.
    var primaryTextColor: UIColor = .systemGreen
    var candidateTextColor: UIColor = .label
    let catView = CatPawView()
    let flashLabel = UILabel()

    weak var shiftButton: KeyButton?
    weak var toggleButton: KeyButton?
    weak var spaceButton: KeyButton?
    weak var commaButton: KeyButton?
    weak var returnButton: KeyButton?
    weak var clipboardPanel: ClipboardPanelView?
    /// F3 panel reuse: letters/numbers are built once per
    /// VC and hidden/shown on switch instead of rebuilding
    /// ~33 glass keys (plus layers/backing stores) every
    /// time -- panelBuild delta accumulated ~0.4MB per
    /// switch on device and the arena kept the peak.
    /// Heavy panels (symbols/emoji/clipboard/settings)
    /// are still built fresh and released on close.
    var lettersPanel: UIView?
    /// Which letters layout the cached panel was
    /// built as ("nine" / "full"); a settings or
    /// 中英 change that flips it rebuilds the panel
    /// (syncLettersLayout).
    var builtLettersLayout = ""
    /// inputMode+layout as last applied on appear.
    /// A change made in the host app must land on
    /// the next appear even if this controller was
    /// left in English mode (nine-grid is
    /// Chinese-only, so a retained 英 would hide
    /// the switch the user just made).
    var lastAppliedModeKey = ""
    var numbersPanel: UIView?
    var heavyPanelView: UIView?
    /// Weak refs belonging to the cached panels, restored
    /// on reuse: building another panel overwrites
    /// shift/toggle/space/returnButton, so without this
    /// updateReturnKeyTitle/updateToggleTitles would
    /// write to the wrong (or a dead) panel's keys.
    weak var lettersShiftButton: KeyButton?
    weak var lettersToggleButton: KeyButton?
    weak var lettersSpaceButton: KeyButton?
    weak var lettersReturnButton: KeyButton?
    weak var numbersReturnButton: KeyButton?
    var stripButtons: [CandidateButton] = []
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
    var expandButtonPool: [CandidateButton] = []
    var expandSeparatorPool: [UIView] = []
    var expandSidebarPool: [UIButton] = []
    var expandButtonCursor = 0
    var expandSeparatorCursor = 0
    var expandSidebarCursor = 0
    var stripPanStartOffset: CGFloat = 0
    weak var numberSymbolScroll: UIScrollView?
    weak var ninePunctScroll: UIScrollView?
    var symbolPanStartOffset: CGFloat = 0
    var symbolTapSuppressUntil = Date.distantPast
    var stripPanDragging = false
    var stripPanStartTranslationX: CGFloat = 0
    var stripPanMomentumUntil = Date.distantPast
    var expandPanStartOffset: CGFloat = 0
    var expandPanDragging = false
    var expandPanMomentumUntil = Date.distantPast
    var stripWidthCache =
        HalfEvictingCache<String, CGFloat>(
            limit: 600, byteLimit: 131_072,
            costOf: { _ in 16 })
    /// Cloud-dict attributed titles by text+style: strip
    /// rebuilds are per keystroke and re-allocating the
    /// attributed string + invalidating the button title
    /// for every cloud candidate every rebuild was pure
    /// main-thread churn (the marker image itself is
    /// already a process-wide static).
    var cloudTitleCache =
        HalfEvictingCache<String, NSAttributedString>(
            limit: 128, byteLimit: 262_144,
            costOf: { 96 + $0.length * 2 })
    var countedLive = false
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
    var viewTreeBuilt = false
    var isOnScreen = false
    /// Actions on the two persistent `let` controls
    /// (clearAssocButton, expandSegment) install once;
    /// setupTopBar re-runs on every rebuild and
    /// UIAction has no remove-all API.
    var persistentActionsInstalled = false
    /// Weak registry of every live controller, so a
    /// memory-pressure event can tear down idle
    /// (off-screen) controllers' view trees, not just
    /// the one that received the event.
    struct WeakController {
        weak var vc: KeyboardViewController?
    }
    static var controllerRegistry: [WeakController] = []
    /// Last hide-trim instant, shared across
    /// controllers (trimMemory hide branch).
    static var lastHideTrimAt = Date.distantPast
    static var lastFullTrimAt = Date.distantPast
    /// The one process-wide memory-pressure source
    /// (see startMemoryPressureMonitor); never
    /// cancelled -- it must outlive any single
    /// controller, and a deinit cancelling it would
    /// disarm pressure trimming for the rest.
    static var sharedMemoryPressureSource:
        DispatchSourceMemoryPressure?
    var stripTrailingToExpand: NSLayoutConstraint?
    var stripTrailingToClear: NSLayoutConstraint?
    var stripTrailingToEdge: NSLayoutConstraint?
    var stripTitles: [String] = []
    /// Visible strip identity as values, not a joined
    /// string: building 20 interpolations + join per
    /// refresh (before the skip check) was pure
    /// allocation churn, and the string form's
    /// 4-field entries never matched the 3-field
    /// identity flushCandidateRefresh compared
    /// against, so rendered cloud words read as
    /// unseen. Element compare early-exits on the
    /// first changed candidate while typing.
    var lastVisible: [(text: String, consumed: Int,
                       source: Candidate.Source,
                       cloudConfirmed: Bool)] = []
    var stripResetWork: DispatchWorkItem?
    var chevronDownImage: UIImage?
    var chevronUpImage: UIImage?
    var calcCacheKey: String?
    var calcCacheValue: [String] = []
    var llmConfigCache: (at: Date, config: LLMConfig)?

    /// Every per-controller cache, registered once;
    /// reclaim walks the registry (hand lists missed
    /// settingsLogo/cachedContext).
    /// Trim == clear here; expand pools stay manual
    /// (view-tree objects, open-grid guard).
    lazy var cacheRegistry: CacheRegistry = {
        let registry = CacheRegistry()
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
        registry.register("leavesImages",
            groups: ["trim"],
            clear: { FallingLeavesView.clearImageCache() },
            stats: { FallingLeavesView.imageCacheStats })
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
    var backgroundColor: UIColor {
        UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 0.04, alpha: 0.38)
            : UIColor(white: 0.94, alpha: 0.45) }
    }
    var keyColor: UIColor {
        UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.10)
            : UIColor(white: 1, alpha: 0.96) }
    }
    var functionKeyColor: UIColor {
        UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.09)
            : UIColor(white: 0.72, alpha: 0.85) }
    }

    /// Haptic feedback. Intensity is adjustable
    /// in the settings panel; 0 turns it off. Needs Full Access on iOS.
    /// One prepared rigid generator reused for every key press:
    /// creating a generator per tap adds latency, which reads as a
    /// soft membrane instead of a solid key.
    let hapticGenerator = UIImpactFeedbackGenerator(style: .rigid)
    /// Context tail (text before the cursor) ending with the auto
    /// space inserted last, to recognise the user deleting it.
    var autoSpaceTail: String?
    /// Context tail right after the user deleted an auto space. While
    /// the text before the cursor is exactly this, no auto space is
    /// added there again; typing on, deleting more or moving the
    /// cursor changes the context and ends it.
    var autoSpaceSuppressedTail: String?
    /// The last English-mode letter came with an auto space.
    var lastLetterAutoSpaced = false
    /// The context autoSpaced worked from for the text it was just
    /// asked about (nil when it did not need one). Only meaningful
    /// right after that call.
    var lastAutoSpaceContext: String?
    /// Text before the cursor right after our own insert, known
    /// without asking the host again. Set only while selectCandidate /
    /// selectAssoc run, so the read in scheduleLLMPrediction reuses it:
    /// at most one host read per commit.
    var contextHint: String?
    /// Last known text before the cursor, refreshed whenever
    /// committedContextBefore() reads the host and after our
    /// own inserts. Rerank prefers this over a host read.
    var cachedContextBefore: String?

    deinit {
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
        PerfLog.controllerDeinitCount += 1
        PerfLog.recordLifecycle("deinit")
    }
}
