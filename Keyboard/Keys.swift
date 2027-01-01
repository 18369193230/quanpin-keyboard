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
    /// typewriter skin (round caps, metal ring,
    /// serif glyphs, red delete capsule, vertical
    /// flat strips in the W-O band + stem/link per
    /// key, real 3D linkage). Touch geometry
    /// never changes with theme.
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
    /// Palette colour by key ("<key>Dark" at
    /// night, falling back to "<key>"), else
    /// the built-in default. Internal so the
    /// Metal scenes read the same palette.
    static func themed(
        _ key: String, _ fallback: UIColor
    ) -> UIColor {
        let name = darkMode ? key + "Dark" : key
        guard let hex = palette?.palette[name]
                ?? palette?.palette[key],
              let (r, g, b, a) = ThemePack.rgb(hex)
        else { return fallback }
        return UIColor(red: r, green: g, blue: b,
                       alpha: a)
    }
    /// System dark mode, set by the controller in
    /// applyAppearanceSetting (and on trait change).
    /// The typewriter skin follows it fully:
    /// light grey body + white caps by day, deep
    /// charcoal body + black caps at night (user
    /// 2026-12-31: night must not be a white
    /// base); rods are brushed steel both modes.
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
        themed("capPressed", darkMode
            ? UIColor(red: 0.055, green: 0.058,
                      blue: 0.062, alpha: 1)
            : UIColor(red: 0.88, green: 0.865,
                      blue: 0.74, alpha: 1))
    }
    static var metalColor: UIColor {
        // Day silver (user 2027-01-01: base
        // 0.85 under daylight lift reads as
        // real silver, 0.70 read black);
        // palette "metal"/"metalDark", the
        // built-in pack carries these values
        // so a stale pushed pack cannot wash
        // it out (isCurrent floor).
        themed("metal", darkMode
            ? UIColor(red: 0.52, green: 0.535,
                      blue: 0.565, alpha: 1)
            : UIColor(red: 0.85, green: 0.86,
                      blue: 0.88, alpha: 1))
    }
    static var metalLightColor: UIColor {
        themed("metalLight", darkMode
            ? UIColor(red: 0.92, green: 0.93,
                      blue: 0.94, alpha: 1)
            : UIColor(red: 0.88, green: 0.89,
                      blue: 0.90, alpha: 1))
    }
    /// Rod colour: brushed-steel mid grey in
    /// both modes (user 2026-12-31: metal feel
    /// was wrong -- pale flat grey by day, near
    /// black hooks at the slots). The base sits
    /// mid grey; the bright left highlight band
    /// and deep right edge (rodHighlight/Edge,
    /// drawn as geometry in 3D and strokes in
    /// 2D) carry the metal read, so the base
    /// itself must not go pale or black. Day
    /// day base set 0.32 gunmetal (user
    /// 2027-01-01: reference-photo metal;
    /// dark steel base, bright highlight
    /// band, near-black edge). Night
    /// base is a touch
    /// lighter/bluer to read against the
    /// charcoal body. Palette "rod"/"rodDark";
    /// the built-in pack carries these values
    /// and the isCurrent floor keeps a stale
    /// pushed pack's pale rodDark (white
    /// arches on device) from overriding.
    static var metalDarkColor: UIColor {
        themed("rod", darkMode
            ? UIColor(red: 0.50, green: 0.52,
                      blue: 0.55, alpha: 1)
            : UIColor(red: 0.85, green: 0.86,
                      blue: 0.88, alpha: 1))
    }
    /// Rod cylinder shading (user 2026-12-31:
    /// linkage must read as metal): a bright
    /// specular line down one side of the dark
    /// steel rod and a near-black edge down the
    /// other. Thin lines only, so night never
    /// turns into white arches again.
    static var rodHighlightColor: UIColor {
        themed("rodHighlight", darkMode
            ? UIColor(red: 0.68, green: 0.70,
                      blue: 0.74, alpha: 0.50)
            : UIColor(red: 0.75, green: 0.77,
                      blue: 0.80, alpha: 0.55))
    }
    static var rodEdgeColor: UIColor {
        themed("rodEdge", darkMode
            ? UIColor(red: 0.30, green: 0.31,
                      blue: 0.34, alpha: 0.50)
            : UIColor(red: 0.15, green: 0.155,
                      blue: 0.17, alpha: 0.45))
    }
    /// Slot hole + machined rim (2D fallback
    /// and 3D scene share these palette keys).
    static var slotColor: UIColor {
        themed("slot", darkMode
            ? UIColor(red: 0.08, green: 0.085,
                      blue: 0.095, alpha: 1)
            : UIColor(red: 0.26, green: 0.265,
                      blue: 0.285, alpha: 1))
    }
    static var slotRimColor: UIColor {
        themed("slotRim", darkMode
            ? UIColor(red: 0.25, green: 0.26,
                      blue: 0.28, alpha: 0.30)
            : UIColor(red: 0.38, green: 0.39,
                      blue: 0.41, alpha: 0.50))
    }
    /// Press observers for the 3D theme scenes:
    /// the typewriter mechanism underlay and the
    /// Christmas overlay both register here (they
    /// coexist in the letters panel, each guards
    /// on its own theme). Keyed by owner identity
    /// so a torn-down panel cannot clear a rebuilt
    /// panel's registration in its deinit. Covers
    /// every KeyButton/DeleteKey highlight change,
    /// space and bottom row included.
    private static var pressObservers:
        [ObjectIdentifier: (UIView, Bool) -> Void] = [:]
    static func addPressObserver(
        owner: ObjectIdentifier,
        handler: @escaping (UIView, Bool) -> Void
    ) {
        pressObservers[owner] = handler
    }
    static func removePressObserver(
        owner: ObjectIdentifier
    ) {
        pressObservers[owner] = nil
    }
    static func notifyPress(
        _ key: UIView, pressed: Bool
    ) {
        for handler in pressObservers.values {
            handler(key, pressed)
        }
    }
    /// Geometry param from the theme pack, else the
    /// built-in default (preview geometry).
    /// Pack param with night variant: a pack
    /// may carry "<name>Dark" to tune night
    /// separately by push (user 2027-01-01:
    /// night slot lower). Missing Dark key
    /// falls back to the day value.
    static func param(_ name: String,
                      _ fallback: CGFloat) -> CGFloat {
        let params = palette?.params
        let v = (darkMode
            ? params?[name + "Dark"] : nil)
            ?? params?[name]
        guard let v, ThemePack.paramValid(v)
        else { return fallback }
        return CGFloat(v)
    }
    /// Press travel (user 2026-12-31): cap
    /// press is mild/normal only. The visible
    /// action is the linkage itself: the key's
    /// stem segment sinks back under the press
    /// while the nearest flat strip presses
    /// into its slot toward the body.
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
            let scale = param("pressScale", 0.96)
            UIView.animate(
                withDuration: param(
                    "pressDuration", 0.12),
                delay: 0,
                options: [.beginFromCurrentState,
                          .curveEaseOut]) {
                view.transform = CGAffineTransform(
                    scaleX: scale, y: scale)
                    .translatedBy(
                        x: 0,
                        y: param("pressDrop", 1.5))
            }
        } else {
            UIView.animate(
                withDuration: param(
                    "releaseDuration", 0.42),
                delay: 0,
                usingSpringWithDamping: param(
                    "releaseDamping", 0.42),
                initialSpringVelocity: param(
                    "releaseVelocity", 0.6),
                options: [.beginFromCurrentState,
                          .allowUserInteraction]) {
                view.transform = .identity
            }
        }
    }
    /// Light steel for rivet / link detail
    /// under the space bar.
    static var holeRodColor: UIColor {
        // Same steel family as the rods;
        // palette "rivet"/"rivetDark" (the old
        // pack's pale holeRodDark read as white
        // detail at night; floor guards it).
        themed("rivet", darkMode
            ? UIColor(red: 0.52, green: 0.545,
                      blue: 0.58, alpha: 1)
            : UIColor(red: 0.85, green: 0.86,
                      blue: 0.88, alpha: 1))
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
        // Typewriter body: light grey by day,
        // deep charcoal at night (user
        // 2026-12-31: night must not be a white
        // base -- this reverses the earlier
        // light-body-at-night read). The pack's
        // body/bodyDark drive it; a pack without
        // bodyDark falls back to built-in
        // charcoal at night, never to its light
        // day body.
        if typewriter {
            let key = darkMode ? "bodyDark" : "body"
            if let hex = palette?.palette[key],
               let (r, g, b, a) = ThemePack.rgb(hex) {
                return UIColor(red: r, green: g,
                               blue: b, alpha: a)
            }
            return darkMode
                ? UIColor(red: 0.115, green: 0.12,
                          blue: 0.13, alpha: 1)
                : UIColor(red: 0.905, green: 0.91,
                          blue: 0.92, alpha: 1)
        }
        return themed("body", darkMode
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
        // Bright red capsule by day, deep red at
        // night (reference videos).
        themed("delete", darkMode
            ? UIColor(red: 0.495, green: 0.078,
                      blue: 0.125, alpha: 1)
            : UIColor(red: 0.85, green: 0.12,
                      blue: 0.18, alpha: 1))
    }
    static var deletePressedColor: UIColor {
        themed("deletePressed", darkMode
            ? UIColor(red: 0.34, green: 0.055,
                      blue: 0.075, alpha: 1)
            : UIColor(red: 0.40, green: 0.055,
                      blue: 0.095, alpha: 1))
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
    /// Christmas decor up: snow/bulb declared
    /// and the typewriter mechanism not up.
    static var christmasDecor: Bool {
        hasDecor && !typewriter
            && (decor("snow") != nil
                || decor("bulb") != nil)
    }
    /// Glass key-face tint alpha under decor
    /// (cap colour showing through the glass).
    static var glassCapAlpha: CGFloat {
        param(darkMode ? "glassCapAlphaDark"
                       : "glassCapAlpha",
              darkMode ? 0.18 : 0.22)
    }
    /// Liquid Glass view alpha on decor keys.
    static var christmasGlassAlpha: CGFloat {
        param("christmasGlassAlpha", 0.9)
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
        // lower rim. Shade stops are pack params
        // (negative = toward black).
        faceGrad.colors = [
            shade(KeyStyle.param("faceGradTop", 0.17)),
            shade(KeyStyle.param("faceGradMid", 0.03)),
            shade(KeyStyle.param(
                "faceGradBottom", -0.40))]
        faceGrad.locations = [
            NSNumber(value: 0),
            NSNumber(value: Double(KeyStyle.param(
                "faceGradMidLocation", 0.4))),
            NSNumber(value: 1)]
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
            KeyStyle.themed(
                "ringShade",
                UIColor(white: KeyStyle.darkMode
                            ? 0.20 : 0.32,
                        alpha: 1)).cgColor,
            KeyStyle.themed(
                "ringEdge",
                UIColor(white: KeyStyle.darkMode
                            ? 0.05 : 0.14,
                        alpha: 1)).cgColor]
        ringGrad.locations = KeyStyle.darkMode
            ? [0, 0.28, 0.72, 1] : [0, 0.35, 0.75, 1]
        face.strokeColor = UIColor(
            white: KeyStyle.darkMode ? 1 : 0,
            alpha: KeyStyle.param(
                "faceStrokeAlpha", 0.15)).cgColor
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
        // Keys enlarged a touch (user
        // 2026-12-31), touch cell unchanged.
        // (1.0.154 bigger caps reverted
        // 2027-01-01: style back to 1.0.153.)
        // The old +4 enlargement is merged
        // into the defaults: capGrow 0->4
        // (net grow 4-2=2, same as before,
        // pushed capGrow values unchanged),
        // capHeight 36+4 -> default 40.
        let grow = KeyStyle.param("capGrow", 4)
            - KeyStyle.param("capShrink", 2)
        let capExtra = KeyStyle.param(
            "capHeightExtra", 2)
        let height = min(
            bounds.height + capExtra,
            KeyStyle.param("capHeight", 40))
        let rect: CGRect
        if !forceCapsule,
           bounds.width <= bounds.height
               * KeyStyle.param(
                   "capsuleWidthRatio", 1.15) {
            let d = min(bounds.height + capExtra,
                        bounds.width + grow)
            rect = CGRect(x: bounds.midX - d / 2,
                          y: bounds.midY - d / 2,
                          width: d, height: d)
        } else {
            let insetX = KeyStyle.param(
                "capsuleInsetX", 1)
            rect = CGRect(
                x: -insetX,
                y: bounds.midY - height / 2,
                width: bounds.width + insetX * 2,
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
        let ringInset = KeyStyle.param(
            "ringInset", 1)
        let ringRect = rect.insetBy(
            dx: ringInset, dy: ringInset)
        ringGrad.frame = bounds
        ring.frame = bounds
        ring.path = UIBezierPath(
            roundedRect: ringRect,
            cornerRadius: ringRect.height / 2).cgPath
        let faceInset = KeyStyle.param(
            "faceInset", 2.2)
        let faceRect = rect.insetBy(
            dx: faceInset, dy: faceInset)
        faceGrad.frame = bounds
        face.frame = bounds
        face.path = UIBezierPath(
            roundedRect: faceRect,
            cornerRadius: faceRect.height / 2).cgPath
        return rect
    }
}

/// Typewriter mechanism (user-corrected
/// 2026-12-31): 17 flat metal strips vertical
/// and parallel in the W-O band, heads resting
/// in front of dark slot holes, feet on one
/// common transverse shaft hidden behind the
/// space row. Each key stem drops about one
/// row and a middle link drives the nearest
/// strip; pressing rotates the strip about
/// the shaft so its head arcs into the body
/// toward its slot (true Z, press-in). Space drives
/// two small hinge groups. The motion is a
/// real Metal 3D scene (TypewriterMetal.swift)
/// sitting behind the caps; this view keeps
/// the body gradient, the key/strip geometry
/// collection, the stack insets, and a static
/// 2D drawing of the same layout as the
/// low-memory / pressure fallback. No active
/// overlay ever paints over a key face.
/// No touch.
final class TypewriterMechanismView: UIView {
    private var bandStart: CGFloat = 0
    private var bandEnd: CGFloat = 0
    private var stripTopY: CGFloat = 16
    private var slotTopY: CGFloat = 7
    private var pivotY: CGFloat = 226
    /// GH home-row centre: strip hinge height.
    private var hingeY: CGFloat = 121
    private var rowPitch: CGFloat = 45
    private var letterFrame: [ObjectIdentifier: CGRect] = [:]
    private var keyList:
        [(id: ObjectIdentifier, frame: CGRect)] = []
    private var spaceFrame: CGRect?
    private var engine: TypewriterMetalEngine?
    private let host = ThemeSceneHost(
        probePrefix: "typewriter3d", onTop: false)
    weak var stackTopConstraint: NSLayoutConstraint?
    weak var stackBottomConstraint: NSLayoutConstraint?
    weak var keyStack: UIStackView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        contentMode = .redraw
        KeyStyle.addPressObserver(
            owner: ObjectIdentifier(self)
        ) { [weak self] key, pressed in
            self?.setActive(key: key, pressed: pressed)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        // Unregister only our own press observer;
        // a rebuilt panel's mechanism registers
        // under its own identity. The scene dies
        // with the view tree on hide (no probe
        // here: it would flood the lifecycle ring
        // every popup); pressure/theme teardowns
        // below are explicit and probed.
        KeyStyle.removePressObserver(
            owner: ObjectIdentifier(self))
    }

    func refresh() {
        // Preview row pitch is ~45pt, not the
        // default 51: reserve the slot/strip
        // strip on top, space-hinge strip at the
        // bottom, and tighten row spacing, all
        // by push params. Default theme restores
        // 0/0/10.
        let themed = KeyStyle.typewriter
        // Keys shifted down 12 (user
        // 2026-12-31): top 46->58, bottom
        // reserve 24->12, stack height and
        // key size unchanged, touch geometry
        // moves with the stack. Rod heads,
        // slots and GH hinges stay anchored
        // (collectFrames), rods lengthen.
        let inset: CGFloat = themed
            ? max(KeyStyle.param("topInset", 58),
                  KeyStyle.param("topInsetMin", 58))
            : 0
        let bottom: CGFloat = themed
            ? -min(KeyStyle.param("bottomInset", 12),
                   KeyStyle.param(
                       "bottomInsetMax", 12))
            : 0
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
        isHidden = !themed
        if !themed {
            teardownEngine(probe: true, cooldown: 0)
            return
        }
        engine?.updateColors()
        setNeedsDisplay()
        ensureEngine()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard KeyStyle.typewriter else { return }
        collectFrames()
        ensureEngine()
        setNeedsDisplay()
    }

    /// Build the 3D scene lazily via the shared
    /// host (avail/cooldown gates, probes,
    /// signature rebuild); otherwise the 2D
    /// static drawing is the mechanism.
    private func ensureEngine() {
        guard KeyStyle.typewriter,
              bounds.width > 100, bounds.height > 100,
              bandEnd > bandStart,
              letterFrame.count > 10
        else { return }
        host.ensure(
            host: self, signature: layoutSignature(),
            build: { [weak self] renderer in
                guard let self else { return }
                engine = TypewriterMetalEngine(
                    renderer: renderer,
                    layout: sceneLayout())
            },
            onChanged: { [weak self] in
                self?.setNeedsDisplay()
            })
    }

    /// draw() runs after layout, when key frames
    /// are finally valid (layoutSubviews can run
    /// before the key stack has laid out); build
    /// or reposition the scene on the next runloop
    /// instead of inside draw.
    private func scheduleEnsureEngine() {
        host.scheduleEnsure { [weak self] in
            self?.ensureEngine()
        }
    }

    private func teardownEngine(probe: Bool,
                                cooldown: TimeInterval) {
        host.teardown(
            probe: probe, cooldown: cooldown,
            clear: { [weak self] in
                self?.engine?.clearState()
                self?.engine = nil
            },
            onChanged: { [weak self] in
                self?.setNeedsDisplay()
            })
    }

    func teardownForMemoryPressure() {
        teardownEngine(probe: true, cooldown: 60)
    }

    private func sceneLayout() -> TypewriterSceneLayout {
        TypewriterSceneLayout(
            bounds: bounds, bandStart: bandStart,
            bandEnd: bandEnd, stripTopY: stripTopY,
            slotTopY: slotTopY, pivotY: pivotY,
            hingeY: hingeY,
            rowPitch: rowPitch,
            keys: keyList, spaceFrame: spaceFrame)
    }

    /// Rounded geometry fingerprint; rebuild
    /// only when this changes.
    private func layoutSignature() -> Int {
        ThemeSceneHost.signature(
            [Int(bounds.width), Int(bounds.height),
             Int(bandStart.rounded()),
             Int(bandEnd.rounded()),
             Int(stripTopY.rounded()),
             Int(slotTopY.rounded()),
             Int(pivotY.rounded()),
             Int(hingeY.rounded()),
             Int(rowPitch.rounded())],
            frames: keyList.map { $0.frame })
    }

    /// Pressed linkage: hand the key to the 3D
    /// engine (its stem sinks, the link drives
    /// the nearest strip out of its slot). With
    /// no engine (fallback/cooldown) the static
    /// rods simply stay put -- never an overlay.
    private func setActive(key: UIView, pressed: Bool) {
        guard KeyStyle.typewriter else { return }
        // letterFrame is filled by layout/draw; if
        // a press lands before either (or the panel
        // was rebuilt), collect synchronously so
        // the trigger cannot silently miss.
        if letterFrame[ObjectIdentifier(key)] == nil
            || bandEnd <= bandStart {
            collectFrames()
        }
        guard let frame = letterFrame[
            ObjectIdentifier(key)] else { return }
        if let engine,
           !engine.hasKey(ObjectIdentifier(key)) {
            // Panel rebuilt under the scene:
            // bindings keyed by dead view ids,
            // press would silently miss (same
            // guard as Christmas bulbs).
            collectFrames()
            host.invalidateSignature()
        }
        ensureEngine()
        engine?.setPressed(
            id: ObjectIdentifier(key),
            frame: frame, pressed: pressed)
    }

    /// Collect key frames/comb geometry without
    /// waiting for draw (press trigger must never
    /// miss). draw() refreshes the same data.
    private func collectFrames() {
        guard let container = superview else { return }
        let found = ThemeSceneHost.keyFrames(
            in: container, excluding: self,
            convertTo: self)
        let frames = found.map { $0.frame }
        let letters = found.map {
            (ObjectIdentifier($0.view), $0.frame)
        }
        guard frames.count > 10 else { return }
        letterFrame = Dictionary(
            uniqueKeysWithValues: letters)
        keyList = letters.map { (id: $0.0, frame: $0.1) }
        spaceFrame = frames
            .filter { $0.width > 100 }
            .max { $0.width < $1.width }
        let topY = frames.map(\.midY).min() ?? 0
        let bottomY = frames.map(\.midY).max()
            ?? bounds.height - 30
        // Common shaft hides behind the space
        // row; strip feet never show below it.
        pivotY = spaceFrame?.midY ?? bottomY
        let topRow = frames
            .filter { abs($0.midY - topY) < 10 }
            .sorted { $0.midX < $1.midX }
        if topRow.count >= 9 {
            // Strip band (reference videos): W to
            // O key centres (second to second-last
            // top-row keys). Heads sit low in the
            // reserved strip above the Q row, slot
            // tops just above the heads: the tall
            // black slot+head read as a row of
            // hooks/loops standing over the caps
            // (device 2026-12-31), so the whole
            // slot/head assembly is lowered and
            // shortened into the body plane.
            // Slot assembly shifted right by a
            // quarter slot width (11.5/4, user
            // 2026-12-31), then back left by
            // half of that (user 2026-12-31);
            // strip heads follow sideways so
            // they stay centred in the holes.
            let bandOffset = KeyStyle.param(
                "bandOffset", 1.45)
            bandStart = topRow[1].midX + bandOffset
            bandEnd = topRow[topRow.count - 2].midX
                + bandOffset
            // Slots raised clear of the Q caps
            // (user 2026-12-31: holes too small,
            // too close to the keys), then up
            // another third of the slot height
            // (28/3). The strip heads do NOT
            // follow that last raise (user
            // 2026-12-31: raise the holes, not
            // the rods): heads stay at the
            // pre-raise height, 15.3 below the
            // slot top, slot taller than head
            // with headroom to spare.
            // Anchored absolute (pre-shift
            // derived values): keys moved
            // down 12, heads/holes do not.
            stripTopY = KeyStyle.param(
                "stripTopY", 30)
            slotTopY = KeyStyle.param(
                "slotTopY", 14.7)
        }
        // Row pitch scales the key stem length
        // (about one row, never past the shaft).
        var rowMids: [CGFloat] = []
        for y in frames.map(\.midY).sorted() {
            if rowMids.last.map({ abs($0 - y) > 10 })
                ?? true {
                rowMids.append(y)
            }
        }
        // GH home row (second row) carries the
        // strip hinges.
        if rowMids.count > 1 {
            // GH hinge anchored pre-shift.
            hingeY = rowMids[1]
                - KeyStyle.param("hingeDrop", 12)
        }
        let pitches = zip(
            rowMids, rowMids.dropFirst()
        ).map { $1 - $0 }.filter { $0 > 20 }
        if let first = pitches.first {
            rowPitch = first
        }
    }

    override func draw(_ rect: CGRect) {
        guard KeyStyle.typewriter,
              superview != nil else { return }
        // Body light falloff for depth: lighter at
        // top, darker at bottom. Drawn in both
        // modes; the 3D scene is transparent over
        // it, the 2D fallback adds static rods.
        if let ctx = UIGraphicsGetCurrentContext() {
            let base = KeyStyle.paperColor
            var r: CGFloat = 0, g: CGFloat = 0
            var b: CGFloat = 0, a: CGFloat = 0
            base.getRed(&r, green: &g, blue: &b,
                        alpha: &a)
            // Lerp toward white/black, not a
            // multiplier: x1.06/x0.88 on the
            // charcoal night body crushed the
            // falloff to nothing.
            let lift = KeyStyle.param(
                "bodyGradLight", 0.07)
            let fall = KeyStyle.param(
                "bodyGradDark", 0.82)
            let light = UIColor(
                red: r + (1 - r) * lift,
                green: g + (1 - g) * lift,
                blue: b + (1 - b) * lift, alpha: 1)
            let darkC = UIColor(
                red: r * fall, green: g * fall,
                blue: b * fall, alpha: 1)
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
        collectFrames()
        if host.renderer == nil
            || layoutSignature() != host.signature {
            scheduleEnsureEngine()
        }
        // 3D scene active: it draws strips,
        // links and space groups; drawing here
        // would double every line.
        guard engine == nil, bandEnd > bandStart
        else { return }
        drawStaticMechanism()
    }

    /// 2D fallback (low headroom / pressure
    /// cooldown / scene not built yet): the same
    /// slot holes, hinged straight flat strips,
    /// key stems
    /// with middle links, and space hinge
    /// groups, static. No active overlay --
    /// that sticker motion is exactly what was
    /// rejected.
    private func drawStaticMechanism() {
        let rod = KeyStyle.metalDarkColor
        // Shared geometry params (same names
        // the 3D scene reads; defaults are the
        // current hard-coded values).
        let stripWidth = KeyStyle.param(
            "stripWidth", 4)
        let stemWidth = KeyStyle.param(
            "stemWidth", 3.4)
        let linkWidth = KeyStyle.param(
            "linkWidth", 2.9)
        let earSize = KeyStyle.param("earSize", 5.8)
        let earCorner = KeyStyle.param(
            "earCorner", 1.5)
        let rivetCapSize = KeyStyle.param(
            "rivetCapSize", 3.4)
        func stroke(_ path: UIBezierPath, _ color: UIColor,
                    _ width: CGFloat) {
            color.setStroke()
            path.lineWidth = width
            path.lineCapStyle = .round
            path.stroke()
        }
        func flatBar(_ a: CGPoint, _ b: CGPoint,
                     width: CGFloat) {
            let path = UIBezierPath()
            path.move(to: a)
            path.addLine(to: b)
            stroke(path, rod, width)
            // Bands offset perpendicular to the
            // bar (x-only offset put the bands
            // along horizontal runs instead of
            // across them -- global audit
            // 2026-12-31). Highlight toward
            // top-left, edge opposite.
            let dx = b.x - a.x
            let dy = b.y - a.y
            let len = max(
                (dx * dx + dy * dy).squareRoot(), 1)
            var nx = -dy / len
            var ny = dx / len
            if ny > 0 || (ny == 0 && nx > 0) {
                nx = -nx
                ny = -ny
            }
            func band(_ off: CGFloat)
                -> UIBezierPath {
                let p = UIBezierPath()
                p.move(to: CGPoint(
                    x: a.x + nx * off,
                    y: a.y + ny * off))
                p.addLine(to: CGPoint(
                    x: b.x + nx * off,
                    y: b.y + ny * off))
                return p
            }
            stroke(band(width * KeyStyle.param(
                       "highlightOffsetRatio", 0.22)),
                   KeyStyle.rodHighlightColor,
                   width * KeyStyle.param(
                       "highlightWidthRatio", 0.2))
            stroke(band(-width * KeyStyle.param(
                       "edgeOffsetRatio", 0.34)),
                   KeyStyle.rodEdgeColor,
                   width * KeyStyle.param(
                       "edgeWidthRatio", 0.16))
        }
        let centers = TypewriterLeverMath
            .combCenters(
                count: TypewriterLeverMath.combCount,
                bandStart: Double(bandStart),
                bandEnd: Double(bandEnd))
        // Capsule slots behind the strip
        // heads (user 2027-01-01: 9 wide,
        // straight sides, round ends, top
        // anchored; width = 2*slotHalfWidth,
        // corner radius = slotHalfWidth).
        let slotHalfWidth = KeyStyle.param(
            "slotHalfWidth", 4.5)
        let slotH = stripTopY - slotTopY
            + KeyStyle.param("slotExtraHeight", 8.7)
        for center in centers {
            let cx = CGFloat(center)
            let slot = UIBezierPath(
                roundedRect: CGRect(
                    x: cx - slotHalfWidth,
                    y: slotTopY,
                    width: slotHalfWidth * 2,
                    height: slotH),
                cornerRadius: slotHalfWidth)
            KeyStyle.slotColor.setFill()
            slot.fill()
            // Steel rim so the slot still reads
            // as a hole in the charcoal night
            // body (and a machined edge by day);
            // rim alpha rides in the palette.
            slot.lineWidth = KeyStyle.param(
                KeyStyle.darkMode
                    ? "slotRimWidthDark"
                    : "slotRimWidth",
                KeyStyle.darkMode ? 1 : 0.5)
            KeyStyle.slotRimColor.setStroke()
            slot.stroke()
        }
        // Flat strips: two straight segments
        // joined at the GH-row hinge, head to
        // the shaft behind the space row. Hinge
        // drawn Q/A-style: ear plate + pin cap
        // facing the viewer (user 2026-12-31).
        let points = TypewriterLeverMath
            .stripPoints(
                topY: Double(stripTopY),
                pivotY: Double(pivotY),
                hingeY: Double(hingeY))
        for center in centers {
            let cx = CGFloat(center)
            // Back-plane shadow strip at the
            // 3D scene's rest projection
            // (fixed light (-70,110,460),
            // plane z=-18: offset +2.7 right,
            // +4.3 down). 2D is static, so
            // it cannot follow a press;
            // slots/rods share centers
            // exactly here, no perspective.
            let shadowW = KeyStyle.param(
                "stripShadowWidth", 3.2)
            stroke(UIBezierPath(rect: CGRect(
                x: cx + KeyStyle.param(
                    "stripShadowOffsetX", 0.7),
                y: stripTopY + KeyStyle.param(
                    "stripShadowOffsetY", 4.3),
                width: shadowW,
                height: pivotY - stripTopY)),
                UIColor.black.withAlphaComponent(
                    KeyStyle.param(
                        KeyStyle.darkMode
                            ? "stripShadowAlphaDark"
                            : "stripShadowAlpha",
                        KeyStyle.darkMode
                            ? 0.22 : 0.18)),
                shadowW)
            for i in 1..<points.count {
                let a = points[i - 1]
                let b = points[i]
                flatBar(
                    CGPoint(x: cx + CGFloat(a.x),
                            y: CGFloat(a.y)),
                    CGPoint(x: cx + CGFloat(b.x),
                            y: CGFloat(b.y)),
                    width: stripWidth)
            }
            let headWidth = KeyStyle.param(
                "headWidth", 4.4)
            let head = UIBezierPath(ovalIn: CGRect(
                x: cx - headWidth / 2,
                y: stripTopY - KeyStyle.param(
                    "headTopOffset", 1),
                width: headWidth,
                height: KeyStyle.param(
                    "headHeight", 9)))
            rod.setFill()
            head.fill()
            let ear = UIBezierPath(
                roundedRect: CGRect(
                    x: cx - earSize / 2,
                    y: hingeY - earSize / 2,
                    width: earSize, height: earSize),
                cornerRadius: earCorner)
            rod.setFill()
            ear.fill()
            let cap = UIBezierPath(ovalIn: CGRect(
                x: cx - rivetCapSize / 2,
                y: hingeY - rivetCapSize / 2,
                width: rivetCapSize,
                height: rivetCapSize))
            KeyStyle.holeRodColor.setFill()
            cap.fill()
        }
        // Key roles: shared geometry math,
        // same as the 3D scene.
        let roles = TypewriterLeverMath.keyRoles(
            frames: keyList.map {
                (x: Double($0.frame.midX),
                 y: Double($0.frame.midY),
                 w: Double($0.frame.width))
            })
        let edgeIdx = roles.edge
        let skipIdx = roles.skip.union(roles.bare)

        // Key stems (about one row) + middle
        // links to the nearest strip, visible
        // in the row gaps.
        for (keyIdx, key) in keyList.enumerated()
        where key.frame.width <= 110
            && !skipIdx.contains(keyIdx) {
            guard let index = TypewriterLeverMath
                .nearestCombIndex(
                    x: Double(key.frame.midX),
                    centers: centers)
            else { continue }
            let capBottom = key.frame.maxY
                - KeyStyle.param("stemTopInset", 3)
            let isEdge = edgeIdx.contains(keyIdx)
            let stemLen = isEdge
                ? KeyStyle.param("stemEdgeLength", 4)
                : min(
                    rowPitch * KeyStyle.param(
                        "stemPitchRatio", 0.62),
                    max(pivotY - capBottom
                            - KeyStyle.param(
                                "stemPivotInset", 4),
                        KeyStyle.param(
                            "stemMinLength", 8)))
            let stemEndY = capBottom + stemLen
            flatBar(
                CGPoint(x: key.frame.midX,
                        y: capBottom),
                CGPoint(x: key.frame.midX,
                        y: stemEndY),
                width: stemWidth)
            let attachY = isEdge
                ? min(CGFloat(TypewriterLeverMath
                    .edgeAttachY(
                        capBottom: Double(capBottom))),
                    pivotY - KeyStyle.param(
                        "edgeAttachPivotInset", 24))
                : CGFloat(TypewriterLeverMath
                    .attachY(
                        stemEndY: Double(stemEndY),
                        stripTopY: Double(stripTopY),
                        pivotY: Double(pivotY)))
            let attachX = CGFloat(centers[index])
            // Every key: straight down, hinge,
            // straight across -- no diagonal.
            let elbow = CGPoint(
                x: key.frame.midX, y: attachY)
            flatBar(
                CGPoint(x: key.frame.midX,
                        y: stemEndY),
                elbow, width: linkWidth)
            flatBar(elbow,
                    CGPoint(x: attachX,
                            y: attachY),
                    width: linkWidth)
            let ear = UIBezierPath(
                roundedRect: CGRect(
                    x: elbow.x - earSize / 2,
                    y: elbow.y - earSize / 2,
                    width: earSize, height: earSize),
                cornerRadius: earCorner)
            rod.setFill()
            ear.fill()
            let cap = UIBezierPath(ovalIn: CGRect(
                x: elbow.x - rivetCapSize / 2,
                y: elbow.y - rivetCapSize / 2,
                width: rivetCapSize,
                height: rivetCapSize))
            KeyStyle.holeRodColor.setFill()
            cap.fill()
            // First-row long rod mid hinge.
            if !isEdge,
               abs(key.frame.midY
                   - (keyList.map(\.frame.midY)
                       .min() ?? 0)) < 10 {
                let midY = (stemEndY + attachY) / 2
                let mEar = UIBezierPath(
                    roundedRect: CGRect(
                        x: elbow.x - earSize / 2,
                        y: midY - earSize / 2,
                        width: earSize,
                        height: earSize),
                    cornerRadius: earCorner)
                rod.setFill()
                mEar.fill()
                let mCap = UIBezierPath(
                    ovalIn: CGRect(
                        x: elbow.x - rivetCapSize / 2,
                        y: midY - rivetCapSize / 2,
                        width: rivetCapSize,
                        height: rivetCapSize))
                KeyStyle.holeRodColor.setFill()
                mCap.fill()
            }
        }
        // Two small space hinge groups: mount
        // plate, two rivets, centre link, flat
        // hook foot each side.
        if let space = spaceFrame {
            // Space-group sizes are the 2D
            // values; the 3D scene reads the
            // same params and applies its own
            // 0.7 group scale on top.
            let groupSpread = KeyStyle.param(
                "spaceGroupSpread", 0.196)
            let plateW = KeyStyle.param(
                "spacePlateW", 16.66)
            let plateH = KeyStyle.param(
                "spacePlateH", 5.39)
            let rivetSpread = KeyStyle.param(
                "spaceRivetSpread", 5.64)
            let rivetSize = KeyStyle.param(
                "spaceRivetSize", 1.67)
            let rodLen = KeyStyle.param(
                "spaceRodLen", 7.35)
            let hookSpread = KeyStyle.param(
                "spaceHookSpread", 7.35)
            let hookLen = KeyStyle.param(
                "spaceHookLen", 11.76)
            let footLen = KeyStyle.param(
                "spaceHookFootLen", 2.45)
            for fx in [
                space.midX - space.width * groupSpread,
                space.midX + space.width * groupSpread,
            ] {
                let top = space.maxY - KeyStyle.param(
                    "spaceTopInset", 1)
                let plate = UIBezierPath(
                    roundedRect: CGRect(
                        x: fx - plateW / 2, y: top,
                        width: plateW, height: plateH),
                    cornerRadius: KeyStyle.param(
                        "spacePlateCorner", 2.1))
                rod.withAlphaComponent(
                    KeyStyle.param(
                        "spacePlateAlpha", 0.92)
                ).setFill()
                plate.fill()
                for rx in [fx - rivetSpread,
                           fx + rivetSpread] {
                    let rivet = UIBezierPath(
                        ovalIn: CGRect(
                            x: rx - rivetSize / 2,
                            y: top + KeyStyle.param(
                                "spaceRivetYOffset",
                                1.86),
                            width: rivetSize,
                            height: rivetSize))
                    KeyStyle.holeRodColor.setFill()
                    rivet.fill()
                }
                flatBar(
                    CGPoint(x: fx, y: top + plateH),
                    CGPoint(x: fx,
                            y: top + plateH + rodLen),
                    width: KeyStyle.param(
                        "spaceRodW", 3.43))
                for hx in [fx - hookSpread,
                           fx + hookSpread] {
                    flatBar(
                        CGPoint(x: hx, y: top),
                        CGPoint(x: hx,
                                y: top + hookLen),
                        width: KeyStyle.param(
                            "spaceHookW", 2.21))
                    flatBar(
                        CGPoint(x: hx,
                                y: top + hookLen),
                        CGPoint(
                            x: hx + (hx < fx
                                ? footLen : -footLen),
                            y: top + hookLen),
                        width: KeyStyle.param(
                            "spaceHookFootW", 1.96))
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
                KeyStyle.glassCapAlpha)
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
    /// Christmas 3D overlay covers this key:
    /// 3D owns snow+glow/halo; bulb/motifs
    /// stay 2D above glass at night (sharp),
    /// light alone under it (user
    /// 2026-12-31). Teardown restores 2D glow.
    var suppressSnowGlowDecor = false {
        didSet {
            if suppressSnowGlowDecor != oldValue {
                refreshDecor()
            }
        }
    }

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
        mainLabel.layer.zPosition = 1
        addSubview(mainLabel)

        altLabel.text = alternate
        altLabel.font = .systemFont(ofSize: 11)
        altLabel.textColor = .secondaryLabel
        altLabel.textAlignment = .center
        altLabel.isUserInteractionEnabled = false
        altLabel.layer.zPosition = 1
        if alternate != nil { addSubview(altLabel) }

        hintLabel.text = hint
        hintLabel.font = .systemFont(ofSize: 10)
        hintLabel.textColor = .secondaryLabel
        hintLabel.textAlignment = .center
        hintLabel.adjustsFontSizeToFitWidth = true
        hintLabel.minimumScaleFactor = 0.7
        hintLabel.isUserInteractionEnabled = false
        hintLabel.layer.zPosition = 1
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
        // Typewriter glyphs ~15% smaller
        // (user 2026-12-31); hints unchanged.
        mainLabel.font = themed
            ? KeyStyle.serifFont(
                size: min(faceFontSize, 21) * 0.85,
                bold: faceBold)
            : (faceBold
                ? .systemFont(ofSize: faceFontSize,
                              weight: .medium)
                : .systemFont(ofSize: faceFontSize))
        // Christmas: real Liquid Glass back
        // (user 2026-12-31). Night two-part:
        // halo/glow under the glass refract
        // through it, bulb/motifs above it
        // stay sharp; cap tint thinned so
        // it no longer washes pink.
        glassView?.alpha = chromeHidden || themed
            ? 0 : (KeyStyle.christmasDecor
                ? KeyStyle.christmasGlassAlpha
                : KeyStyle.glassAlpha)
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
            chromeHidden: chromeHidden,
            suppressSnowGlow: suppressSnowGlowDecor)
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
        KeyStyle.notifyPress(self, pressed: highlighted)
        decor.setLit(highlighted, animated: true,
            sceneActive: suppressSnowGlowDecor)
        // Physical key travel: sink slightly and lose the drop shadow.
        // Shadow stays constant: toggling shadow opacity/offset per
        // press forced the glass key to recomposite offscreen.
        KeyStyle.lift(self, pressed: highlighted)
    }

    func waveLight(delay: Double,
                   strength: Float, own: Bool,
                   colors: [CGColor]?,
                   dir: CGPoint = .zero) {
        decor.wave(
            delay: delay, strength: strength,
            own: own, colors: colors, dir: dir)
    }

    var bulbGlowColors: [CGColor]? {
        decor.glowColors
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
    /// See KeyButton.suppressSnowGlowDecor.
    var suppressSnowGlowDecor = false {
        didSet {
            if suppressSnowGlowDecor != oldValue {
                refreshDecor()
            }
        }
    }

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
        label.layer.zPosition = 1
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
            ? 0 : (KeyStyle.christmasDecor
                ? KeyStyle.christmasGlassAlpha
                : KeyStyle.glassAlpha)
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
            chromeHidden: false,
            suppressSnowGlow: suppressSnowGlowDecor)
    }

    private var restingBackground: UIColor {
        if KeyStyle.typewriter {
            return .clear
        }
        if KeyStyle.hasDecor {
            return KeyStyle.capColor.withAlphaComponent(
                KeyStyle.glassCapAlpha)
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
        KeyStyle.notifyPress(self, pressed: highlighted)
        decor.setLit(highlighted, animated: false,
            sceneActive: suppressSnowGlowDecor)
        KeyStyle.lift(self, pressed: highlighted)
    }

    func waveLight(delay: Double,
                   strength: Float, own: Bool,
                   colors: [CGColor]?,
                   dir: CGPoint = .zero) {
        decor.wave(
            delay: delay, strength: strength,
            own: own, colors: colors, dir: dir)
    }

    var bulbGlowColors: [CGColor]? {
        decor.glowColors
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

/// 2D fallback bulb light (user 2026-12-31):
/// pressing a key lights only its own bulb;
/// light spills through the glass onto
/// neighbours with distance falloff in the
/// source colour, neighbour bulbs stay at
/// rest. Walks the live key tree; no
/// registry to keep in sync.
enum BulbWave {
    static func fire(from source: UIView) {
        guard KeyStyle.darkMode,
              KeyStyle.decor("bulb") != nil
        else { return }
        var root: UIView = source
        while let parent = root.superview {
            root = parent
        }
        // Light source is the bulb itself
        // (top-right of the cap), not the
        // key centre.
        let multi = ChristmasMath.bulbCount(
            title: (source as? KeyButton)?
                .titleText ?? "") >= 2
        let bulb = KeyStyle.decor("bulb")
        let origin = source.convert(
            CGPoint(
                x: multi
                    ? source.bounds.midX
                    : source.bounds.maxX
                        - CGFloat(bulb?.param(
                            "centerXInset", 9) ?? 9),
                y: CGFloat(bulb?.param(
                    "centerY", 12) ?? 12)),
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
            // Only the pressed key lights its
            // bulb; neighbours receive spilled
            // light in the source colour with
            // natural falloff, their bulbs stay
            // at rest (user 2026-12-31). Same
            // spill math as the 3D scene.
            let own = key === source
            let delay = own
                ? 0
                : ChristmasMath.spillDelay(
                    distance: Double(dist))
            let strength = Float(own
                ? ChristmasMath.glassGlowAlpha(
                    level: 1)
                : ChristmasMath.glassGlowAlpha(
                    level: ChristmasMath
                        .spillStrength(
                            distance: Double(dist))))
            let colors = (source as? KeyButton)?
                .bulbGlowColors
                ?? (source as? DeleteKey)?
                    .bulbGlowColors
            // Direction from this key to the
            // source bulb: neighbours catch
            // light on the facing side only.
            let vx = origin.x - centre.x
            let vy = origin.y - centre.y
            let vlen = max(hypot(vx, vy), 1)
            let dir = CGPoint(
                x: vx / vlen, y: vy / vlen)
            if let button = key as? KeyButton {
                button.waveLight(
                    delay: delay,
                    strength: strength,
                    own: own, colors: colors,
                    dir: dir)
            } else if let delete = key as? DeleteKey {
                delete.waveLight(
                    delay: delay,
                    strength: strength,
                    own: own, colors: colors,
                    dir: dir)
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
    private let elementLayers = (0..<8).map {
        _ in CAShapeLayer()
    }
    private let frostLayer = CAShapeLayer()
    private let bulbGlow = CAGradientLayer()
    // Three slots max: wide bottom keys
    // carry up to three bulbs.
    private let bulbLayers = (0..<3).map {
        _ in CAShapeLayer()
    }
    private let bulbDetailLayers = (0..<3).map {
        _ in CAShapeLayer()
    }
    private let bulbCoreLayers = (0..<3).map {
        _ in CAShapeLayer()
    }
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
    private var hasSnowPile = false
    private var bulbDarkColors: [CGColor] = []
    private var bulbLitColors: [CGColor] = []
    var onBulbPress: (() -> Void)?

    func install(in layer: CALayer) {
        // Night two-part bulb (user
        // 2026-12-31; day unchanged): glow
        // alone under Liquid Glass (z -3);
        // motifs+bulb above it at night
        // (refresh flips z), glyph z 1,
        // snow 39+, shards top. Whole scene
        // under keys blurred bulb+motifs.
        let snow: [(CAShapeLayer, CGFloat)] = [
            (snowShadeLayer, 39),
            (decorLayer, 40),
            (frostLayer, 40.5),
            (snowGrainLayer, 44),
        ]
        for pair in snow {
            pair.0.isHidden = true
            pair.0.zPosition = pair.1
            if pair.0 !== frostLayer {
                pair.0.masksToBounds = true
                pair.0.mask = snowClipLayers[
                    pair.0 === decorLayer ? 0
                        : pair.0 === snowShadeLayer
                            ? 1 : 2]
            }
            layer.addSublayer(pair.0)
        }
        decorLayer.fillColor = UIColor.white.cgColor
        for (i, element) in
            elementLayers.enumerated() {
            element.isHidden = true
            element.zPosition = 0.5
                + CGFloat(i) * 0.01
            element.lineCap = .round
            element.lineJoin = .round
            layer.addSublayer(element)
        }
        bulbGlow.opacity = 0
        bulbGlow.isHidden = true
        bulbGlow.type = .radial
        bulbGlow.cornerRadius = 11
        bulbGlow.masksToBounds = true
        bulbGlow.zPosition = -3
        layer.addSublayer(bulbGlow)
        for (layers, z) in [(bulbLayers, 0.6),
                            (bulbDetailLayers, 0.65),
                            (bulbCoreLayers, 0.7),
                            (snowShardLayers, 46)] {
            for sub in layers {
                sub.isHidden = true
                if z == 46 { sub.opacity = 0 }
                sub.zPosition = z
                layer.addSublayer(sub)
            }
        }
    }

    func layout(_ bounds: CGRect) {
        for sub in [decorLayer, snowShadeLayer,
                    snowGrainLayer, frostLayer,
                    bulbGlow] {
            sub.frame = bounds
        }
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
        for sub in elementLayers + bulbLayers
            + bulbDetailLayers + bulbCoreLayers {
            sub.frame = bounds
        }
    }

    mutating func refresh(
        bounds: CGRect, seedText: String,
        chromeHidden: Bool,
        suppressSnowGlow: Bool = false
    ) {
        let hash = ChristmasMath.seed(
            title: seedText,
            width: Double(bounds.width))
        let next = KeyStyle.hasDecor
            ? "\(KeyStyle.theme)|\(KeyStyle.palette?.version ?? "")|\(KeyStyle.darkMode)|\(bounds.width)|\(bounds.height)|\(hash)|\(suppressSnowGlow)"
            : ""
        guard next != signature else { return }
        signature = next
        // Day order untouched (user: day is
        // fine); night motifs+bulb above
        // glass, glow alone under it.
        let night = KeyStyle.darkMode
        for (i, element) in elementLayers.enumerated() {
            element.zPosition = (night ? 0.5 : -0.5)
                + CGFloat(i) * 0.01
        }
        let bulbZ: [([CAShapeLayer],
                     CGFloat, CGFloat)] = [
            (bulbLayers, 0.6, -2),
            (bulbDetailLayers, 0.65, -1),
            (bulbCoreLayers, 0.7, -0.9)]
        for (layers, nz, dz) in bulbZ {
            for layer in layers {
                layer.zPosition = night ? nz : dz
            }
        }
        ThemeDecorRenderer.apply(
            to: decorLayer, shade: snowShadeLayer,
            grains: snowGrainLayer,
            elements: elementLayers,
            frost: frostLayer,
            bulbs: bulbLayers,
            details: bulbDetailLayers,
            cores: bulbCoreLayers,
            title: seedText,
            shards: snowShardLayers, glow: bulbGlow,
            bounds: bounds, seed: hash,
            chromeHidden: chromeHidden,
            suppressSnowGlow: suppressSnowGlow,
            hasSnow: &hasSnowPile,
            bulbDark: &bulbDarkColors,
            bulbLit: &bulbLitColors)
    }

    /// Press effect: night, only the pressed
    /// bulb lights and light spills onto
    /// neighbours (BulbWave); day snow
    /// shatters -- uneven
    /// shards burst outward and tumble ~0.45s
    /// while the pile briefly sinks. Both are
    /// interruptible for fast typing.
    func setLit(_ lit: Bool, animated: Bool,
                sceneActive: Bool = false) {
        // 3D owns burst/flurry/glow+halo;
        // 2D copies on the touch path cost
        // key-delivery p95 48ms (user
        // 2026-12-31). Sharp bulb above
        // glass is 2D-owned: flare only.
        if sceneActive {
            if lit {
                if bulbLayers.contains(
                    where: { !$0.isHidden }) {
                    wave(delay: 0, strength: Float(
                        ChristmasMath
                            .glassGlowAlpha(
                                level: 1)),
                         own: true, colors: nil)
                } else if !hasSnowPile {
                    bounceMotifs(musicBox: false)
                }
            }
            return
        }
        if !bulbGlow.isHidden {
            // Night bulb: the press fires
            // BulbWave; release does nothing,
            // the light fades on its own.
            if lit {
                onBulbPress?()
                // Night: bulb light only, no
                // music-box snow (user
                // 2026-12-31).
            }
            return
        }
        guard lit else { return }
        // Bare day key (no snow pile): the
        // Christmas motifs bounce and a few
        // snowflake sparkles pop, so every
        // key answers the press (user
        // 2026-12-31). Snow keys shatter
        // below; night bulbs handled above.
        if !hasSnowPile,
           elementLayers.contains(
               where: { !$0.isHidden }) {
            bounceMotifs()
            return
        }
        guard snowShardLayers.contains(
            where: { !$0.isHidden })
        else { return }
        let shatterDuration = KeyStyle.decor("snow")?
            .param("shatterDuration", 0.45) ?? 0.45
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
            flight.duration = shatterDuration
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
            tumble.duration = shatterDuration
            shard.add(tumble, forKey: "tumble")
            let fade = CAKeyframeAnimation(
                keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, 0.6, 1]
            fade.duration = shatterDuration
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
            sink.duration = shatterDuration
            layer.add(sink, forKey: "sink")
        }
        // Shatter settles into a music-box
        // drift inside the key.
        musicBoxSnow(delay: KeyStyle.decor("snow")?
            .param("musicBoxDelay", 0.35) ?? 0.35)
    }

    /// Music-box snowfall (user
    /// 2026-12-31): flakes stirred up
    /// inside the key, drifting down
    /// swaying to the key bottom, all
    /// contained in the key frame --
    /// first row never flat-cuts.
    /// Reuses the shard layers as flakes.
    private func musicBoxSnow(
        delay: CFTimeInterval = 0
    ) {
        let bounds = decorLayer.bounds
        guard bounds.width > 20 else { return }
        let specs = ChristmasMath.flurryFlakes(
            seed: UInt64(bounds.width.rounded())
                &* 2654435761
                ^ UInt64(bounds.height.rounded()),
            burst: Int(CACurrentMediaTime())
                % 1000,
            count: snowShardLayers.count)
        for (shard, spec) in zip(
            snowShardLayers, specs) {
            shard.removeAnimation(
                forKey: "flurryFlight")
            shard.removeAnimation(
                forKey: "flurryFade")
            let r = CGFloat(spec.radius) + 1.2
            shard.path = UIBezierPath(
                ovalIn: CGRect(
                    x: 0, y: 0,
                    width: r * 2, height: r * 2)
            ).cgPath
            shard.fillColor = UIColor.white.cgColor
            shard.strokeColor = UIColor(
                red: 0.75, green: 0.88,
                blue: 1, alpha: 0.8).cgColor
            shard.lineWidth = 0.5
            shard.bounds = CGRect(
                x: 0, y: 0,
                width: r * 2, height: r * 2)
            shard.isHidden = false
            shard.opacity = 0
            var points: [NSValue] = []
            let steps = 8
            for step in 0...steps {
                let age = spec.delay
                    + spec.life * Double(step)
                    / Double(steps)
                let st = ChristmasMath
                    .flurryState(
                        spec, age: age,
                        width: Double(bounds.width),
                        height: Double(bounds.height))
                points.append(NSValue(cgPoint:
                    CGPoint(
                        x: bounds.midX
                            + CGFloat(st.x),
                        y: bounds.maxY - 3
                            - CGFloat(st.y))))
            }
            shard.position = points[0].cgPointValue
            let flight = CAKeyframeAnimation(
                keyPath: "position")
            flight.values = points
            flight.duration = spec.life
            flight.beginTime =
                CACurrentMediaTime() + delay
                + spec.delay
            flight.timingFunction =
                CAMediaTimingFunction(
                    name: .easeInEaseOut)
            shard.add(flight, forKey: "flurryFlight")
            let fade = CAKeyframeAnimation(
                keyPath: "opacity")
            fade.values = [0, 0.95, 0.95, 0]
            fade.keyTimes = [0, 0.12, 0.75, 1]
            fade.duration = spec.life
            fade.beginTime = flight.beginTime
            shard.add(fade, forKey: "flurryFade")
        }
    }
    /// Bare-key press: motifs scale-bounce
    /// gently with an opacity flash, plus
    /// the music-box snowfall inside the
    /// key (user 2026-12-31).
    private func bounceMotifs(musicBox: Bool = true) {
        let motif = KeyStyle.decor("motif")
            ?? KeyStyle.decor("leaves")
        func mp(_ name: String,
                _ fallback: Double) -> Double {
            motif?.param(name, fallback) ?? fallback
        }
        for element in elementLayers
        where !element.isHidden {
            element.removeAnimation(
                forKey: "motifBounce")
            let bounce = CAKeyframeAnimation(
                keyPath: "transform.scale")
            bounce.values = [
                1, mp("bounceScale", 1.28),
                mp("bounceDip", 0.96), 1]
            bounce.keyTimes = [0, 0.35, 0.7, 1]
            bounce.duration = mp(
                "bounceDuration", 0.42)
            element.add(
                bounce, forKey: "motifBounce")
            let flash = CAKeyframeAnimation(
                keyPath: "opacity")
            let rest = element.opacity
            flash.values = [
                rest,
                min(1, rest + Float(mp(
                    "bounceFlash", 0.35))),
                rest]
            flash.keyTimes = [0, 0.35, 1]
            flash.duration = mp(
                "bounceDuration", 0.42)
            element.add(flash, forKey: "motifFlash")
        }
        if musicBox { musicBoxSnow() }
    }
    /// Spilled/own light wash: fade in to
    /// `strength`, hold, fade out. Bulb
    /// layers flare only when `own`.
    var glowColors: [CGColor]? {
        bulbGlow.colors as? [CGColor]
    }

    func wave(delay: Double, strength: Float,
              own: Bool, colors: [CGColor]?,
              dir: CGPoint = .zero) {
        // Own flare runs even when the 3D
        // scene owns the glow (glow hidden):
        // bulb body/core above glass light
        // here, halo/glow under it in 3D.
        guard !bulbGlow.isHidden || own
        else { return }
        if let colors { bulbGlow.colors = colors }
        // Contained point-source structure
        // (user 2026-12-31): own key light
        // centres on the bulb; neighbours
        // centre on the side facing the
        // source, back side dark. Steep
        // stops (set in the renderer) kill
        // it inside the cap -- emission
        // outward, but restrained, no fog.
        let bw = max(bulbGlow.bounds.width, 1)
        let bh = max(bulbGlow.bounds.height, 1)
        let multi = bulbLayers.filter {
            !$0.isHidden
        }.count >= 2
        let bulb = KeyStyle.decor("bulb")
        func bp(_ name: String,
                _ fallback: Double) -> CGFloat {
            CGFloat(bulb?.param(name, fallback)
                ?? fallback)
        }
        let start = own
            ? CGPoint(
                x: multi ? 0.5
                    : (bw - bp("centerXInset", 9)) / bw,
                y: bp("glowCenterY", 18) / bh)
            : CGPoint(x: 0.5 + dir.x * 0.34,
                      y: 0.5 + dir.y * 0.34)
        bulbGlow.startPoint = start
        bulbGlow.endPoint = CGPoint(
            x: start.x + 0.42,
            y: start.y + 0.42)
        // No rim ring in any state (user
        // 2026-12-31).
        bulbGlow.borderWidth = 0
        let now = CACurrentMediaTime()
        if !bulbGlow.isHidden {
            bulbGlow.removeAnimation(
                forKey: "ripple")
            bulbGlow.removeAnimation(
                forKey: "bulbFade")
            bulbGlow.removeAnimation(forKey: "wave")
            let glowAnim = CAKeyframeAnimation(
                keyPath: "opacity")
            glowAnim.values = [0, strength,
                               strength, 0]
            glowAnim.keyTimes = [0, 0.12, 0.38, 1]
            glowAnim.duration = bp("waveDuration", 1)
            glowAnim.beginTime = now + delay
            glowAnim.fillMode = .backwards
            bulbGlow.add(glowAnim, forKey: "wave")
            bulbGlow.opacity = 0
        }
        // No scale ripple: an expanding
        // ring is not through-light.
        // Neighbour bulbs do not light: only
        // the pressed key's bulb layers flare.
        for layer in own
            ? bulbLayers + bulbDetailLayers
              + bulbCoreLayers
              .filter({ !$0.isHidden })
            : [] {
            layer.removeAnimation(forKey: "waveLit")
            let lit = CAKeyframeAnimation(
                keyPath: "opacity")
            let rest: Float = bulbLayers.contains {
                $0 === layer
            } ? Float(bp("opacity", 0.92))
              : Float(bp("detailOpacity", 0.85))
            let peak = min(
                1, rest + strength
                    * Float(bp("wavePeakGain", 1.4)))
            lit.values = [rest, peak, peak, rest]
            lit.keyTimes = [0, 0.12, 0.38, 1]
            lit.duration = bp("waveDuration", 1)
            lit.beginTime = now + delay
            lit.fillMode = .backwards
            layer.add(lit, forKey: "waveLit")
            layer.opacity = rest
        }
        // Own bulb body: dark glass -> lit
        // colour -> dark, same envelope.
        if own {
            for (slot, layer) in
                bulbLayers.enumerated()
            where !layer.isHidden
                && slot < bulbDarkColors.count {
                let dark = bulbDarkColors[slot]
                let litC = bulbLitColors[slot]
                for keyPath in ["fillColor",
                                "strokeColor"] {
                    let flare = CAKeyframeAnimation(
                        keyPath: keyPath)
                    flare.values = [dark, litC,
                                    litC, dark]
                    flare.keyTimes = [0, 0.12, 0.38, 1]
                    flare.duration = bp(
                        "waveDuration", 1)
                    flare.beginTime = now + delay
                    flare.fillMode = .backwards
                    layer.add(
                        flare,
                        forKey: "wave" + keyPath)
                }
            }
            // Core/filament: pale rest ->
            // hot lit colour -> pale.
            for (slot, layer) in
                bulbCoreLayers.enumerated()
            where !layer.isHidden
                && slot < bulbLitColors.count {
                let rest = UIColor(
                    white: 0.72, alpha: 0.9).cgColor
                let hot = bulbLitColors[slot]
                let flare = CAKeyframeAnimation(
                    keyPath: "strokeColor")
                flare.values = [rest, hot, hot, rest]
                flare.keyTimes = [0, 0.12, 0.38, 1]
                flare.duration = bp("waveDuration", 1)
                flare.beginTime = now + delay
                flare.fillMode = .backwards
                layer.add(flare, forKey: "waveCore")
            }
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
    // Same LCG as the 3D scene math.
    private typealias RNG = ChristmasMath.RNG

    static func apply(
        to decor: CAShapeLayer,
        shade: CAShapeLayer, grains: CAShapeLayer,
        elements: [CAShapeLayer],
        frost: CAShapeLayer,
        bulbs: [CAShapeLayer],
        details: [CAShapeLayer],
        cores: [CAShapeLayer], title: String,
        shards: [CAShapeLayer],
        glow: CAGradientLayer,
        bounds: CGRect, seed: UInt64,
        chromeHidden: Bool,
        suppressSnowGlow: Bool = false,
        hasSnow: inout Bool,
        bulbDark: inout [CGColor],
        bulbLit: inout [CGColor]
    ) {
        bulbDark = []
        bulbLit = []
        hasSnow = false
        decor.isHidden = true
        shade.isHidden = true
        grains.isHidden = true
        elements.forEach { $0.isHidden = true }
        frost.isHidden = true
        bulbs.forEach { $0.isHidden = true }
        details.forEach { $0.isHidden = true }
        cores.forEach { $0.isHidden = true }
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
        // 3D scene up: real shard layer
        // replaces drawn cracks (user
        // 2027-01-01); 2D frost is fallback
        // only when 3D is unavailable.
        // Decor "frost" params win; without
        // it the pack-level frostDensity and
        // the snow element's mode gate apply
        // (pre-frost packs render unchanged).
        let frostDecor = KeyStyle.decor("frost")
        let frostShows = frostDecor?.showsIn(
                dark: dark, defaultMode: 0)
            ?? (KeyStyle.decor("snow")?.showsIn(
                dark: dark, defaultMode: 0) ?? false)
        if !suppressSnowGlow, frostShows {
            var frostRng = RNG(
                state: seed ^ 0xF2057C4AC15EED)
            let density = frostDecor?.param(
                    "density",
                    Double(KeyStyle.param(
                        "frostDensity", 0.15)))
                ?? Double(KeyStyle.param(
                    "frostDensity", 0.15))
            if frostRng.next() < density {
                frost.path = frostPath(
                    bounds: bounds, rng: &frostRng)
                frost.fillColor = UIColor.clear.cgColor
                let alpha = CGFloat(
                    frostDecor?.param("alpha", 0.78)
                        ?? 0.78)
                if let hex = frostDecor?.colors?.first,
                   let (r, g, b, a) =
                       ThemePack.rgb(hex) {
                    frost.strokeColor = UIColor(
                        red: r, green: g, blue: b,
                        alpha: a * alpha).cgColor
                } else {
                    frost.strokeColor = UIColor(
                        red: 0.82, green: 0.92,
                        blue: 1, alpha: alpha).cgColor
                }
                frost.lineWidth = CGFloat(
                    frostDecor?.param(
                        "lineWidth", 0.8) ?? 0.8)
                frost.lineCap = .round
                frost.isHidden = false
            }
        }
        // Density roll first (same stream as
        // the 3D snowMounds roll), recorded
        // even when 3D suppresses the 2D pile
        // so bare keys know to bounce motifs
        // instead of shattering.
        let snowRoll = rng.next()
        if let snow = KeyStyle.decor("snow"),
           snow.showsIn(dark: dark, defaultMode: 0) {
            hasSnow = snowRoll
                < snow.param("density", 0.62)
        }
        if !suppressSnowGlow, hasSnow,
           let snow = KeyStyle.decor("snow") {
            let pile = snowPaths(
                bounds: bounds, rng: &rng,
                thickness: CGFloat(
                    snow.param("thickness", 6)))
            // Pure white whatever the pack
            // tint: grey snow read as lumps
            // on device (user 2026-12-31).
            let snowColor = UIColor.white
            // Side/contact shade: very pale
            // blue under the white pile, volume
            // cue only, never grey.
            shade.path = pile.shade
            shade.fillColor = UIColor(
                red: 0.82, green: 0.90, blue: 1,
                alpha: CGFloat(snow.param(
                    "shadeAlpha", 0.38))).cgColor
            shade.strokeColor = UIColor.clear.cgColor
            shade.isHidden = pile.shade == nil
            decor.path = pile.main
            decor.fillColor = snowColor.cgColor
            decor.strokeColor = UIColor.clear.cgColor
            decor.isHidden = pile.main == nil
            grains.path = pile.grains
            grains.fillColor = snowColor.cgColor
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
                shard.fillColor = snowColor.cgColor
                shard.strokeColor = UIColor(
                    red: 0.88, green: 0.93, blue: 1,
                    alpha: CGFloat(snow.param(
                        "shardAlpha", 0.6))).cgColor
                shard.lineWidth = CGFloat(
                    snow.param("shardLineWidth", 0.6))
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
           element.showsIn(dark: dark, defaultMode: 2),
           rng.next() < element.param("density", 0.95)
               * (dark
                   ? element.param(
                       "nightDensityRatio",
                       Double(KeyStyle.param(
                           "nightDensityRatio",
                           0.725)))
                   : 1) {
            // Random Christmas motifs, seeded
            // kind/spot/size/tilt, soft and
            // clear of glyph centre/bulb corner.
            // Night halved (user 2026-12-31:
            // too busy, bulbs kept, day as-is):
            // 0.725 = 1.45/2 (old mean per
            // decorated key), count capped at
            // 1 below; day factor 1 unchanged.
            // Decor "motif" params win; old
            // packs carry them on "leaves".
            let motifDecor = KeyStyle.decor("motif")
            let motifs = (motifDecor?.showsIn(
                    dark: dark, defaultMode: 2) ?? true)
                ? christmasMotifs(
                    bounds: bounds, rng: &rng,
                    size: CGFloat(
                        motifDecor?.param(
                            "size",
                            element.param("size", 11))
                        ?? element.param("size", 11)),
                    dark: dark,
                    decor: motifDecor ?? element)
                : []
            for (layer, motif) in
                zip(elements, motifs) {
                layer.path = motif.path
                layer.fillColor = motif.fill
                layer.strokeColor = motif.stroke
                layer.lineWidth = motif.lineWidth
                layer.isHidden = false
            }
        }
        // Bulb body/socket/core always 2D
        // above glass; suppress only hides
        // the 2D glow (3D halo/glow under
        // glass owns the light then).
        if let element = KeyStyle.decor("bulb"),
           element.showsIn(dark: dark, defaultMode: 1) {
            // Per-key random hue over the full
            // colour wheel (user 2026-12-31), not
            // a fixed palette rotation. A separate
            // seeded stream keeps the colour stable
            // across redraws and independent of how
            // much randomness snow/leaves consumed.
            let bulbCount = ChristmasMath
                .bulbCount(title: title)
            for slot in 0..<bulbCount {
            let bulb = bulbs[slot]
            let detail = details[slot]
            let core = cores[slot]
            let hsb = ChristmasMath.bulbHSB(
                seed: seed, slot: slot)
            let bulbColor = UIColor(
                hue: CGFloat(hsb.hue),
                saturation: CGFloat(hsb.saturation),
                brightness: CGFloat(hsb.brightness),
                alpha: 1)
            let cx = CGFloat(ChristmasMath
                .bulbCenterX(
                    minX: Double(bounds.minX),
                    width: Double(bounds.width),
                    count: bulbCount, slot: slot))
            let cy = CGFloat(
                element.param("centerY", 12))
            // ~8pt glass bulb (user
            // 2026-12-31: too small, dark dot,
            // no bulb shape): round body with
            // a narrow neck into the socket,
            // dark tinted glass at rest --
            // unlit, but the silhouette plus
            // socket/filament read as a bulb.
            // Press flares fill to lit colour
            // (wave()).
            var br: CGFloat = 0, bg: CGFloat = 0
            var bb: CGFloat = 0, ba: CGFloat = 0
            bulbColor.getRed(
                &br, green: &bg, blue: &bb,
                alpha: &ba)
            let dg = ChristmasMath.darkGlass(
                Double(br), Double(bg), Double(bb))
            let darkGlass = UIColor(
                red: CGFloat(dg.r),
                green: CGFloat(dg.g),
                blue: CGFloat(dg.b), alpha: 1)
            bulbDark.append(darkGlass.cgColor)
            bulbLit.append(bulbColor.cgColor)
            let body = UIBezierPath()
            body.move(to: CGPoint(x: cx - 2, y: cy - 4.6))
            body.addCurve(
                to: CGPoint(x: cx, y: cy + 4.4),
                controlPoint1: CGPoint(
                    x: cx - 4.4, y: cy - 1.2),
                controlPoint2: CGPoint(
                    x: cx - 4.0, y: cy + 3.2))
            body.addCurve(
                to: CGPoint(x: cx + 2, y: cy - 4.6),
                controlPoint1: CGPoint(
                    x: cx + 4.0, y: cy + 3.2),
                controlPoint2: CGPoint(
                    x: cx + 4.4, y: cy - 1.2))
            body.close()
            bulb.path = body.cgPath
            bulb.fillColor = darkGlass.cgColor
            bulb.strokeColor = darkGlass
                .withAlphaComponent(CGFloat(
                    element.param(
                        "strokeAlpha", 0.9))).cgColor
            bulb.lineWidth = CGFloat(
                element.param("lineWidth", 1))
            bulb.opacity = Float(
                element.param("opacity", 0.92))
            bulb.isHidden = false
            // Detail: hanging wire, ribbed
            // socket, filament silhouette.
            let det = UIBezierPath()
            det.move(to: CGPoint(x: cx, y: 0))
            det.addLine(to: CGPoint(x: cx, y: cy - 8.2))
            det.append(UIBezierPath(
                roundedRect: CGRect(
                    x: cx - 2.6, y: cy - 8.2,
                    width: 5.2, height: 3.8),
                cornerRadius: 1))
            det.move(to: CGPoint(
                x: cx - 2.6, y: cy - 6.4))
            det.addLine(to: CGPoint(
                x: cx + 2.6, y: cy - 6.4))
            detail.path = det.cgPath
            // Filament/core its own layer so
            // press can heat it without
            // tinting the socket.
            let fil = UIBezierPath()
            fil.move(to: CGPoint(
                x: cx - 1.3, y: cy - 4.2))
            fil.addLine(to: CGPoint(
                x: cx - 0.7, y: cy + 0.8))
            fil.addLine(to: CGPoint(
                x: cx + 0.7, y: cy + 0.8))
            fil.addLine(to: CGPoint(
                x: cx + 1.3, y: cy - 4.2))
            core.path = fil.cgPath
            core.fillColor = UIColor.clear.cgColor
            core.strokeColor = UIColor(
                white: 0.72,
                alpha: CGFloat(element.param(
                    "coreStrokeAlpha", 0.9))).cgColor
            core.lineWidth = CGFloat(
                element.param("coreLineWidth", 1.1))
            core.lineCap = .round
            core.lineJoin = .round
            core.opacity = Float(
                element.param("coreOpacity", 0.9))
            core.isHidden = false
            detail.fillColor = UIColor(
                white: 0.38, alpha: 1).cgColor
            detail.strokeColor = UIColor(
                white: 0.32, alpha: 1).cgColor
            detail.lineWidth = CGFloat(
                element.param("detailLineWidth", 1))
            detail.opacity = Float(
                element.param("detailOpacity", 0.85))
            detail.isHidden = false
            if suppressSnowGlow
                || slot != bulbCount / 2 { continue }

            // Halo covering most of the cap
            // (user 2026-12-30), fading to
            // clear at the edges -- bright
            // ring of light, not a flat fill.
            glow.colors = [
                UIColor.white.withAlphaComponent(
                    CGFloat(element.param(
                        "glowWhiteAlpha", 0.88)))
                    .cgColor,
                bulbColor.withAlphaComponent(
                    CGFloat(element.param(
                        "glowColorAlpha", 0.26)))
                    .cgColor,
                bulbColor.withAlphaComponent(0)
                    .cgColor,
            ]
            glow.locations = [
                NSNumber(value: 0),
                NSNumber(value: element.param(
                    "glowMidLocation", 0.28)),
                NSNumber(value: 1)]
            glow.startPoint = CGPoint(
                x: cx / bounds.width,
                y: cy / bounds.height)
            let glowReach = CGFloat(
                element.param("glowReach", 0.55))
            glow.endPoint = CGPoint(
                x: cx / bounds.width - glowReach,
                y: cy / bounds.height + glowReach)
            glow.anchorPoint = CGPoint(
                x: cx / bounds.width,
                y: cy / bounds.height)
            glow.position = CGPoint(x: cx, y: cy)
            glow.bounds = bounds
            glow.opacity = 0
            glow.isHidden = false
            }
        }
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
        // Pile sits ON the cap face with
        // 8-12pt of thickness (user
        // 2026-12-31: flat cloud sticker on
        // the top edge), not a crest strip.
        let baseline: CGFloat = 7
        let spanW = bounds.width
            * CGFloat(rng.range(0.85, 0.95))
        let lo = bounds.minX + CGFloat(
            rng.range(0, Double(
                max(0, bounds.width - spanW))))
        let hi = lo + spanW
        let maxH = min(
            max(CGFloat(rng.range(4, 7))
                * min(max(scale, 0.85), 1.1), 4),
            7)
        let peakCount = 4 + Int(rng.next() * 3)
        var peaks: [(x: CGFloat, h: CGFloat)] = []
        for _ in 0..<peakCount {
            peaks.append((
                x: lo + spanW * CGFloat(
                    rng.range(0.12, 0.88)),
                h: CGFloat(rng.range(0.55, 1))))
        }
        let samples = 24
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
            // Wet highlight down the drip
            // (2D approximation of the 3D
            // wet-snow specular, 2026-12-31).
            grains.append(UIBezierPath(ovalIn:
                CGRect(
                    x: cx - w * 0.22,
                    y: baseline + len * 0.18,
                    width: w * 0.28,
                    height: len * 0.55)))
        }
        return (shade.cgPath, main.cgPath,
                grains.cgPath)
    }
    /// One soft Christmas motif piece: a path
    /// plus its own translucent fill/stroke.
    private struct Motif {
        let path: CGPath
        let fill: CGColor
        let stroke: CGColor
        let lineWidth: CGFloat
    }

    /// Random Christmas elements scattered on
    /// the key face (user 2026-12-31): snow-
    /// flake, candy cane, bell, star, ginger-
    /// bread, bauble, and only occasionally a
    /// small soft tree. One or two motifs per
    /// key at seeded edge/corner spots --
    /// never the glyph centre, never the
    /// top-right bulb corner -- sized/tilted
    /// per key, translucent so they sit inside
    /// the glass instead of sticker-hard.
    private static func christmasMotifs(
        bounds: CGRect, rng: inout RNG,
        size: CGFloat, dark: Bool,
        decor: ThemeDecor
    ) -> [Motif] {
        // Day motifs sit under the snow
        // sheet on a pale cap: stronger
        // alpha so they still show (user
        // 2026-12-31: day keys also carry
        // Christmas elements, snow stays).
        let alpha = CGFloat(dark
            ? decor.param("alphaNight", 0.62)
            : decor.param("alphaDay", 0.78))
        func col(_ r: CGFloat, _ g: CGFloat,
                 _ b: CGFloat,
                 _ a: CGFloat = 1) -> CGColor {
            UIColor(red: r, green: g, blue: b,
                    alpha: a * alpha).cgColor
        }
        let clear = UIColor.clear.cgColor
        // Edge spots away from centre glyph
        // and the bulb at top-right.
        let spots: [(CGFloat, CGFloat)] = [
            (0.18, 0.34), (0.16, 0.72),
            (0.5, 0.84), (0.84, 0.74),
            (0.2, 0.5), (0.82, 0.46),
        ]
        var order = Array(spots.indices)
        for i in order.indices {
            let j = i + Int(rng.next()
                * Double(order.count - i))
            order.swapAt(i, min(j, order.count - 1))
        }
        var motifs: [Motif] = []
        let count = rng.next()
            < decor.param("twoMotifChance", 0.45)
            && !dark ? 2 : 1
        let jitter = decor.param("spotJitter", 2)
        let tiltRange = decor.param("tiltRange", 0.35)
        for n in 0..<count {
            let spot = spots[order[n]]
            let cx = bounds.minX + bounds.width
                * spot.0 + CGFloat(
                    rng.range(-jitter, jitter))
            let cy = bounds.minY + bounds.height
                * spot.1 + CGFloat(
                    rng.range(-jitter, jitter))
            let s = size * CGFloat(rng.range(
                decor.param("sizeMinRatio", 0.75),
                decor.param("sizeMaxRatio", 1.25)))
            let tilt = CGFloat(
                rng.range(-tiltRange, tiltRange))
            func pt(_ x: CGFloat,
                    _ y: CGFloat) -> CGPoint {
                CGPoint(
                    x: cx + (x * cos(tilt)
                        - y * sin(tilt)) * s / 11,
                    y: cy + (x * sin(tilt)
                        + y * cos(tilt)) * s / 11)
            }
            // Weighted kind: tree is rare.
            // Night: no snowflake motif
            // (user 2027-01-01); its weight
            // spreads over the rest (weights
            // renormalise), day mapping
            // unchanged at the defaults
            // (cumulative 0.20/0.38/0.54/0.70/
            // 0.84/0.95/1).
            var weights = [
                decor.param("weightSnowflake", 0.20),
                decor.param("weightCandy", 0.18),
                decor.param("weightBell", 0.16),
                decor.param("weightStar", 0.16),
                decor.param("weightGingerbread", 0.14),
                decor.param("weightBauble", 0.11),
                decor.param("weightTree", 0.05),
            ]
            if dark { weights[0] = 0 }
            let total = max(weights.reduce(0, +), 0.0001)
            var roll = rng.next() * total
            var kind = weights.count - 1
            for (i, w) in weights.enumerated() {
                if roll < w { kind = i; break }
                roll -= w
            }
            switch kind {
            case 0: // Snowflake: six soft arms.
                let path = UIBezierPath()
                for arm in 0..<6 {
                    let a = Double(arm) * .pi / 3
                    let dx = CGFloat(cos(a)) * 5
                    let dy = CGFloat(sin(a)) * 5
                    path.move(to: pt(0, 0))
                    path.addLine(to: pt(dx, dy))
                    for side in [-0.6, 0.6] {
                        let ba = a + side
                        path.move(to: pt(
                            dx * 0.62, dy * 0.62))
                        path.addLine(to: pt(
                            dx * 0.62 + CGFloat(
                                cos(ba)) * 2.2,
                            dy * 0.62 + CGFloat(
                                sin(ba)) * 2.2))
                    }
                }
                motifs.append(Motif(
                    path: path.cgPath, fill: clear,
                    stroke: dark
                        ? col(0.75, 0.88, 1)
                        : col(0.35, 0.55, 0.85),
                    lineWidth: 1.3))
            case 1: // Candy cane: white body,
                // red diagonal stripes.
                let cane = UIBezierPath()
                cane.move(to: pt(-2.5, 5.5))
                cane.addLine(to: pt(-2.5, -1))
                cane.addQuadCurve(
                    to: pt(2.5, -1),
                    controlPoint: pt(-2.5, -6))
                cane.addQuadCurve(
                    to: pt(2.5, 1.5),
                    controlPoint: pt(2.5, -3.5))
                motifs.append(Motif(
                    path: cane.cgPath, fill: clear,
                    stroke: col(1, 1, 1),
                    lineWidth: 3.4))
                let stripes = UIBezierPath()
                for y: CGFloat in [-4.2, -1.2, 1.8, 4.6] {
                    stripes.move(to: pt(-3.6, y))
                    stripes.addLine(to: pt(-1.4, y - 1.6))
                }
                stripes.move(to: pt(1.2, -4.6))
                stripes.addLine(to: pt(3.4, -3.2))
                motifs.append(Motif(
                    path: stripes.cgPath, fill: clear,
                    stroke: col(0.85, 0.2, 0.24),
                    lineWidth: 1.7))
            case 2: // Bell: gold dome + clapper.
                let bell = UIBezierPath()
                bell.move(to: pt(-4, 3.6))
                bell.addQuadCurve(
                    to: pt(0, -4.6),
                    controlPoint: pt(-4.2, -2))
                bell.addQuadCurve(
                    to: pt(4, 3.6),
                    controlPoint: pt(4.2, -2))
                bell.addQuadCurve(
                    to: pt(-4, 3.6),
                    controlPoint: pt(0, 5.2))
                bell.close()
                motifs.append(Motif(
                    path: bell.cgPath,
                    fill: col(0.95, 0.72, 0.25),
                    stroke: clear, lineWidth: 0))
                let dot = UIBezierPath(ovalIn:
                    CGRect(x: pt(0, 5.4).x - 1.4,
                           y: pt(0, 5.4).y - 1.4,
                           width: 2.8, height: 2.8))
                motifs.append(Motif(
                    path: dot.cgPath,
                    fill: col(0.85, 0.55, 0.15),
                    stroke: clear, lineWidth: 0))
            case 3: // Star: rounded five points.
                let star = UIBezierPath()
                for i in 0..<10 {
                    let a = -Double.pi / 2
                        + Double(i) * .pi / 5
                    let r: CGFloat = i % 2 == 0
                        ? 5.6 : 2.5
                    let p = pt(CGFloat(cos(a)) * r,
                               CGFloat(sin(a)) * r)
                    if i == 0 { star.move(to: p) }
                    else {
                        star.addQuadCurve(
                            to: p,
                            controlPoint: pt(
                                CGFloat(cos(a - 0.31))
                                    * r * 0.92,
                                CGFloat(sin(a - 0.31))
                                    * r * 0.92))
                    }
                }
                star.close()
                motifs.append(Motif(
                    path: star.cgPath,
                    fill: col(0.97, 0.78, 0.28),
                    stroke: clear, lineWidth: 0))
            case 4: // Gingerbread figure.
                let body = UIBezierPath()
                body.append(UIBezierPath(ovalIn:
                    CGRect(x: pt(0, -3.6).x - 2.6,
                           y: pt(0, -3.6).y - 2.6,
                           width: 5.2, height: 5.2)))
                body.move(to: pt(-4.6, -0.6))
                body.addLine(to: pt(4.6, -0.6))
                body.move(to: pt(0, -1.2))
                body.addLine(to: pt(0, 2.6))
                body.move(to: pt(0, 2.6))
                body.addLine(to: pt(-3, 5.8))
                body.move(to: pt(0, 2.6))
                body.addLine(to: pt(3, 5.8))
                motifs.append(Motif(
                    path: body.cgPath,
                    fill: col(0.62, 0.4, 0.24),
                    stroke: col(0.62, 0.4, 0.24),
                    lineWidth: 3))
                let icing = UIBezierPath()
                for y: CGFloat in [-0.2, 1.2] {
                    icing.append(UIBezierPath(
                        ovalIn: CGRect(
                            x: pt(0, y).x - 0.7,
                            y: pt(0, y).y - 0.7,
                            width: 1.4, height: 1.4)))
                }
                motifs.append(Motif(
                    path: icing.cgPath,
                    fill: col(1, 1, 1),
                    stroke: clear, lineWidth: 0))
            case 5: // Bauble: coloured ball,
                // cap and highlight.
                let hues: [(CGFloat, CGFloat,
                            CGFloat)] = [
                    (0.85, 0.25, 0.3),
                    (0.3, 0.55, 0.9),
                    (0.35, 0.75, 0.45),
                    (0.7, 0.4, 0.85),
                ]
                let c = hues[Int(rng.next() * 4) % 4]
                let ball = UIBezierPath(ovalIn:
                    CGRect(x: pt(0, 1).x - 4.6,
                           y: pt(0, 1).y - 4.6,
                           width: 9.2, height: 9.2))
                motifs.append(Motif(
                    path: ball.cgPath,
                    fill: col(c.0, c.1, c.2),
                    stroke: clear, lineWidth: 0))
                let cap = UIBezierPath(
                    roundedRect: CGRect(
                        x: pt(0, -4.4).x - 1.8,
                        y: pt(0, -4.4).y - 1.4,
                        width: 3.6, height: 2.8),
                    cornerRadius: 0.8)
                cap.move(to: pt(0, -5.8))
                cap.addLine(to: pt(0, -7.4))
                motifs.append(Motif(
                    path: cap.cgPath,
                    fill: col(0.95, 0.75, 0.3),
                    stroke: col(0.95, 0.75, 0.3),
                    lineWidth: 1.2))
                let shine = UIBezierPath(ovalIn:
                    CGRect(x: pt(-1.8, -0.6).x - 1.2,
                           y: pt(-1.8, -0.6).y - 1.8,
                           width: 2.4, height: 3.6))
                motifs.append(Motif(
                    path: shine.cgPath,
                    fill: col(1, 1, 1, 0.75),
                    stroke: clear, lineWidth: 0))
            default: // Small soft tree, rare:
                // rounded tiers, no hard edges.
                let tree = UIBezierPath()
                for (w, y) in [(9.0, 2.6),
                               (7.0, -0.6),
                               (4.6, -3.6)] {
                    tree.move(to: pt(0, y - 3.4))
                    tree.addQuadCurve(
                        to: pt(CGFloat(w / 2), y + 1.6),
                        controlPoint: pt(
                            CGFloat(w / 3), y - 0.6))
                    tree.addQuadCurve(
                        to: pt(CGFloat(-w / 2), y + 1.6),
                        controlPoint: pt(0, y + 2.8))
                    tree.addQuadCurve(
                        to: pt(0, y - 3.4),
                        controlPoint: pt(
                            CGFloat(-w / 3), y - 0.6))
                    tree.close()
                }
                motifs.append(Motif(
                    path: tree.cgPath,
                    fill: col(0.25, 0.58, 0.36),
                    stroke: clear, lineWidth: 0))
                let trunk = UIBezierPath(
                    roundedRect: CGRect(
                        x: pt(0, 5).x - 1.2,
                        y: pt(0, 5).y - 1.4,
                        width: 2.4, height: 2.8),
                    cornerRadius: 0.7)
                motifs.append(Motif(
                    path: trunk.cgPath,
                    fill: col(0.5, 0.34, 0.22),
                    stroke: clear, lineWidth: 0))
            }
        }
        return motifs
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
                // Long stick centred (user
                // 2026-12-31: cane sat right):
                // hook reaches left from x=15.
                let cane = UIBezierPath()
                cane.addArc(
                    withCenter: CGPoint(
                        x: 10, y: 10),
                    radius: 5, startAngle: .pi,
                    endAngle: 0, clockwise: true)
                cane.addLine(to: CGPoint(
                    x: 15, y: 26))
                cane.lineWidth = 5.5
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
