import Darwin
import UIKit

extension KeyboardViewController {
    /// Register the cat pat hook. Idempotent and
    /// self-healing: the hook is a single static slot
    /// shared by every retained controller, so another
    /// controller appearing/disappearing can steal or
    /// clear it while this one stays on screen -- then
    /// no press ever woke the cat and it sat ducked on
    /// the O/P keys with faded arms (user 2026-12-15).
    /// Re-asserted from refreshTopBar (typing path)
    /// whenever the slot is not ours.
    func registerCatPatHook() {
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
            self.catView.pat(
                keyFrame: frame,
                title: (key as? KeyButton)?.titleText)
        }
    }

    func applyCatSetting() {
        if Settings.catPaw {
            catView.start(style: .saved, mode: .saved)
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
    func refreshCatVisibility() {
        catView.isHidden = !Settings.catPaw
            || !(panel == .letters || panel == .numbers)
    }

    func applyLeavesSetting() {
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
    /// Backdrop pair at the very back of the tree.
    /// Re-installed on load after release removed it:
    /// a hidden full-screen layer keeps its backing
    /// store (iosurface) resident, so release detaches
    /// the views instead of only hiding them.
    func installBackdropIfNeeded() {
        guard backgroundImageView.superview == nil
        else { return }
        for (index, backdrop) in [backgroundImageView,
                                  backgroundDimView]
            .enumerated() {
            backdrop.translatesAutoresizingMaskIntoConstraints
                = false
            view.insertSubview(backdrop, at: index)
            NSLayoutConstraint.activate([
                backdrop.topAnchor.constraint(
                    equalTo: view.topAnchor),
                backdrop.bottomAnchor.constraint(
                    equalTo: view.bottomAnchor),
                backdrop.leadingAnchor.constraint(
                    equalTo: view.leadingAnchor),
                backdrop.trailingAnchor.constraint(
                    equalTo: view.trailingAnchor)
            ])
        }
    }

    func releaseBackgroundImage() {
        let wasActive = backgroundImageView.image != nil
        backgroundImageView.image = nil
        backgroundImageView.layer.contents = nil
        backgroundImageView.removeFromSuperview()
        backgroundDimView.removeFromSuperview()
        appearanceSignature = ""
        backgroundImageSignature = ""
        if KeyStyle.backgroundActive {
            KeyStyle.backgroundActive = false
            applyKeyStyleToTree()
        }
        if wasActive {
            // Return the freed bitmap pages now instead
            // of waiting for the next panel/idle sweep.
            DispatchQueue.main.async {
                ArenaRelief.boundary()
            }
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
            } else if let block = view
                as? NineGridReturnBlock {
                block.applyStyle()
            }
            for subview in view.subviews { walk(subview) }
        }
        walk(view)
        // Detached cached panels are not in the tree:
        // without this their keys keep the thin
        // background-mode glass after the image is
        // cleared (numbers panel is only rebuilt under
        // full pressure, so it could stay wrong for
        // the process lifetime).
        if let lettersPanel, lettersPanel.superview == nil {
            walk(lettersPanel)
        }
        if let numbersPanel, numbersPanel.superview == nil {
            walk(numbersPanel)
        }
    }

    /// Custom colours + background image, applied on
    /// appear when the settings signature changed.
    /// Colour objects are parsed once here and cached;
    /// per-key paths only read the cached UIColors.
    /// Clearing the image in the host app lands here
    /// as enabled=false / file gone: image released,
    /// glass restored to default parameters.
    func applyAppearanceSetting() {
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
            Settings.keyboardTheme,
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
        KeyStyle.theme = Settings.keyboardTheme
        // Typewriter body: warm paper in light, dark
        // metal in dark. A background image, when on,
        // still covers it.
        view.backgroundColor = KeyStyle.typewriter
            ? UIColor { $0.userInterfaceStyle == .dark
                ? UIColor(red: 0.08, green: 0.07,
                          blue: 0.06, alpha: 1)
                : UIColor(red: 0.87, green: 0.80,
                          blue: 0.68, alpha: 1) }
            : UIColor(white: 0, alpha: 0.01)
        previewLabel.textColor = primaryTextColor
        cloudTitleCache.removeAll()
        let showBackground = Settings.keyboardBackgroundEnabled
            && KeyboardBackground.exists
        let imageSignature = showBackground
            ? "bg|" + stamp : "nobg"
        if imageSignature != backgroundImageSignature {
            backgroundImageSignature = imageSignature
            let wasActive =
                backgroundImageView.image != nil
            if showBackground {
                // One decode, replacing any previous
                // image; the old bitmap is released
                // with the swap. Dim/colour-only
                // changes never reach this branch.
                backgroundImageView.image =
                    KeyboardBackground.loadImage()
                if backgroundImageView.image != nil {
                    installBackdropIfNeeded()
                }
            } else {
                backgroundImageView.image = nil
                backgroundImageView.layer.contents = nil
                backgroundImageView.removeFromSuperview()
                backgroundDimView.removeFromSuperview()
                if wasActive {
                    DispatchQueue.main.async {
                        ArenaRelief.boundary()
                    }
                }
            }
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
        lastVisible = []
        stripTitles = []
        refreshTopBar()
    }
}
