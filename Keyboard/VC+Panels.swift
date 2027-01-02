import Darwin
import UIKit

/// Right block of the nine-grid panel. Draws the
/// L-shaped return keycap as one shape behind its
/// two touch segments (vertical segment at row 3
/// right, horizontal segment across the bottom
/// row's right columns), so the corner reads as a
/// single key with no seam, gap or blank segment.
final class NineGridReturnBlock: UIView {
    weak var verticalSegment: UIView?
    weak var bottomSegment: UIView?
    var fillColor: UIColor = .gray {
        didSet { setNeedsLayout() }
    }
    private let shape = CAShapeLayer()
    /// Same Liquid Glass backing as every other
    /// key (KeyButton.glassView), one piece per
    /// segment exactly like a normal key. A
    /// single glass masked to the L path rendered
    /// nothing (the effect dies under a layer
    /// mask), leaving bare ↵/换行 glyphs in decor
    /// themes (device screenshots 2026-12-29,
    /// 2027-01-02); solid fill instead was
    /// rejected for not matching the other keys.
    private let glassVertical = makeGlassView()
    private let glassBottom = makeGlassView()
    /// Press mask: segments are chromeHidden, so
    /// neither draws its own highlight; the L
    /// shape swaps fill while either segment is
    /// pressed (user 2027-01-02: no press mask).
    private var pressed = false {
        didSet { if pressed != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        shape.lineWidth = 0.5
        shape.shadowColor = UIColor.black.cgColor
        shape.shadowOffset = CGSize(width: 0, height: 1.5)
        shape.shadowRadius = 0.5
        layer.insertSublayer(shape, at: 0)
        for glass in [glassVertical, glassBottom] {
            if let glass { addSubview(glass) }
        }
        KeyStyle.addPressObserver(
            owner: ObjectIdentifier(self)
        ) { [weak self] key, pressed, _ in
            guard let self,
                  key === verticalSegment
                      || key === bottomSegment
            else { return }
            self.pressed = pressed
        }
    }

    deinit {
        KeyStyle.removePressObserver(
            owner: ObjectIdentifier(self))
    }

    /// KeyStyle changed (background image on/off):
    /// re-read glass/border/shadow in layout, like
    /// KeyButton.applyStyle.
    func applyStyle() { setNeedsLayout() }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func traitCollectionDidChange(
        _ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Segment frames must be final before the
        // L path is derived from them; the block's
        // own bounds can settle a pass earlier and
        // never change again.
        for sub in subviews { sub.layoutIfNeeded() }
        guard let verticalSegment, let bottomSegment
        else { return }
        let v = verticalSegment.convert(
            verticalSegment.bounds, to: self)
        let b = bottomSegment.convert(
            bottomSegment.bounds, to: self)
        guard v.width > 0, b.width > 0, b.minY > v.minY
        else { return }
        let r: CGFloat = 11
        let path = UIBezierPath()
        // Clockwise from the vertical segment's
        // top-left; inner corner is concave.
        path.move(to: CGPoint(x: v.minX + r, y: v.minY))
        path.addLine(to: CGPoint(x: v.maxX - r, y: v.minY))
        path.addQuadCurve(
            to: CGPoint(x: v.maxX, y: v.minY + r),
            controlPoint: CGPoint(x: v.maxX, y: v.minY))
        path.addLine(to: CGPoint(x: b.maxX, y: b.maxY - r))
        path.addQuadCurve(
            to: CGPoint(x: b.maxX - r, y: b.maxY),
            controlPoint: CGPoint(x: b.maxX, y: b.maxY))
        path.addLine(to: CGPoint(x: b.minX + r, y: b.maxY))
        path.addQuadCurve(
            to: CGPoint(x: b.minX, y: b.maxY - r),
            controlPoint: CGPoint(x: b.minX, y: b.maxY))
        path.addLine(to: CGPoint(x: b.minX, y: b.minY + r))
        path.addQuadCurve(
            to: CGPoint(x: b.minX + r, y: b.minY),
            controlPoint: CGPoint(x: b.minX, y: b.minY))
        path.addLine(to: CGPoint(x: v.minX - r, y: b.minY))
        path.addQuadCurve(
            to: CGPoint(x: v.minX, y: b.minY - r),
            controlPoint: CGPoint(x: v.minX, y: b.minY))
        path.addLine(to: CGPoint(x: v.minX, y: v.minY + r))
        path.addQuadCurve(
            to: CGPoint(x: v.minX + r, y: v.minY),
            controlPoint: CGPoint(x: v.minX, y: v.minY))
        path.close()
        shape.path = path.cgPath
        shape.shadowPath = path.cgPath
        // Mirror KeyButton exactly (resting
        // background + glass alpha): decor themes
        // keep the Liquid Glass ON at
        // christmasGlassAlpha over a thinned cap
        // tint -- that glass is what makes the cap
        // read. This block used to zero the glass
        // for decor and raise the tint instead,
        // so the L return vanished into the body
        // (device screenshots 2026-12-30 and
        // 2027-01-02).
        shape.fillColor = pressed
            ? (KeyStyle.themedCap
                ? KeyStyle.capPressedColor
                : UIColor.systemGray2)
                .resolvedColor(with: traitCollection)
                .cgColor
            : KeyStyle.themedCap
            ? KeyStyle.capColor
                .resolvedColor(with: traitCollection)
                .cgColor
            : KeyStyle.hasDecor
            ? KeyStyle.capColor.withAlphaComponent(
                KeyStyle.glassCapAlpha)
                .resolvedColor(with: traitCollection)
                .cgColor
            : glassVertical != nil
            ? UIColor.clear.cgColor
            : (KeyStyle.backgroundActive
                ? fillColor.withAlphaComponent(0.25)
                : fillColor)
                .resolvedColor(with: traitCollection)
                .cgColor
        shape.lineWidth = KeyStyle.themedCap ? 3 : 0.5
        shape.strokeColor = KeyStyle.themedCap
            ? KeyStyle.metalColor.cgColor
            : UIColor(white: 1,
                      alpha: KeyStyle.borderAlpha).cgColor
        shape.shadowOpacity = KeyStyle.themedCap
            ? 0.35 : KeyStyle.shadowOpacity
        // Per-segment glass, frames exactly the
        // segment rects like a normal key's; the
        // vertical piece stretches over the row
        // gap so the L reads continuous, with the
        // tinted L shape beneath bridging corners.
        let glassAlpha = KeyStyle.themedCap
            ? 0 : (KeyStyle.overlayDecor
                ? KeyStyle.christmasGlassAlpha
                : KeyStyle.glassAlpha)
        if let glassVertical {
            glassVertical.frame = CGRect(
                x: v.minX, y: v.minY,
                width: v.width,
                height: b.minY - v.minY)
            glassVertical.alpha = glassAlpha
        }
        if let glassBottom {
            glassBottom.frame = b
            glassBottom.alpha = glassAlpha
        }
    }
}

extension KeyboardViewController {
    // MARK: - Content / panels

    func setupContent() {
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

    func setupOverlays() {
        flashLabel.font = .systemFont(ofSize: 15, weight: .medium)
        flashLabel.textColor = .white
        flashLabel.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        flashLabel.layer.cornerRadius = 8
        flashLabel.layer.masksToBounds = true
        flashLabel.textAlignment = .center
        flashLabel.isHidden = true
        view.addSubview(flashLabel)
    }

    func flash(_ message: String) {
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

    func viewCount(_ root: UIView) -> Int {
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

    func showPanel(_ newPanel: Panel,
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
            // Layout flipped while another panel was
            // up (settings change on appear): the
            // cached tree is the wrong keyboard.
            if lettersPanel != nil,
               builtLettersLayout != lettersLayoutKey {
                lettersPanel?.removeFromSuperview()
                lettersPanel = nil
                lettersShiftButton = nil
                lettersToggleButton = nil
                lettersSpaceButton = nil
                lettersReturnButton = nil
                letterKeyButtons = []
            }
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
                builtLettersLayout = lettersLayoutKey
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
        // Panel visibility decides whether 3D
        // snowfall or the 2D layer is on
        // screen (numbers keep 2D snow).
        applyLeavesSetting()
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

    /// Touch-up half of the touch-down key contract,
    /// shared by letter keys and nine-grid digit
    /// keys: the deferred strip window closes when
    /// the last finger lifts.
    private func touchDownKeyLifted() {
        pendingTouchDownCount = max(
            0, pendingTouchDownCount - 1)
        updateComposingPreview()
        if pendingTouchDownCount == 0 {
            // Gap between two fast keys has count 0.
            // Cloud and LLM must not rebuild the
            // strip here either: they go through the
            // same window as local landings. Outside
            // the window, surface now.
            if shouldDeferStripRefresh {
                mergeCloudDictCandidates(refresh: false)
                scheduleDeferredStripRefresh()
            } else {
                surfacePendingLLMSentence()
                mergeCloudDictCandidates()
                if applyPendingRerank() {
                    refreshTopBar()
                }
            }
        }
    }

    /// Nine-grid digit key: letters on the face,
    /// digit as the hint. Tap appends the digit to
    /// the composition (same touch-down contract as
    /// letter keys); long-press picks one letter,
    /// swipe-up inserts the digit itself.
    private func nineKey(_ letters: String,
                         digit: String) -> KeyButton {
        let key = KeyButton(title: letters, hint: digit,
                            fontSize: 20)
        key.keyBackground = keyColor
        key.setTitleColor(KeyStyle.keyColor ?? .label)
        key.onTap = { [weak self] in
            guard let self else { return }
            self.pendingTouchDownCount += 1
            self.letterTapped(digit)
        }
        key.onTouchUp = { [weak self] in
            self?.touchDownKeyLifted()
        }
        key.firesOnTouchDown = true
        key.repeatsOnExtraTouch = true
        key.onUndoTouchDown = { [weak self] in
            guard let self else { return }
            self.pendingTouchDownCount = max(
                0, self.pendingTouchDownCount - 1)
            // Only undo if this digit is still last.
            if self.buffer.last == digit.first {
                self.buffer.removeLast()
                self.refreshCandidates()
            }
        }
        key.alternateTitle = digit
        key.longPressOptions = letters.map { String($0) }
        key.onPickOption = { [weak self] option in
            guard let self else { return }
            self.feedback()
            self.commitBuffer()
            self.textDocumentProxy.insertText(
                self.autoSpaced(option))
            self.refreshTopBar()
        }
        key.onAlternate = { [weak self] in
            guard let self else { return }
            self.feedback()
            self.commitBuffer()
            self.textDocumentProxy.insertText(
                self.autoSpaced(digit))
            self.refreshTopBar()
        }
        attachCursorDrag(to: key)
        return key
    }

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
            self?.touchDownKeyLifted()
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
                             hint: String? = nil,
                             action: @escaping () -> Void) -> KeyButton {
        let key = KeyButton(title: title, hint: hint,
                            fontSize: fontSize)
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
            // Crash 2027-01-01 (1.0.153 ips):
            // EXC_BAD_ACCESS 0xbad0 inside
            // UIKit reading document state on
            // delete swipe-up -- host document
            // interface already gone during a
            // transition. No window, no read.
            guard let self, self.view.window != nil
            else { return nil }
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
        guard view.window != nil else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        cursorDragText = Array(before + after)
        cursorDragBeforeCount = before.count
        cursorDragAfterCount = after.count
        cursorDragAppliedOffset = 0
    }

    private func endCursorDragCache() {
        updateEnglishSuggestions()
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
    @objc func stripPanned(_ recognizer: UIPanGestureRecognizer) {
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
    @objc func expandPanned(_ recognizer: UIPanGestureRecognizer) {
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
                    } completion: { [weak self] _ in
                        // Momentum finished: a fresh tap must not be
                        // suppressed by the drag that already ended.
                        CandidateButton.suppressTapUntil = nil
                        CandidateButton.suppressTapSetAt = nil
                        // Idle drive: momentum landed
                        self?.buildExpandCellsIfNearBottom()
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
    func buildExpandCellsIfNearBottom() {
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
        guard let scroll = recognizer.view as? UIScrollView else { return }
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

    @objc func gapPanned(_ recognizer: UIPanGestureRecognizer) {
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

    /// Comma/period key, shared by the full
    /// keyboard bottom row (fixed width) and the
    /// nine-grid third row (digit-column width).
    private func makeCommaKey(
        width: CGFloat? = 46) -> KeyButton {
        let comma = KeyButton(
            title: chineseMode ? "，" : ",",
            alternate: chineseMode ? "。" : ".",
            fontSize: 20)
        commaButton = comma
        comma.keyBackground = keyColor
        comma.setTitleColor(KeyStyle.keyColor ?? .label)
        if let width {
            comma.widthAnchor.constraint(
                equalToConstant: width).isActive = true
        }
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
            self.updateEnglishSuggestions()
            commaUndo = { [weak self] in
                guard let self,
                      (self.textDocumentProxy
                        .documentContextBeforeInput ?? "")
                        .hasSuffix(inserted) else { return }
                self.textDocumentProxy.deleteBackward()
                self.updateEnglishSuggestions()
            }
        }
        comma.onUndoTouchDown = {
            commaUndo?()
            commaUndo = nil
        }
        comma.alternateTitle = "。"
        comma.onAlternate = { [weak self] in
            guard let self else { return }
            self.feedback()
            self.commitBuffer()
            self.textDocumentProxy.insertText(
                self.chineseMode ? "。" : ".")
            self.updateEnglishSuggestions()
        }
        comma.onLongPress = { [weak self] in
            self?.punctuationBarVisible = true
            self?.refreshTopBar()
        }
        attachCursorDrag(to: comma)
        return comma
    }

    /// 中英 toggle, shared by the full bottom
    /// row and the nine-grid bottom row.
    private func makeToggleKey(
        width: CGFloat? = 52,
        titleOverride: String? = nil) -> KeyButton {
        let toggle = functionKey(
            titleOverride
                ?? (chineseMode
                    ? (isQuanpin ? "拼" : "双") : "英"),
            fontSize: 16) { [weak self] in
            guard let self else { return }
            self.commitBuffer()
            self.chineseMode.toggle()
            self.updateToggleTitles()
            self.updateEnglishSuggestions()
            // Nine-grid is Chinese-only: English
            // typing gets the full keyboard, and
            // coming back restores the keypad.
            self.syncLettersLayout()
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
                self.updateEnglishSuggestions()
                self.syncLettersLayout()
            }
        }
        toggle.onUndoTouchDown = {
            toggleUndo?()
            toggleUndo = nil
        }
        // Long-press cycles the input layout directly
        // （双拼 -> 拼音全键盘 -> 拼音九宫格 -> 双拼）:
        // switching used to require leaving for the
        // host app's 输入方式 page. The touch-down
        // 中英 toggle is undone by the long press
        // (onUndoTouchDown above) before this fires.
        toggle.onLongPress = { [weak self] in
            self?.cycleInputLayout()
        }
        if let width {
            toggle.widthAnchor.constraint(
                equalToConstant: width).isActive = true
        }
        // A title-override toggle （九宫格 ABC key)
        // keeps its face; updateToggleTitles must
        // not repaint it 拼/英.
        if titleOverride == nil {
            toggleButton = toggle
        }
        return toggle
    }

    /// Return/send key, shared by the full
    /// bottom row and the nine-grid bottom row.
    private func makeReturnKey(
        width: CGFloat? = 84) -> KeyButton {
        // Return stays touch-UP on purpose: it sends, which
        // cannot be undone, and long-press is newline -- firing
        // on touch-down would send before the hold could ever
        // be recognised. Rollover order matters least here.
        let returnKey = functionKey("发送", fontSize: 17) { [weak self] in
            self?.returnTapped()
        }
        returnKey.onLongPress = { [weak self] in self?.newlineTapped() }
        if let width {
            returnKey.widthAnchor.constraint(
                equalToConstant: width).isActive = true
        }
        returnButton = returnKey
        return returnKey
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

        let comma = makeCommaKey()

        let space = makeSpaceKey(
            title: chineseMode ? (isQuanpin ? "拼音" : "双拼")
                               : "English")

        let toggle = makeToggleKey()

        let returnKey = makeReturnKey()

        return rowStack([left, comma, space, toggle, returnKey])
    }

    /// Layout the letters panel should have right
    /// now: nine-grid only for quanpin Chinese;
    /// English and shuangpin are always full.
    var lettersLayoutKey: String {
        isNineGrid && chineseMode ? "nine" : "full"
    }

    /// Rebuild the cached letters panel when the
    /// layout flipped under it （中英 toggle, or a
    /// settings change picked up on appear). The
    /// composition is the caller's to settle first
    /// (toggle commits; appear drops a buffer the
    /// new layout cannot read).
    func syncLettersLayout() {
        guard panel == .letters, lettersPanel != nil,
              builtLettersLayout != lettersLayoutKey
        else { return }
        lettersPanel?.removeFromSuperview()
        lettersPanel = nil
        lettersShiftButton = nil
        lettersToggleButton = nil
        lettersSpaceButton = nil
        lettersReturnButton = nil
        letterKeyButtons = []
        showPanel(.letters, restoring: true)
    }

    /// Long-press on the 中英 toggle: cycle
    /// 双拼全键盘 -> 拼音全键盘 -> 拼音九宫格.
    /// Writes the same Settings the host app writes,
    /// so both entries stay in agreement.
    func cycleInputLayout() {
        feedback()
        commitBuffer()
        let next = Settings.nextInputLayout(
            mode: Settings.inputMode,
            layout: Settings.quanpinLayout)
        Settings.inputMode = next.mode
        Settings.quanpinLayout = next.layout
        chineseMode = true
        lastAppliedModeKey =
            "\(next.mode)/\(next.layout)"
        // 双拼<->拼音全键盘 keeps the "full" layout
        // key, so syncLettersLayout would not rebuild:
        // repaint hints/titles in place for that leg.
        for key in letterKeyButtons {
            key.setHintHidden(isQuanpin)
        }
        syncLettersLayout()
        updateToggleTitles()
        refreshTopBar()
    }

    private func buildLetters() -> UIView {
        if lettersLayoutKey == "nine" {
            return buildNineGrid()
        }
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
        // Row stagger (theme cap param) is
        // visual only; rows tag their keys.
        let row2KeysList = zip(row2Letters, row2Alternates)
            .map { letterKey($0.0, alternate: $0.1) }
        row2KeysList.forEach { $0.staggerRow = 1 }
        let row2 = rowStack([leftSpacer]
            + row2KeysList + [rightSpacer])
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
        // Delete stays unstaggered: it sits
        // on the right screen edge, offset
        // would clip its cap.
        shift.staggerRow = 2
        let row3KeysList = zip(row3Letters, row3Alternates)
            .map { letterKey($0.0, alternate: $0.1) }
        row3KeysList.forEach { $0.staggerRow = 2 }
        let row3 = rowStack([shift]
            + row3KeysList + [deleteKey])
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
        // Typewriter rod underlay behind the caps
        // (hidden under the default theme); refresh
        // reserves the rod-tip strip above row 1.
        let stack = verticalStack([row1, row2, row3, bottom])
        let container = UIView()
        let mechanism = ThemeUnderlayView()
        mechanism.refresh()
        container.addSubview(mechanism)
        container.addSubview(stack)
        mechanism.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        let stackTop = stack.topAnchor.constraint(
            equalTo: container.topAnchor)
        mechanism.stackTopConstraint = stackTop
        let stackBottom = stack.bottomAnchor
            .constraint(equalTo: container.bottomAnchor)
        mechanism.stackBottomConstraint = stackBottom
        mechanism.keyStack = stack
        NSLayoutConstraint.activate([
            mechanism.topAnchor.constraint(
                equalTo: container.topAnchor),
            mechanism.bottomAnchor.constraint(
                equalTo: container.bottomAnchor),
            mechanism.leadingAnchor.constraint(
                equalTo: container.leadingAnchor),
            mechanism.trailingAnchor.constraint(
                equalTo: container.trailingAnchor),
            stackTop,
            stackBottom,
            stack.leadingAnchor.constraint(
                equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(
                equalTo: container.trailingAnchor),
        ])
        mechanism.refresh()
        mountThemeOverlay(in: container)
        return container
    }

    /// Christmas + falling-decor 3D scene
    /// (non-interactive; hidden unless a
    /// snow/bulb decor theme or the falling
    /// effect is up). It reorders itself by
    /// mode: above the caps by day and for
    /// falling-only scenes, behind the key
    /// stack on Christmas nights (bulbs and
    /// flakes under the glass). Same mount
    /// for the full keyboard and nine-grid;
    /// numbers/symbols panels keep 2D.
    private func mountThemeOverlay(
        in container: UIView
    ) {
        let overlay = ThemeOverlayView()
        // 3D falling up/down flips the 2D
        // falling layer (hide / resume).
        overlay.onFallingStateChanged = {
            [weak self] in
            self?.applyLeavesSetting()
        }
        overlay.translatesAutoresizingMaskIntoConstraints
            = false
        container.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(
                equalTo: container.topAnchor),
            overlay.bottomAnchor.constraint(
                equalTo: container.bottomAnchor),
            overlay.leadingAnchor.constraint(
                equalTo: container.leadingAnchor),
            overlay.trailingAnchor.constraint(
                equalTo: container.trailingAnchor),
        ])
        overlay.refresh()
    }

    /// Nine-grid （九宫格） home panel, user-fixed
    /// layout (2026-12-29):
    ///   ， #?!  ABC  DEF  删除
    ///   。 GHI  JKL  MNO  0
    ///   ？ PQRS TUV  WXYZ 换行┐
    ///   123 空格 拼音 换行（L形大键，右侧+底栏右）
    /// Left column is a scrollable punctuation
    /// strip (， 。 ？ first, more below), like the
    /// number pad's left column; its first key ，
    /// doubles as the 分词 separator while
    /// composing. #?! is the symbols key (opens
    /// the symbols panel). 拼音 is the 中英 toggle.
    /// Same total height as the full keyboard.
    private func buildNineGrid() -> UIView {
        func sideKey(_ title: String, fontSize: CGFloat = 17,
                     hint: String? = nil,
                     action: @escaping () -> Void)
            -> KeyButton {
            functionKey(title, fontSize: fontSize,
                        hint: hint, action: action)
        }
        let punctuations = ["，", "。", "？", "！", "、",
                            "；", "：", "…", "—", "·",
                            "“", "”", "‘", "’", "（",
                            "）", "《", "》", "【", "】",
                            "~", "¥", "%", "@", "#",
                            "*", "+", "-", "=", "/",
                            "\\", "|", "<", ">", "^",
                            "_", "`", "$", "&"]
        let punctKeys = punctuations.enumerated().map {
            index, mark -> KeyButton in
            let key = KeyButton(
                title: mark,
                hint: index == 0 ? "分词" : nil,
                fontSize: 20)
            key.keyBackground = functionKeyColor
            key.setTitleColor(KeyStyle.keyColor ?? .label)
            key.onTap = { [weak self] in
                guard let self else { return }
                self.feedback()
                if index == 0, !self.buffer.isEmpty {
                    guard !self.buffer.hasSuffix("'"),
                          self.buffer.count < 36
                    else { return }
                    self.buffer += "'"
                    self.scheduleCandidateRefresh()
                    return
                }
                self.commitBuffer()
                self.insertPairedSymbol(mark)
                self.refreshTopBar()
            }
            return key
        }
        let punctScroll = makeSymbolScrollColumn(
            keys: punctKeys, width: 68)
        ninePunctScroll = punctScroll
        let numbers = sideKey("123") { [weak self] in
            guard let self else { return }
            self.commitBuffer()
            self.showPanel(.numbers)
        }
        numbers.firesOnTouchDown = true
        let leftStack = UIStackView(
            arrangedSubviews: [punctScroll, numbers])
        leftStack.axis = .vertical
        leftStack.spacing = 10
        leftStack.widthAnchor.constraint(
            equalToConstant: 68).isActive = true

        // #?! is the symbols key; small 1 hint and
        // swipe-up inserts 1 (the digit with no
        // nine-grid key of its own), like the digit
        // keys. Touch-up, not touch-down: firing on
        // touch-down opened the symbols panel before
        // a swipe could ever register.
        let symbols = sideKey("#?!", fontSize: 16,
                              hint: "1") {
            [weak self] in
            guard let self else { return }
            self.commitBuffer()
            self.showPanel(.symbols)
        }
        symbols.alternateTitle = "1"
        symbols.onAlternate = { [weak self] in
            guard let self else { return }
            self.feedback()
            self.commitBuffer()
            self.textDocumentProxy.insertText(
                self.autoSpaced("1"))
            self.refreshTopBar()
        }
        let zero = sideKey("0", fontSize: 20) {
            [weak self] in
            guard let self else { return }
            self.commitBuffer()
            self.textDocumentProxy.insertText("0")
            self.refreshTopBar()
        }
        let row1 = rowStack([symbols,
                             nineKey("ABC", digit: "2"),
                             nineKey("DEF", digit: "3"),
                             makeDeleteKey()])
        row1.distribution = .fillEqually
        let row2 = rowStack([nineKey("GHI", digit: "4"),
                             nineKey("JKL", digit: "5"),
                             nineKey("MNO", digit: "6"),
                             zero])
        row2.distribution = .fillEqually
        let row3 = rowStack([nineKey("PQRS", digit: "7"),
                             nineKey("TUV", digit: "8"),
                             nineKey("WXYZ", digit: "9")])
        row3.distribution = .fillEqually
        // L-shaped return: vertical segment at row 3
        // right, horizontal segment spanning the
        // bottom row's right two columns. Neither
        // segment draws its own chrome; the right
        // block draws one L keycap behind both (see
        // NineGridReturnBlock), so no seam or blank
        // segment shows. Title lives on the bottom
        // segment (makeReturnKey, so 发送/搜索 still
        // update); the vertical segment carries ↵.
        let returnVertical = sideKey("↵", fontSize: 20) {
            [weak self] in self?.returnTapped()
        }
        returnVertical.onLongPress = { [weak self] in
            self?.newlineTapped()
        }
        returnVertical.chromeHidden = true
        let lower = rowStack([row3, returnVertical])
        returnVertical.widthAnchor.constraint(
            equalTo: row3.widthAnchor,
            multiplier: 1.0 / 3.0, constant: -10.0 / 3.0)
            .isActive = true
        let space = makeSpaceKey(title: "空格")
        let toggle = makeToggleKey(
            width: nil, titleOverride: "拼音")
        let returnKey = makeReturnKey(width: nil)
        returnKey.chromeHidden = true
        let row4 = rowStack([space, toggle, returnKey])
        toggle.widthAnchor.constraint(
            equalTo: space.widthAnchor).isActive = true
        // Bottom segment spans two columns plus gap.
        returnKey.widthAnchor.constraint(
            equalTo: toggle.widthAnchor,
            multiplier: 2, constant: 5).isActive = true
        let rightStack = UIStackView(
            arrangedSubviews: [row1, row2, lower, row4])
        rightStack.axis = .vertical
        rightStack.spacing = 10
        rightStack.distribution = .fillEqually
        let rightBlock = NineGridReturnBlock()
        rightBlock.fillColor = functionKeyColor
        rightBlock.verticalSegment = returnVertical
        rightBlock.bottomSegment = returnKey
        rightStack.translatesAutoresizingMaskIntoConstraints
            = false
        rightBlock.addSubview(rightStack)
        NSLayoutConstraint.activate([
            rightStack.topAnchor.constraint(
                equalTo: rightBlock.topAnchor),
            rightStack.bottomAnchor.constraint(
                equalTo: rightBlock.bottomAnchor),
            rightStack.leadingAnchor.constraint(
                equalTo: rightBlock.leadingAnchor),
            rightStack.trailingAnchor.constraint(
                equalTo: rightBlock.trailingAnchor),
        ])
        let outer = rowStack([leftStack, rightBlock])
        // 123 lines up with the bottom row. Activated
        // only now: numbers (left column) and row4
        // (right block) have no common ancestor until
        // outer joins them, and activating earlier
        // throws (1.0.112 crash on switching to
        // nine-grid).
        numbers.heightAnchor.constraint(
            equalTo: row4.heightAnchor).isActive = true
        outer.isLayoutMarginsRelativeArrangement = true
        outer.layoutMargins = UIEdgeInsets(
            top: 4, left: 6, bottom: 6, right: 6)
        // Wrap so the Christmas overlay can sit
        // above the nine-grid caps too.
        let container = UIView()
        outer.translatesAutoresizingMaskIntoConstraints
            = false
        container.addSubview(outer)
        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(
                equalTo: container.topAnchor),
            outer.bottomAnchor.constraint(
                equalTo: container.bottomAnchor),
            outer.leadingAnchor.constraint(
                equalTo: container.leadingAnchor),
            outer.trailingAnchor.constraint(
                equalTo: container.trailingAnchor),
        ])
        mountThemeOverlay(in: container)
        return container
    }

    /// Vertically scrollable gray symbol column,
    /// shared by the number pad (left symbols) and
    /// the nine-grid punctuation column. Keys fire
    /// on touch-up only and taps are suppressed
    /// while scrolling, so a swipe never inserts.
    /// The fourth key peeks past the fold, which
    /// signals the column scrolls.
    private func makeSymbolScrollColumn(
        keys: [KeyButton], width: CGFloat) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.canCancelContentTouches = true
        scroll.delaysContentTouches = false
        // The scroll view's own pan never won against
        // the key touches on device (same failure as
        // the candidate strip), so drive contentOffset
        // with our own pan recognizer.
        scroll.panGestureRecognizer.isEnabled = false
        let pan = UIPanGestureRecognizer(
            target: self,
            action: #selector(symbolColumnPanned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = self
        scroll.addGestureRecognizer(pan)
        let keyHeight: CGFloat = 44
        let spacing: CGFloat = 6
        for (index, key) in keys.enumerated() {
            key.firesOnTouchDown = false
            key.onUndoTouchDown = nil
            let tap = key.onTap
            key.onTap = { [weak self] in
                guard let self,
                      Date() >= self.symbolTapSuppressUntil
                else { return }
                tap?()
            }
            key.onDragBegan = nil
            key.onDragChanged = nil
            key.onDragEnded = nil
            key.onDragArmed = nil
            key.layer.cornerRadius = 6
            key.frame = CGRect(
                x: 0,
                y: CGFloat(index) * (keyHeight + spacing),
                width: width, height: keyHeight)
            scroll.addSubview(key)
        }
        scroll.contentSize = CGSize(
            width: width,
            height: CGFloat(keys.count)
                * (keyHeight + spacing) - spacing)
        return scroll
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
        // Left gray column: scrollable symbol strip
        // spanning the first three digit rows, with
        // the transparent back key fixed below it.
        let leftSymbols = ["@", "%", "-", "+", "×", "÷", "=",
                           "(", ")", "#", "*"]
        let symbolKeys = leftSymbols.map { symbol -> KeyButton in
            if symbol == "@" {
                return padKey("@", function: true, fontSize: 20) {
                    [weak self] in
                    guard let self else { return }
                    self.commitBuffer()
                    self.pendingPaste = nil
                    self.textDocumentProxy.insertText("@")
                    self.refreshTopBar()
                }
            }
            // Calculator input path, same as before for
            // % - +; / x ÷ = and friends join it so
            // expressions typed from this column still
            // produce calc candidates.
            return insertKey(symbol, function: true, fontSize: 20)
        }
        let symbolScroll = makeSymbolScrollColumn(
            keys: symbolKeys, width: 68)
        numberSymbolScroll = symbolScroll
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
            // Operator-first from the symbol panel
            // seeds from a number already in the
            // field, same as appendCalc.
            if self.calcBuffer.isEmpty, symbol.count == 1,
               "+-×÷%*/".contains(symbol),
               let seed = Calculator.trailingExpression(
                   in: self.textDocumentProxy
                       .documentContextBeforeInput ?? "") {
                self.calcBuffer = seed
            }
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

    /// Requests the host app queued in shared settings:
    /// dictionary files and the model live in this
    /// container, so the app only sets flags and the
    /// keyboard executes them on appear.
    func runPendingRequests() {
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
            let pending = CloudDictionary.pendingPacks(
                catalog: dictionaries,
                hasBase: Engine.shared.hasDictionary,
                importedVersion: {
                    Engine.shared.importedVersion($0)
                })
            func step(_ index: Int) {
                guard index < pending.count else { return }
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
            // allocated alongside mem: the 2026-12-17
            // 1.0.24 log's arena step (84.1 -> 88.1)
            // landed during the settings dwell, before
            // settings->letters was even tapped, and
            // later panel switches never stepped again.
            // The copy transient (summary + pasteboard
            // + diagnose) is the one large allocation
            // in that dwell; stamp allocated before it
            // here and after it in the button action so
            // the next log prices copy vs dwell.
            PerfLog.diagnoseLine = String(
                format: "diagnose: copyClick mem=%.1fMB"
                    + " allocated=%.1f",
                PerfLog.footprintMB(),
                PerfLog.mallocAllocatedMB())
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
    func insertPairedSymbol(_ symbol: String) {
        // Text after the cursor: no pair completion,
        // insert only what was typed.
        guard CandidatePipeline.shouldCompletePair(
            contextAfterInput: textDocumentProxy
                .documentContextAfterInput)
        else {
            textDocumentProxy.insertText(symbol)
            return
        }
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

}
