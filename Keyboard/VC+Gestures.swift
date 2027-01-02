import Darwin
import UIKit

extension KeyboardViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        // Expand tap wins outright; strip/gap pans must not also
        // run for a touch that expanded the grid.
        gestureRecognizer !== expandTapRecognizer
            && other !== expandTapRecognizer
            && gestureRecognizer !== clearTapRecognizer
            && other !== clearTapRecognizer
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
        if gestureRecognizer === clearTapRecognizer {
            // Zone frame depends only on the root
            // view (like expand), never on the
            // strip's constraint state.
            guard !clearTouchOverlay.isHidden else {
                return false
            }
            return clearTouchOverlay.frame.contains(
                touch.location(in: view))
        }
        // The strip's own pan lives on candidateScroll; let it see
        // touches on the candidate buttons it must slide.
        if gestureRecognizer.view === candidateScroll { return true }
        if gestureRecognizer.view === expandScroll { return true }
        // The number pad's symbol column pan likewise lives on its
        // scroll view and must see touches on the symbol keys.
        if gestureRecognizer.view === numberSymbolScroll
            || gestureRecognizer.view === ninePunctScroll {
            return true
        }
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
        LibimeBridge.shared.resetFrequency(word)
        Engine.shared.resetFrequency(word)
        feedback(scale: 1.5)
        flash("已重置「\(word)」词频")
        // Force the expanded grid to rebuild even if its signature
        // (count + first word) happens to stay the same.
        expandSignature = ""
        refreshCandidates()
    }

    func dismissResetPopup() {
        resetPopupButton?.removeFromSuperview()
        resetPopupButton = nil
        resetPopupWord = nil
    }
}
