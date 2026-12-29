import UIKit

/// iOS 26+ Liquid Glass backing for keys; nil on older systems.
func makeGlassView() -> UIVisualEffectView? {
    if #available(iOS 26.0, *) {
        let effect = UIGlassEffect(style: .clear)
        // Non-interactive: interactive glass tracks touches and forces
        // every key to recomposite continuously, which made typing lag.
        effect.isInteractive = false
        effect.tintColor = UIColor.white.withAlphaComponent(0)
        let view = UIVisualEffectView(effect: effect)
        view.isUserInteractionEnabled = false
        view.layer.cornerRadius = 11
        view.clipsToBounds = true
        return view
    }
    return nil
}

/// Shared keycap appearance, set once per appear /
/// settings change by the controller (never per key):
/// custom keycap glyph colour (nil = system label)
/// and whether a background image is showing, which
/// thins the glass so the image reads through.
/// Glass parameters: default glass alpha 1.0, border
/// alpha 0.22, shadow opacity 0.12 (glass) / 0.28
/// (solid fallback); with background image glass
/// alpha 0.15, border alpha 0.04, shadow opacity
/// 0 (device screenshot: at 0.35/0.10/0.05 the keycaps
/// still jumped off a busy background image), and the
/// solid fallback key colour is applied at 0.25 alpha.
/// Clearing the image restores
/// the defaults through the same apply path.
enum KeyStyle {
    static var keyColor: UIColor?
    static var backgroundActive = false
    /// Theme id from Settings.keyboardTheme, applied
    /// on appear (applyAppearanceSetting). "default"
    /// is Liquid Glass; "typewriter" is the retro
    /// typewriter skin (round cream caps, metal ring,
    /// serif glyphs, red delete, lever under each
    /// key). Touch geometry never changes with theme.
    static var theme = "default"
    static var typewriter: Bool { theme == "typewriter" }
    /// Typewriter cap: cream in light, dark metal in
    /// dark (requirement: 深色模式配深色金属版）.
    static var capColor: UIColor {
        UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.17, green: 0.15, blue: 0.13,
                      alpha: 1)
            : UIColor(red: 0.96, green: 0.92, blue: 0.82,
                      alpha: 1) }
    }
    static var capPressedColor: UIColor {
        UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.26, green: 0.22, blue: 0.18,
                      alpha: 1)
            : UIColor(red: 0.88, green: 0.81, blue: 0.68,
                      alpha: 1) }
    }
    static var metalColor: UIColor {
        UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 0.72, alpha: 1)
            : UIColor(white: 0.42, alpha: 1) }
    }
    static var glyphColor: UIColor {
        UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.93, green: 0.88, blue: 0.76,
                      alpha: 1)
            : UIColor(red: 0.23, green: 0.16, blue: 0.10,
                      alpha: 1) }
    }
    static var deleteCapColor: UIColor {
        UIColor(red: 0.72, green: 0.16, blue: 0.13,
                alpha: 1)
    }
    static var deletePressedColor: UIColor {
        UIColor(red: 0.58, green: 0.11, blue: 0.09,
                alpha: 1)
    }
    /// Serif face for typewriter glyphs, same size.
    static func serifFont(size: CGFloat,
                          bold: Bool) -> UIFont {
        let base = UIFont.systemFont(
            ofSize: size, weight: bold ? .semibold : .regular)
        guard let descriptor = base.fontDescriptor
            .withDesign(.serif) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }
    static var glassAlpha: CGFloat {
        backgroundActive ? 0.15 : 1.0
    }
    static var borderAlpha: CGFloat {
        backgroundActive ? 0.04 : 0.22
    }
    static var shadowOpacity: Float {
        backgroundActive ? 0.0 : 0.12
    }
}

/// Typewriter key lever （键杆）: a metal rod under
/// the cap, anchored at the key's bottom edge,
/// swinging while pressed. One layer per key, so
/// keys swing independently and a new press simply
/// retargets the animation (interruptible, no
/// queue). Drawn inside the key frame; the touch
/// rect stays the whole cell.
final class KeyLeverLayer: CAShapeLayer {
    override init() {
        super.init()
        lineWidth = 3
        lineCap = .round
        fillColor = UIColor.clear.cgColor
        isHidden = true
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func layout(in bounds: CGRect) {
        frame = bounds
        anchorPoint = CGPoint(x: 0.5, y: 1)
        position = CGPoint(x: bounds.midX, y: bounds.maxY)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: bounds.midX,
                              y: bounds.maxY - 2))
        path.addLine(to: CGPoint(
            x: bounds.midX,
            y: bounds.maxY - min(16, bounds.height * 0.34)))
        self.path = path.cgPath
        strokeColor = KeyStyle.metalColor.cgColor
        isHidden = !KeyStyle.typewriter
    }

    func setPressed(_ pressed: Bool) {
        guard KeyStyle.typewriter else { return }
        let swing = CABasicAnimation(keyPath: "transform.rotation.z")
        swing.fromValue = presentation()?
            .value(forKeyPath: "transform.rotation.z")
            ?? (pressed ? 0 : 0.16)
        swing.toValue = pressed ? 0.16 : 0
        swing.duration = pressed ? 0.08 : 0.12
        swing.timingFunction = CAMediaTimingFunction(
            name: .easeOut)
        add(swing, forKey: "leverSwing")
        transform = CATransform3DMakeRotation(
            pressed ? 0.16 : 0, 0, 0, 1)
    }
}

/// A keyboard key: tap fires `onTap`, swipe up fires `onAlternate`,
/// long press fires `onLongPress` when set.
final class KeyButton: UIControl {
    /// Decoration hook (cat paw pat): notified on every
    /// key press, including extra-finger repeats and the
    /// delete key. Set by the on-screen controller only;
    /// the handler must stay cheap (layer animations) so
    /// typing never waits on it.
    static var onAnyKeyPress: ((UIView) -> Void)?
    static var onAnyKeyPressOwner: ObjectIdentifier?

    var onTap: (() -> Void)?
    var onAlternate: (() -> Void)?
    var onLongPress: (() -> Void)?
    /// Drag support: sliding on any key (except delete) moves the cursor.
    var onDragBegan: (() -> Void)?
    var onDragChanged: ((CGPoint) -> Void)?
    var onDragEnded: (() -> Void)?
    /// Fired when the hold-to-slide gate opens (cursor control armed).
    var onDragArmed: (() -> Void)?
    /// Letter keys fire on touch-down like system keyboards, so fast
    /// rollover typing cannot lose letters waiting for touchesEnded.
    var firesOnTouchDown = false
    /// Character keys (letters/digits) count a second finger on
    /// the same key as another press. Function keys must not:
    /// a second finger on space/Shift/toggle/123/comma is the
    /// same press, not a double-space period, caps lock, a
    /// double mode switch or two commas.
    var repeatsOnExtraTouch = false
    /// Undo a touch-down firing when the gesture turns into an
    /// alternate swipe, long press, or cursor drag instead.
    var onUndoTouchDown: (() -> Void)?
    var onTouchUp: (() -> Void)?
    /// Long-press options (e.g. H / ) / h): hold, slide, release to pick.
    var longPressOptions: [String] = []
    var onPickOption: ((String) -> Void)?

    var keyBackground: UIColor = .white {
        didSet { if !isHighlightedKey { backgroundColor = restingBackground } }
    }
    /// Solid keys (e.g. the green back key on the number pad) keep
    /// their color under the clear glass instead of going transparent.
    var solidBackground = false {
        didSet { if !isHighlightedKey { backgroundColor = restingBackground } }
    }
    /// Segments of a multi-part key (nine-grid L return)
    /// draw no chrome of their own; one shape behind
    /// them is the keycap, so no seam shows.
    var chromeHidden = false {
        didSet { applyStyle() }
    }
    private var restingBackground: UIColor {
        if chromeHidden { return .clear }
        if KeyStyle.typewriter && !solidBackground {
            return KeyStyle.capColor
        }
        if solidBackground { return keyBackground }
        if glassView == nil {
            return KeyStyle.backgroundActive
                ? keyBackground.withAlphaComponent(0.25)
                : keyBackground
        }
        return .clear
    }
    var highlightedBackground: UIColor = UIColor.systemGray2

    private let glassView = makeGlassView()
    private let lever = KeyLeverLayer()
    private let mainLabel = UILabel()
    private let altLabel = UILabel()
    private let hintLabel = UILabel()
    private var faceFontSize: CGFloat = 22
    private var faceBold = false
    private var startPoint: CGPoint = .zero
    private var alternateFired = false
    private var touchDownFired = false
    private var longPressFired = false
    private var dragging = false
    private var dragArmed = false
    private var lastPoint: CGPoint = .zero
    private var touchBeganAt: TimeInterval = 0
    private var longPressTimer: Timer?
    /// Uptime when the long-press timer was armed, to notice when the
    /// main thread was too busy to fire it on time.
    private var longPressScheduledAt: TimeInterval = 0
    private var longPressDeferred = false
    /// The long press fired and undid a touch-down letter; needed to
    /// redo it if the touch turns out to have been a quick tap.
    private var touchDownUndoneByLongPress = false
    private var isHighlightedKey = false
    private weak var activeTouch: UITouch?
    /// Additional fingers landing on this same key while the primary
    /// touch is still down (fast rollover / overlapping hit areas).
    /// Only repeatsOnExtraTouch character keys count each as a
    /// press. Value = fired on touch-down.
    private var extraTouches: [ObjectIdentifier: Bool] = [:]
    private var optionsView: UIView?
    private var optionLabels: [UILabel] = []
    private var selectedOption = 0

    init(title: String, alternate: String? = nil, hint: String? = nil, fontSize: CGFloat = 22, bold: Bool = false) {
        super.init(frame: .zero)
        PerfLog.liveKeys += 1
        isExclusiveTouch = false
        isMultipleTouchEnabled = true
        layer.cornerRadius = 11
        layer.borderWidth = 0.5
        layer.borderColor = UIColor(white: 1, alpha: 0.22).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 1.5)
        layer.shadowOpacity = glassView == nil ? 0.28 : 0.12
        layer.shadowRadius = 0.5
        backgroundColor = keyBackground
        if let glassView { addSubview(glassView) }
        layer.addSublayer(lever)
        faceFontSize = fontSize
        faceBold = bold

        mainLabel.text = title
        mainLabel.font = bold ? .systemFont(ofSize: fontSize, weight: .medium)
                              : .systemFont(ofSize: fontSize)
        mainLabel.textAlignment = .center
        mainLabel.isUserInteractionEnabled = false
        addSubview(mainLabel)

        altLabel.text = alternate
        altLabel.font = .systemFont(ofSize: 11)
        altLabel.textColor = .secondaryLabel
        altLabel.textAlignment = .center
        altLabel.isUserInteractionEnabled = false
        if alternate != nil { addSubview(altLabel) }

        hintLabel.text = hint
        hintLabel.font = .systemFont(ofSize: 10)
        hintLabel.textColor = .secondaryLabel
        hintLabel.textAlignment = .center
        hintLabel.adjustsFontSizeToFitWidth = true
        hintLabel.minimumScaleFactor = 0.7
        hintLabel.isUserInteractionEnabled = false
        if hint != nil { addSubview(hintLabel) }
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { PerfLog.liveKeys -= 1 }

    func setTitle(_ title: String) { mainLabel.text = title }
    /// Current key-face title (case follows the face);
    /// read by the cat sign mode on each press.
    var titleText: String? { mainLabel.text }
    func setAlternate(_ alternate: String) {
        altLabel.text = alternate
    }

    /// Quanpin mode hides the shuangpin final hints; the
    /// letter recentres as if no hint were set.
    func setHintHidden(_ hidden: Bool) {
        guard hintLabel.isHidden != hidden else { return }
        hintLabel.isHidden = hidden
        setNeedsLayout()
    }
    func setTitleColor(_ color: UIColor) {
        // Creation sites pass the default glyph colour;
        // under the typewriter theme (and no custom
        // colour) the themed glyph wins.
        mainLabel.textColor = KeyStyle.typewriter
            && KeyStyle.keyColor == nil
            ? KeyStyle.glyphColor : color
    }

    /// Apply KeyStyle (glyph colour + glass thinning).
    /// Called at init and by the controller when
    /// appearance settings change; cheap layer writes
    /// only, no allocation.
    func applyStyle() {
        let themed = KeyStyle.typewriter
        let glyph = KeyStyle.keyColor
            ?? (themed ? KeyStyle.glyphColor : .label)
        mainLabel.textColor = glyph
        altLabel.textColor = glyph.withAlphaComponent(0.65)
        hintLabel.textColor = glyph.withAlphaComponent(0.65)
        mainLabel.font = themed
            ? KeyStyle.serifFont(size: faceFontSize,
                                 bold: faceBold)
            : (faceBold
                ? .systemFont(ofSize: faceFontSize,
                              weight: .medium)
                : .systemFont(ofSize: faceFontSize))
        glassView?.alpha = chromeHidden || themed
            ? 0 : KeyStyle.glassAlpha
        layer.borderWidth = themed && !chromeHidden
            ? 1.5 : 0.5
        layer.borderColor = chromeHidden
            ? UIColor.clear.cgColor
            : themed
                ? KeyStyle.metalColor.cgColor
                : UIColor(white: 1,
                          alpha: KeyStyle.borderAlpha).cgColor
        layer.shadowOpacity = chromeHidden ? 0
            : themed ? 0.35 : KeyStyle.shadowOpacity
        lever.isHidden = !themed || chromeHidden
        if !isHighlightedKey {
            backgroundColor = restingBackground
        }
        setNeedsLayout()
    }

    private var shadowPathSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        // Typewriter: round cap on character keys,
        // capsule on wide function keys -- both are
        // min(w,h)/2. Visual only; touch rect is the
        // whole cell either way.
        let radius = KeyStyle.typewriter
            ? min(bounds.width, bounds.height) / 2 : 11
        if layer.cornerRadius != radius {
            layer.cornerRadius = radius
            shadowPathSize = .zero
        }
        if shadowPathSize != bounds.size {
            shadowPathSize = bounds.size
            layer.shadowPath = UIBezierPath(
                roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        }
        glassView?.frame = bounds
        glassView?.layer.cornerRadius = radius
        lever.layout(in: bounds)
        lever.isHidden = !KeyStyle.typewriter
            || chromeHidden
        altLabel.frame = CGRect(x: 0, y: 2, width: bounds.width, height: 14)
        hintLabel.frame = CGRect(x: 1, y: bounds.height - 15, width: bounds.width - 2, height: 13)
        if altLabel.text != nil, hintLabel.text != nil,
           !hintLabel.isHidden {
            // Letter sits midway between the alternate symbol above and
            // the final hint below, so both gaps look equal.
            let centerY = (altLabel.frame.midY + hintLabel.frame.midY) / 2
            mainLabel.frame = CGRect(x: 0, y: centerY - 15,
                                     width: bounds.width, height: 30)
        } else {
            let top: CGFloat = altLabel.text == nil ? 0 : 6
            let bottom: CGFloat = (hintLabel.text == nil
                || hintLabel.isHidden) ? 0 : 13
            mainLabel.frame = CGRect(x: 0, y: top, width: bounds.width,
                                     height: bounds.height - top - bottom)
        }
    }

    private func setHighlighted(_ highlighted: Bool) {
        isHighlightedKey = highlighted
        backgroundColor = highlighted && !chromeHidden
            ? (KeyStyle.typewriter
                ? KeyStyle.capPressedColor
                : highlightedBackground)
            : restingBackground
        lever.setPressed(highlighted)
        // Physical key travel: sink slightly and lose the drop shadow.
        // Shadow stays constant: toggling shadow opacity/offset per
        // press forced the glass key to recomposite offscreen.
        transform = highlighted
            ? CGAffineTransform(scaleX: 0.96, y: 0.94) : .identity
    }

    private func showOptions() {
        guard let window else { return }
        hideOptions()
        let container = UIView()
        container.backgroundColor = UIColor.systemGray4
        container.layer.cornerRadius = 12
        container.layer.shadowColor = UIColor.black.cgColor
        container.layer.shadowOpacity = 0.25
        container.layer.shadowOffset = CGSize(width: 0, height: 2)
        container.layer.shadowRadius = 6
        let cellWidth: CGFloat = 52
        let width = cellWidth * CGFloat(longPressOptions.count)
        let frameInWindow = convert(bounds, to: window)
        var x = frameInWindow.midX - width / 2
        x = max(4, min(x, window.bounds.width - width - 4))
        container.frame = CGRect(x: x, y: frameInWindow.minY - 62,
                                 width: width, height: 54)
        optionLabels = longPressOptions.enumerated().map { index, option in
            let label = UILabel()
            label.text = option
            label.font = .systemFont(ofSize: 26)
            label.textAlignment = .center
            label.frame = CGRect(x: CGFloat(index) * cellWidth, y: 0,
                                 width: cellWidth, height: 54)
            label.layer.cornerRadius = 10
            label.layer.masksToBounds = true
            container.addSubview(label)
            return label
        }
        window.addSubview(container)
        optionsView = container
        selectedOption = longPressOptions.count / 2
        updateOptionHighlight()
    }

    private func updateOptionHighlight() {
        for (index, label) in optionLabels.enumerated() {
            label.backgroundColor = index == selectedOption
                ? .systemGreen : .clear
            label.textColor = index == selectedOption ? .white : .label
        }
    }

    private func hideOptions() {
        optionsView?.removeFromSuperview()
        optionsView = nil
        optionLabels = []
    }

    // Popups live in the window: if the key leaves the window mid-press
    // (keyboard hidden, panel rebuilt) touchesEnded may never arrive.
    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        guard newWindow == nil else { return }
        resetTransientState()
    }

    /// Same cleanup as leaving the window, for a cached panel
    /// that is hidden instead of removed mid-press.
    func resetTransientState() {
        longPressTimer?.invalidate()
        longPressTimer = nil
        hideOptions()
        // Panel switch on touch-down (123) removes
        // the key mid-press; without this the cached
        // panel returns with the key stuck in the
        // light-gray highlighted state.
        activeTouch = nil
        extraTouches.removeAll()
        if touchDownFired {
            touchDownFired = false
            onTouchUp?()
        }
        setHighlighted(false)
    }

    /// Slightly larger hit area than the visible key, like system
    /// keyboards: gaps between keys still register the nearest key.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -4, dy: -5).contains(point)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Process every touch in the set, in timestamp order: taking
        // only touches.first silently dropped a letter whenever two
        // touches on this key were delivered in one event.
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            if let activeTouch, activeTouch !== touch,
               activeTouch.phase == .began || activeTouch.phase == .moved
                || activeTouch.phase == .stationary {
                // Second finger on the same key while the first is
                // still down: character keys count the press, but
                // gestures stay with the primary touch. Function
                // keys ignore it entirely (see repeatsOnExtraTouch),
                // which also keeps their single-slot undo closures
                // from being overwritten by a repeat firing.
                let fired = firesOnTouchDown && repeatsOnExtraTouch
                PerfLog.recordCounter(
                    fired ? "keyExtraFired" : "keyExtraIgnored")
                extraTouches[ObjectIdentifier(touch)] = fired
                if fired {
                    KeyButton.onAnyKeyPress?(self)
                    onTap?()
                }
                continue
            }
            beginPrimaryTouch(touch)
        }
    }

    private func beginPrimaryTouch(_ touch: UITouch) {
        // 按不上 attribution: began count vs undo/cancel
        // counts below, plus delivery delay samples.
        // touch.timestamp and systemUptime share a clock,
        // but the delay includes the system touch pipeline
        // (digitizer -> HID -> WindowServer -> runloop),
        // which alone exceeds 16ms: the first log had
        // 251/251 touches over 16ms with key handling at
        // avg 1.02ms, so a 16ms bucket measures the
        // pipeline, not main-thread stalls. Record the
        // distribution (key-delivery avg/p95/max) and
        // count only the >50ms tail, where a stall on
        // top of the pipeline becomes plausible.
        PerfLog.recordCounter("keyBegan")
        let deliveryDelay = ProcessInfo.processInfo
            .systemUptime - touch.timestamp
        PerfLog.recordStageMs(
            "key-delivery", deliveryDelay * 1000)
        if deliveryDelay > 0.1 {
            PerfLog.recordCounter("keyBeganLate100")
        } else if deliveryDelay > 0.05 {
            PerfLog.recordCounter("keyBeganLate50")
        }
        // Force takeover: a stale touch must never wedge the key.
        if touchDownFired { touchDownFired = false; onTouchUp?() }
        longPressTimer?.invalidate()
        activeTouch = touch
        touchBeganAt = touch.timestamp
        startPoint = touch.location(in: self)
        lastPoint = startPoint
        alternateFired = false
        touchDownFired = false
        longPressFired = false
        longPressDeferred = false
        touchDownUndoneByLongPress = false
        dragging = false
        dragArmed = false
        // Highlight before the (synchronous) candidate computation in
        // onTap, so the key visibly responds on touch-down even when
        // the engine takes a few ms.
        setHighlighted(true)
        KeyButton.onAnyKeyPress?(self)
        if firesOnTouchDown {
            touchDownFired = true
            onTap?()
        }
        if onLongPress != nil || !longPressOptions.isEmpty {
            longPressScheduledAt = ProcessInfo.processInfo.systemUptime
            longPressTimer = Timer.scheduledTimer(withTimeInterval: 0.38, repeats: false) { [weak self] _ in
                self?.longPressTimerFired()
            }
        }
    }

    /// The timer runs on wall-clock time, touch events carry their own
    /// timestamps. If the main thread stalled, this can fire before a
    /// touch-up that happened earlier but is still queued, which would
    /// turn a quick tap into a long press. When the timer is clearly
    /// late, wait one short beat so the queued touch events are handled
    /// first (touchesEnded invalidates this timer); a real hold still
    /// becomes a long press, a few ms later at most.
    private func longPressTimerFired() {
        guard !alternateFired, !dragging else { return }
        if !longPressDeferred {
            let lateness = ProcessInfo.processInfo.systemUptime
                - (longPressScheduledAt + 0.38)
            if lateness > 0.01 {
                longPressDeferred = true
                longPressTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: false) { [weak self] _ in
                    self?.longPressTimerFired()
                }
                return
            }
        }
        longPressFired = true
        dragArmed = false
        PerfLog.recordCounter("keyLongFired")
        if touchDownFired {
            touchDownFired = false
            touchDownUndoneByLongPress = true
            PerfLog.recordCounter("keyUndoLong")
            onUndoTouchDown?()
        }
        if !longPressOptions.isEmpty {
            showOptions()
        } else {
            onLongPress?()
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch, touches.contains(activeTouch),
              !alternateFired else { return }
        if optionsView != nil {
            let dx = activeTouch.location(in: self).x - startPoint.x
            let center = longPressOptions.count / 2
            let index = max(0, min(longPressOptions.count - 1,
                                   center + Int((dx / 44).rounded())))
            if index != selectedOption {
                selectedOption = index
                updateOptionHighlight()
            }
            return
        }
        guard !longPressFired else { return }
        let touch = activeTouch
        let point = touch.location(in: self)
        // Cursor sliding arms after a 150ms hold (fine adjustment);
        // checked here instead of with a per-touch timer.
        if !dragArmed, onDragChanged != nil, !alternateFired,
           touch.timestamp - touchBeganAt >= 0.15 {
            dragArmed = true
            startPoint = lastPoint
            onDragArmed?()
        }
        lastPoint = point
        if onDragChanged != nil {
            var translation = CGPoint(x: point.x - startPoint.x, y: point.y - startPoint.y)
            if !dragging {
                // A mostly-upward swipe on a key with an alternate keeps
                // firing the alternate; other directions slide the cursor.
                // Once the hold gate has armed cursor control, upward
                // means "cursor up a line" instead -- the alternate
                // only wins on an unarmed (fast) swipe up.
                let upwardAlternate = onAlternate != nil
                    && !dragArmed
                    && translation.y < -10
                    && abs(translation.y) > abs(translation.x) * 1.5
                // Distance-based detection: a clear slide starts
                // cursor control; after the short hold gate, even
                // 10pt counts for fine adjustment. Unarmed, require
                // 64pt and 120ms: fast rollover typing slides the
                // finger toward the next key (one key pitch, ~40pt)
                // before lifting, and at 34/44pt that slide was
                // misread as cursor drag and undid the letter
                // (occasional dropped letters). Deliberate cursor
                // slides hold first (armed, 10pt) or travel far.
                let threshold: CGFloat = dragArmed ? 10 : 64
                if !upwardAlternate,
                   dragArmed || touch.timestamp - touchBeganAt >= 0.12,
                   hypot(translation.x, translation.y) > threshold {
                    dragging = true
                    // Anchor at the crossing point so the cursor does
                    // not jump by the threshold distance at once.
                    startPoint = point
                    translation = .zero
                    longPressTimer?.invalidate()
                    if touchDownFired {
                        touchDownFired = false
                        PerfLog.recordCounter("keyUndoDrag")
                        onUndoTouchDown?()
                    }
                    onDragBegan?()
                }
            }
            if dragging {
                onDragChanged?(translation)
                return
            }
        }
        let dy = point.y - startPoint.y
        let dx = point.x - startPoint.x
        if dy < -55, abs(dy) > abs(dx) * 2, onAlternate != nil {
            alternateFired = true
            longPressTimer?.invalidate()
            if touchDownFired {
                touchDownFired = false
                PerfLog.recordCounter("keyUndoAlt")
                onUndoTouchDown?()
            }
            onAlternate?()
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        var primary: UITouch?
        for touch in touches {
            if let fired = extraTouches.removeValue(
                forKey: ObjectIdentifier(touch)) {
                if fired { onTouchUp?() }
            } else if touch === activeTouch {
                primary = touch
            }
        }
        guard let activeTouch = primary else { return }
        self.activeTouch = nil
        longPressTimer?.invalidate()
        setHighlighted(false)
        let hold = activeTouch.timestamp - touchBeganAt
        if hold >= 0.38 {
            PerfLog.recordCounter("keyHold380")
        } else if hold >= 0.15 {
            PerfLog.recordCounter("keyHold150")
        }
        // Same pipeline-inclusive delay as key-delivery;
        // distribution only, no 16ms bucket (see above).
        PerfLog.recordStageMs(
            "key-end-delivery",
            (ProcessInfo.processInfo.systemUptime
                - activeTouch.timestamp) * 1000)
        if optionsView != nil, activeTouch.timestamp - touchBeganAt < 0.36 {
            // The touch's own timestamps say it lifted before the
            // long-press delay: the timer only won because the main
            // thread stalled. Finish it as the tap it was.
            hideOptions()
            longPressFired = false
            PerfLog.recordCounter("keyLongRedo")
            if touchDownUndoneByLongPress {
                touchDownUndoneByLongPress = false
                onTap?()
                onTouchUp?()
            } else {
                let point = activeTouch.location(in: self)
                let moved = hypot(point.x - startPoint.x, point.y - startPoint.y)
                if bounds.insetBy(dx: -14, dy: -14).contains(point), moved <= 32 { onTap?() }
            }
        } else if optionsView != nil {
            PerfLog.recordCounter("keyLongPick")
            let picked = longPressOptions[selectedOption]
            hideOptions()
            onPickOption?(picked)
        } else if dragging {
            dragging = false
            onDragEnded?()
        } else if !alternateFired && !longPressFired && !touchDownFired {
            // Less sensitive tap: finger must lift inside the key and not
            // have wandered, so fast typing does not graze neighbour keys.
            do {
                let point = activeTouch.location(in: self)
                let moved = hypot(point.x - startPoint.x, point.y - startPoint.y)
                if bounds.insetBy(dx: -14, dy: -14).contains(point), moved <= 32 {
                    onTap?()
                } else {
                    PerfLog.recordCounter("keyEndedNoFire")
                }
            }
        }
        dragArmed = false
        if touchDownFired { touchDownFired = false; onTouchUp?() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        var primaryEnded = false
        for touch in touches {
            if let fired = extraTouches.removeValue(
                forKey: ObjectIdentifier(touch)) {
                if fired { onTouchUp?() }
            } else if touch === activeTouch {
                primaryEnded = true
            }
        }
        guard primaryEnded else { return }
        PerfLog.recordCounter(
            touchDownFired ? "keyCancelFired" : "keyCancelPlain")
        self.activeTouch = nil
        longPressTimer?.invalidate()
        dragArmed = false
        setHighlighted(false)
        hideOptions()
        if dragging {
            dragging = false
            onDragEnded?()
        }
        if touchDownFired { touchDownFired = false; onTouchUp?() }
    }
}

/// Delete key with WeChat-style gestures:
/// tap deletes one, hold repeats with acceleration, swipe left deletes
/// char by char, and swiping back right (without lifting) restores them.
final class DeleteKey: UIControl {
    /// Delete one unit; return what was deleted so it can be restored.
    var onDeleteStep: (() -> String?)?
    var onRestoreStep: ((String) -> Void)?
    var onTouchEnded: (() -> Void)?
    var onDeleteParagraph: (() -> String?)?
    var onTapHaptic: (() -> Void)?

    var keyBackground: UIColor = UIColor.systemGray4 {
        didSet { if !isHighlightedKey { backgroundColor = restingBackground } }
    }

    private let label = UILabel()
    private var stack: [String] = []
    private var anchorX: CGFloat = 0
    private var anchorY: CGFloat = 0
    /// Original touch point. The repeat timer shifts anchorX
    /// right by one step per repeat delete, so judging finger
    /// drift against anchorX kills the repeat after ~3 deletes
    /// on any touchesMoved; drift is judged against this.
    private var touchOriginX: CGFloat = 0
    private var paragraphDeleted = false
    private var deletedCount = 0
    private var repeatTimer: Timer?
    private var repeatCount = 0
    private var isHighlightedKey = false
    private weak var activeTouch: UITouch?
    private let step: CGFloat = 28
    private let glassView = makeGlassView()
    private let lever = KeyLeverLayer()

    init() {
        super.init(frame: .zero)
        PerfLog.liveKeys += 1
        isExclusiveTouch = false
        layer.cornerRadius = 11
        layer.borderWidth = 0.5
        layer.borderColor = UIColor(white: 1, alpha: 0.22).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 1.5)
        layer.shadowOpacity = glassView == nil ? 0.28 : 0.12
        layer.shadowRadius = 0.5
        backgroundColor = keyBackground
        isMultipleTouchEnabled = true
        if let glassView { addSubview(glassView) }
        layer.addSublayer(lever)
        label.text = "⌫"
        label.font = .systemFont(ofSize: 22)
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        addSubview(label)
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { PerfLog.liveKeys -= 1 }

    /// Same KeyStyle application as KeyButton: the
    /// delete glyph follows the keycap colour and the
    /// glass thins over a background image.
    func applyStyle() {
        // Typewriter: red cap, cream glyph.
        label.textColor = KeyStyle.typewriter
            ? UIColor(red: 0.97, green: 0.93,
                      blue: 0.85, alpha: 1)
            : KeyStyle.keyColor ?? .label
        glassView?.alpha = KeyStyle.typewriter
            ? 0 : KeyStyle.glassAlpha
        layer.borderWidth = KeyStyle.typewriter ? 1.5 : 0.5
        layer.borderColor = KeyStyle.typewriter
            ? KeyStyle.metalColor.cgColor
            : UIColor(white: 1,
                      alpha: KeyStyle.borderAlpha).cgColor
        layer.shadowOpacity = KeyStyle.typewriter
            ? 0.35 : KeyStyle.shadowOpacity
        lever.isHidden = !KeyStyle.typewriter
        if !isHighlightedKey {
            backgroundColor = restingBackground
        }
        setNeedsLayout()
    }

    private var restingBackground: UIColor {
        if KeyStyle.typewriter {
            return KeyStyle.deleteCapColor
        }
        if glassView == nil {
            return KeyStyle.backgroundActive
                ? keyBackground.withAlphaComponent(0.25)
                : keyBackground
        }
        return .clear
    }

    private var shadowPathSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        if shadowPathSize != bounds.size {
            shadowPathSize = bounds.size
            layer.shadowPath = UIBezierPath(
                roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        }
        let radius = KeyStyle.typewriter
            ? min(bounds.width, bounds.height) / 2 : 11
        if layer.cornerRadius != radius {
            layer.cornerRadius = radius
            shadowPathSize = .zero
            setNeedsLayout()
            return
        }
        glassView?.frame = bounds
        glassView?.layer.cornerRadius = radius
        lever.layout(in: bounds)
        label.frame = bounds
    }

    private func setHighlighted(_ highlighted: Bool) {
        isHighlightedKey = highlighted
        backgroundColor = highlighted
            ? (KeyStyle.typewriter
                ? KeyStyle.deletePressedColor
                : UIColor.systemGray2)
            : restingBackground
        lever.setPressed(highlighted)
        transform = highlighted
            ? CGAffineTransform(scaleX: 0.93, y: 0.90) : .identity
    }

    @discardableResult
    private func performDelete() -> Bool {
        guard let unit = onDeleteStep?() else { return false }
        stack.append(unit)
        return true
    }

    private func performRestore() {
        guard let unit = stack.popLast() else { return }
        onRestoreStep?(unit)
    }

    private func scheduleRepeat(delay: TimeInterval) {
        repeatTimer?.invalidate()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            // A nil unit (app hides document context) still
            // deleted a character; stopping here froze the
            // repeat mid-hold. Always reschedule.
            if self.performDelete() {
                self.deletedCount += 1
            }
            self.anchorX += self.step
            self.repeatCount += 1
            let interval = max(0.04, 0.11 - Double(self.repeatCount) * 0.008)
            self.scheduleRepeat(delay: interval)
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        PerfLog.recordCounter(
            activeTouch == nil ? "delBegan" : "delExtraBegan")
        repeatTimer?.invalidate()
        activeTouch = touch
        stack = []
        deletedCount = 0
        repeatCount = 0
        anchorX = touch.location(in: superview).x
        touchOriginX = anchorX
        anchorY = touch.location(in: superview).y
        paragraphDeleted = false
        setHighlighted(true)
        KeyButton.onAnyKeyPress?(self)
        // Tap vibrates once; holding to repeat-delete stays silent.
        onTapHaptic?()
        if performDelete() {
            deletedCount = 1
        }
        scheduleRepeat(delay: 0.45)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch, touches.contains(activeTouch) else { return }
        let y = activeTouch.location(in: superview).y
        // Swipe up deletes the whole paragraph; swipe back down undoes.
        if y - anchorY < -40, !paragraphDeleted {
            repeatTimer?.invalidate()
            if let unit = onDeleteParagraph?() {
                stack.append(unit)
                paragraphDeleted = true
            }
            return
        }
        if y - anchorY > 40, paragraphDeleted {
            performRestore()
            paragraphDeleted = false
            return
        }
        if paragraphDeleted { return }
        let x = activeTouch.location(in: superview).x
        if abs(x - touchOriginX) > 24 {
            repeatTimer?.invalidate()
            repeatTimer = nil
        }
        let target = max(0, 1 - Int(floor((x - anchorX) / step)))
        while deletedCount < target {
            performDelete()
            deletedCount += 1
        }
        while deletedCount > target {
            performRestore()
            deletedCount -= 1
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        self.activeTouch = nil
        repeatTimer?.invalidate()
        setHighlighted(false)
        onTouchEnded?()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        self.activeTouch = nil
        repeatTimer?.invalidate()
        setHighlighted(false)
        onTouchEnded?()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            resetTransientState()
        }
    }

    /// Same cleanup as leaving the window (cached panel hidden).
    func resetTransientState() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        activeTouch = nil
        setHighlighted(false)
    }
}
