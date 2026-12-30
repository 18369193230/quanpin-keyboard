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
    static var capPressedColor: UIColor {
        darkMode
            ? UIColor(red: 0.20, green: 0.20,
                      blue: 0.21, alpha: 1)
            : UIColor(red: 0.85, green: 0.84,
                      blue: 0.80, alpha: 1)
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
    /// Rod colour: dark steel by day, bright steel
    /// at night.
    static var metalDarkColor: UIColor {
        themed("rod", darkMode
            ? UIColor(red: 0.62, green: 0.64,
                      blue: 0.66, alpha: 1)
            : UIColor(red: 0.27, green: 0.28,
                      blue: 0.30, alpha: 1))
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
    /// Press swing (reference video): the whole
    /// cap swings on its lever -- dips, tilts away
    /// from keyboard centre, springs back with a
    /// small overshoot. Pushable angle/drop.
    static func swing(_ view: UIView,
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
            let w = view.superview?.bounds.width ?? 390
            let side: CGFloat =
                view.center.x < w / 2 ? -1 : 1
            let angle = max(param("swingAngle", 7), 7)
                * .pi / 180 * side
            UIView.animate(
                withDuration: 0.08, delay: 0,
                options: [.beginFromCurrentState,
                          .curveEaseOut]) {
                view.transform = CGAffineTransform(
                    rotationAngle: angle)
                    .scaledBy(x: 0.90, y: 0.90)
                    .translatedBy(
                        x: 0,
                        y: max(param("swingDrop", 5), 5))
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
    /// Rod segment inside the black hole: light steel
    /// so it reads centred in the slot (preview);
    /// the dark rod colour on black made the hole
    /// look like a solid thick black capsule.
    static var holeRodColor: UIColor {
        themed("holeRod", darkMode
            ? UIColor(red: 0.85, green: 0.87,
                      blue: 0.88, alpha: 1)
            : UIColor(red: 0.79, green: 0.80,
                      blue: 0.82, alpha: 1))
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
            ? UIColor(red: 0.48, green: 0.10,
                      blue: 0.085, alpha: 1)
            : UIColor(red: 0.58, green: 0.11,
                      blue: 0.09, alpha: 1)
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
        shadowOffset = CGSize(
            width: pressedState ? 0.5 : 1.5,
            height: pressedState
                ? offsetY * 0.375 : offsetY)
        shadowOpacity = Float(
            pressedState ? opacity * 0.5 : opacity)
        shadowRadius = pressedState
            ? radius * 0.42 : radius
        CATransaction.commit()
    }

    /// Press travel: cap sinks (button transform)
    /// and its drop shadow pulls in, like the
    /// preview's pressed G.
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

/// Typewriter mechanism, final preview
/// (2026-12-30, user-approved link-trace version):
/// 17 single top rods across the middle top
/// (W-O band, measured on the reference:
/// first rod 1.46 pitches right of Q centre,
/// spacing 0.38 pitch, rod ~3.2pt), each rod
/// centred in its fixed black
/// hole slot in the back plate -- the hole never
/// moves, pressing a letter lifts only its rod a
/// little. One thin steel rod behind every key
/// cap, short row-gap segments only, never
/// over the cap face (no fork/axle on the cap:
/// that covered the shuangpin hint). Hinge
/// knuckles sit on the rods in the middle-row
/// cap gaps (barrel + grooves + rivet). Space bar gets two spring hinges.
/// Drawn behind the caps; static except the
/// pressed rod overlay. No touch.
final class TypewriterMechanismView: UIView {
    private let activeRod = CAShapeLayer()
    private let activeHole = CAShapeLayer()
    private let activeKeyRod = CAShapeLayer()
    private let activeKeyCover = CAShapeLayer()
    private var hairpinX: [CGFloat] = []
    private var topCapY: CGFloat = 60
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
        activeRod.lineWidth = 1.8
        activeRod.lineCap = .round
        activeRod.opacity = 0
        layer.addSublayer(activeRod)
        activeHole.opacity = 0
        layer.addSublayer(activeHole)
        activeKeyRod.fillColor = UIColor.clear.cgColor
        activeKeyRod.lineCap = .round
        activeKeyRod.opacity = 0
        activeKeyCover.opacity = 0
        layer.addSublayer(activeKeyCover)
        layer.addSublayer(activeKeyRod)
        KeyStyle.leverPressed = { [weak self] key, pressed in
            self?.setActive(key: key, pressed: pressed)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refresh() {
        isHidden = !KeyStyle.typewriter
        // Preview row pitch is ~45pt, not the
        // default 51: reserve the hairpin strip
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
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        activeRod.frame = bounds
        activeHole.frame = bounds
        activeKeyRod.frame = bounds
        activeKeyCover.frame = bounds
        setNeedsDisplay()
    }

    /// Whole linkage moves (reference video, user
    /// 2026-12-30): the cap sinks and swings, the
    /// vertical rod under that key travels DOWN
    /// with it, and the matching top rod rises in
    /// its slot -- vertical only, timed to the
    /// cap swing so the press visibly drives it.
    /// Pressed rod runs thicker/brighter so the
    /// driven motion reads (user 2026-12-30).
    private func setActive(key: UIView, pressed: Bool) {
        guard KeyStyle.typewriter,
              let frame = letterFrame[
                ObjectIdentifier(key)],
              let rodX = hairpinX.min(by: {
                  abs($0 - frame.midX)
                      < abs($1 - frame.midX)
              }) else { return }
        let rodW = KeyStyle.param("rodWidth", 3.2)
        if pressed {
            let top = KeyStyle.param("holeTop", 4)
            let holeH = KeyStyle.param(
                "holeHeight", 23)
            let color = KeyStyle.holeRodColor
            for layer in [activeRod, activeKeyRod] {
                layer.strokeColor = color.cgColor
                layer.lineWidth = rodW + 1.6
                layer.lineCap = .round
            }
            // Top rod: head mid-slot down through
            // the rows, one continuous bar.
            let body = UIBezierPath()
            body.move(to: CGPoint(
                x: rodX, y: top + 11))
            body.addLine(to: CGPoint(
                x: rodX, y: topCapY - 12))
            activeRod.path = body.cgPath
            // Cover the static slot+head so the
            // rising rod does not duplicate it;
            // slot colour keeps the slot reading.
            activeHole.fillColor = UIColor(
                white: KeyStyle.darkMode
                    ? 0.20 : 0.16,
                alpha: 0.95).cgColor
            activeHole.strokeColor =
                KeyStyle.metalColor.cgColor
            activeHole.lineWidth = 1
            activeHole.path = UIBezierPath(
                roundedRect: CGRect(
                    x: rodX - 3.5, y: top,
                    width: 7, height: holeH),
                cornerRadius: 3.5).cgPath
            // Rod under the pressed key: from cap
            // centre down past the row gap, sinking
            // with the cap. Cover hides the static
            // segment behind it.
            let keyRod = UIBezierPath()
            keyRod.move(to: CGPoint(
                x: frame.midX, y: frame.maxY - 12))
            keyRod.addLine(to: CGPoint(
                x: frame.midX, y: frame.maxY + 14))
            activeKeyRod.path = keyRod.cgPath
        }
        activeHole.opacity = pressed ? 1 : 0
        // Pure vertical linkage, locked to the cap
        // swing (user 2026-12-30: no tilt, must feel
        // driven by the press): press 0.08s easeOut
        // exactly like KeyStyle.swing, with a small
        // overshoot before settling; release springs
        // back on the same 0.42s spring as the cap.
        let lift = min(max(KeyStyle.param("lift", 10), 8), 10)
        let sink = max(KeyStyle.param("swingDrop", 5), 5) + 2
        let moves: [(CAShapeLayer, CGFloat)] = [
            (activeRod, pressed ? -lift : 0),
            (activeKeyRod, pressed ? sink : 0),
        ]
        for (layer, target) in moves {
            let from = layer.presentation()?
                .transform.m42 ?? 0
            if pressed {
                let move = CAKeyframeAnimation(
                    keyPath: "transform.translation.y")
                move.values = [from,
                               target * 1.18, target]
                move.keyTimes = [0, 0.65, 1]
                move.duration = 0.08
                move.timingFunctions = [
                    CAMediaTimingFunction(
                        name: .easeOut),
                    CAMediaTimingFunction(
                        name: .easeInEaseOut),
                ]
                layer.add(move, forKey: "activeLift")
            } else {
                let move = CASpringAnimation(
                    keyPath: "transform.translation.y")
                move.fromValue = from
                move.toValue = target
                move.mass = 1
                move.stiffness = 220
                move.damping = 16
                move.initialVelocity = 0.6
                move.duration = move.settlingDuration
                layer.add(move, forKey: "activeLift")
            }
            layer.transform =
                CATransform3DMakeTranslation(
                    0, target, 0)
            // Stay visible through the whole travel,
            // fade only at the very end of release.
            let fade = CAKeyframeAnimation(
                keyPath: "opacity")
            fade.values = pressed
                ? [layer.opacity, 1] : [1, 1, 0]
            fade.keyTimes = pressed
                ? [0, 1] : [0, 0.82, 1]
            fade.duration = pressed ? 0.02 : 0.42
            layer.add(fade, forKey: "activeFade")
            layer.opacity = pressed ? 1 : 0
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
                if let t = key.titleText, t.count == 1,
                   t.first?.isASCII == true,
                   t.first?.isLetter == true {
                    letters.append((ObjectIdentifier(key), f))
                }
            } else if let key = view as? DeleteKey {
                let f = key.convert(key.bounds, to: self)
                if f.width > 0 { frames.append(f) }
            }
            view.subviews.forEach(walk)
        }
        walk(container)
        guard frames.count > 10 else { return }
        letterFrame = Dictionary(
            uniqueKeysWithValues: letters)
        let rod = KeyStyle.metalDarkColor
        let dark = KeyStyle.darkMode
        func stroke(_ path: UIBezierPath, _ color: UIColor,
                    _ width: CGFloat) {
            color.setStroke()
            path.lineWidth = width
            path.lineCapStyle = .round
            path.stroke()
        }
        let rodW = KeyStyle.param("rodWidth", 3.2)
        func vRod(x: CGFloat, y0: CGFloat, y1: CGFloat,
                  width: CGFloat? = nil) {
            let w = width ?? rodW
            let path = UIBezierPath()
            path.move(to: CGPoint(x: x, y: y0))
            path.addLine(to: CGPoint(x: x, y: y1))
            stroke(path, rod, w)
            // Steel highlight down the right edge
            // (preview rods are round bar, not flat
            // lines).
            let hi = UIBezierPath()
            hi.move(to: CGPoint(x: x + w * 0.22, y: y0))
            hi.addLine(to: CGPoint(x: x + w * 0.22, y: y1))
            stroke(hi, KeyStyle.holeRodColor
                .withAlphaComponent(0.35), 0.6)
        }
        // Static rods: short segments in the row
        // gaps only (user 2026-12-30 recording:
        // full-length rods through every row were
        // too long/conspicuous and hid the press
        // motion). Nothing crosses a cap row.
        let rows = Dictionary(grouping: frames) {
            Int(($0.midY / 10).rounded())
        }
        let rowMidYs = rows.values
            .compactMap { $0.first?.midY }.sorted()
        func pitchBelow(_ midY: CGFloat) -> CGFloat? {
            rowMidYs.first { $0 > midY + 10 }
                .map { $0 - midY }
        }
        for f in frames {
            guard let pitch = pitchBelow(f.midY)
            else { continue }
            vRod(x: f.midX, y0: f.midY + 10,
                 y1: f.midY + pitch - 10)
        }
        // Hinge knuckles at the rod joints in the
        // row gaps (reference zoom, user
        // 2026-12-30: small and refined, on the
        // connection, no big blocks): a slim
        // barrel, one groove, a tiny rivet.
        for f in frames {
            guard let pitch = pitchBelow(f.midY)
            else { continue }
            let y = f.midY + pitch / 2
            let barrel = UIBezierPath(
                roundedRect: CGRect(
                    x: f.midX - 2.8, y: y - 4.5,
                    width: 5.6, height: 9),
                cornerRadius: 2.8)
            rod.withAlphaComponent(0.95).setFill()
            barrel.fill()
            let groove = UIBezierPath()
            groove.move(to: CGPoint(
                x: f.midX - 2.8, y: y))
            groove.addLine(to: CGPoint(
                x: f.midX + 2.8, y: y))
            stroke(groove, KeyStyle.holeRodColor.withAlphaComponent(0.5), 0.8)
            let rivet = UIBezierPath(ovalIn: CGRect(
                x: f.midX - 0.8, y: y - 0.8,
                width: 1.6, height: 1.6))
            KeyStyle.holeRodColor.setFill()
            rivet.fill()
        }
        // 17 top rods, W-O band (reference zoom
        // 2026-12-30): each is ONE thick rod with a
        // rounded head and a small dark slot near
        // the top -- not a double-leg hairpin loop.
        let topY = frames.map(\.midY).min() ?? 0
        topCapY = topY
        let topRow = frames.filter { abs($0.midY - topY) < 10 }
            .sorted { $0.midX < $1.midX }
        if topRow.count >= 2 {
            let pitch = topRow[1].midX - topRow[0].midX
            let startX = topRow[0].midX + pitch
                * KeyStyle.param("hairpinStart", 1.46)
            hairpinX = (0..<17).map {
                startX + CGFloat($0) * pitch
                    * KeyStyle.param(
                        "hairpinSpacing", 0.38)
            }
            let holeTop = KeyStyle.param("holeTop", 4)
            let holeH = KeyStyle.param(
                "holeHeight", 23)
            for x in hairpinX {
                // Slot recessed in the body behind
                // the rod (reference zoom
                // 2026-12-30): black long slot,
                // wider than the rod and offset
                // right; the rod slides in front
                // of it, head inside the slot.
                let slot = UIBezierPath(
                    roundedRect: CGRect(
                        x: x - 3.5, y: holeTop,
                        width: 7, height: holeH),
                    cornerRadius: 3.5)
                UIColor(white: dark ? 0.20 : 0.16,
                        alpha: 0.95)
                    .setFill()
                slot.fill()
                // Metal rim so the slot reads on
                // the dark night body too.
                stroke(slot, KeyStyle.metalColor, 1)
                vRod(x: x, y0: holeTop + 11,
                     y1: topY - 12)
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
                         width: 2.6)
                }
                // Bracket plate.
                let plate = UIBezierPath(
                    roundedRect: CGRect(
                        x: fx - 14, y: top,
                        width: 28, height: 13),
                    cornerRadius: 3)
                rod.withAlphaComponent(0.92).setFill()
                plate.fill()
                // Spring coil: vertical loops across
                // the barrel.
                for i in 0..<5 {
                    let cx = fx - 8 + CGFloat(i) * 4
                    let loop = UIBezierPath(
                        ovalIn: CGRect(
                            x: cx - 2.5, y: top + 1.5,
                            width: 5, height: 10))
                    stroke(loop, KeyStyle.holeRodColor, 1.4)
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
        KeyStyle.swing(self, pressed: highlighted)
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
        decor.setLit(highlighted, animated: false)
        KeyStyle.swing(self, pressed: highlighted)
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
            // A soft ripple, not a colour wash:
            // ~60ms per key pitch, glow peak low
            // and falling off fast with distance.
            let delay = Double(dist) / 650
            let strength = Float(max(
                0.03, 0.38 - dist / 320))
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
        bulb.isHidden = true
        detail.isHidden = true
        shards.forEach { $0.isHidden = true }
        glow.isHidden = true
        guard KeyStyle.hasDecor, !chromeHidden,
              bounds.width > 20, bounds.height > 20
        else { return }
        var rng = RNG(state: seed | 1)
        let dark = KeyStyle.darkMode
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
                blue: 0.84, alpha: 0.52).cgColor
            shade.isHidden = pile.shade == nil
            decor.path = pile.main
            decor.fillColor = snowColor
                .withAlphaComponent(0.97).cgColor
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
            leaves.path = leavesPath(
                bounds: bounds, rng: &rng,
                size: CGFloat(element.param("size", 11)))
            leaves.fillColor = UIColor.clear.cgColor
            leaves.strokeColor = color(
                element.colors?.first,
                fallback: UIColor(
                    red: 0.15, green: 0.45,
                    blue: 0.25, alpha: 1)).cgColor
            leaves.lineWidth = 1.7
            leaves.lineCap = .round
            leaves.isHidden = false
        }
        if let element = KeyStyle.decor("bulb"),
           element.showsIn(dark: dark, defaultMode: 1) {
            let colors = (element.colors ?? []).compactMap {
                ThemePack.rgb($0)
            }
            let palette = colors.isEmpty
                ? [(0.86, 0.24, 0.24)] : colors
            let pick = palette[
                Int(seed % UInt64(palette.count))]
            let bulbColor = UIColor(
                red: pick.0, green: pick.1,
                blue: pick.2, alpha: 1)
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

            // Halo only (user 2026-12-30): a
            // small soft ring of light around
            // the bulb, fading to clear well
            // inside the cap -- the key face
            // itself is never filled with colour.
            glow.colors = [
                UIColor.white
                    .withAlphaComponent(0.35).cgColor,
                bulbColor.withAlphaComponent(0.28)
                    .cgColor,
                bulbColor.withAlphaComponent(0)
                    .cgColor,
            ]
            glow.locations = [0, 0.35, 1]
            glow.startPoint = CGPoint(
                x: cx / bounds.width,
                y: cy / bounds.height)
            glow.endPoint = CGPoint(
                x: cx / bounds.width - 0.55,
                y: cy / bounds.height + 0.55)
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
        let main = UIBezierPath()
        let shade = UIBezierPath()
        let baseline: CGFloat = 4
        let mounds = 2 + Int(rng.next() * 4)
        var covered: [CGFloat] = []
        for _ in 0..<mounds {
            let rolledCX = bounds.minX + bounds.width
                * CGFloat(rng.range(0.08, 0.92))
            let rx = referenceWidth
                * CGFloat(rng.range(0.14, 0.34))
            // Centres stay a radius inside the
            // key so mounds never spill sideways
            // (the layer mask is the backstop).
            let cx = min(
                max(rolledCX, bounds.minX + rx + 1),
                bounds.maxX - rx - 1)
            let rolledRY = max(2.2, CGFloat(
                rng.range(3, 8.5)) * scale)
            let ry = wideKey
                ? min(rolledRY, 8) : rolledRY
            covered.append(cx)
            // Mound: ellipse sitting on the
            // baseline, top above the key edge.
            main.append(UIBezierPath(ovalIn: CGRect(
                x: cx - rx, y: baseline - ry,
                width: rx * 2, height: ry * 2)))
            shade.append(UIBezierPath(ovalIn: CGRect(
                x: cx - rx, y: baseline - ry + 3,
                width: rx * 2, height: ry * 2)))
            // Bright cap on the mound top:
            // sunlit crest above the shade.
            grains.append(UIBezierPath(ovalIn:
                CGRect(x: cx - rx * 0.62,
                       y: baseline - ry - 0.6,
                       width: rx * 1.24,
                       height: ry * 0.85)))
        }
        // Fill gaps between mounds with a low
        // connecting drift so the pile reads as
        // one accumulation, not separate balls.
        if let lo = covered.min(),
           let hi = covered.max(), hi > lo {
            let driftH = max(1.6, 3.2 * scale)
            main.append(UIBezierPath(
                roundedRect: CGRect(
                    x: lo, y: baseline - driftH,
                    width: hi - lo,
                    height: driftH + 2),
                cornerRadius: driftH))
            shade.append(UIBezierPath(
                roundedRect: CGRect(
                    x: lo, y: baseline - driftH + 2.2,
                    width: hi - lo,
                    height: driftH + 2),
                cornerRadius: driftH))
        }
        // Translucent melt edge where snow
        // meets glass: thin shade band. On wide
        // keys it spans only the pile, not the
        // whole key width.
        let bandLo = wideKey
            ? max(bounds.minX + 1,
                  (covered.min() ?? bounds.midX)
                      - referenceWidth * 0.34)
            : bounds.minX + 1
        let bandHi = wideKey
            ? min(bounds.maxX - 1,
                  (covered.max() ?? bounds.midX)
                      + referenceWidth * 0.34)
            : bounds.maxX - 1
        shade.append(UIBezierPath(ovalIn: CGRect(
            x: bandLo, y: baseline - 1,
            width: max(0, bandHi - bandLo),
            height: 5)))
        // Occasional overhang drooping past a
        // side edge of the cap (letter keys
        // only; wide keys keep snow inside).
        if !wideKey, rng.next() < 0.3 {
            let left = rng.next() < 0.5
            let ex = left ? bounds.minX + 1
                : bounds.maxX - 1
            let droop = CGFloat(rng.range(4, 10))
            main.append(UIBezierPath(ovalIn:
                CGRect(x: ex - 3.5, y: baseline - 3,
                       width: 7, height: droop)))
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

    /// Pine sprigs: count, spot, tilt, size and
    /// needle spread all seeded per key -- some
    /// keys bare, some carry several (user:
    /// not uniform).
    private static func leavesPath(
        bounds: CGRect, rng: inout RNG,
        size: CGFloat
    ) -> CGPath {
        let roll = rng.next()
        let count = roll < 0.3 ? 0
            : roll < 0.65 ? 1
            : roll < 0.88 ? 2 : 3
        let path = UIBezierPath()
        for _ in 0..<count {
            let bx = bounds.minX + bounds.width
                * CGFloat(rng.range(0.05, 0.95))
            let by = CGFloat(rng.range(-4, 6))
            let scale = size
                * CGFloat(rng.range(0.5, 1.5)) / 11
            let tilt = rng.range(-0.7, 0.7)
            let needles = 4 + Int(rng.next() * 5)
            for i in 0..<needles {
                let t = needles > 1
                    ? Double(i) / Double(needles - 1)
                    : 0.5
                let angle = -1.15 + t * 2.3 + tilt
                    + rng.range(-0.18, 0.18)
                let len = rng.range(6, 14) * Double(scale)
                path.move(to: CGPoint(x: bx, y: by))
                path.addLine(to: CGPoint(
                    x: bx + CGFloat(sin(angle) * len),
                    y: by + CGFloat(
                        abs(sin(angle)) * len * 0.65
                        + rng.range(-1.5, 2.5))))
            }
        }
        return path.cgPath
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
