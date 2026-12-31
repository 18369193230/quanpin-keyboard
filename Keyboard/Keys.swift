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
    /// typewriter skin (round black caps, metal ring,
    /// serif glyphs, red delete capsule, one vertical
    /// rod per letter key). Touch geometry never changes with theme.
    static var theme = "default"
    /// Downloaded theme pack for the current id,
    /// loaded by the controller on appear. Palette
    /// entries override the built-in colours below;
    /// mechanism picks the renderer.
    static var palette: ThemePack?
    static var typewriter: Bool {
        theme == "typewriter"
            || palette?.mechanism == "typewriter"
    }
    private static func themed(
        _ key: String, _ fallback: UIColor
    ) -> UIColor {
        let name = darkMode ? key + "Dark" : key
        guard let hex = palette?.palette[name]
                ?? palette?.palette[key],
              let (r, g, b) = ThemePack.rgb(hex)
        else { return fallback }
        return UIColor(red: r, green: g, blue: b,
                       alpha: 1)
    }
    /// System dark mode, set by the controller in
    /// applyAppearanceSetting (and on trait change).
    /// The typewriter skin follows it: light grey
    /// body by day, dark body at night, white caps
    /// by day and black caps at night (user
    /// 2026-12-30), chrome rings
    /// and bright steel rods at night.
    static var darkMode = false
    static var capColor: UIColor {
        themed("cap", darkMode
            ? UIColor(red: 0.105, green: 0.11,
                      blue: 0.115, alpha: 1)
            : UIColor(red: 0.95, green: 0.94,
                      blue: 0.905, alpha: 1))
    }
    /// Pressed face darkens only slightly
    /// (user 2026-12-31: NOT cap sinking --
    /// the ROD segment at the cap must move;
    /// cap press stays mild/normal).
    static var capPressedColor: UIColor {
        darkMode
            ? UIColor(red: 0.055, green: 0.058,
                      blue: 0.062, alpha: 1)
            : UIColor(red: 0.88, green: 0.865,
                      blue: 0.74, alpha: 1)
    }
    static var metalColor: UIColor {
        themed("metal", darkMode
            ? UIColor(red: 0.62, green: 0.64,
                      blue: 0.66, alpha: 1)
            : UIColor(red: 0.43, green: 0.445,
                      blue: 0.46, alpha: 1))
    }
    static var metalLightColor: UIColor {
        darkMode
            ? UIColor(red: 0.92, green: 0.93,
                      blue: 0.94, alpha: 1)
            : UIColor(red: 0.88, green: 0.89,
                      blue: 0.90, alpha: 1)
    }
    /// Rod colour: dark steel in both modes. Do
    /// not take the pack's rodDark here -- the
    /// pushed pack's pale value turned the top
    /// loops into a row of white arches on device
    /// (user 2026-12-31). Night is only a touch
    /// lighter so the line still reads against
    /// the dark body without going white.
    static var metalDarkColor: UIColor {
        darkMode
            ? UIColor(red: 0.30, green: 0.325,
                      blue: 0.355, alpha: 1)
            : UIColor(red: 0.22, green: 0.235,
                      blue: 0.255, alpha: 1)
    }
    /// Rod cylinder shading (user 2026-12-31:
    /// linkage must read as metal): a bright
    /// specular line down one side of the dark
    /// steel rod and a near-black edge down the
    /// other. Thin lines only, so night never
    /// turns into white arches again.
    static var rodHighlightColor: UIColor {
        darkMode
            ? UIColor(red: 0.82, green: 0.85,
                      blue: 0.88, alpha: 0.80)
            : UIColor(red: 0.96, green: 0.97,
                      blue: 0.98, alpha: 0.85)
    }
    static var rodEdgeColor: UIColor {
        UIColor(white: 0, alpha: darkMode ? 0.55 : 0.45)
    }
    /// Typewriter rod hook: the mechanism underlay
    /// registers here to lift the pressed letter's
    /// vertical rod. Set/cleared by the underlay.
    static var leverPressed: ((UIView, Bool) -> Void)?
    /// Geometry param from the theme pack, else the
    /// built-in default (preview geometry).
    static func param(_ name: String,
                      _ fallback: CGFloat) -> CGFloat {
        guard let v = palette?.params?[name],
              v.isFinite, v >= 0, v <= 100
        else { return fallback }
        return CGFloat(v)
    }
    /// Press travel (user 2026-12-31): cap
    /// press is mild/normal only. The visible
    /// action is the linkage itself: the rod
    /// segment AT the cap bends/pivots under
    /// the press while the head lifts out of
    /// its hole (see setActive).
    static func lift(_ view: UIView,
                     pressed: Bool) {
        guard typewriter else {
            view.transform = pressed
                ? CGAffineTransform(
                    scaleX: 0.94, y: 0.92)
                    .translatedBy(x: 0, y: 2)
                : .identity
            return
        }
        if pressed {
            UIView.animate(
                withDuration: 0.12, delay: 0,
                options: [.beginFromCurrentState,
                          .curveEaseOut]) {
                view.transform = CGAffineTransform(
                    scaleX: 0.96, y: 0.96)
                    .translatedBy(x: 0, y: 1.5)
            }
        } else {
            UIView.animate(
                withDuration: 0.42, delay: 0,
                usingSpringWithDamping: 0.42,
                initialSpringVelocity: 0.6,
                options: [.beginFromCurrentState,
                          .allowUserInteraction]) {
                view.transform = .identity
            }
        }
    }
    /// Light steel for spring-coil / rivet detail
    /// under the space bar.
    static var holeRodColor: UIColor {
        // Same dark steel family as the rods;
        // the pack's pale holeRodDark read as
        // white detail at night.
        darkMode
            ? UIColor(red: 0.36, green: 0.38,
                      blue: 0.405, alpha: 1)
            : UIColor(red: 0.32, green: 0.335,
                      blue: 0.355, alpha: 1)
    }
    static var glyphColor: UIColor {
        themed("glyph", darkMode
            ? UIColor(red: 0.91, green: 0.875,
                      blue: 0.785, alpha: 1)
            : UIColor(red: 0.13, green: 0.13,
                      blue: 0.14, alpha: 1))
    }
    /// Paper-texture body: one 160pt tile generated
    /// once and tiled as a pattern colour; no image
    /// asset, no per-key cost.
    static var paperColor: UIColor {
        // Preview body is a clean flat grey (dark at
        // night); the old speckled paper tile read as
        // dirty rectangular patches on device.
        themed("body", darkMode
            ? UIColor(red: 0.085, green: 0.085,
                      blue: 0.09, alpha: 1)
            : UIColor(red: 0.905, green: 0.91,
                      blue: 0.92, alpha: 1))
    }
    /// Cap side wall under the ring; palette
    /// "wall"/"wallDark" by push.
    static var wallColor: UIColor {
        themed("wall", UIColor(
            white: 0.035, alpha: 1))
    }
    static var deleteCapColor: UIColor {
        themed("delete", UIColor(
            red: 0.495, green: 0.078,
            blue: 0.125, alpha: 1))
    }
    static var deletePressedColor: UIColor {
        darkMode
            ? UIColor(red: 0.34, green: 0.055,
                      blue: 0.075, alpha: 1)
            : UIColor(red: 0.40, green: 0.055,
                      blue: 0.095, alpha: 1)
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
    /// Generic decoration interpreter entry: the
    /// pack declares elements, renderers below draw
    /// them. No decor = plain theme.
    static func decor(_ type: String) -> ThemeDecor? {
        palette?.decorElement(type)
    }
    static var hasDecor: Bool {
        !(palette?.decor?.isEmpty ?? true)
    }
    static var glassAlpha: CGFloat {
        backgroundActive ? 0.15 : 1.0
    }
    static var borderAlpha: CGFloat {
        backgroundActive ? 0.04 : 0.22
    }
    static var shadowOpacity: Float {
        backgroundActive ? 0.0 : 0.18
    }
}

/// Typewriter keycap: a true circle (wide keys a
/// capsule) centred in the cell, black face inside
/// a metal double ring. Drawing the cap as the
/// button's own rounded rect stretched it into a
/// vertical oval -- the cell is taller than wide --
/// which is what the 2026-12-30 screenshot showed.
/// Diameter reaches into the inter-key gap
/// (width + 3, capped at height - 12) so caps sit
/// dense like a real typewriter; touch geometry is
/// still the whole cell.
final class TypewriterCapLayer: CAShapeLayer {
    private let wall = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let face = CAShapeLayer()
    private let ringGrad = CAGradientLayer()
    private let faceGrad = CAGradientLayer()
    private(set) var capRect: CGRect = .zero
    private var pressedState = false

    override init() {
        super.init()
        fillColor = KeyStyle.metalColor.cgColor
        shadowColor = UIColor.black.cgColor
        applyShadow(animated: false)
        wall.fillColor = KeyStyle.wallColor.cgColor
        addSublayer(wall)
        ring.fillColor = UIColor.white.cgColor
        face.fillColor = UIColor.white.cgColor
        face.strokeColor = UIColor(white: 0, alpha: 0.15).cgColor
        face.lineWidth = 1
        // Chrome ring + dished face gradients, masked
        // by the ring/face shapes (preview: thin chrome
        // ring, concave face, top light).
        ringGrad.mask = ring
        faceGrad.mask = face
        addSublayer(ringGrad)
        addSublayer(faceGrad)
        setFaceColor(KeyStyle.capColor)
        isHidden = true
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setFaceColor(_ color: UIColor) {
        func shade(_ f: CGFloat) -> CGColor {
            var r: CGFloat = 0, g: CGFloat = 0
            var b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b,
                         alpha: &a)
            let t: CGFloat = f > 0 ? 1 : 0
            let k = abs(f)
            return UIColor(
                red: r + (t - r) * k,
                green: g + (t - g) * k,
                blue: b + (t - b) * k,
                alpha: a).cgColor
        }
        // Dished face: dark top inner shadow, light
        // lower rim.
        faceGrad.colors = [shade(0.17), shade(0.03),
                           shade(-0.40)]
        faceGrad.locations = [0, 0.4, 1]
    }

    /// Cap drop shadow, pushable by theme pack
    /// params (2026-12-30): shadowOffsetY /
    /// shadowRadius in points, shadowOpacity /
    /// shadowOpacityDark in percent. Defaults are
    /// the preview's big soft drop (4 / 6 / 32 /
    /// 55); pressed pulls it in by ratio.
    func applyShadow(animated: Bool) {
        let offsetY = KeyStyle.param(
            "shadowOffsetY", 6)
        let radius = KeyStyle.param(
            "shadowRadius", 9)
        let opacity = KeyStyle.param(
            KeyStyle.darkMode
                ? "shadowOpacityDark"
                : "shadowOpacity",
            KeyStyle.darkMode ? 55 : 40) / 100
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(
                pressedState ? 0.07 : 0.12)
        } else {
            CATransaction.setDisableActions(true)
        }
        // Mild press: shadow contracts a
        // little only; rod does the acting.
        shadowOffset = CGSize(
            width: pressedState ? 0.5 : 1.5,
            height: pressedState
                ? offsetY * 0.65 : offsetY)
        shadowOpacity = Float(
            pressedState
                ? opacity * 0.8 : opacity)
        shadowRadius = pressedState
            ? radius * 0.7 : radius
        CATransaction.commit()
    }

    /// Press travel: mild cap press; the rod
    /// segment at the cap carries the motion.
    func setPressed(_ pressed: Bool) {
        pressedState = pressed
        applyShadow(animated: true)
    }

    /// Re-read the day/night palette (init colours go
    /// stale when the system flips appearance).
    func refreshColors() {
        fillColor = KeyStyle.metalColor.cgColor
        ringGrad.colors = [
            KeyStyle.metalLightColor.cgColor,
            KeyStyle.metalColor.cgColor,
            UIColor(white: KeyStyle.darkMode
                        ? 0.24 : 0.34, alpha: 1).cgColor,
            UIColor(white: KeyStyle.darkMode
                        ? 0.08 : 0.16, alpha: 1).cgColor]
        ringGrad.locations = [0, 0.35, 0.75, 1]
        face.strokeColor = UIColor(
            white: KeyStyle.darkMode ? 1 : 0,
            alpha: 0.15).cgColor
        applyShadow(animated: false)
        wall.fillColor = KeyStyle.wallColor.cgColor
    }

    @discardableResult
    func layout(in bounds: CGRect,
                forceCapsule: Bool = false) -> CGRect {
        refreshColors()
        frame = bounds
        // Preview density (measured 2026-12-30):
        // cap diameter = cell width + capGrow,
        // row pitch only ~5pt more, caps nearly
        // touch. Old height-4 cap floated in a
        // 51pt row pitch -- the device/preview gap.
        let grow = KeyStyle.param("capGrow", 0)
            - KeyStyle.param("capShrink", 2)
        let height = min(bounds.height + 2,
                         KeyStyle.param("capHeight", 36))
        let rect: CGRect
        if !forceCapsule,
           bounds.width <= bounds.height * 1.15 {
            let d = min(bounds.height + 2,
                        bounds.width + grow)
            rect = CGRect(x: bounds.midX - d / 2,
                          y: bounds.midY - d / 2,
                          width: d, height: d)
        } else {
            rect = CGRect(x: 1, y: bounds.midY - height / 2,
                          width: bounds.width - 2,
                          height: height)
        }
        capRect = rect
        wall.frame = bounds
        wall.path = UIBezierPath(
            roundedRect: rect.offsetBy(
                dx: 0,
                dy: KeyStyle.param("wallOffset", 3.2)),
            cornerRadius: rect.height / 2).cgPath
        path = UIBezierPath(roundedRect: rect,
                            cornerRadius: rect.height / 2).cgPath
        shadowPath = path
        let ringRect = rect.insetBy(dx: 1, dy: 1)
        ringGrad.frame = bounds
        ring.frame = bounds
        ring.path = UIBezierPath(
            roundedRect: ringRect,
            cornerRadius: ringRect.height / 2).cgPath
        let faceRect = rect.insetBy(dx: 2.2, dy: 2.2)
        faceGrad.frame = bounds
        face.frame = bounds
        face.path = UIBezierPath(
            roundedRect: faceRect,
            cornerRadius: faceRect.height / 2).cgPath
        return rect
    }
}

/// Typewriter mechanism (user 2026-12-31):
/// the top is a row of HOLES, not loops. 17
/// thin dark rods run vertically BEHIND the
/// caps, each from its hole above the first
/// row straight down through every row gap,
/// unbroken, rod head seated in the hole.
/// Pressing a letter bends/pivots the rod
/// segment AT that cap (hinges above/below
/// the cap) while the rod head lifts out
/// of its hole at the top -- one live lever,
/// visibly deforming, not a static decal.
/// Space bar keeps two
/// spring hinges. Drawn behind the caps;
/// static except the pressed rod overlay.
/// No touch.
final class TypewriterMechanismView: UIView {
    private let activeRod = CAShapeLayer()
    private let activeRodHi = CAShapeLayer()
    private let activeRodEdge = CAShapeLayer()
    private let activeCover = CAShapeLayer()
    private var holeX: [CGFloat] = []
    private let holeY: CGFloat = 15
    private let activeHead = CAShapeLayer()
    private var topCapY: CGFloat = 60
    private var nextRowY: CGFloat = 112
    private var bottomRowY: CGFloat = 216
    private var letterFrame: [ObjectIdentifier: CGRect] = [:]
    weak var stackTopConstraint: NSLayoutConstraint?
    weak var stackBottomConstraint: NSLayoutConstraint?
    weak var keyStack: UIStackView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        contentMode = .redraw
        activeRod.fillColor = UIColor.clear.cgColor
        activeRod.lineCap = .round
        activeRod.opacity = 0
        for extra in [activeRodHi, activeRodEdge] {
            extra.fillColor = UIColor.clear.cgColor
            extra.lineCap = .round
            extra.opacity = 0
        }
        activeRodHi.strokeColor =
            KeyStyle.rodHighlightColor.cgColor
        activeRodEdge.strokeColor =
            KeyStyle.rodEdgeColor.cgColor
        activeCover.fillColor = UIColor.clear.cgColor
        activeCover.lineCap = .round
        activeCover.opacity = 0
        activeHead.fillColor =
            KeyStyle.metalLightColor.cgColor
        activeHead.strokeColor =
            KeyStyle.metalDarkColor.cgColor
        activeHead.lineWidth = 1
        activeHead.opacity = 0
        activeHead.shadowColor = UIColor.black.cgColor
        layer.addSublayer(activeCover)
        layer.addSublayer(activeRod)
        layer.addSublayer(activeRodEdge)
        layer.addSublayer(activeRodHi)
        layer.addSublayer(activeHead)
        KeyStyle.leverPressed = { [weak self] key, pressed in
            self?.setActive(key: key, pressed: pressed)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Thin rod only (~1.5pt): pushed packs still
    /// carry the old thick-bar rodWidth, clamp it.
    private var rodWidth: CGFloat {
        min(KeyStyle.param("rodWidth", 1.8), 1.9)
    }

    func refresh() {
        isHidden = !KeyStyle.typewriter
        // Preview row pitch is ~45pt, not the
        // default 51: reserve the hole strip
        // on top, hook-foot strip at the bottom,
        // and tighten row spacing, all by push
        // params. Default theme restores 0/0/10.
        let themed = KeyStyle.typewriter
        let inset: CGFloat = themed
            ? KeyStyle.param("topInset", 34) : 0
        let bottom: CGFloat = themed
            ? -KeyStyle.param("bottomInset", 24) : 0
        let spacing: CGFloat = themed
            ? KeyStyle.param("rowSpacing", 8) : 10
        var dirty = false
        if stackTopConstraint?.constant != inset {
            stackTopConstraint?.constant = inset
            dirty = true
        }
        if stackBottomConstraint?.constant != bottom {
            stackBottomConstraint?.constant = bottom
            dirty = true
        }
        if let keyStack, keyStack.spacing != spacing {
            keyStack.spacing = spacing
            dirty = true
        }
        if dirty { superview?.setNeedsLayout() }
        activeRod.strokeColor =
            KeyStyle.metalDarkColor.cgColor
        activeRodHi.strokeColor =
            KeyStyle.rodHighlightColor.cgColor
        activeRodEdge.strokeColor =
            KeyStyle.rodEdgeColor.cgColor
        activeHead.fillColor =
            KeyStyle.metalLightColor.cgColor
        activeHead.strokeColor =
            KeyStyle.metalDarkColor.cgColor
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        activeRod.frame = bounds
        activeRodHi.frame = bounds
        activeRodEdge.frame = bounds
        activeCover.frame = bounds
        activeHead.frame = bounds
        setNeedsDisplay()
    }

    /// Pressed linkage (user 2026-12-31):
    /// the rod is a LIVE lever, not a decal.
    /// Pressing bends/pivots the rod segment
    /// AT the cap -- hinge points just above
    /// and below the cap swing toward centre
    /// and down under the press -- while the
    /// head lifts out of its hole. The whole
    /// path deforms (animated `path`, same
    /// command count rest<->bent), in front
    /// of the caps at high zPosition, so the
    /// motion is unmissable. Release springs
    /// back with a small overshoot.
    private func setActive(key: UIView, pressed: Bool) {
        guard KeyStyle.typewriter else { return }
        // letterFrame is filled by draw(); if a
        // press lands before first draw (or the
        // panel was rebuilt), collect frames
        // synchronously so the trigger cannot
        // silently miss.
        if letterFrame[ObjectIdentifier(key)] == nil
            || holeX.isEmpty {
            collectFrames()
        }
        guard let frame = letterFrame[
                ObjectIdentifier(key)],
              let rodX = holeX.min(by: {
                  abs($0 - frame.midX)
                      < abs($1 - frame.midX)
              }) else { return }
        // Active rod/head ride in FRONT of the
        // caps (container layer, same bounds as
        // this view -- mechanism is pinned to
        // all container edges, so coordinates
        // match 1:1). The paper cover stays in
        // THIS underlay, behind the caps, where
        // it hides the static rod copy in the
        // row gaps without painting over caps.
        if let host = superview?.layer {
            for l in [activeRod, activeRodEdge,
                      activeRodHi, activeHead]
            where l.superlayer !== host {
                l.frame = bounds
                l.zPosition = 900
                host.addSublayer(l)
            }
        }
        if activeCover.superlayer !== layer {
            activeCover.frame = bounds
            layer.addSublayer(activeCover)
        }
        // Bent-lever geometry. Sign bends the
        // cap segment toward keyboard centre
        // so edge keys never throw the rod
        // off-screen. k=0 rest, k=1 pressed,
        // k<0 release overshoot.
        let sign: CGFloat = rodX < bounds.midX ? 1 : -1
        func rodPath(_ k: CGFloat, dx: CGFloat = 0)
            -> CGPath {
            let pts: [CGPoint] = [
                CGPoint(x: rodX + dx,
                        y: holeY - 10 * k),
                CGPoint(x: rodX + dx + sign * 2 * k,
                        y: max(holeY + 14,
                               frame.minY - 26)),
                CGPoint(x: rodX + dx + sign * 6 * k,
                        y: frame.minY - 5 + 3 * k),
                CGPoint(x: rodX + dx + sign * 8 * k,
                        y: frame.midY + 6 * k),
                CGPoint(x: rodX + dx + sign * 4 * k,
                        y: frame.maxY + 5 + 3 * k),
                CGPoint(x: rodX + dx, y: bottomRowY),
            ]
            let path = UIBezierPath()
            path.move(to: pts[0])
            for pt in pts.dropFirst() {
                path.addLine(to: pt)
            }
            return path.cgPath
        }
        if pressed {
            // Start from the straight rod so the
            // bend animates from the static pose.
            activeRod.path = rodPath(0)
            activeRodHi.path =
                rodPath(0, dx: -rodWidth * 0.22)
            activeRodEdge.path =
                rodPath(0, dx: rodWidth * 0.30)
            activeRod.lineWidth = rodWidth
            activeRodHi.lineWidth = rodWidth * 0.36
            activeRodEdge.lineWidth = rodWidth * 0.32
            // Cover: straight, static, behind caps.
            let cover = UIBezierPath()
            cover.move(to: CGPoint(x: rodX, y: holeY))
            cover.addLine(to: CGPoint(
                x: rodX, y: bottomRowY))
            activeCover.path = cover.cgPath
            activeCover.strokeColor =
                KeyStyle.paperColor.cgColor
            activeCover.lineWidth = rodWidth + 3.5
            activeCover.opacity = 1
            let headR: CGFloat = 3.4
            activeHead.path = UIBezierPath(
                ovalIn: CGRect(
                    x: rodX - headR, y: holeY - headR,
                    width: headR * 2,
                    height: headR * 2)).cgPath
            activeHead.anchorPoint = CGPoint(
                x: rodX / max(bounds.width, 1),
                y: holeY / max(bounds.height, 1))
            activeHead.position = CGPoint(
                x: rodX, y: holeY)
        }
        let dur = pressed ? 0.12 : 0.42
        // Deform the path itself: cap segment
        // pivots, head end rises. Keyframes on
        // release pass through a slight reverse
        // bend (spring overshoot).
        for (l, dx) in [(activeRod, 0),
                        (activeRodHi,
                         -rodWidth * 0.22),
                        (activeRodEdge,
                         rodWidth * 0.30)] {
            let bend = CAKeyframeAnimation(
                keyPath: "path")
            bend.values = pressed
                ? [rodPath(0, dx: dx),
                   rodPath(1, dx: dx)]
                : [rodPath(1, dx: dx),
                   rodPath(-0.18, dx: dx),
                   rodPath(0, dx: dx)]
            bend.keyTimes = pressed
                ? [0, 1] : [0, 0.55, 1]
            bend.duration = dur
            bend.timingFunction =
                CAMediaTimingFunction(
                    name: pressed ? .easeOut
                        : .easeInEaseOut)
            l.add(bend, forKey: "activeBend")
            l.path = rodPath(pressed ? 1 : 0, dx: dx)
            l.transform = CATransform3DIdentity
        }
        // Head lifts out of the hole (Z scale
        // + rise), synced with the bend.
        let scale: CGFloat = pressed ? 1.9 : 1
        var headTo = CATransform3DMakeScale(
            scale, scale, 1)
        headTo.m42 = pressed ? -10 : 0
        let headMove = CABasicAnimation(
            keyPath: "transform")
        headMove.fromValue = NSValue(caTransform3D:
            activeHead.presentation()?.transform
            ?? activeHead.transform)
        headMove.toValue =
            NSValue(caTransform3D: headTo)
        headMove.duration = dur
        headMove.timingFunction =
            CAMediaTimingFunction(
                name: pressed ? .easeOut
                    : .easeInEaseOut)
        activeHead.add(headMove, forKey: "activeLift")
        activeHead.transform = headTo
        activeHead.shadowOffset = CGSize(
            width: pressed ? 2.5 : 0,
            height: pressed ? 8 : 0)
        activeHead.shadowRadius = pressed ? 6 : 0
        activeHead.shadowOpacity = pressed ? 0.7 : 0
        // Rod thickens + brightens + shadow as
        // it comes toward the viewer.
        let widthMove = CABasicAnimation(
            keyPath: "lineWidth")
        widthMove.fromValue =
            activeRod.presentation()?.lineWidth
            ?? activeRod.lineWidth
        widthMove.toValue = pressed
            ? rodWidth * 2.6 : rodWidth
        widthMove.duration = dur
        activeRod.add(widthMove, forKey: "activeWidth")
        activeRod.lineWidth = pressed
            ? rodWidth * 2.6 : rodWidth
        activeRodHi.lineWidth = rodWidth
            * (pressed ? 0.95 : 0.36)
        activeRodEdge.lineWidth = rodWidth
            * (pressed ? 0.85 : 0.32)
        activeRod.strokeColor = (pressed
            ? KeyStyle.metalColor
            : KeyStyle.metalDarkColor).cgColor
        activeRod.shadowColor = UIColor.black.cgColor
        activeRod.shadowOffset = CGSize(
            width: pressed ? 2 : 0,
            height: pressed ? 6 : 0)
        activeRod.shadowRadius = pressed ? 4 : 0
        activeRod.shadowOpacity = pressed ? 0.5 : 0
        for layer in [activeRod, activeRodHi,
                      activeRodEdge, activeHead] {
            let fade = CAKeyframeAnimation(
                keyPath: "opacity")
            fade.values = pressed
                ? [1, 1] : [1, 1, 0]
            fade.keyTimes = pressed
                ? [0, 1] : [0, 0.82, 1]
            fade.duration = pressed ? 0.02 : 0.42
            layer.add(fade, forKey: "activeFade")
            layer.opacity = pressed ? 1 : 0
        }
        if !pressed {
            // Cover drops only after the rod has
            // sprung back over the static copy.
            let fade = CAKeyframeAnimation(
                keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, 0.82, 1]
            fade.duration = 0.42
            activeCover.add(fade, forKey: "coverFade")
            activeCover.opacity = 0
        }
    }

    /// Collect key frames/hole positions
    /// without waiting for draw (press trigger
    /// must never miss). draw() refreshes the
    /// same data when it runs.
    private func collectFrames() {
        guard let container = superview else { return }
        var frames: [CGRect] = []
        var letters: [(ObjectIdentifier, CGRect)] = []
        func walk(_ view: UIView) {
            if view === self { return }
            if let key = view as? KeyButton {
                let f = key.convert(key.bounds, to: self)
                if f.width > 0 {
                    frames.append(f)
                    letters.append(
                        (ObjectIdentifier(key), f))
                }
            } else if let key = view as? DeleteKey {
                let f = key.convert(key.bounds, to: self)
                if f.width > 0 {
                    frames.append(f)
                    letters.append(
                        (ObjectIdentifier(key), f))
                }
            }
            view.subviews.forEach(walk)
        }
        walk(container)
        guard frames.count > 10 else { return }
        letterFrame = Dictionary(
            uniqueKeysWithValues: letters)
        let topY = frames.map(\.midY).min() ?? 0
        topCapY = topY
        bottomRowY = frames.map(\.midY).max()
            ?? bottomRowY
        let topRow = frames
            .filter { abs($0.midY - topY) < 10 }
            .sorted { $0.midX < $1.midX }
        if topRow.count >= 2 {
            let pitch = topRow[1].midX - topRow[0].midX
            let firstX = topRow.first!.midX
            let lastX = topRow.last!.midX
            let step = pitch * min(max(KeyStyle.param(
                "hairpinSpacing", 0.34), 0.25), 0.5)
            let count = max(2, Int(((lastX - firstX)
                / step).rounded()) + 1)
            holeX = (0..<count).map {
                firstX + (lastX - firstX)
                    * CGFloat($0) / CGFloat(count - 1)
            }
        }
    }

    override func draw(_ rect: CGRect) {
        guard KeyStyle.typewriter,
              let container = superview else { return }
        // Body light falloff for depth (user
        // 2026-12-30: overall 3D feel too flat):
        // lighter at top, darker at bottom, one
        // gradient in the static underlay draw.
        if let ctx = UIGraphicsGetCurrentContext() {
            let base = KeyStyle.paperColor
            var r: CGFloat = 0, g: CGFloat = 0
            var b: CGFloat = 0, a: CGFloat = 0
            base.getRed(&r, green: &g, blue: &b,
                        alpha: &a)
            let light = UIColor(
                red: min(1, r * 1.06),
                green: min(1, g * 1.06),
                blue: min(1, b * 1.06), alpha: 1)
            let darkC = UIColor(
                red: r * 0.88, green: g * 0.88,
                blue: b * 0.88, alpha: 1)
            if let grad = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [light.cgColor,
                         darkC.cgColor] as CFArray,
                locations: [0, 1]) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: 0,
                                 y: bounds.height),
                    options: [])
            }
        }
        var frames: [CGRect] = []
        var letters: [(ObjectIdentifier, CGRect)] = []
        func walk(_ view: UIView) {
            if view === self { return }
            if let key = view as? KeyButton {
                let f = key.convert(key.bounds, to: self)
                if f.width > 0 { frames.append(f) }
                letters.append((ObjectIdentifier(key), f))
            } else if let key = view as? DeleteKey {
                let f = key.convert(key.bounds, to: self)
                if f.width > 0 { frames.append(f) }
                letters.append((ObjectIdentifier(key), f))
            }
            view.subviews.forEach(walk)
        }
        walk(container)
        guard frames.count > 10 else { return }
        letterFrame = Dictionary(
            uniqueKeysWithValues: letters)
        let rod = KeyStyle.metalDarkColor
        func stroke(_ path: UIBezierPath, _ color: UIColor,
                    _ width: CGFloat) {
            color.setStroke()
            path.lineWidth = width
            path.lineCapStyle = .round
            path.stroke()
        }
        let rodW = rodWidth
        // Metal cylinder (user 2026-12-31):
        // dark steel body, specular line down
        // the left, near-black edge down the
        // right -- reads as a round steel rod
        // day and night, not a flat stripe.
        func vRod(x: CGFloat, y0: CGFloat, y1: CGFloat,
                  width: CGFloat? = nil) {
            let w = width ?? rodW
            func line(_ dx: CGFloat, _ color: UIColor,
                      _ lw: CGFloat) {
                let path = UIBezierPath()
                path.move(to: CGPoint(x: x + dx, y: y0))
                path.addLine(to: CGPoint(
                    x: x + dx, y: y1))
                stroke(path, color, lw)
            }
            line(0, rod, w)
            line(w * 0.30, KeyStyle.rodEdgeColor,
                 w * 0.32)
            line(-w * 0.22, KeyStyle.rodHighlightColor,
                 w * 0.36)
        }
        // Full-width rods: each runs from its
        // hole above the first row straight down
        // behind every row's caps, unbroken and
        // visible in the row gaps (user
        // 2026-12-31: holes on top, not loops;
        // linkage continuous behind the caps).
        let rows = Dictionary(grouping: frames) {
            Int(($0.midY / 10).rounded())
        }
        let rowMidYs = rows.values
            .compactMap { $0.first?.midY }.sorted()
        let topY = frames.map(\.midY).min() ?? 0
        topCapY = topY
        nextRowY = rowMidYs.first { $0 > topY + 10 }
            ?? topY + 52
        bottomRowY = rowMidYs.max() ?? nextRowY
        let topRow = frames.filter { abs($0.midY - topY) < 10 }
            .sorted { $0.midX < $1.midX }
        if topRow.count >= 2 {
            let pitch = topRow[1].midX - topRow[0].midX
            // Full width (user 2026-12-31): rods
            // and holes span first to last top key
            // so Q/P/A/L/shift/delete columns all
            // connect, not just the W-O band.
            let firstX = topRow.first!.midX
            let lastX = topRow.last!.midX
            let step = pitch * min(max(KeyStyle.param(
                "hairpinSpacing", 0.34), 0.25), 0.5)
            let count = max(2, Int(((lastX - firstX)
                / step).rounded()) + 1)
            holeX = (0..<count).map {
                firstX + (lastX - firstX)
                    * CGFloat($0) / CGFloat(count - 1)
            }
            // Rods first (behind caps), then the
            // hole row over their tops.
            for x in holeX {
                vRod(x: x, y0: holeY, y1: bottomRowY)
            }
            for x in holeX {
                // Hole: dark bore, metal rim, rod
                // head seated inside it. Rim is a
                // diagonal metal gradient (bright
                // top-left, dark bottom-right) and
                // the head a radial bright-steel
                // ball, so both read as machined
                // metal day and night.
                let boreR: CGFloat = 5.6
                let boreRect = CGRect(
                    x: x - boreR, y: holeY - boreR,
                    width: boreR * 2, height: boreR * 2)
                let bore = UIBezierPath(ovalIn: boreRect)
                UIColor(white: KeyStyle.darkMode
                            ? 0.02 : 0.10,
                        alpha: 1).setFill()
                bore.fill()
                if let ctx = UIGraphicsGetCurrentContext() {
                    // Rim ring: clip to annulus, fill
                    // with the metal gradient.
                    ctx.saveGState()
                    let ring = UIBezierPath(
                        ovalIn: boreRect.insetBy(
                            dx: -0.8, dy: -0.8))
                    ring.append(UIBezierPath(
                        ovalIn: boreRect.insetBy(
                            dx: 0.8, dy: 0.8)))
                    ring.usesEvenOddFillRule = true
                    ring.addClip()
                    if let grad = CGGradient(
                        colorsSpace:
                            CGColorSpaceCreateDeviceRGB(),
                        colors: [
                            KeyStyle.metalLightColor
                                .cgColor,
                            KeyStyle.metalColor.cgColor,
                            KeyStyle.metalDarkColor
                                .cgColor] as CFArray,
                        locations: [0, 0.55, 1]) {
                        ctx.drawLinearGradient(
                            grad,
                            start: CGPoint(
                                x: x - boreR,
                                y: holeY - boreR),
                            end: CGPoint(
                                x: x + boreR,
                                y: holeY + boreR),
                            options: [])
                    }
                    ctx.restoreGState()
                } else {
                    stroke(bore, KeyStyle.metalColor, 1.6)
                }
                // Inner top shadow of the bore.
                let shade = UIBezierPath()
                shade.addArc(
                    withCenter: CGPoint(x: x, y: holeY),
                    radius: boreR - 1.2,
                    startAngle: .pi * 1.05,
                    endAngle: .pi * 1.95,
                    clockwise: true)
                stroke(shade,
                       UIColor(white: 0, alpha: 0.55),
                       1.4)
                // Rod head in the hole: bright
                // steel ball, light from top-left.
                let headR: CGFloat = 3.4
                let headRect = CGRect(
                    x: x - headR, y: holeY - headR,
                    width: headR * 2, height: headR * 2)
                let head = UIBezierPath(ovalIn: headRect)
                if let ctx = UIGraphicsGetCurrentContext() {
                    ctx.saveGState()
                    head.addClip()
                    if let grad = CGGradient(
                        colorsSpace:
                            CGColorSpaceCreateDeviceRGB(),
                        colors: [
                            UIColor(white: 0.99,
                                    alpha: 1).cgColor,
                            KeyStyle.metalLightColor
                                .cgColor,
                            KeyStyle.metalColor.cgColor,
                            KeyStyle.metalDarkColor
                                .cgColor] as CFArray,
                        locations: [0, 0.35, 0.75, 1]) {
                        ctx.drawRadialGradient(
                            grad,
                            startCenter: CGPoint(
                                x: x - headR * 0.35,
                                y: holeY - headR * 0.4),
                            startRadius: 0,
                            endCenter: CGPoint(
                                x: x, y: holeY),
                            endRadius: headR * 1.35,
                            options: [])
                    }
                    ctx.restoreGState()
                    // Specular pin-point.
                    let spec = UIBezierPath(ovalIn: CGRect(
                        x: x - headR * 0.52,
                        y: holeY - headR * 0.62,
                        width: 1.3, height: 1.3))
                    UIColor(white: 1, alpha: 0.95)
                        .setFill()
                    spec.fill()
                } else {
                    KeyStyle.metalLightColor.setFill()
                    head.fill()
                }
                stroke(head, KeyStyle.metalDarkColor, 1)
            }
        }
        // Under-space spring hinges (reference zoom
        // 2026-12-30): two bracket plates with a
        // coiled spring barrel between rivets, and
        // a hanging rod each side -- not hook feet.
        if let space = frames.max(by: { $0.width < $1.width }),
           space.width > 100 {
            for fx in [space.midX - space.width * 0.28,
                       space.midX + space.width * 0.28] {
                let top = space.maxY - 2
                let bottom = top + 24
                guard bottom > top + 14 else { continue }
                // Hanging rods either side.
                for hx in [fx - 17, fx + 17] {
                    vRod(x: hx, y0: top, y1: bottom - 2,
                         width: rodW)
                }
                // Bracket plate.
                let plate = UIBezierPath(
                    roundedRect: CGRect(
                        x: fx - 14, y: top,
                        width: 28, height: 13),
                    cornerRadius: 3)
                rod.withAlphaComponent(0.92).setFill()
                plate.fill()
                // Machined top edge of the plate.
                let plateHi = UIBezierPath()
                plateHi.move(to: CGPoint(
                    x: fx - 12, y: top + 1))
                plateHi.addLine(to: CGPoint(
                    x: fx + 12, y: top + 1))
                stroke(plateHi,
                       KeyStyle.rodHighlightColor, 0.9)
                // Spring coil: vertical loops across
                // the barrel.
                for i in 0..<5 {
                    let cx = fx - 8 + CGFloat(i) * 4
                    let loop = UIBezierPath(
                        ovalIn: CGRect(
                            x: cx - 2.5, y: top + 1.5,
                            width: 5, height: 10))
                    stroke(loop, KeyStyle.holeRodColor, 1.4)
                    let loopHi = UIBezierPath(
                        ovalIn: CGRect(
                            x: cx - 3.1, y: top + 1.5,
                            width: 5, height: 10))
                    stroke(loopHi,
                           KeyStyle.rodHighlightColor,
                           0.6)
                }
                // Rivets at both ends of the barrel.
                for rx in [fx - 11.5, fx + 11.5] {
                    let rivet = UIBezierPath(ovalIn: CGRect(
                        x: rx - 1.4, y: top + 5.1,
                        width: 2.8, height: 2.8))
                    KeyStyle.holeRodColor.setFill()
                    rivet.fill()
                }
            }
        }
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
        if chromeHidden || KeyStyle.typewriter {
            return .clear
        }
        if KeyStyle.hasDecor, !solidBackground {
            // Glass cap: translucent so the body
            // shows through, snow sits on it.
            return KeyStyle.capColor.withAlphaComponent(
                KeyStyle.darkMode ? 0.38 : 0.45)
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
    private let cap = TypewriterCapLayer()
    private var decor = KeyDecorLayers()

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
        layer.shadowOffset = CGSize(width: 0, height: 2.5)
        layer.shadowOpacity = glassView == nil ? 0.34 : 0.18
        layer.shadowRadius = 2
        backgroundColor = keyBackground
        if let glassView { addSubview(glassView) }
        layer.addSublayer(cap)
        decor.install(in: layer)
        decor.onBulbPress = { [weak self] in
            guard let self else { return }
            BulbWave.fire(from: self)
        }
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
            ?? (themed || KeyStyle.hasDecor
                ? KeyStyle.glyphColor : .label)
        mainLabel.textColor = glyph
        altLabel.textColor = glyph.withAlphaComponent(0.65)
        hintLabel.textColor = glyph.withAlphaComponent(0.65)
        altLabel.font = themed
            ? KeyStyle.serifFont(size: 10.5, bold: false)
            : .systemFont(ofSize: 11)
        hintLabel.font = themed
            ? KeyStyle.serifFont(size: 10.5, bold: false)
            : .systemFont(ofSize: 10)
        mainLabel.font = themed
            ? KeyStyle.serifFont(
                size: min(faceFontSize, 21),
                bold: faceBold)
            : (faceBold
                ? .systemFont(ofSize: faceFontSize,
                              weight: .medium)
                : .systemFont(ofSize: faceFontSize))
        // Decor themes: no glass layer. It washed
        // the bulb glow / cap colour into one pale
        // pink press tint (user 2026-12-30); the
        // translucent cap itself is the glass.
        glassView?.alpha = chromeHidden || themed
            || KeyStyle.hasDecor
            ? 0 : KeyStyle.glassAlpha
        layer.borderWidth = themed || chromeHidden
            ? 0 : 0.5
        layer.borderColor = chromeHidden || themed
            ? UIColor.clear.cgColor
            : UIColor(white: 1,
                      alpha: KeyStyle.borderAlpha).cgColor
        layer.shadowOpacity = chromeHidden || themed
            ? 0 : KeyStyle.shadowOpacity
        cap.isHidden = !themed || chromeHidden
        if themed && !isHighlightedKey {
            cap.setFaceColor(solidBackground
                ? keyBackground : KeyStyle.capColor)
        }
        if !isHighlightedKey {
            backgroundColor = restingBackground
        }
        refreshDecor()
        setNeedsLayout()
    }

    func refreshDecor() {
        decor.refresh(
            bounds: bounds,
            seedText: mainLabel.text ?? "",
            chromeHidden: chromeHidden)
    }

    private var shadowPathSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        // Typewriter cap is its own centred circle /
        // capsule layer; the button itself stays
        // square and clear (a rounded-rect button
        // stretched the cap into an oval).
        let themed = KeyStyle.typewriter
        let radius: CGFloat = themed ? 0 : 11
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
        decor.layout(bounds)
        refreshDecor()
        glassView?.layer.cornerRadius = 11
        let capRect = cap.layout(in: bounds)
        cap.isHidden = !themed || chromeHidden
        if themed {
            // Alt / hint tuck inside the round cap,
            // letter centred between them.
            altLabel.frame = CGRect(
                x: 0, y: capRect.minY + 1,
                width: bounds.width, height: 11)
            hintLabel.frame = CGRect(
                x: 0, y: capRect.maxY - 12,
                width: bounds.width, height: 11)
            mainLabel.frame = CGRect(
                x: 0, y: bounds.midY - 13,
                width: bounds.width, height: 26)
            return
        }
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
            && !KeyStyle.typewriter && !KeyStyle.hasDecor
            ? highlightedBackground : restingBackground
        if KeyStyle.typewriter {
            cap.setPressed(highlighted)
            cap.setFaceColor(highlighted
                ? (solidBackground ? highlightedBackground
                   : KeyStyle.capPressedColor)
                : (solidBackground ? keyBackground
                   : KeyStyle.capColor))
        }
        KeyStyle.leverPressed?(self, highlighted)
        decor.setLit(highlighted, animated: true)
        // Physical key travel: sink slightly and lose the drop shadow.
        // Shadow stays constant: toggling shadow opacity/offset per
        // press forced the glass key to recomposite offscreen.
        KeyStyle.lift(self, pressed: highlighted)
    }

    func waveLight(delay: Double,
                   strength: Float) {
        decor.wave(delay: delay, strength: strength)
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
    private let cap = TypewriterCapLayer()
    private var decor = KeyDecorLayers()


    init() {
        super.init(frame: .zero)
        PerfLog.liveKeys += 1
        isExclusiveTouch = false
        layer.cornerRadius = 11
        layer.borderWidth = 0.5
        layer.borderColor = UIColor(white: 1, alpha: 0.22).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 2.5)
        layer.shadowOpacity = glassView == nil ? 0.34 : 0.18
        layer.shadowRadius = 2
        backgroundColor = keyBackground
        isMultipleTouchEnabled = true
        if let glassView { addSubview(glassView) }
        layer.addSublayer(cap)
        decor.install(in: layer)
        decor.onBulbPress = { [weak self] in
            guard let self else { return }
            BulbWave.fire(from: self)
        }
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
            || KeyStyle.hasDecor
            ? 0 : KeyStyle.glassAlpha
        layer.borderWidth = KeyStyle.typewriter ? 0 : 0.5
        layer.borderColor = KeyStyle.typewriter
            ? UIColor.clear.cgColor
            : UIColor(white: 1,
                      alpha: KeyStyle.borderAlpha).cgColor
        layer.shadowOpacity = KeyStyle.typewriter
            ? 0 : KeyStyle.shadowOpacity
        cap.isHidden = !KeyStyle.typewriter
        if KeyStyle.typewriter && !isHighlightedKey {
            cap.setFaceColor(KeyStyle.deleteCapColor)
        }
        if !isHighlightedKey {
            backgroundColor = restingBackground
        }
        refreshDecor()
        setNeedsLayout()
    }

    func refreshDecor() {
        decor.refresh(
            bounds: bounds, seedText: "delete",
            chromeHidden: false)
    }

    private var restingBackground: UIColor {
        if KeyStyle.typewriter {
            return .clear
        }
        if KeyStyle.hasDecor {
            return KeyStyle.capColor.withAlphaComponent(
                KeyStyle.darkMode ? 0.38 : 0.45)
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
        let radius: CGFloat = KeyStyle.typewriter ? 0 : 11
        if layer.cornerRadius != radius {
            layer.cornerRadius = radius
            shadowPathSize = .zero
        }
        glassView?.frame = bounds
        decor.layout(bounds)
        refreshDecor()
        glassView?.layer.cornerRadius = 11
        // Delete is a red capsule, not a circle.
        _ = cap.layout(in: bounds, forceCapsule: true)
        cap.isHidden = !KeyStyle.typewriter
        label.frame = bounds
    }

    private func setHighlighted(_ highlighted: Bool) {
        isHighlightedKey = highlighted
        backgroundColor = highlighted
            && !KeyStyle.typewriter && !KeyStyle.hasDecor
            ? UIColor.systemGray2
            : restingBackground
        if KeyStyle.typewriter {
            cap.setPressed(highlighted)
            cap.setFaceColor(highlighted
                ? KeyStyle.deletePressedColor
                : KeyStyle.deleteCapColor)
        }
        KeyStyle.leverPressed?(self, highlighted)
        decor.setLit(highlighted, animated: false)
        KeyStyle.lift(self, pressed: highlighted)
    }

    func waveLight(delay: Double,
                   strength: Float) {
        decor.wave(delay: delay, strength: strength)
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


/// Keyboard-wide bulb wave (user 2026-12-30):
/// pressing a key lights its bulb brightest,
/// then the light ripples ring by ring across
/// the whole keyboard -- each key delays by
/// distance and peaks dimmer -- and fades in
/// the same order. Walks the live key tree;
/// no registry to keep in sync.
enum BulbWave {
    static func fire(from source: UIView) {
        guard KeyStyle.darkMode,
              KeyStyle.decor("bulb") != nil
        else { return }
        var root: UIView = source
        while let parent = root.superview {
            root = parent
        }
        let origin = source.convert(
            CGPoint(x: source.bounds.midX,
                    y: source.bounds.midY),
            to: root)
        var keys: [UIView] = []
        func walk(_ view: UIView) {
            if view is KeyButton
                || view is DeleteKey {
                keys.append(view)
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(root)
        for key in keys {
            let centre = key.convert(
                CGPoint(x: key.bounds.midX,
                        y: key.bounds.midY),
                to: root)
            let dist = hypot(centre.x - origin.x,
                             centre.y - origin.y)
            // Visible ripple, not a colour
            // wash (user 2026-12-30: previous
            // soft version vanished, the one
            // before filled whole keys).
            // Peak 0.65, ~55ms per key pitch,
            // rings clearly readable.
            let delay = Double(dist) / 700
            let strength = Float(max(
                0.08, 0.65 - dist / 520))
            if let button = key as? KeyButton {
                button.waveLight(
                    delay: delay, strength: strength)
            } else if let delete = key as? DeleteKey {
                delete.waveLight(
                    delay: delay, strength: strength)
            }
        }
    }
}

/// Per-key generic theme decoration layers
/// (snow/leaves/bulb), shared by KeyButton and
/// DeleteKey. Rebuilt only when the
/// theme/bounds/seed signature changes, never
/// per press (bulb glow is opacity only).
/// Seed is stable per key (seed text + width
/// bucket): same key, same snow every redraw.
struct KeyDecorLayers {
    private let decorLayer = CAShapeLayer()
    private let snowShadeLayer = CAShapeLayer()
    private let snowGrainLayer = CAShapeLayer()
    private let leavesLayer = CAShapeLayer()
    private let leavesLightLayer = CAShapeLayer()
    private let frostLayer = CAShapeLayer()
    private let bulbGlow = CAGradientLayer()
    private let bulbLayer = CAShapeLayer()
    private let bulbDetailLayer = CAShapeLayer()
    private let snowShardLayers = (0..<14).map {
        _ in CAShapeLayer()
    }
    /// One rounded-rect mask per snow layer: a
    /// shape layer's own path is not clipped by
    /// masksToBounds (that only clips sublayers),
    /// so without masks a wide nine-grid key's
    /// pile spilled over neighbouring keys.
    private let snowClipLayers = [
        CAShapeLayer(), CAShapeLayer(),
        CAShapeLayer(),
    ]
    private var signature = ""
    var onBulbPress: (() -> Void)?

    func install(in layer: CALayer) {
        decorLayer.fillColor = UIColor.white.cgColor
        decorLayer.isHidden = true
        decorLayer.zPosition = 40
        decorLayer.masksToBounds = true
        decorLayer.mask = snowClipLayers[0]
        layer.addSublayer(decorLayer)
        snowShadeLayer.isHidden = true
        snowShadeLayer.zPosition = 39
        snowShadeLayer.masksToBounds = true
        snowShadeLayer.mask = snowClipLayers[1]
        layer.addSublayer(snowShadeLayer)
        snowGrainLayer.isHidden = true
        snowGrainLayer.zPosition = 44
        snowGrainLayer.masksToBounds = true
        snowGrainLayer.mask = snowClipLayers[2]
        layer.addSublayer(snowGrainLayer)
        leavesLayer.isHidden = true
        leavesLayer.zPosition = 41
        layer.addSublayer(leavesLayer)
        leavesLightLayer.isHidden = true
        leavesLightLayer.zPosition = 41.5
        layer.addSublayer(leavesLightLayer)
        frostLayer.isHidden = true
        frostLayer.zPosition = 40.5
        layer.addSublayer(frostLayer)
        bulbGlow.opacity = 0
        bulbGlow.isHidden = true
        bulbGlow.type = .radial
        bulbGlow.cornerRadius = 11
        bulbGlow.masksToBounds = true
        bulbGlow.zPosition = 42
        layer.addSublayer(bulbGlow)
        bulbLayer.isHidden = true
        bulbLayer.zPosition = 43
        layer.addSublayer(bulbLayer)
        bulbDetailLayer.isHidden = true
        bulbDetailLayer.zPosition = 45
        layer.addSublayer(bulbDetailLayer)
        for shard in snowShardLayers {
            shard.isHidden = true
            shard.opacity = 0
            shard.zPosition = 46
            layer.addSublayer(shard)
        }
    }

    func layout(_ bounds: CGRect) {
        decorLayer.frame = bounds
        snowShadeLayer.frame = bounds
        snowGrainLayer.frame = bounds
        // Snow stays inside the keycap's rounded
        // rect (radius 11, same as the cap).
        if snowClipLayers.first?.frame.size
            != bounds.size {
            let clipPath = UIBezierPath(
                roundedRect: CGRect(
                    origin: .zero, size: bounds.size),
                cornerRadius: 11).cgPath
            for clip in snowClipLayers {
                clip.frame = CGRect(
                    origin: .zero, size: bounds.size)
                clip.path = clipPath
            }
        }
        leavesLayer.frame = bounds
        leavesLightLayer.frame = bounds
        frostLayer.frame = bounds
        bulbLayer.frame = bounds
        bulbDetailLayer.frame = bounds
        bulbGlow.frame = bounds
    }

    mutating func refresh(
        bounds: CGRect, seedText: String,
        chromeHidden: Bool
    ) {
        var hash: UInt64 = 1469598103934665603
        for byte in seedText.utf8 {
            hash = (hash ^ UInt64(byte))
                &* 1099511628211
        }
        hash ^= UInt64(bounds.width.rounded())
            &* 2654435761
        let next = KeyStyle.hasDecor
            ? "\(KeyStyle.theme)|\(KeyStyle.palette?.version ?? "")|\(KeyStyle.darkMode)|\(bounds.width)|\(bounds.height)|\(hash)"
            : ""
        guard next != signature else { return }
        signature = next
        ThemeDecorRenderer.apply(
            to: decorLayer, shade: snowShadeLayer,
            grains: snowGrainLayer,
            leaves: leavesLayer,
            leavesLight: leavesLightLayer,
            frost: frostLayer,
            bulb: bulbLayer, detail: bulbDetailLayer,
            shards: snowShardLayers, glow: bulbGlow,
            bounds: bounds, seed: hash,
            chromeHidden: chromeHidden)
    }

    /// Press effect (user 2026-12-30): night
    /// bulb glow ripples out from the bulb over
    /// ~0.35s, holds, fades ~0.5s after release
    /// (not a flash); day snow shatters -- uneven
    /// shards burst outward and tumble ~0.45s
    /// while the pile briefly sinks. Both are
    /// interruptible for fast typing.
    func setLit(_ lit: Bool, animated: Bool) {
        if !bulbGlow.isHidden {
            // Night bulb: the press fires a
            // keyboard-wide wave (BulbWave);
            // release does nothing, the wave
            // fades ring by ring on its own.
            if lit { onBulbPress?() }
            return
        }
        guard lit,
              snowShardLayers.contains(
                  where: { !$0.isHidden })
        else { return }
        // Snow shatter (user 2026-12-30): the
        // pile breaks into uneven shards that
        // burst outward, tumble and fall away
        // over ~0.45s -- not one blob scaling up.
        for shard in snowShardLayers
        where !shard.isHidden {
            shard.removeAllAnimations()
            shard.opacity = 1
            let start = shard.position
            let dx = (shard.value(
                forKey: "dx") as? NSNumber)?
                .doubleValue ?? 0
            let rise = (shard.value(
                forKey: "rise") as? NSNumber)?
                .doubleValue ?? 8
            let fall = (shard.value(
                forKey: "fall") as? NSNumber)?
                .doubleValue ?? 18
            let spin = (shard.value(
                forKey: "spin") as? NSNumber)?
                .doubleValue ?? 2
            let flight = CAKeyframeAnimation(
                keyPath: "position")
            flight.values = [
                NSValue(cgPoint: start),
                NSValue(cgPoint: CGPoint(
                    x: start.x + dx * 0.55,
                    y: start.y - rise)),
                NSValue(cgPoint: CGPoint(
                    x: start.x + dx,
                    y: start.y + fall)),
            ]
            flight.keyTimes = [0, 0.35, 1]
            flight.duration = 0.45
            flight.timingFunctions = [
                CAMediaTimingFunction(
                    name: .easeOut),
                CAMediaTimingFunction(
                    name: .easeIn),
            ]
            shard.add(flight, forKey: "flight")
            let tumble = CABasicAnimation(
                keyPath: "transform.rotation.z")
            tumble.fromValue = 0
            tumble.toValue = spin
            tumble.duration = 0.45
            shard.add(tumble, forKey: "tumble")
            let fade = CAKeyframeAnimation(
                keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, 0.6, 1]
            fade.duration = 0.45
            shard.add(fade, forKey: "shardFade")
            shard.opacity = 0
        }
        for layer in [decorLayer, snowShadeLayer,
                      snowGrainLayer]
        where !layer.isHidden {
            layer.removeAnimation(forKey: "sink")
            let sink = CAKeyframeAnimation(
                keyPath: "transform.translation.y")
            sink.values = [0, 1.5, 0]
            sink.keyTimes = [0, 0.25, 1]
            sink.duration = 0.45
            layer.add(sink, forKey: "sink")
        }
    }
    /// One ring of the keyboard-wide wave
    /// (user 2026-12-30): light after `delay`,
    /// peak at `strength`, then fade. The
    /// pressed key fires with delay 0 /
    /// strength 1; neighbours follow by
    /// distance, dimmer each ring.
    func wave(delay: Double, strength: Float) {
        guard !bulbGlow.isHidden else { return }
        let now = CACurrentMediaTime()
        bulbGlow.removeAnimation(forKey: "ripple")
        bulbGlow.removeAnimation(forKey: "bulbFade")
        bulbGlow.removeAnimation(forKey: "wave")
        let glowAnim = CAKeyframeAnimation(
            keyPath: "opacity")
        glowAnim.values = [0, strength, strength, 0]
        glowAnim.keyTimes = [0, 0.2, 0.38, 1]
        glowAnim.duration = 0.85
        glowAnim.beginTime = now + delay
        glowAnim.fillMode = .backwards
        bulbGlow.add(glowAnim, forKey: "wave")
        bulbGlow.opacity = 0
        let scale = CABasicAnimation(
            keyPath: "transform.scale")
        scale.fromValue = 0.15
        scale.toValue = 1
        scale.duration = 0.3
        scale.beginTime = now + delay
        scale.fillMode = .backwards
        scale.timingFunction =
            CAMediaTimingFunction(name: .easeOut)
        bulbGlow.add(scale, forKey: "ripple")
        bulbGlow.transform = CATransform3DIdentity
        for layer in [bulbLayer, bulbDetailLayer] {
            layer.removeAnimation(forKey: "waveLit")
            let lit = CAKeyframeAnimation(
                keyPath: "opacity")
            let rest: Float =
                layer === bulbLayer ? 0.55 : 0.7
            // Pressed bulb lights fully;
            // neighbours only brighten slightly.
            let peak = min(1, rest + strength * 1.4)
            lit.values = [rest, peak, peak, rest]
            lit.keyTimes = [0, 0.2, 0.38, 1]
            lit.duration = 0.85
            lit.beginTime = now + delay
            lit.fillMode = .backwards
            layer.add(lit, forKey: "waveLit")
            layer.opacity = rest
        }
    }

}

/// Generic theme decoration interpreter
/// (2026-12-30): packs declare decor elements,
/// this renders them on any key -- snow by day,
/// pine leaves + a bulb at night for Christmas,
/// but nothing here is Christmas-specific except
/// the element types. Per-key randomness is
/// seeded (stable across redraws) and sparse:
/// density is the share of keys carrying the
/// element, amount/position vary per key so it
/// never reads as a uniform strip (user).
enum ThemeDecorRenderer {
    private struct RNG {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005
                &+ 1442695040888963407
            return Double(state >> 33)
                / Double(1 << 31)
        }
        mutating func range(
            _ lo: Double, _ hi: Double
        ) -> Double { lo + next() * (hi - lo) }
    }

    static func apply(
        to decor: CAShapeLayer,
        shade: CAShapeLayer, grains: CAShapeLayer,
        leaves: CAShapeLayer,
        leavesLight: CAShapeLayer,
        frost: CAShapeLayer,
        bulb: CAShapeLayer, detail: CAShapeLayer,
        shards: [CAShapeLayer],
        glow: CAGradientLayer,
        bounds: CGRect, seed: UInt64,
        chromeHidden: Bool
    ) {
        decor.isHidden = true
        shade.isHidden = true
        grains.isHidden = true
        leaves.isHidden = true
        leavesLight.isHidden = true
        frost.isHidden = true
        bulb.isHidden = true
        detail.isHidden = true
        shards.forEach { $0.isHidden = true }
        glow.isHidden = true
        guard KeyStyle.hasDecor, !chromeHidden,
              bounds.width > 20, bounds.height > 20
        else { return }
        var rng = RNG(state: seed | 1)
        let dark = KeyStyle.darkMode
        // Frost-cracked glass (user
        // 2026-12-31): ~15% of keys in the
        // daytime snow theme, seeded per key
        // so the same keys stay cracked.
        if let snow = KeyStyle.decor("snow"),
           snow.showsIn(dark: dark, defaultMode: 0) {
            var frostRng = RNG(
                state: seed ^ 0xF2057C4AC15EED)
            if frostRng.next() < 0.15 {
                frost.path = frostPath(
                    bounds: bounds, rng: &frostRng)
                frost.fillColor = UIColor.clear.cgColor
                frost.strokeColor = UIColor(
                    red: 0.82, green: 0.92,
                    blue: 1, alpha: 0.78).cgColor
                frost.lineWidth = 0.8
                frost.lineCap = .round
                frost.isHidden = false
            }
        }
        if let snow = KeyStyle.decor("snow"),
           snow.showsIn(dark: dark, defaultMode: 0),
           rng.next() < snow.param("density", 0.62) {
            let pile = snowPaths(
                bounds: bounds, rng: &rng,
                thickness: CGFloat(
                    snow.param("thickness", 6)))
            let snowColor = color(
                snow.colors?.first,
                fallback: UIColor(
                    white: 1, alpha: 0.96))
            // Melt shadow under the pile, main
            // mounds, then loose grains on the face.
            shade.path = pile.shade
            shade.fillColor = UIColor(
                red: 0.62, green: 0.72,
                blue: 0.84, alpha: 0.44).cgColor
            shade.isHidden = pile.shade == nil
            decor.path = pile.main
            decor.fillColor = snowColor
                .withAlphaComponent(0.94).cgColor
            decor.strokeColor = UIColor.clear.cgColor
            decor.isHidden = pile.main == nil
            grains.path = pile.grains
            grains.fillColor = snowColor
                .withAlphaComponent(0.9).cgColor
            grains.isHidden = pile.grains == nil
            // Shards for the press shatter:
            // uneven polygons clustered at the
            // pile top, each with its own burst
            // vector / tumble stored for setLit.
            var shardRng = rng
            // Spread capped at a normal key's
            // width: on a wide nine-grid key the
            // burst must not scale with the key.
            let shardWidth = min(bounds.width, 42)
            for shard in shards {
                let radius = CGFloat(
                    shardRng.range(1.6, 4.2))
                let points = 5 + Int(
                    shardRng.next() * 3)
                let poly = UIBezierPath()
                for i in 0..<points {
                    let angle = Double(i)
                        / Double(points) * 2 * .pi
                    let r = radius * CGFloat(
                        shardRng.range(0.55, 1.15))
                    let pt = CGPoint(
                        x: radius + CGFloat(
                            cos(angle)) * r,
                        y: radius + CGFloat(
                            sin(angle)) * r)
                    if i == 0 { poly.move(to: pt) }
                    else { poly.addLine(to: pt) }
                }
                poly.close()
                shard.path = poly.cgPath
                shard.fillColor = snowColor
                    .withAlphaComponent(0.96)
                    .cgColor
                shard.strokeColor = UIColor(
                    red: 0.62, green: 0.72,
                    blue: 0.84, alpha: 0.55)
                    .cgColor
                shard.lineWidth = 0.6
                shard.bounds = CGRect(
                    x: 0, y: 0,
                    width: radius * 2,
                    height: radius * 2)
                shard.position = CGPoint(
                    x: bounds.midX + CGFloat(
                        shardRng.range(
                            -0.34, 0.34))
                        * shardWidth,
                    y: CGFloat(
                        shardRng.range(-1, 5)))
                let side = shard.position.x
                    >= bounds.midX ? 1.0 : -1.0
                shard.setValue(NSNumber(
                    value: side * shardRng.range(
                        6, 22)), forKey: "dx")
                shard.setValue(NSNumber(
                    value: shardRng.range(5, 14)),
                    forKey: "rise")
                shard.setValue(NSNumber(
                    value: shardRng.range(12, 26)),
                    forKey: "fall")
                shard.setValue(NSNumber(
                    value: side * shardRng.range(
                        1.2, 4.2)), forKey: "spin")
                shard.isHidden = pile.main == nil
            }
        }
        if let element = KeyStyle.decor("leaves"),
           element.showsIn(dark: dark, defaultMode: 1),
           rng.next() < element.param("density", 0.9) {
            let sprigs = leavesPaths(
                bounds: bounds, rng: &rng,
                size: CGFloat(element.param("size", 11)))
            let base = color(
                element.colors?.first,
                fallback: UIColor(
                    red: 0.15, green: 0.45,
                    blue: 0.25, alpha: 1))
            var r: CGFloat = 0, g: CGFloat = 0
            var b: CGFloat = 0, a: CGFloat = 0
            if !base.getRed(&r, green: &g,
                            blue: &b, alpha: &a) {
                r = 0.15; g = 0.45; b = 0.25
            }
            // Back needles + stem in deep green,
            // front needles in a lighter
            // yellow-green: two tones read as
            // depth instead of flat line art.
            leaves.path = sprigs.dark
            leaves.fillColor = UIColor(
                red: r * 0.45, green: g * 0.55,
                blue: b * 0.5, alpha: 0.96).cgColor
            leaves.strokeColor = leaves.fillColor
            leaves.lineWidth = 1.25
            leaves.lineCap = .round
            leaves.isHidden = sprigs.dark == nil
            leavesLight.path = sprigs.light
            leavesLight.fillColor = UIColor.clear.cgColor
            leavesLight.strokeColor = UIColor(
                red: min(1, r * 1.5 + 0.18),
                green: min(1, g * 1.35 + 0.16),
                blue: b * 0.8, alpha: 0.92).cgColor
            leavesLight.lineWidth = 0.85
            leavesLight.lineCap = .round
            leavesLight.isHidden = sprigs.light == nil
        }
        if let element = KeyStyle.decor("bulb"),
           element.showsIn(dark: dark, defaultMode: 1) {
            // Per-key random hue over the full
            // colour wheel (user 2026-12-31), not
            // a fixed palette rotation. A separate
            // seeded stream keeps the colour stable
            // across redraws and independent of how
            // much randomness snow/leaves consumed.
            var bulbRng = RNG(
                state: seed ^ 0x9E3779B97F4A7C15)
            let bulbColor = UIColor(
                hue: CGFloat(bulbRng.next()),
                saturation: CGFloat(
                    bulbRng.range(0.72, 1)),
                brightness: CGFloat(
                    bulbRng.range(0.88, 1)),
                alpha: 1)
            let cx = bounds.maxX - 8
            let cy: CGFloat = 10
            // Glass teardrop bulb: narrow neck at
            // the socket, round body below.
            let body = UIBezierPath()
            body.move(to: CGPoint(x: cx - 1.6, y: cy - 4))
            body.addCurve(
                to: CGPoint(x: cx, y: cy + 4.6),
                controlPoint1: CGPoint(
                    x: cx - 3.6, y: cy - 1),
                controlPoint2: CGPoint(
                    x: cx - 3.2, y: cy + 3.4))
            body.addCurve(
                to: CGPoint(x: cx + 1.6, y: cy - 4),
                controlPoint1: CGPoint(
                    x: cx + 3.2, y: cy + 3.4),
                controlPoint2: CGPoint(
                    x: cx + 3.6, y: cy - 1))
            body.close()
            bulb.path = body.cgPath
            bulb.fillColor = bulbColor.cgColor
            bulb.strokeColor = bulbColor
                .withAlphaComponent(0.55).cgColor
            bulb.lineWidth = 0.8
            bulb.opacity = 0.55
            bulb.isHidden = false
            // Detail: hanging wire, ribbed socket,
            // filament, glass highlight.
            let det = UIBezierPath()
            det.move(to: CGPoint(x: cx, y: 0))
            det.addLine(to: CGPoint(x: cx, y: cy - 6.5))
            det.append(UIBezierPath(
                roundedRect: CGRect(
                    x: cx - 2, y: cy - 6.5,
                    width: 4, height: 3),
                cornerRadius: 0.8))
            det.move(to: CGPoint(
                x: cx - 2, y: cy - 5.2))
            det.addLine(to: CGPoint(
                x: cx + 2, y: cy - 5.2))
            det.move(to: CGPoint(
                x: cx - 1, y: cy - 3.5))
            det.addLine(to: CGPoint(
                x: cx - 0.6, y: cy + 0.5))
            det.addLine(to: CGPoint(
                x: cx + 0.6, y: cy + 0.5))
            det.addLine(to: CGPoint(
                x: cx + 1, y: cy - 3.5))
            detail.path = det.cgPath
            detail.fillColor = UIColor(
                white: 0.32, alpha: 1).cgColor
            detail.strokeColor = UIColor(
                white: 0.25, alpha: 1).cgColor
            detail.lineWidth = 0.9
            detail.opacity = 0.7
            detail.isHidden = false

            // Halo covering most of the cap
            // (user 2026-12-30), fading to
            // clear at the edges -- bright
            // ring of light, not a flat fill.
            glow.colors = [
                UIColor.white
                    .withAlphaComponent(0.6).cgColor,
                bulbColor.withAlphaComponent(0.5)
                    .cgColor,
                bulbColor.withAlphaComponent(0)
                    .cgColor,
            ]
            glow.locations = [0, 0.45, 1]
            glow.startPoint = CGPoint(
                x: cx / bounds.width,
                y: cy / bounds.height)
            glow.endPoint = CGPoint(
                x: cx / bounds.width - 0.85,
                y: cy / bounds.height + 0.85)
            glow.anchorPoint = CGPoint(
                x: cx / bounds.width,
                y: cy / bounds.height)
            glow.position = CGPoint(x: cx, y: cy)
            glow.bounds = bounds
            glow.opacity = 0
            glow.isHidden = false
        }
    }

    private static func color(
        _ hex: String?, fallback: UIColor
    ) -> UIColor {
        guard let hex, let (r, g, b) =
            ThemePack.rgb(hex) else { return fallback }
        return UIColor(red: r, green: g, blue: b,
                       alpha: 1)
    }

    /// Ice-flower frost cracks spreading
    /// from one corner: jagged main branches
    /// toward the key centre, fern-like side
    /// ticks, and a couple of arc cracks
    /// linking the branches.
    private static func frostPath(
        bounds: CGRect, rng: inout RNG
    ) -> CGPath {
        let path = UIBezierPath()
        let corner = Int(rng.next() * 4)
        let origin = CGPoint(
            x: corner % 2 == 0
                ? bounds.minX + 1.5 : bounds.maxX - 1.5,
            y: corner < 2
                ? bounds.minY + 1.5 : bounds.maxY - 1.5)
        let inward = atan2(
            Double(bounds.midY - origin.y),
            Double(bounds.midX - origin.x))
        let reach = Double(min(
            bounds.width, bounds.height))
            * rng.range(0.75, 1.15)
        let branches = 3 + Int(rng.next() * 3)
        var branchEnds: [CGPoint] = []
        for branch in 0..<branches {
            let spread = branches > 1
                ? Double(branch)
                    / Double(branches - 1) - 0.5
                : 0
            var angle = inward + spread
                * rng.range(0.9, 1.4)
            var point = origin
            let steps = 4 + Int(rng.next() * 4)
            let stepLen = reach
                * rng.range(0.55, 1)
                / Double(steps)
            path.move(to: point)
            for step in 0..<steps {
                angle += rng.range(-0.22, 0.22)
                let len = stepLen
                    * (1 - Double(step)
                        / Double(steps) * 0.35)
                point = CGPoint(
                    x: min(max(point.x + CGFloat(
                        cos(angle) * len),
                        bounds.minX + 1),
                        bounds.maxX - 1),
                    y: min(max(point.y + CGFloat(
                        sin(angle) * len),
                        bounds.minY + 1),
                        bounds.maxY - 1))
                path.addLine(to: point)
                // Fern ticks off the branch.
                if rng.next() < 0.75 {
                    for side in [-1.0, 1.0] {
                        if rng.next() >= 0.7 { continue }
                        let tickAngle = angle
                            + side * rng.range(
                                0.55, 0.95)
                        let tickLen = len
                            * rng.range(0.35, 0.7)
                        path.move(to: point)
                        path.addLine(to: CGPoint(
                            x: min(max(point.x
                                + CGFloat(cos(
                                    tickAngle)
                                    * tickLen),
                                bounds.minX + 1),
                                bounds.maxX - 1),
                            y: min(max(point.y
                                + CGFloat(sin(
                                    tickAngle)
                                    * tickLen),
                                bounds.minY + 1),
                                bounds.maxY - 1)))
                        path.move(to: point)
                    }
                }
            }
            branchEnds.append(point)
        }
        // Arc cracks linking neighbouring
        // branch ends, bowed toward the corner.
        for i in 0..<(branchEnds.count - 1) {
            if rng.next() >= 0.8 { continue }
            let a = branchEnds[i]
            let b = branchEnds[i + 1]
            path.move(to: a)
            path.addQuadCurve(
                to: b,
                controlPoint: CGPoint(
                    x: (a.x + b.x + origin.x) / 3,
                    y: (a.y + b.y + origin.y) / 3))
        }
        return path.cgPath
    }

    /// Real accumulated snow (user 2026-12-30,
    /// not a smooth triangular peak): several
    /// rounded mounds of different sizes piled
    /// along the top edge, melt drips hanging
    /// below the baseline, a blue-grey shade
    /// layer offset underneath for depth, and
    /// loose grains scattered on the face.
    /// Amount rolls per key: some keys almost
    /// bare (grains only), some carry a thick
    /// pile. Stable seed, same every redraw.
    private static func snowPaths(
        bounds: CGRect, rng: inout RNG,
        thickness: CGFloat
    ) -> (shade: CGPath?, main: CGPath?,
          grains: CGPath?) {
        // Mound size is capped at a normal letter
        // key's width: nine-grid keys are ~2x as
        // wide, and width-proportional mounds
        // became giant white blobs burying the
        // letters and overlapping neighbours
        // (device screenshot 2026-12-30). Wide
        // keys also get a tighter thickness cap;
        // letter keys keep the existing look.
        let referenceWidth = min(bounds.width, 42)
        let wideKey = bounds.width > 48
        let amount = rng.next()
        let grains = UIBezierPath()
        let grainCount = 3 + Int(rng.next() * 12)
        for _ in 0..<grainCount {
            let r = CGFloat(rng.range(0.5, 1.3))
            let cx = bounds.minX + bounds.width
                * CGFloat(rng.range(0.06, 0.94))
            let cy = CGFloat(rng.range(
                5, Double(min(
                    bounds.height * 0.55, 24))))
            grains.append(UIBezierPath(ovalIn:
                CGRect(x: cx - r, y: cy - r,
                       width: r * 2, height: r * 2)))
        }
        // Sparkle glints: tiny 4-point stars
        // catching light on the pile/face.
        let glints = 1 + Int(rng.next() * 4)
        for _ in 0..<glints {
            let cx = bounds.minX + bounds.width
                * CGFloat(rng.range(0.08, 0.92))
            let cy = CGFloat(rng.range(
                -1, Double(min(
                    bounds.height * 0.3, 14))))
            let r = CGFloat(rng.range(1.6, 3.2))
            let star = UIBezierPath()
            star.move(to: CGPoint(x: cx, y: cy - r))
            star.addQuadCurve(
                to: CGPoint(x: cx + r, y: cy),
                controlPoint: CGPoint(x: cx, y: cy))
            star.addQuadCurve(
                to: CGPoint(x: cx, y: cy + r),
                controlPoint: CGPoint(x: cx, y: cy))
            star.addQuadCurve(
                to: CGPoint(x: cx - r, y: cy),
                controlPoint: CGPoint(x: cx, y: cy))
            star.addQuadCurve(
                to: CGPoint(x: cx, y: cy - r),
                controlPoint: CGPoint(x: cx, y: cy))
            grains.append(star)
        }
        // Almost bare: grains only.
        guard amount > 0.18 else {
            return (nil, nil, grains.cgPath)
        }
        let rolledScale = thickness
            * CGFloat(rng.range(0.18, 2.1)) / 6
        let scale = wideKey
            ? min(rolledScale, 1) : rolledScale
        // One continuous fluffy silhouette
        // (user 2026-12-31), not hard ellipse
        // balls: a wavy crest from overlapping
        // soft peaks, tapered ends, and an
        // irregular melt edge underneath. The
        // shade copy sits lower/wider for
        // thickness; crest caps + glints in the
        // grains layer catch the light.
        let main = UIBezierPath()
        let shade = UIBezierPath()
        let baseline: CGFloat = 5
        let spanW = min(
            bounds.width
                * CGFloat(rng.range(0.55, 1)),
            referenceWidth * 1.6)
        let lo = bounds.minX + CGFloat(
            rng.range(0, Double(
                max(0, bounds.width - spanW))))
        let hi = lo + spanW
        let maxH = min(
            CGFloat(rng.range(4, 8.5)) * scale,
            wideKey ? 8 : 11)
        let peakCount = 2 + Int(rng.next() * 3)
        var peaks: [(x: CGFloat, h: CGFloat)] = []
        for _ in 0..<peakCount {
            peaks.append((
                x: lo + spanW * CGFloat(
                    rng.range(0.12, 0.88)),
                h: CGFloat(rng.range(0.55, 1))))
        }
        let samples = 16
        var crest: [CGPoint] = []
        for i in 0...samples {
            let t = CGFloat(i) / CGFloat(samples)
            let x = lo + spanW * t
            var lift: CGFloat = 0.25
            for peak in peaks {
                let d = (x - peak.x)
                    / max(6, spanW * 0.3)
                lift = max(lift, peak.h
                    * exp(-d * d))
            }
            let envelope = pow(
                sin(.pi * Double(t)), 0.65)
            let h = max(0.7, maxH * lift
                * CGFloat(envelope)
                + CGFloat(rng.range(-0.5, 0.5)))
            crest.append(CGPoint(
                x: x, y: baseline - h))
        }
        let silhouette = UIBezierPath()
        silhouette.move(to: CGPoint(
            x: lo, y: baseline + 1))
        silhouette.addLine(to: crest[0])
        for i in 1..<crest.count {
            let mid = CGPoint(
                x: (crest[i - 1].x + crest[i].x) / 2,
                y: (crest[i - 1].y + crest[i].y) / 2)
            silhouette.addQuadCurve(
                to: mid, controlPoint: crest[i - 1])
        }
        silhouette.addLine(to: crest[crest.count - 1])
        silhouette.addLine(to: CGPoint(
            x: hi, y: baseline + 1))
        // Melt edge: shallow irregular waves
        // back along the bottom, deeper where
        // the pile is thickest.
        for i in stride(
            from: samples, through: 0, by: -2) {
            let t = CGFloat(i) / CGFloat(samples)
            let depth = 1 + (baseline
                - crest[i].y) * 0.22
                + CGFloat(rng.range(0, 1.2))
            silhouette.addQuadCurve(
                to: CGPoint(
                    x: lo + spanW * t,
                    y: baseline + depth),
                controlPoint: CGPoint(
                    x: lo + spanW
                        * min(1, t + 0.06),
                    y: baseline + depth + 0.8))
        }
        silhouette.close()
        main.append(silhouette)
        let shadeCopy = UIBezierPath(
            cgPath: silhouette.cgPath)
        shadeCopy.apply(CGAffineTransform(
            translationX: 0,
            y: 1.8 + scale * 0.9))
        shade.append(shadeCopy)
        // Feathered melt halo under the pile.
        shade.append(UIBezierPath(ovalIn: CGRect(
            x: lo - 2, y: baseline - 0.5,
            width: spanW + 4, height: 5.5)))
        // Sunlit crest caps on the peaks plus
        // extra glints right on the snow.
        for peak in peaks {
            let py = baseline - maxH * peak.h
            grains.append(UIBezierPath(ovalIn:
                CGRect(x: peak.x - spanW * 0.13,
                       y: py - 0.8,
                       width: spanW * 0.26,
                       height: maxH * 0.42)))
            if rng.next() < 0.7 {
                let r = CGFloat(rng.range(1.4, 2.6))
                let star = UIBezierPath()
                star.move(to: CGPoint(
                    x: peak.x, y: py - r))
                star.addQuadCurve(
                    to: CGPoint(x: peak.x + r, y: py),
                    controlPoint: CGPoint(
                        x: peak.x, y: py))
                star.addQuadCurve(
                    to: CGPoint(x: peak.x, y: py + r),
                    controlPoint: CGPoint(
                        x: peak.x, y: py))
                star.addQuadCurve(
                    to: CGPoint(x: peak.x - r, y: py),
                    controlPoint: CGPoint(
                        x: peak.x, y: py))
                star.addQuadCurve(
                    to: CGPoint(x: peak.x, y: py - r),
                    controlPoint: CGPoint(
                        x: peak.x, y: py))
                grains.append(star)
            }
        }
        // Occasional soft overhang drooping
        // past a side edge (letter keys only).
        if !wideKey, rng.next() < 0.3 {
            let left = rng.next() < 0.5
            let ex = left ? bounds.minX + 1
                : bounds.maxX - 1
            let droop = CGFloat(rng.range(4, 9))
            main.append(UIBezierPath(ovalIn:
                CGRect(x: ex - 3, y: baseline - 3,
                       width: 6, height: droop)))
        }
        // Melt drips: teardrops hanging below
        // the baseline at irregular spots.
        let drips = Int(rng.next() * 4)
        for _ in 0..<drips {
            let rolledCX = bounds.minX + bounds.width
                * CGFloat(rng.range(0.1, 0.9))
            let w = CGFloat(rng.range(2.6, 5.5))
            let cx = min(
                max(rolledCX,
                    bounds.minX + w / 2 + 1),
                bounds.maxX - w / 2 - 1)
            let len = CGFloat(rng.range(3, 9))
                * max(0.6, scale)
            let drip = UIBezierPath()
            drip.move(to: CGPoint(
                x: cx - w / 2, y: baseline))
            drip.addQuadCurve(
                to: CGPoint(x: cx, y: baseline + len),
                controlPoint: CGPoint(
                    x: cx - w / 2,
                    y: baseline + len * 0.7))
            drip.addQuadCurve(
                to: CGPoint(
                    x: cx + w / 2, y: baseline),
                controlPoint: CGPoint(
                    x: cx + w / 2,
                    y: baseline + len * 0.7))
            drip.close()
            main.append(drip)
        }
        return (shade.cgPath, main.cgPath,
                grains.cgPath)
    }

    /// Mini Christmas trees (user 2026-12-31):
    /// one neat tree per key, or a half tree
    /// cropped at a side edge -- triangular
    /// layered tiers over a short trunk, size
    /// and spot seeded per key. Dark layer is
    /// the tier/trunk silhouette, light layer
    /// strokes each tier's scalloped lower edge
    /// plus a few tidy needle ticks, so the
    /// layers read without messy line work.
    private static func leavesPaths(
        bounds: CGRect, rng: inout RNG,
        size: CGFloat
    ) -> (dark: CGPath?, light: CGPath?) {
        let dark = UIBezierPath()
        let light = UIBezierPath()
        let half = rng.next() < 0.3
        // Half trees hug an edge (mostly the
        // left, clear of the bulb top-right)
        // and only draw the inward half, so
        // nothing spills onto the next key.
        let side: CGFloat = rng.next() < 0.7 ? 1 : -1
        let cx = half
            ? (side > 0 ? bounds.minX + 1
                        : bounds.maxX - 1)
            : bounds.minX + bounds.width
                * CGFloat(rng.range(0.16, 0.66))
        let top = CGFloat(rng.range(0, 4))
        let height = size
            * CGFloat(rng.range(1.05, 1.6))
        let maxHalfW = height
            * CGFloat(rng.range(0.34, 0.42))
        let tiers = rng.next() < 0.5 ? 3 : 4
        let tierStep = height / CGFloat(tiers)
        let tierH = tierStep * 1.55
        for i in 0..<tiers {
            let frac = CGFloat(i + 1)
                / CGFloat(tiers)
            let halfW = maxHalfW
                * (0.34 + 0.66 * frac)
            let tierTop = top + tierStep
                * CGFloat(i)
            let tierBottom = tierTop + tierH
            let leftX = half && side > 0
                ? cx : cx - halfW
            let rightX = half && side < 0
                ? cx : cx + halfW
            // Tier silhouette: apex, sloping
            // sides, scalloped lower edge.
            dark.move(to: CGPoint(
                x: cx, y: tierTop))
            dark.addQuadCurve(
                to: CGPoint(x: leftX,
                            y: tierBottom),
                controlPoint: CGPoint(
                    x: cx - halfW * 0.5,
                    y: tierTop + tierH * 0.42))
            let segs = half ? 2 : 3
            for seg in 0..<segs {
                let x0 = leftX + (rightX - leftX)
                    * CGFloat(seg) / CGFloat(segs)
                let x1 = leftX + (rightX - leftX)
                    * CGFloat(seg + 1)
                    / CGFloat(segs)
                dark.addQuadCurve(
                    to: CGPoint(x: x1,
                                y: tierBottom),
                    controlPoint: CGPoint(
                        x: (x0 + x1) / 2,
                        y: tierBottom + 1.6))
                light.move(to: CGPoint(
                    x: x0, y: tierBottom))
                light.addQuadCurve(
                    to: CGPoint(x: x1,
                                y: tierBottom),
                    controlPoint: CGPoint(
                        x: (x0 + x1) / 2,
                        y: tierBottom + 1.6))
            }
            dark.addQuadCurve(
                to: CGPoint(x: cx, y: tierTop),
                controlPoint: CGPoint(
                    x: cx + halfW * 0.5,
                    y: tierTop + tierH * 0.42))
            dark.close()
            // Tidy needle ticks inside the tier,
            // angled down-out from the trunk line.
            let ticks = half ? 2 : 4
            for tick in 0..<ticks {
                let t = CGFloat(tick + 1)
                    / CGFloat(ticks + 1)
                let tx = leftX + (rightX - leftX) * t
                let dir: CGFloat = tx < cx ? -1 : 1
                let ty = tierBottom - tierH
                    * (0.18 + 0.3 * abs(t - 0.5) * 2)
                light.move(to: CGPoint(
                    x: tx, y: ty))
                light.addLine(to: CGPoint(
                    x: tx + dir * 1.8,
                    y: ty + 2.2))
            }
        }
        // Short tapered trunk under the tiers.
        let trunkTop = top + height
            + tierH - tierStep - 1
        let trunkW: CGFloat = half ? 1.7 : 3.4
        let trunkLeft = half && side > 0
            ? cx : cx - trunkW / 2
        dark.move(to: CGPoint(
            x: trunkLeft, y: trunkTop))
        dark.addLine(to: CGPoint(
            x: trunkLeft + trunkW, y: trunkTop))
        dark.addLine(to: CGPoint(
            x: trunkLeft + trunkW * 0.82,
            y: trunkTop + 3.4))
        dark.addLine(to: CGPoint(
            x: trunkLeft + trunkW * 0.18,
            y: trunkTop + 3.4))
        dark.close()
        return (dark.cgPath, light.cgPath)
    }

    /// Expand-icon variant image (christmas tree),
    /// drawn once and cached by the caller.
    private static var cachedTreeIcon: UIImage?
    static func expandIconImage(
        style: String?
    ) -> UIImage? {
        guard style == "christmas-tree" else {
            return nil
        }
        if let cachedTreeIcon { return cachedTreeIcon }
        let size = CGSize(width: 24, height: 28)
        let image = UIGraphicsImageRenderer(
            size: size).image { _ in
            let green = UIColor(
                red: 0.15, green: 0.45,
                blue: 0.25, alpha: 1)
            green.setFill()
            for (w, y) in [(22.0, 12.0), (17, 8),
                           (12, 4)] {
                let tri = UIBezierPath()
                tri.move(to: CGPoint(x: 12, y: y))
                tri.addLine(to: CGPoint(
                    x: 12 - w / 2, y: y + 10))
                tri.addLine(to: CGPoint(
                    x: 12 + w / 2, y: y + 10))
                tri.close()
                tri.fill()
            }
            UIColor(red: 0.47, green: 0.31,
                    blue: 0.20, alpha: 1).setFill()
            UIBezierPath(rect: CGRect(
                x: 10, y: 22, width: 4,
                height: 5)).fill()
            UIColor(red: 0.94, green: 0.78,
                    blue: 0.24, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(
                x: 9.5, y: 0, width: 5,
                height: 5)).fill()
            UIColor(red: 0.78, green: 0.16,
                    blue: 0.20, alpha: 1).setFill()
            for (x, y) in [(8.0, 15.0), (15, 18),
                           (11, 21)] {
                UIBezierPath(ovalIn: CGRect(
                    x: x - 1.6, y: y - 1.6,
                    width: 3.2, height: 3.2)).fill()
            }
        }.withRenderingMode(.alwaysOriginal)
        cachedTreeIcon = image
        return image
    }

    /// Christmas toolbar icons (user
    /// 2026-12-30): the four top-right toolbar
    /// buttons swap their glyph entirely for a
    /// sweet -- candy cane, wrapped candy,
    /// gingerbread figure, bell -- drawn at
    /// half glyph size, centred, no corner
    /// badge (user 2026-12-30: full size was
    /// far too big). Nil unless
    /// the pack declares the christmas-tree
    /// expand icon, so other themes keep the
    /// untouched SF Symbol.
    static func toolbarIconImage(
        kind: Int
    ) -> UIImage? {
        guard KeyStyle.decor("expandIcon")?.style
                == "christmas-tree"
        else { return nil }
        let size = CGSize(width: 15, height: 15)
        let red = UIColor(red: 0.78, green: 0.16,
                          blue: 0.20, alpha: 1)
        let gold = UIColor(red: 0.94, green: 0.72,
                           blue: 0.24, alpha: 1)
        return UIGraphicsImageRenderer(
            size: size).image { ctx in
            // Paths below are drawn on a 30pt
            // canvas; render at half scale.
            ctx.cgContext.scaleBy(x: 0.5, y: 0.5)
            switch kind {
            case 0: // Candy cane, full glyph.
                let cane = UIBezierPath()
                cane.addArc(
                    withCenter: CGPoint(
                        x: 16.5, y: 10),
                    radius: 6.5, startAngle: .pi,
                    endAngle: 0, clockwise: true)
                cane.addLine(to: CGPoint(
                    x: 23, y: 26))
                cane.lineWidth = 6.5
                cane.lineCapStyle = .round
                UIColor.white.setStroke()
                cane.stroke()
                red.setStroke()
                cane.setLineDash([3.6, 4.2],
                                 count: 2, phase: 1)
                cane.stroke()
            case 1: // Wrapped candy, full glyph.
                gold.setFill()
                for flip in [CGFloat(-1), 1] {
                    let wrap = UIBezierPath()
                    wrap.move(to: CGPoint(
                        x: 15 + flip * 6.5, y: 15))
                    wrap.addLine(to: CGPoint(
                        x: 15 + flip * 13.5, y: 8.5))
                    wrap.addLine(to: CGPoint(
                        x: 15 + flip * 13.5, y: 21.5))
                    wrap.close()
                    wrap.fill()
                }
                red.setFill()
                UIBezierPath(ovalIn: CGRect(
                    x: 6.5, y: 6.5, width: 17,
                    height: 17)).fill()
                UIColor.white.setStroke()
                let swirl = UIBezierPath()
                swirl.addArc(
                    withCenter: CGPoint(x: 15, y: 15),
                    radius: 4.6, startAngle: 0.4,
                    endAngle: 4.6, clockwise: true)
                swirl.lineWidth = 2.4
                swirl.lineCapStyle = .round
                swirl.stroke()
                UIColor.white.setFill()
                UIBezierPath(ovalIn: CGRect(
                    x: 10.6, y: 9.6, width: 3.6,
                    height: 3.6)).fill()
            case 2: // Gingerbread figure.
                let brown = UIColor(
                    red: 0.55, green: 0.34,
                    blue: 0.18, alpha: 1)
                brown.setStroke()
                let limbs = UIBezierPath()
                limbs.move(to: CGPoint(x: 5, y: 15))
                limbs.addLine(to: CGPoint(
                    x: 25, y: 15))
                limbs.move(to: CGPoint(x: 15, y: 19))
                limbs.addLine(to: CGPoint(
                    x: 10, y: 27))
                limbs.move(to: CGPoint(x: 15, y: 19))
                limbs.addLine(to: CGPoint(
                    x: 20, y: 27))
                limbs.lineWidth = 5.2
                limbs.lineCapStyle = .round
                limbs.stroke()
                brown.setFill()
                UIBezierPath(ovalIn: CGRect(
                    x: 9.2, y: 1.2, width: 11.6,
                    height: 11.6)).fill()
                UIBezierPath(roundedRect: CGRect(
                    x: 10.4, y: 11.5, width: 9.2,
                    height: 10), cornerRadius: 4).fill()
                UIColor.white.setFill()
                for x in [12.2, 16.6] {
                    UIBezierPath(ovalIn: CGRect(
                        x: x, y: 5.6, width: 1.9,
                        height: 1.9)).fill()
                }
                for y in [14.6, 18.2] {
                    UIBezierPath(ovalIn: CGRect(
                        x: 14.1, y: y, width: 1.9,
                        height: 1.9)).fill()
                }
                red.setStroke()
                let smile = UIBezierPath()
                smile.addArc(
                    withCenter: CGPoint(x: 15, y: 8),
                    radius: 2.8, startAngle: 0.3,
                    endAngle: .pi - 0.3,
                    clockwise: true)
                smile.lineWidth = 1.5
                smile.lineCapStyle = .round
                smile.stroke()
            default: // Bell, full glyph.
                gold.setFill()
                let bell = UIBezierPath()
                bell.move(to: CGPoint(x: 6, y: 23))
                bell.addQuadCurve(
                    to: CGPoint(x: 15, y: 6),
                    controlPoint: CGPoint(
                        x: 6.8, y: 8))
                bell.addQuadCurve(
                    to: CGPoint(x: 24, y: 23),
                    controlPoint: CGPoint(
                        x: 23.2, y: 8))
                bell.close()
                bell.fill()
                UIColor(red: 0.80, green: 0.55,
                        blue: 0.14, alpha: 1).setFill()
                UIBezierPath(roundedRect: CGRect(
                    x: 5.4, y: 21.4, width: 19.2,
                    height: 3.4),
                    cornerRadius: 1.7).fill()
                red.setFill()
                UIBezierPath(ovalIn: CGRect(
                    x: 12.4, y: 1.6, width: 5.2,
                    height: 5.2)).fill()
                UIBezierPath(ovalIn: CGRect(
                    x: 12.7, y: 24.6, width: 4.6,
                    height: 4.6)).fill()
                UIColor.white.withAlphaComponent(0.75)
                    .setFill()
                UIBezierPath(ovalIn: CGRect(
                    x: 9.6, y: 10, width: 3.4,
                    height: 7)).fill()
            }
        }.withRenderingMode(.alwaysOriginal)
    }
}
