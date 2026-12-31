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

    var christmasThemed: Bool {
        KeyStyle.christmasDecor
    }

    /// True while a visible Christmas scene
    /// is actually rendering 3D snowfall.
    /// Hidden panels do not count: their snow
    /// is not on screen.
    func christmasSnowfall3DActive() -> Bool {
        var found = false
        func walk(_ view: UIView) {
            if found || view.isHidden { return }
            if let christmas = view
                as? ChristmasSceneView,
               christmas.snowfall3DActive {
                found = true
                return
            }
            view.subviews.forEach(walk)
        }
        walk(view)
        return found
    }

    /// Pause/resume every Christmas scene
    /// (letters + nine-grid overlays) with
    /// the 2D falling layer. Change-guarded:
    /// callers run per keystroke.
    func setChristmasPaused(_ paused: Bool) {
        guard paused != christmasSnowPaused
        else { return }
        christmasSnowPaused = paused
        func walk(_ view: UIView) {
            if let christmas = view
                as? ChristmasSceneView {
                christmas.setPaused(paused)
            }
            view.subviews.forEach(walk)
        }
        walk(view)
    }

    func applyLeavesSetting() {
        // Typewriter theme: falling leaves are
        // forbidden, even if already enabled
        // before switching (user 2026-12-30).
        // Christmas: falling snow runs in the
        // 3D scene when it is up; the 2D layer
        // hides then (no double snow) and
        // carries the snowfall in snow style
        // whenever 3D is not up, so fallback
        // never means no snow (2026-12-31).
        // Christmas night: ambient falling
        // snow runs on this front layer
        // (user 2026-12-31); the 3D scene
        // is behind the caps at night and
        // its flakes stay off, so no
        // double snow.
        if Settings.fallingLeaves
            && !KeyStyle.typewriter {
            if christmasThemed
                && christmasSnowfall3DActive() {
                leavesView.stop()
            } else {
                leavesView.setStyle(
                    christmasThemed ? .snow : .saved)
                leavesView.start()
            }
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
            } else if let mechanism = view
                as? TypewriterMechanismView {
                mechanism.refresh()
            } else if let christmas = view
                as? ChristmasSceneView {
                christmas.refresh()
            }
            // Top five function buttons: metal round
            // caps under the theme, same positions,
            // no rods (user 2026-12-30).
            if let button = view as? UIButton,
               button.superview === toolbarStack {
                if KeyStyle.typewriter {
                    button.backgroundColor = KeyStyle.capColor
                    button.layer.borderWidth = 2
                    button.layer.borderColor =
                        KeyStyle.metalColor.cgColor
                    button.layer.shadowColor =
                        UIColor.black.cgColor
                    button.layer.shadowOffset =
                        CGSize(width: 0, height: 3)
                    button.layer.shadowOpacity =
                        KeyStyle.darkMode ? 0.6 : 0.35
                    button.layer.shadowRadius = 4
                    button.tintColor = KeyStyle.glyphColor
                } else {
                    button.backgroundColor = UIColor {
                        $0.userInterfaceStyle == .dark
                            ? UIColor(white: 1, alpha: 0.14)
                            : UIColor(white: 1, alpha: 0.55)
                    }
                    button.layer.borderWidth = 0.5
                    button.layer.borderColor =
                        UIColor(white: 1, alpha: 0.18).cgColor
                    button.layer.shadowOpacity = 0
                    button.tintColor = KeyStyle.keyColor ?? .label
                }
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
            ThemeStore.stamp(
                id: Settings.keyboardTheme),
            traitCollection.userInterfaceStyle == .dark
                ? "dark" : "light",
            stamp,
        ].joined(separator: "|")
        guard signature != appearanceSignature else { return }
        appearanceSignature = signature
        KeyStyle.theme = Settings.keyboardTheme
        KeyStyle.palette = ThemeStore.load(
            id: Settings.keyboardTheme)
        KeyStyle.darkMode =
            traitCollection.userInterfaceStyle == .dark
        primaryTextColor = KeyboardColorHex.color(
            Settings.colorPrimaryHex) ?? .systemGreen
        // Typewriter body is light grey by day
        // (dark candidate text) and deep
        // charcoal at night (light text, user
        // 2026-12-31: night is not a white
        // base), so candidate text follows the
        // body, not the system label alone.
        candidateTextColor = KeyboardColorHex.color(
            Settings.colorCandidateHex)
            ?? (KeyStyle.typewriter
                    && !KeyStyle.darkMode
                ? UIColor(red: 0.13, green: 0.13,
                          blue: 0.14, alpha: 1)
                : .label)
        KeyStyle.keyColor = KeyboardColorHex.color(
            Settings.colorKeyHex)
        updateSettingsLogo()
        applyLeavesSetting()
        updateToolbarDecor()
        // Typewriter body: light grey by day,
        // deep charcoal at night (paperColor
        // reads the pack body/bodyDark; black
        // caps + light candidate text at night
        // -- see candidateTextColor above).
        // Appearance itself is never forced.
        view.backgroundColor = KeyStyle.typewriter
            || KeyStyle.hasDecor
            ? KeyStyle.paperColor
            : UIColor(white: 0, alpha: 0.01)
        if view.overrideUserInterfaceStyle != .unspecified {
            view.overrideUserInterfaceStyle = .unspecified
            view.setNeedsLayout()
        }
        previewLabel.textColor = primaryTextColor
        cloudTitleCache.removeAll()
        // A theme owns the body: the background
        // image must not show through it (device
        // screenshot: image bands over the preview).
        let showBackground = !KeyStyle.typewriter
            && !KeyStyle.hasDecor
            && Settings.keyboardBackgroundEnabled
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
