import Darwin
import UIKit

extension KeyboardViewController {
    // MARK: - Top bar

    func setupTopBar() {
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
        // Tags mark the four right-hand buttons for
        // the Christmas toolbar icons (kind order:
        // cane / candy / gingerbread / bell).
        correct.tag = 9101
        emoji.tag = 9102
        clipboard.tag = 9103
        dismiss.tag = 9104
        [settings, spacer, correct, emoji, clipboard, dismiss].forEach {
            toolbarStack.addArrangedSubview($0)
        }
        updateToolbarDecor()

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
        let clearConfig = UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        clearAssocButton.setImage(
            UIImage(systemName: "xmark.circle.fill", withConfiguration: clearConfig),
            for: .normal)
        clearAssocButton.tintColor = .tertiaryLabel
        // 1% fill like expandTouchOverlay/collapse: a fully
        // transparent button frame passes touches to the host
        // app in the extension, so only taps landing exactly
        // on the 12pt glyph registered (device: clear x
        // "sometimes" dead). The fill makes the whole 48x54
        // frame a real touch target.
        clearAssocButton.backgroundColor = UIColor(white: 0, alpha: 0.01)
        clearAssocButton.isHidden = true
        if !persistentActionsInstalled {
            clearAssocButton.addAction(UIAction { [weak self] _ in
                self?.clearAssocTapped()
            }, for: .touchUpInside)
            // Root recognizer like expand zone: button
            // touchUpInside intermittently swallowed
            // (assoc clear x dead taps). Touch-down in
            // the clear frame always lands; cancels the
            // button touch so it cannot double-fire.
            let clearTap = TouchDownGestureRecognizer(
                target: self,
                action: #selector(clearAssocTapped))
            clearTap.cancelsTouchesInView = true
            clearTap.delaysTouchesBegan = false
            clearTap.delaysTouchesEnded = false
            clearTap.delegate = self
            clearTapRecognizer = clearTap
            view.addGestureRecognizer(clearTap)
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
        // Clear-x zone, same construction. The two
        // zones share the corner but never show
        // together (expand needs a composition,
        // clear needs none); refreshExpandOverlay
        // keeps both hidden states in sync.
        clearTouchOverlay.backgroundColor =
            UIColor(white: 0, alpha: 0.01)
        clearTouchOverlay.isHidden = true
        clearTouchOverlay.isUserInteractionEnabled = true
        clearTouchOverlay.isExclusiveTouch = false
        clearTouchOverlay.isMultipleTouchEnabled = true
        clearTouchOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(clearTouchOverlay)
        NSLayoutConstraint.activate([
            clearTouchOverlay.topAnchor.constraint(
                equalTo: view.topAnchor),
            clearTouchOverlay.heightAnchor.constraint(equalToConstant: 54),
            clearTouchOverlay.trailingAnchor.constraint(
                equalTo: view.trailingAnchor),
            clearTouchOverlay.widthAnchor.constraint(equalToConstant: 48)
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
            // Same 1% fill as clearAssocButton: transparent
            // frames pass touches through in the extension.
            button.backgroundColor = UIColor(white: 0, alpha: 0.01)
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
        dismissPunct.backgroundColor = UIColor(white: 0, alpha: 0.01)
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
        // Manual-frame grid content, strip-style: the
        // rebuild sets frame + contentSize explicitly.
        expandScroll.addSubview(expandStack)
    }

    /// Expand/collapse from the root recognizer. The chevron was
    /// visible when the finger landed, so that tap is intent:
    /// flush deferred candidates for the grid, but do NOT re-check
    /// count > 6 afterwards -- the old guard swallowed the tap
    /// whenever the flush recomputed to <= 6 (stale chevron),
    /// which read as "expand zone hard to tap".
    @objc func clearAssocTapped() {
        if pendingPaste != nil {
            pendingPaste = nil
            refreshTopBar()
        } else {
            clearLLMSuggestions()
        }
    }

    @objc func expandZoneTapped() {
        guard !buffer.isEmpty else { return }
        flushCandidateRefresh()
        guard !buffer.isEmpty, !candidates.isEmpty else { return }
        feedback()
        candidateExpanded.toggle()
        expandFilterConsumed = 0
        expandFilterSyllable = ""
        expandFilterSyllableIndex = -1
        refreshTopBar()
    }

    /// Christmas icons replace the glyphs of the
    /// four top-right toolbar buttons; plain
    /// symbols otherwise.
    /// Called from setup and from
    /// applyAppearanceSetting (theme / dark-mode
    /// signature change), never per keystroke.
    func updateToolbarDecor() {
        let names = [9101: "wand.and.sparkles",
                     9102: "face.smiling.inverse",
                     9103: "list.clipboard",
                     9104: "chevron.down"]
        for case let button as UIButton
            in toolbarStack.arrangedSubviews {
            guard let name = names[button.tag]
            else { continue }
            if let icon = ThemeDecorRenderer
                .toolbarIconImage(
                    kind: button.tag - 9101) {
                button.setImage(icon, for: .normal)
                button.clipsToBounds = false
            } else {
                button.setImage(
                    UIImage(
                        systemName: name,
                        withConfiguration:
                            UIImage.SymbolConfiguration(
                                pointSize: 11.2,
                                weight: .regular)),
                    for: .normal)
            }
        }
    }
}
