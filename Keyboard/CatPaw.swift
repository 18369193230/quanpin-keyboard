import UIKit

/// Cat styles for the paw-pat decoration. Layered
/// artwork is user-supplied (five cats, 16 files):
/// cat-<style>-body.png, arm-<style>.png and
/// cat-<style>-head.png stacked in that order, body
/// and head the same size and aligned top-left.
/// pivots.json gives the shoulder points in cat-image
/// coordinates and the arm's own pivot (64, 110);
/// aligning the arm pivot on a shoulder and rotating
/// around it is the pat motion. The arm is split at
/// the sock line: the solid shaft stretches along its
/// length while the sock/paw tip keeps its shape, so
/// the paw actually reaches the pressed key (user
/// 2026-12-15: +-30 degrees only reached the center
/// keys) and rest legs stay short instead of dangling
/// 41pt over the top row. Bundled copies are downscaled to
/// 192px wide (display 48pt) for memory; all geometry
/// below is in fractions of the original 712x739
/// layer / 128x724 arm, so it is resolution-free.
/// Pupils are code layers over the painted irises so
/// the gaze can follow the pressed key.
enum CatPawStyle: String, CaseIterable {
    case orange
    case black
    case white
    case calico
    case gray
    /// Selection policy, not artwork: resolved to a
    /// concrete style in start() on every keyboard
    /// appear (user 2026-12-16).
    case random

    var title: String {
        switch self {
        case .orange: return "橘猫"
        case .black: return "黑猫"
        case .white: return "白猫"
        case .calico: return "三花"
        case .gray: return "灰猫"
        case .random: return "随机"
        }
    }

    static var saved: CatPawStyle {
        CatPawStyle(rawValue: Settings.catPawStyle) ?? .orange
    }

    /// Concrete styles random resolves among.
    static var concrete: [CatPawStyle] {
        allCases.filter { $0 != .random }
    }
}

/// What the cat does on a press (user 2026-12-21):
/// pat = reach out and pat the pressed key (the
/// original behaviour, default); sign = both arms
/// raise overhead holding a big board that shows
/// the pressed key's face title (user 2026-12-21:
/// two paws, big board, over the head -- the
/// one-paw beside-the-head version was too small).
/// Both ride the same arm swing/length/head-tilt/
/// gaze machinery -- sign only retargets both paw
/// tips from the key center to the board grips and
/// adds the sign layer itself.
enum CatPawMode: String {
    case pat
    case sign

    static var saved: CatPawMode {
        CatPawMode(rawValue: Settings.catPawMode) ?? .pat
    }
}

/// One cat perched on the keyboard's top edge, both
/// short front legs resting on the top row. Every key
/// press swings the nearer arm around its shoulder
/// toward that key (pink flash under it), the head
/// tilts around the neck toward the key, then both
/// settle back. Pure decoration: never intercepts
/// touches, never blocks typing.
///
/// Memory-first (user rule: fun feature, must not
/// bloat memory): three small bundled images (body,
/// head, one arm shown by two layers), reused
/// animation objects, no display link, no per-press
/// allocation beyond the restore work item. stop()
/// releases the images, every layer and the clips.
///
/// Perch (user 2026-12-16): above the G key, body
/// bottom flush with G's top edge, head overlapping
/// the top row, rest paws reaching down onto G.
/// Pressing a key above the cat (top row) turns it
/// around -- back artwork (back-cats.zip, same
/// 712x739 geometry/shoulders, styles 1-5 =
/// orange/black/white/calico/gray) swapped in at
/// the midpoint of a 0.16s horizontal squash, arms
/// dropped behind the body layer and clipped at
/// the body-bottom line (back view: the arms are
/// on the far side; rest paws hang below the body
/// silhouette onto G, where no body occludes them,
/// so layer order alone still showed both white
/// paws under the turned cat -- user 2026-12-17:
/// turned around, the paws must not be visible at
/// all). The pat paw reaching the top row crosses
/// the clip line and shows above it, emerging from
/// behind the body; front-facing the clip is off
/// and rest/pat paws show as before. Second/
/// third/bottom row presses turn it back to front.
/// Idle: 1.2s after the last press the cat sinks
/// behind G behind a FIXED clip line exactly at
/// G's top edge, ears peeking over G; the clip
/// height must NOT animate (shrinking it made the
/// body vanish in one jump, user video). Arms fade
/// with the sink. The next press wakes it and the
/// pat proceeds in the same beat.
final class CatPawView: UIView {
    private(set) var style: CatPawStyle = .orange
    private(set) var mode: CatPawMode = .pat
    private var hasStarted = false
    private var isRunning = false
    private var builtWidth: CGFloat = 0
    private var builtHeight: CGFloat = 0

    /// Stack, bottom to top: key flash, body (clipped),
    /// both arms, head + pupils (clipped) front-facing;
    /// back-facing the arms restack below the body
    /// (far side, occluded). Body and
    /// head need separate clips because the arms draw
    /// between them yet hang below the duck clip line
    /// over the top row; the arm container is unclipped
    /// and fades out while ducked. All three sink/rise
    /// together, so the layers never separate.
    private let highlightLayer = CAShapeLayer()
    // Internal (not private) so tests can assert the
    // arm/body/head stack order per facing.
    let bodyClipView = UIView()
    private let bodySinkLayer = CALayer()
    private let bodyFlipLayer = CALayer()
    private let bodyLayer = CALayer()
    let armContainer = CALayer()
    /// Back-facing arm clip: opaque rect above the
    /// body-bottom line (secondRowTop), installed as
    /// armContainer's mask only while displayedBack.
    /// Internal so tests can assert the clip state
    /// per facing.
    let armBackClipLayer = CALayer()
    private let armFlipLayer = CALayer()
    /// Per arm: a container at the shoulder (rotation),
    /// a shaft layer (length scale) and a paw-tip layer
    /// (position along the arm, shape never stretches).
    // Internal so tests can assert both arms swing
    // in sign mode.
    let armContainers = [CALayer(), CALayer()]
    private let shaftLayers = [CALayer(), CALayer()]
    private let pawLayers = [CALayer(), CALayer()]
    let headClipView = UIView()
    private let headSinkLayer = CALayer()
    private let headFlipLayer = CALayer()
    private let headLayer = CALayer()
    /// Santa hat (theme decor catHat), drawn in
    /// head-layer coordinates so head tilt/sink/
    /// flip carry it with the cat.
    private let hatLayer = CAShapeLayer()
    private let hatTrimLayer = CAShapeLayer()
    /// Cached catHat visibility: layoutHat runs on
    /// every layout, ThemeStore.load reads+decodes
    /// the pack file -- only re-read when the
    /// selected theme id changes.
    private var hatThemeID: String?
    private var hatVisible = false
    /// Pupils + highlights on tiny layers inside the
    /// head layer, so the head tilt carries them; a
    /// pat translates the group toward the pressed
    /// key -- the cat watches your finger.
    private let pupilGroup = CALayer()
    private let pupilLayer = CAShapeLayer()
    private let highlightDotLayer = CAShapeLayer()
    /// Sign mode's board: one rounded layer + one
    /// text layer, resident while running, only the
    /// string changes per press. It sits topmost in
    /// the view layer, outside armContainer: sign
    /// mode restacks the arms in FRONT of the head
    /// (user 2026-12-21: raised arms must cross in
    /// front of the face, not hide behind the body),
    /// and the board stays fully visible above them.
    /// Outside every rotating/flipping container, so
    /// it stays upright and readable. No sink
    /// needed: the board fades out with the raise
    /// (0.3s), long before the 1.2s idle duck.
    /// Internal so tests can assert text/cleanup.
    let signLayer = CALayer()
    let signTextLayer = CATextLayer()

    /// Swing-out/hold/settle animations per arm
    /// (rotation, shaft scale, paw position, paw
    /// scale), preallocated like the return sets:
    /// pat swings one arm, sign swings both at once
    /// with mirrored values, so each arm needs its
    /// own objects -- one shared set cannot carry
    /// two value lists.
    private let armSwingAnimations: [[CAKeyframeAnimation]] = [
        [CAKeyframeAnimation(keyPath: "transform.rotation.z"),
         CAKeyframeAnimation(keyPath: "transform.scale.y"),
         CAKeyframeAnimation(keyPath: "position.y"),
         CAKeyframeAnimation(keyPath: "transform.scale.y")],
        [CAKeyframeAnimation(keyPath: "transform.rotation.z"),
         CAKeyframeAnimation(keyPath: "transform.scale.y"),
         CAKeyframeAnimation(keyPath: "position.y"),
         CAKeyframeAnimation(keyPath: "transform.scale.y")],
    ]
    /// Return-to-rest animations per arm (rotation,
    /// shaft scale, paw position, paw scale), preallocated
    /// so interrupting the other arm allocates nothing.
    private let armReturnAnimations: [[CABasicAnimation]] = [
        [CABasicAnimation(keyPath: "transform.rotation.z"),
         CABasicAnimation(keyPath: "transform.scale.y"),
         CABasicAnimation(keyPath: "position.y"),
         CABasicAnimation(keyPath: "transform.scale.y")],
        [CABasicAnimation(keyPath: "transform.rotation.z"),
         CABasicAnimation(keyPath: "transform.scale.y"),
         CABasicAnimation(keyPath: "position.y"),
         CABasicAnimation(keyPath: "transform.scale.y")],
    ]
    private let headAngleAnimation = CAKeyframeAnimation(
        keyPath: "transform.rotation.z")
    private let flashAnimation = CAKeyframeAnimation(
        keyPath: "opacity")
    private let gazeAnimation = CABasicAnimation(
        keyPath: "transform")
    private let fadeAnimation = CABasicAnimation(
        keyPath: "opacity")
    /// Sign raise/hold/lower, same keyTimes and
    /// duration as the arm pat so board and paw
    /// move in one beat.
    private let signPositionAnimation =
        CAKeyframeAnimation(keyPath: "position")
    private let signFadeAnimation =
        CAKeyframeAnimation(keyPath: "opacity")

    // Internal read so tests can assert gaze
    // direction per mode (pat: at the key, sign: up).
    private(set) var gazeOffset: CGPoint = .zero
    private var restoreWork: DispatchWorkItem?
    private var idleWork: DispatchWorkItem?
    private var isDucked = false
    /// Current duck sink offset (0 = up, duckSink =
    /// ducked). Tracked separately from isDucked so a
    /// desynced state (layout/stop/start interleavings)
    /// still heals on the next pat instead of leaving
    /// the cat sunk with faded arms (user 2026-12-15:
    /// cat would not retract, hands would not reach).
    private var sinkOffset: CGFloat = 0
    private var patGeneration = 0
    /// Facing: target (last press row) vs displayed
    /// (artwork currently in the layers); they differ
    /// only during the 0.16s turn squash.
    private var facingBack = false
    private var displayedBack = false
    private var flipWork: DispatchWorkItem?
    /// Front artwork loaded at start; back artwork
    /// lazily on the first top-row press, both held
    /// while running (3 small images each) and
    /// released in stop() -- no per-turn reload.
    private var frontImages: (body: CGImage?,
                              head: CGImage?,
                              arm: CGImage?)?
    private var backImages: (body: CGImage?,
                             head: CGImage?,
                             arm: CGImage?)?

    // Geometry, fractions of the supplied artwork:
    // cat layer 712x739 displayed 48pt wide; body
    // artwork alpha spans y 153-198 of the bundled
    // 192x199 crop (all five styles, front and
    // back), and the layer is placed so that body
    // bottom lands exactly on G's top edge (user
    // 2026-12-16: it sat 10.3pt too low, body over
    // the G key face); shoulders at (253, 642) /
    // (459, 642), i.e. 6.3pt above G's top edge;
    // neck pivot (356, 640) just under the collar; arm
    // 128x724, pivot (64, 110), sock line at y=520.
    // Only the below-pivot part is drawn (contentsRect
    // crops the top segment), so at wide swing angles
    // nothing pokes out the far side of the head; the
    // flat root stays buried under the head/collar.
    /// Perch anchor: the G key center (user
    /// 2026-12-16, moved from O/P). Second row: 6pt
    /// margins, 18pt spacers, nine equal keys, 5pt
    /// spacing; G is the fifth key, near screen
    /// center at any width. Rows: 54pt top bar, then
    /// four equal rows (4pt top / 6pt bottom margins,
    /// 10pt spacing), so the second row's top edge
    /// (G's top edge, the body-bottom line) derives
    /// from the keyboard height.
    private var centerX: CGFloat {
        let keyW = (bounds.width - 98) / 9
        return 29 + 4 * (keyW + 5) + keyW / 2
    }
    private var rowHeight: CGFloat {
        max(40, (bounds.height - 94) / 4)
    }
    private var secondRowTop: CGFloat {
        68 + rowHeight
    }
    private let catWidth: CGFloat = 48
    private var catYOffset: CGFloat {
        // Body bottom (alpha y=198 of 199) flush with
        // G's top edge: layer top sits one body-bottom
        // fraction above secondRowTop.
        secondRowTop - 198.0 / 199 * catHeight
    }
    private var catHeight: CGFloat { catWidth * 739 / 712 }
    private var shoulderDX: CGFloat { 103.0 / 712 * catWidth }
    private var shoulderY: CGFloat {
        catYOffset + 642.0 / 739 * catHeight
    }
    private var neckY: CGFloat {
        catYOffset + 640.0 / 739 * catHeight
    }
    private var armWidth: CGFloat { 128.0 / 712 * catWidth }
    /// Shaft: pivot (110) to sock line (520).
    private var shaftHeight: CGFloat {
        (520.0 - 110.0) / 712 * catWidth
    }
    /// Sock/paw tip: sock line (520) to arm end (724).
    private var pawHeight: CGFloat {
        (724.0 - 520.0) / 712 * catWidth
    }
    /// Rest pose: shaft nearly fully retracted and the
    /// paw slightly squashed, total leg ~14.3pt below
    /// the shoulder (6.3pt above G's top edge), so
    /// paw tips rest ~8pt down the G key face --
    /// not the 41pt stilts of the full-length arm.
    private let restShaftScale: CGFloat = 0.12
    private let restPawScale: CGFloat = 0.8
    private var restLegLength: CGFloat {
        shaftHeight * restShaftScale
            + pawHeight * restPawScale
    }
    /// Rest arms splay slightly outward so the short
    /// legs sit beside the bell, not glued together.
    private let restSplay: CGFloat = 0.17
    /// Head tilt around the neck, up to ~12.6 degrees
    /// toward the pressed key (user 2026-12-15: bigger
    /// head rotation; the old code tilt was ~2-4
    /// degrees and fought the duck sink in one
    /// transform -- now the sink lives on the clip
    /// views and the tilt on the head layer, so they
    /// cannot fight).
    private let maxHeadTilt: CGFloat = 0.22
    /// Ducked: the clip line is exactly G's top
    /// edge (secondRowTop, user 2026-12-16: the
    /// ducked look is right, its flush line must
    /// be G's top). Body bottom sits on that same
    /// edge while up, so the whole cat shows;
    /// ducking sinks it through the line instead.
    private var duckMaskHeight: CGFloat {
        secondRowTop
    }
    /// Sink so eyes (secondRowTop -23.0 while up)
    /// cross below the clip line while ear tips
    /// and forehead (top at secondRowTop -49.6)
    /// still peek over G. The clip moved up 2.25pt
    /// from secondRowTop +2.25, so the sink drops
    /// by the same 2.25 (34 -> 31.75) and the
    /// amount showing above the line is unchanged:
    /// ~17.8pt of ears/forehead, eyes ~8.7pt
    /// under the line.
    private let duckSink: CGFloat = 31.75
    private let idleDelay: TimeInterval = 1.2
    /// Sign board: a bit wider than the 48pt cat
    /// (68x42 read too big on device, user
    /// 2026-12-21, shrunk a size or two), held
    /// overhead with its bottom edge just above
    /// the ears (catYOffset) and both paw tips
    /// gripping that edge inset from the corners,
    /// like holding it up.
    private let signSize = CGSize(width: 54, height: 34)
    private var signGripY: CGFloat { catYOffset - 4 }

    private func shoulder(side: CGFloat) -> CGPoint {
        CGPoint(x: centerX + side * shoulderDX, y: shoulderY)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
        isHidden = true
        // Swing out, brief hold, settle back: plain
        // easeOut/easeIn, no overshoot or spring, the
        // arm only rotates around the shoulder.
        let keyTimes: [NSNumber] = [0, 0.4, 0.58, 1]
        for animation in armSwingAnimations.flatMap({ $0 })
            + [headAngleAnimation,
               signPositionAnimation,
               signFadeAnimation] {
            animation.keyTimes = keyTimes
            animation.duration = 0.3
            animation.timingFunctions = [
                CAMediaTimingFunction(name: .easeOut),
                CAMediaTimingFunction(name: .linear),
                CAMediaTimingFunction(name: .easeIn),
            ]
        }
        for set in armReturnAnimations {
            for animation in set {
                animation.duration = 0.15
                animation.timingFunction =
                    CAMediaTimingFunction(name: .easeIn)
            }
        }
        flashAnimation.keyTimes = [0, 0.4, 0.62, 1]
        flashAnimation.values = [0, 0.40, 0.40, 0]
        flashAnimation.duration = 0.3
        gazeAnimation.duration = 0.18
        gazeAnimation.timingFunction = CAMediaTimingFunction(
            name: .easeOut)
        for clip in [bodyClipView, headClipView] {
            clip.isUserInteractionEnabled = false
            clip.backgroundColor = .clear
            clip.clipsToBounds = true
        }
        fadeAnimation.duration = 0.6
        fadeAnimation.timingFunction = CAMediaTimingFunction(
            name: .easeInEaseOut)
        // Board styling once; per press only the
        // string, font size and animation values
        // change. White board reads on any keyboard
        // theme; text layer at screen scale so the
        // letter stays crisp.
        signLayer.backgroundColor = UIColor(
            white: 1, alpha: 0.96).cgColor
        signLayer.cornerRadius = 7
        signLayer.borderWidth = 1.5
        signLayer.borderColor = UIColor(
            red: 0.85, green: 0.45, blue: 0.35,
            alpha: 1).cgColor
        signLayer.opacity = 0
        signTextLayer.alignmentMode = .center
        signTextLayer.foregroundColor = UIColor(
            red: 0.16, green: 0.13, blue: 0.12,
            alpha: 1).cgColor
        signTextLayer.contentsScale =
            UIScreen.main.scale
        signLayer.addSublayer(signTextLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if isRunning, bounds.width > 0,
           abs(bounds.width - builtWidth) > 1
            || abs(bounds.height - builtHeight) > 1 {
            layoutCat()
        }
    }

    func start(style newStyle: CatPawStyle,
               mode newMode: CatPawMode = .pat) {
        // Random resolves here, in the one existing
        // start path applyCatSetting calls on every
        // viewWillAppear: a different cat each appear
        // (never the same twice running, in-memory
        // only -- stop() keeps `style`, nothing new
        // persists). Mode switches never re-roll:
        // they do not re-run applyCatSetting.
        let resolved: CatPawStyle
        if newStyle == .random {
            let pool = hasStarted
                ? CatPawStyle.concrete.filter { $0 != style }
                : CatPawStyle.concrete
            resolved = pool.randomElement() ?? .orange
        } else {
            resolved = newStyle
        }
        let styleChanged = resolved != style
        style = resolved
        mode = newMode
        if mode == .sign, displayedBack {
            // Sign mode is front-facing only; a cat
            // left turned around by pat mode resets
            // at appear instead of mid-raise.
            facingBack = false
            displayedBack = false
        }
        if mode != .sign {
            // Mode switched away mid-flight: no board
            // may linger over pat mode.
            signLayer.removeAllAnimations()
            signLayer.opacity = 0
        }
        hasStarted = true
        isRunning = true
        isHidden = false
        if frontImages == nil || styleChanged {
            frontImages = (
                Self.loadImage(
                    "cat-\(style.rawValue)-body")?.cgImage,
                Self.loadImage(
                    "cat-\(style.rawValue)-head")?.cgImage,
                Self.loadImage(
                    "arm-\(style.rawValue)")?.cgImage)
            backImages = nil
            facingBack = false
            displayedBack = false
            applyArtwork()
        }
        if bodyClipView.superview == nil {
            // Order is the stack: flash, body, arms,
            // head. Sublayer/subview adds interleave in
            // call order on the same parent layer.
            layer.addSublayer(highlightLayer)
            bodyFlipLayer.addSublayer(bodyLayer)
            bodySinkLayer.addSublayer(bodyFlipLayer)
            bodyClipView.layer.addSublayer(bodySinkLayer)
            addSubview(bodyClipView)
            for index in 0..<2 {
                armContainers[index].addSublayer(
                    shaftLayers[index])
                armContainers[index].addSublayer(
                    pawLayers[index])
                armFlipLayer.addSublayer(armContainers[index])
            }
            armContainer.addSublayer(armFlipLayer)
            layer.addSublayer(armContainer)
            hatLayer.fillColor = UIColor(
                red: 0.78, green: 0.14,
                blue: 0.18, alpha: 1).cgColor
            hatTrimLayer.fillColor =
                UIColor.white.cgColor
            headLayer.addSublayer(hatLayer)
            headLayer.addSublayer(hatTrimLayer)
            pupilGroup.addSublayer(pupilLayer)
            pupilGroup.addSublayer(highlightDotLayer)
            headLayer.addSublayer(pupilGroup)
            headFlipLayer.addSublayer(headLayer)
            headSinkLayer.addSublayer(headFlipLayer)
            headClipView.layer.addSublayer(headSinkLayer)
            addSubview(headClipView)
            // Board topmost, above everything (see
            // signLayer).
            layer.addSublayer(signLayer)
        }
        // Restack for the current mode/facing on
        // every appear, so a mode switch restores
        // the pat stack (arms between body and
        // head) or lifts them in front of the head
        // for sign, whichever was left over.
        applyArtwork()
        if bounds.width > 0 { layoutCat() }
        wake()
        scheduleIdle()
    }

    func stop() {
        isRunning = false
        restoreWork?.cancel()
        restoreWork = nil
        idleWork?.cancel()
        idleWork = nil
        flipWork?.cancel()
        flipWork = nil
        patGeneration += 1
        for layer in armContainers + shaftLayers + pawLayers {
            layer.removeAllAnimations()
            layer.transform = CATransform3DIdentity
            layer.opacity = 1
            layer.contents = nil
            layer.removeFromSuperlayer()
        }
        armContainer.removeAllAnimations()
        armContainer.transform = CATransform3DIdentity
        armContainer.mask = nil
        armContainer.removeFromSuperlayer()
        signLayer.removeAllAnimations()
        signLayer.opacity = 0
        signLayer.removeFromSuperlayer()
        signTextLayer.string = nil
        armFlipLayer.removeAllAnimations()
        armFlipLayer.transform = CATransform3DIdentity
        armFlipLayer.removeFromSuperlayer()
        highlightLayer.removeAllAnimations()
        highlightLayer.removeFromSuperlayer()
        for clip in [bodyClipView, headClipView] {
            clip.layer.removeAllAnimations()
            clip.transform = .identity
            clip.removeFromSuperview()
        }
        bodyLayer.removeAllAnimations()
        bodyLayer.contents = nil
        bodyLayer.removeFromSuperlayer()
        bodySinkLayer.removeAllAnimations()
        bodySinkLayer.transform = CATransform3DIdentity
        bodySinkLayer.removeFromSuperlayer()
        bodyFlipLayer.removeAllAnimations()
        bodyFlipLayer.transform = CATransform3DIdentity
        bodyFlipLayer.removeFromSuperlayer()
        headLayer.removeAllAnimations()
        headLayer.transform = CATransform3DIdentity
        headLayer.contents = nil
        headLayer.removeFromSuperlayer()
        headSinkLayer.removeAllAnimations()
        headSinkLayer.transform = CATransform3DIdentity
        headSinkLayer.removeFromSuperlayer()
        headFlipLayer.removeAllAnimations()
        headFlipLayer.transform = CATransform3DIdentity
        headFlipLayer.removeFromSuperlayer()
        pupilGroup.removeAllAnimations()
        pupilGroup.transform = CATransform3DIdentity
        pupilGroup.removeFromSuperlayer()
        hatLayer.removeFromSuperlayer()
        hatTrimLayer.removeFromSuperlayer()
        pupilLayer.removeFromSuperlayer()
        highlightDotLayer.removeFromSuperlayer()
        gazeOffset = .zero
        isDucked = false
        sinkOffset = 0
        facingBack = false
        displayedBack = false
        frontImages = nil
        backImages = nil
        pupilGroup.opacity = 1
        builtWidth = 0
        builtHeight = 0
        isHidden = true
    }

    private func layoutCat() {
        builtWidth = bounds.width
        builtHeight = bounds.height
        for clip in [bodyClipView, headClipView] {
            clip.frame = CGRect(
                x: 0, y: 0, width: bounds.width,
                height: duckMaskHeight)
            // The clip views NEVER move: transforming a
            // clip view moves its clipping window with
            // the cat, so the sunk cat stayed fully
            // visible sitting on G instead
            // of submerging behind them (user screenshot
            // 2026-12-15). The sink lives on the inner
            // sink layers; the clip line stays fixed.
            clip.transform = .identity
        }
        for sinkLayer in [bodySinkLayer, headSinkLayer,
                          armContainer] {
            sinkLayer.anchorPoint = .zero
            sinkLayer.position = .zero
            sinkLayer.bounds = .zero
            sinkLayer.transform = CATransform3DMakeTranslation(
                0, sinkOffset, 0)
        }
        // Flip wrappers squash around centerX; reset
        // unless a turn is mid-flight (its swap work
        // item still lands the artwork).
        for flipLayer in [bodyFlipLayer, headFlipLayer,
                          armFlipLayer] {
            flipLayer.anchorPoint = .zero
            flipLayer.position = .zero
            flipLayer.bounds = .zero
            if flipLayer.animation(forKey: "turn") == nil {
                flipLayer.transform = CATransform3DIdentity
            }
        }
        // Heal arm opacity desync on relayout (a duck
        // fade interrupted by stop/start/layout must
        // not leave the hands invisible while up).
        if armContainers[0].animation(forKey: "duckFade") == nil {
            for arm in armContainers {
                arm.opacity = isDucked ? 0 : 1
            }
        }
        bodyLayer.bounds = CGRect(
            x: 0, y: 0, width: catWidth, height: catHeight)
        bodyLayer.anchorPoint = CGPoint(x: 0.5, y: 0)
        bodyLayer.position = CGPoint(
            x: centerX, y: catYOffset)
        bodyLayer.contentsGravity = .resize
        // Head rotates around the neck: anchor at
        // (356, 640) of the 712x739 layer, positioned
        // at the same point on screen, so the collar
        // stays planted while the head tilts.
        headLayer.bounds = bodyLayer.bounds
        headLayer.anchorPoint = CGPoint(
            x: 0.5, y: 640.0 / 739)
        headLayer.position = CGPoint(x: centerX, y: neckY)
        headLayer.contentsGravity = .resize
        // Arms rotate around their shoulders. Shaft and
        // paw are contentsRect crops of the one arm
        // image (below-pivot only, split at the sock
        // line); the shaft stretches along its length,
        // the paw tip rides at its end unstretched, so
        // the paw reaches the pressed key at any
        // distance while rest legs stay short. Rest
        // pose splays slightly outward, paws resting
        // on G beside the bell.
        for (index, side) in [CGFloat(-1), 1].enumerated() {
            let container = armContainers[index]
            container.bounds = .zero
            container.anchorPoint = .zero
            container.position = shoulder(side: side)
            container.transform = CATransform3DMakeRotation(
                -side * restSplay, 0, 0, 1)
            let shaft = shaftLayers[index]
            shaft.bounds = CGRect(
                x: 0, y: 0,
                width: armWidth, height: shaftHeight)
            shaft.anchorPoint = CGPoint(x: 0.5, y: 0)
            shaft.position = .zero
            shaft.contentsGravity = .resize
            shaft.contentsRect = CGRect(
                x: 0, y: 110.0 / 724, width: 1,
                height: (520.0 - 110.0) / 724)
            shaft.transform = CATransform3DMakeScale(
                1, restShaftScale, 1)
            let paw = pawLayers[index]
            paw.bounds = CGRect(
                x: 0, y: 0,
                width: armWidth, height: pawHeight)
            paw.anchorPoint = CGPoint(x: 0.5, y: 0)
            paw.position = CGPoint(
                x: 0, y: shaftHeight * restShaftScale)
            paw.contentsGravity = .resize
            paw.contentsRect = CGRect(
                x: 0, y: 520.0 / 724, width: 1,
                height: (724.0 - 520.0) / 724)
            paw.transform = CATransform3DMakeScale(
                1, restPawScale, 1)
        }
        armBackClipLayer.frame = CGRect(
            x: 0, y: 0, width: bounds.width,
            height: secondRowTop)
        armBackClipLayer.backgroundColor =
            UIColor.black.cgColor
        highlightLayer.fillColor = UIColor(
            red: 1.0, green: 0.45, blue: 0.62, alpha: 1).cgColor
        highlightLayer.opacity = 0
        // Board size fixed; only its animated
        // position moves. Model position/opacity are
        // the lowered rest state (animations carry
        // the raise), so relayout mid-raise is safe.
        signLayer.bounds = CGRect(
            origin: .zero, size: signSize)
        signTextLayer.frame = signLayer.bounds
        if signLayer.animation(forKey: "signPos") == nil {
            signLayer.position = signRestCenter
            signLayer.opacity = 0
        }
        layoutPupils()
        layoutHat()
    }

    /// Hat sits tilted over the ears; visible only
    /// when the theme declares catHat decor.
    private func layoutHat() {
        let themeID = Settings.keyboardTheme
        if themeID != hatThemeID {
            hatThemeID = themeID
            hatVisible = ThemeStore.load(id: themeID)?
                .decorElement("catHat") != nil
        }
        let show = hatVisible
        hatLayer.isHidden = !show
        hatTrimLayer.isHidden = !show
        guard show else { return }
        for layer in [hatLayer, hatTrimLayer] {
            layer.frame = CGRect(
                x: 0, y: 0, width: catWidth,
                height: catHeight)
        }
        let cx = catWidth / 2
        let cone = UIBezierPath()
        cone.move(to: CGPoint(x: cx - 13, y: 13))
        cone.addQuadCurve(
            to: CGPoint(x: cx + 15, y: 4),
            controlPoint: CGPoint(
                x: cx + 2, y: -4))
        cone.addLine(to: CGPoint(x: cx + 11, y: 13))
        cone.close()
        cone.append(UIBezierPath(ovalIn: CGRect(
            x: cx + 12, y: 1, width: 7, height: 7)))
        hatLayer.path = cone.cgPath
        hatTrimLayer.path = UIBezierPath(
            roundedRect: CGRect(
                x: cx - 14, y: 11, width: 27,
                height: 5),
            cornerRadius: 2.5).cgPath
    }

    /// Pupil/highlight paths in head-layer coordinates
    /// (48 x catHeight). Iris centers/radius measured
    /// on the supplied layers (all five cats share
    /// geometry): centers (198, 393.5) and
    /// (513, 393.5), radius 50.5, in 712x739. Static
    /// paths; only the group transform moves.
    private func layoutPupils() {
        pupilGroup.bounds = CGRect(
            x: 0, y: 0, width: catWidth, height: catHeight)
        pupilGroup.anchorPoint = CGPoint(x: 0, y: 0)
        pupilGroup.position = .zero
        let irisR = 50.5 / 712 * catWidth
        let pupils = UIBezierPath()
        let dots = UIBezierPath()
        for cx in [CGFloat(198), CGFloat(513)] {
            let ex = cx / 712 * catWidth
            let ey = 393.5 / 739 * catHeight
            let pr = irisR * 0.48
            pupils.append(UIBezierPath(ovalIn: CGRect(
                x: ex - pr, y: ey - pr * 1.15,
                width: pr * 2, height: pr * 2.3)))
            dots.append(UIBezierPath(ovalIn: CGRect(
                x: ex - pr * 0.45, y: ey - pr * 0.75,
                width: pr * 0.4, height: pr * 0.4)))
        }
        pupilLayer.path = pupils.cgPath
        pupilLayer.fillColor = UIColor(
            red: 0.14, green: 0.12, blue: 0.13, alpha: 1).cgColor
        highlightDotLayer.path = dots.cgPath
        highlightDotLayer.fillColor = UIColor(
            white: 1, alpha: 0.95).cgColor
    }

    /// Slide the pupils toward the pressed key: left/
    /// right by horizontal distance, down by row depth,
    /// clamped so they stay inside the iris.
    private func lookAt(keyCenter: CGPoint) {
        // Normalize by the longer side from the G
        // perch, else gaze pins at full-left for
        // almost every key.
        let dx = max(-1, min(1,
            (keyCenter.x - centerX)
                / max(1, max(centerX,
                             bounds.width - centerX))))
            * 1.2
        let dy = max(0, min(1,
            (keyCenter.y - neckY) / 140)) * 1.0
        moveGaze(to: CGPoint(x: dx, y: dy), duration: 0.18)
    }

    private func moveGaze(to offset: CGPoint,
                          duration: TimeInterval) {
        gazeAnimation.duration = duration
        gazeAnimation.fromValue = NSValue(
            caTransform3D: CATransform3DMakeTranslation(
                gazeOffset.x, gazeOffset.y, 0))
        gazeAnimation.toValue = NSValue(
            caTransform3D: CATransform3DMakeTranslation(
                offset.x, offset.y, 0))
        gazeOffset = offset
        pupilGroup.transform = CATransform3DMakeTranslation(
            offset.x, offset.y, 0)
        pupilGroup.removeAnimation(forKey: "gaze")
        pupilGroup.add(gazeAnimation, forKey: "gaze")
    }

    // MARK: - Pat animation

    /// Swing the nearer arm around its shoulder toward
    /// `keyFrame` (this view's coordinates) and tilt
    /// the head the same way. The shaft stretches along
    /// its length so the paw tip lands on the key; the
    /// paw tip itself never stretches or bends. Rapid
    /// presses redirect from the presentation values;
    /// nothing queues.
    func pat(keyFrame: CGRect, title: String? = nil) {
        guard isRunning, bounds.width > 0 else { return }
        // Wake first, same beat: the cat rises back
        // through the clip line while the pat proceeds.
        wake()
        scheduleIdle()
        if abs(bounds.width - builtWidth) > 1
            || abs(bounds.height - builtHeight) > 1 {
            layoutCat()
        }
        patGeneration += 1
        let generation = patGeneration
        restoreWork?.cancel()

        let keyTarget = CGPoint(
            x: keyFrame.midX, y: keyFrame.midY)
        let side: CGFloat = keyTarget.x < centerX ? -1 : 1
        // Keys above the cat (top row) are patted
        // back-facing; everything at/below the
        // shoulders front-facing. The turn runs
        // alongside the pat, never before it. Sign
        // mode stays front-facing (a turned cat
        // holding a readable board makes no sense)
        // and looks UP at the board, not at the key
        // (user 2026-12-21); only the key flash
        // still tracks the pressed key.
        let wantBack = mode != .sign
            && keyTarget.y < shoulderY - 8
        setFacing(back: wantBack)
        if mode == .sign {
            moveGaze(to: CGPoint(x: 0, y: -1),
                     duration: 0.18)
        } else if wantBack {
            moveGaze(to: .zero, duration: 0.12)
        } else {
            lookAt(keyCenter: keyTarget)
        }
        if mode == .sign {
            // Both arms up, paw tips on the board's
            // bottom edge; same swing machinery,
            // mirrored targets.
            for (index, armSide) in
                [(0, CGFloat(-1)), (1, CGFloat(1))] {
                swingArm(index: index, side: armSide,
                         target: signGrip(side: armSide))
            }
            showSign(title: title)
        } else {
            let armIndex = side < 0 ? 0 : 1
            swingArm(index: armIndex, side: side,
                     target: keyTarget)
            // The other arm, if it was mid-pat from
            // the previous press, settles back to
            // its short rest leg instead of snapping.
            let otherIndex = 1 - armIndex
            if armContainers[otherIndex]
                .animation(forKey: "patSwing") != nil {
                returnArm(index: otherIndex,
                          side: -side)
            }
        }
        // Head tilts around the neck toward the key,
        // proportional to horizontal distance. Positive
        // rotation.z tips the top of the head right.
        // Sign mode: no sideways tilt -- the board is
        // centered overhead and the gaze goes straight
        // up; tilting toward the key would fight both.
        let tilt = mode == .sign ? 0 : max(-1, min(1,
            (keyTarget.x - centerX)
                / max(1, max(centerX,
                             bounds.width - centerX))))
            * maxHeadTilt
        let startTilt = headLayer.presentation()?
            .value(forKeyPath: "transform.rotation.z")
            as? CGFloat ?? 0
        headAngleAnimation.values = [startTilt, tilt, tilt, 0]
        headLayer.transform = CATransform3DIdentity
        headLayer.removeAnimation(forKey: "patTilt")
        headLayer.add(headAngleAnimation, forKey: "patTilt")

        highlightLayer.path = UIBezierPath(
            roundedRect: keyFrame.insetBy(dx: 1, dy: 1),
            cornerRadius: 11).cgPath
        highlightLayer.removeAnimation(forKey: "flash")
        highlightLayer.add(flashAnimation, forKey: "flash")


        let work = DispatchWorkItem { [weak self] in
            guard let self, self.patGeneration == generation
            else { return }
            // Eyes drift back to center after the pat;
            // arm and head model values are already rest.
            self.moveGaze(to: .zero, duration: 0.3)
        }
        restoreWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.3, execute: work)
    }

    /// Swing one arm around its shoulder so the paw
    /// tip lands on `target`, hold, settle back to
    /// the short rest leg. The shaft stretches along
    /// its length; the paw tip itself never stretches
    /// or bends. Redirects from the presentation
    /// values, so rapid presses never teleport the
    /// hand (user 2026-12-15). Pat calls this for the
    /// nearer arm, sign for both.
    private func swingArm(index: Int, side: CGFloat,
                          target: CGPoint) {
        let container = armContainers[index]
        let shaft = shaftLayers[index]
        let paw = pawLayers[index]
        let origin = shoulder(side: side)
        // Rotation.z turns the down vector to
        // (-sin, cos), so pointing at the target
        // takes theta = atan2(-dx, dy). No swing
        // clamp: the paw must reach far keys and
        // overhead grips alike, and the cropped root
        // stays buried under the head at any angle.
        let dx = target.x - origin.x
        let dy = target.y - origin.y
        let swing = atan2(-dx, dy)
        let reach = max(restLegLength, hypot(dx, dy))
        let shaftScale = max(restShaftScale,
            (reach - pawHeight) / shaftHeight)
        let pawY = shaftHeight * shaftScale
        let restAngle = -side * restSplay
        let animations = armSwingAnimations[index]
        animations[0].values = [
            container.presentation()?
                .value(forKeyPath: "transform.rotation.z")
                as? CGFloat ?? restAngle,
            swing, swing, restAngle,
        ]
        animations[1].values = [
            shaft.presentation()?
                .value(forKeyPath: "transform.scale.y")
                as? CGFloat ?? restShaftScale,
            shaftScale, shaftScale, restShaftScale,
        ]
        animations[2].values = [
            paw.presentation()?.position.y
                ?? shaftHeight * restShaftScale,
            pawY, pawY, shaftHeight * restShaftScale,
        ]
        animations[3].values = [
            paw.presentation()?
                .value(forKeyPath: "transform.scale.y")
                as? CGFloat ?? restPawScale,
            1, 1, restPawScale,
        ]
        container.transform = CATransform3DMakeRotation(
            restAngle, 0, 0, 1)
        shaft.transform = CATransform3DMakeScale(
            1, restShaftScale, 1)
        paw.position = CGPoint(
            x: 0, y: shaftHeight * restShaftScale)
        paw.transform = CATransform3DMakeScale(
            1, restPawScale, 1)
        let layers: [CALayer] = [
            container, shaft, paw, paw,
        ]
        for key in ["patSwing", "patLength",
                    "patPawY", "patPawScale",
                    "patReturn0", "patReturn1",
                    "patReturn2", "patReturn3"] {
            for layer in layers {
                layer.removeAnimation(forKey: key)
            }
        }
        for (i, key) in ["patSwing", "patLength",
                         "patPawY", "patPawScale"]
            .enumerated() {
            layers[i].add(animations[i], forKey: key)
        }
    }

    /// Settle one arm back to its rest leg from its
    /// presentation values (pat mode's other arm).
    private func returnArm(index: Int, side: CGFloat) {
        let returns = armReturnAnimations[index]
        let layers: [CALayer] = [
            armContainers[index], shaftLayers[index],
            pawLayers[index], pawLayers[index],
        ]
        let froms: [CGFloat] = [
            armContainers[index].presentation()?
                .value(forKeyPath: "transform.rotation.z")
                as? CGFloat ?? -side * restSplay,
            shaftLayers[index].presentation()?
                .value(forKeyPath: "transform.scale.y")
                as? CGFloat ?? restShaftScale,
            pawLayers[index].presentation()?.position.y
                ?? shaftHeight * restShaftScale,
            pawLayers[index].presentation()?
                .value(forKeyPath: "transform.scale.y")
                as? CGFloat ?? restPawScale,
        ]
        let tos: [CGFloat] = [
            -side * restSplay, restShaftScale,
            shaftHeight * restShaftScale, restPawScale,
        ]
        for i in 0..<4 {
            returns[i].fromValue = froms[i]
            returns[i].toValue = tos[i]
        }
        armContainers[index].transform =
            CATransform3DMakeRotation(tos[0], 0, 0, 1)
        shaftLayers[index].transform =
            CATransform3DMakeScale(1, restShaftScale, 1)
        pawLayers[index].position = CGPoint(
            x: 0, y: tos[2])
        pawLayers[index].transform =
            CATransform3DMakeScale(1, restPawScale, 1)
        for key in ["patSwing", "patLength",
                    "patPawY", "patPawScale",
                    "patReturn0", "patReturn1",
                    "patReturn2", "patReturn3"] {
            for layer in layers {
                layer.removeAnimation(forKey: key)
            }
        }
        for i in 0..<4 {
            layers[i].add(returns[i],
                          forKey: "patReturn\(i)")
        }
    }

    // MARK: - Sign mode board

    /// Paw-tip grip on the board's bottom edge,
    /// inset from the corner on that side: both
    /// grips overhead, board bottom just above the
    /// ears.
    private func signGrip(side: CGFloat) -> CGPoint {
        CGPoint(x: centerX + side * 19, y: signGripY)
    }

    /// Board center held overhead / lowered at rest
    /// (in front of the chest, faded out).
    private var signRaisedCenter: CGPoint {
        CGPoint(x: centerX,
                y: signGripY - signSize.height / 2)
    }
    private var signRestCenter: CGPoint {
        CGPoint(x: centerX,
                y: shoulderY + restLegLength
                    - signSize.height / 2)
    }

    /// Board text for a key-face title: the title
    /// as shown (letters keep their face case,
    /// function keys show their glyph/word, e.g.
    /// ⌫ / 123 / 中), capped at 3 characters; a
    /// titleless key (space) shows 喵 -- never a
    /// blank board.
    static func signText(for title: String?) -> String {
        let trimmed = (title ?? "").trimmingCharacters(
            in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            ? "喵" : String(trimmed.prefix(3))
    }

    /// Raise the board overhead with both arms:
    /// same 0.3s keyframe beat as the pat (out,
    /// hold, back). Rapid presses redirect from the
    /// presentation position and swap the letter
    /// immediately -- no queue, no stale board.
    private func showSign(title: String?) {
        let text = Self.signText(for: title)
        signTextLayer.string = text
        signTextLayer.fontSize = text.count <= 1
            ? 21 : (text.count == 2 ? 16 : 12)
        // CATextLayer top-aligns; center the line
        // in the board by insetting its frame.
        let lineHeight = signTextLayer.fontSize * 1.2
        signTextLayer.frame = CGRect(
            x: 0,
            y: (signSize.height - lineHeight) / 2,
            width: signSize.width, height: lineHeight)
        // Pressed while ducked: the arms start sunk
        // (armContainer sink) and rise over 0.25s;
        // the board lives outside that container, so
        // offset its first frame by the sink or it
        // floats a duck-height above the cat.
        let current = signLayer.presentation()?.position
            ?? CGPoint(x: signRestCenter.x,
                       y: signRestCenter.y + sinkOffset)
        let currentOpacity = signLayer.presentation()?
            .opacity ?? 0
        signPositionAnimation.values = [
            NSValue(cgPoint: current),
            NSValue(cgPoint: signRaisedCenter),
            NSValue(cgPoint: signRaisedCenter),
            NSValue(cgPoint: signRestCenter),
        ]
        signFadeAnimation.values = [
            currentOpacity, 1, 1, 0,
        ]
        signLayer.position = signRestCenter
        signLayer.opacity = 0
        signLayer.removeAnimation(forKey: "signPos")
        signLayer.removeAnimation(forKey: "signFade")
        signLayer.add(signPositionAnimation,
                      forKey: "signPos")
        signLayer.add(signFadeAnimation,
                      forKey: "signFade")
    }

    // MARK: - Turn around (top row = back-facing)

    /// Squash horizontally around centerX, swap the
    /// artwork at the narrowest point, expand -- a
    /// turn, not a flash. Rapid row alternation
    /// redirects from the presentation squash; the
    /// generation-guarded swap only lands if this
    /// facing is still wanted.
    private func setFacing(back: Bool) {
        facingBack = back
        if back == displayedBack {
            flipWork?.cancel()
            flipWork = nil
            if bodyFlipLayer.animation(forKey: "turn")
                != nil {
                animateFlip(to: 1)
            }
            return
        }
        if back, backImages == nil {
            backImages = (
                Self.loadImage(
                    "cat-\(style.rawValue)-back-body")?
                    .cgImage,
                Self.loadImage(
                    "cat-\(style.rawValue)-back-head")?
                    .cgImage,
                Self.loadImage(
                    "arm-\(style.rawValue)-back")?.cgImage)
        }
        animateFlip(to: nil)
        flipWork?.cancel()
        let generation = patGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning,
                  self.patGeneration == generation,
                  self.facingBack != self.displayedBack
            else { return }
            self.displayedBack = self.facingBack
            self.applyArtwork()
        }
        flipWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.08, execute: work)
    }

    /// nil target = full turn squash (1 -> 0.08 -> 1);
    /// a value = settle back to that squash (turn
    /// aborted by an opposite-row press).
    private func animateFlip(to target: CGFloat?) {
        let current = bodyFlipLayer.presentation()?
            .transform.m11 ?? 1
        let values: [CGFloat] = target.map {
            [current, $0]
        } ?? [current, 0.08, 1]
        for flipLayer in [bodyFlipLayer, headFlipLayer,
                          armFlipLayer] {
            let turn = CAKeyframeAnimation(
                keyPath: "transform")
            turn.values = values.map {
                NSValue(caTransform3D: flipTransform($0))
            }
            turn.keyTimes = values.count == 3
                ? [0, 0.5, 1] : [0, 1]
            turn.duration = values.count == 3 ? 0.16 : 0.08
            turn.timingFunctions = values.count == 3
                ? [CAMediaTimingFunction(name: .easeIn),
                   CAMediaTimingFunction(name: .easeOut)]
                : [CAMediaTimingFunction(name: .easeOut)]
            flipLayer.transform = flipTransform(
                values.last ?? 1)
            flipLayer.removeAnimation(forKey: "turn")
            flipLayer.add(turn, forKey: "turn")
        }
    }

    private func flipTransform(
        _ scaleX: CGFloat) -> CATransform3D {
        CATransform3DConcat(
            CATransform3DConcat(
                CATransform3DMakeTranslation(
                    -centerX, 0, 0),
                CATransform3DMakeScale(scaleX, 1, 1)),
            CATransform3DMakeTranslation(centerX, 0, 0))
    }

    /// Swap body/head/arm contents to the displayed
    /// facing and restack the arms: pat front =
    /// between body and head; back-facing = below
    /// the body, so body and head occlude the arms
    /// (far side of the cat) and only the paw
    /// reaching past the silhouette shows; sign
    /// mode = ABOVE the head, both raised arms
    /// crossing in front of the face to grip the
    /// board (user 2026-12-21, correcting the
    /// behind-the-body stack), board re-asserted
    /// topmost above them. The back clip mask
    /// stays back-facing only. Pupils only exist
    /// front-facing.
    private func applyArtwork() {
        let images = (displayedBack ? backImages
            : frontImages)
            ?? (body: nil, head: nil, arm: nil)
        bodyLayer.contents = images.body
        headLayer.contents = images.head
        for layer in shaftLayers + pawLayers {
            layer.contents = images.arm
        }
        pupilGroup.opacity = displayedBack ? 0 : 1
        armContainer.mask = displayedBack
            ? armBackClipLayer : nil
        if armContainer.superlayer != nil {
            if displayedBack {
                layer.insertSublayer(
                    armContainer,
                    below: bodyClipView.layer)
            } else if mode == .sign {
                layer.insertSublayer(
                    armContainer,
                    above: headClipView.layer)
                if signLayer.superlayer != nil {
                    layer.addSublayer(signLayer)
                }
            } else {
                layer.insertSublayer(
                    armContainer,
                    below: headClipView.layer)
            }
        }
    }

    // MARK: - Idle duck (ears only)

    /// One reused work item, re-armed on every press:
    /// 1.2s with no press and the cat ducks. No timer
    /// object, nothing allocated per press beyond the
    /// work item the restore path already uses.
    private func scheduleIdle() {
        idleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.duck()
        }
        idleWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + idleDelay, execute: work)
    }

    private func duck() {
        guard isRunning, !isDucked, bounds.width > 0
        else { return }
        isDucked = true
        // Constant-speed sink behind the FIXED clip
        // line: bell, chin, mouth, nose, eyes cross
        // the clip line one after another (user 2026-12-15).
        // Animating the clip height too compressed all
        // crossings into the animation's last frames.
        // Arms fade out over the same span.
        fadeAnimation.fromValue = 1
        fadeAnimation.toValue = 0
        for arm in armContainers {
            arm.opacity = 0
            arm.removeAnimation(forKey: "duckFade")
            arm.add(fadeAnimation, forKey: "duckFade")
        }
        sink(to: duckSink, duration: 0.6, linear: true)
    }

    /// Wake: arm opacity reset, cat rises back up
    /// through the fixed clip line (parts emerge in
    /// reverse order). Safe to call when not ducked --
    /// it just cancels any pending duck.
    private func wake() {
        idleWork?.cancel()
        idleWork = nil
        // Always reset the arms, even when not ducked:
        // if state desynced (duck fade applied but
        // isDucked cleared by stop/start), an early
        // return here left the hands faded out for
        // good -- cat sunk on G, hands never reach.
        for arm in armContainers {
            arm.removeAnimation(forKey: "duckFade")
            arm.opacity = 1
        }
        guard isDucked || sinkOffset != 0 else { return }
        isDucked = false
        sink(to: 0, duration: 0.25, linear: false)
    }

    /// Move the inner sink layers and the arm
    /// container by the same amount so the stack never
    /// separates, while the clip views stay fixed -- that fixed clip line is what makes the
    /// parts submerge behind G one after
    /// another. (Transforming the clip views instead
    /// moved the window with the cat and nothing ever
    /// hid.) The head tilt lives on headLayer inside
    /// its sink layer, so sink and tilt cannot fight.
    private func sink(to offset: CGFloat,
                      duration: TimeInterval,
                      linear: Bool) {
        let from = armContainer.presentation()?
            .transform.m42 ?? sinkOffset
        sinkOffset = offset
        for sinkLayer in [bodySinkLayer, headSinkLayer,
                          armContainer] {
            let move = CABasicAnimation(
                keyPath: "transform.translation.y")
            move.fromValue = from
            move.toValue = offset
            move.duration = duration
            move.timingFunction = CAMediaTimingFunction(
                name: linear ? .linear : .easeOut)
            sinkLayer.transform = CATransform3DMakeTranslation(
                0, offset, 0)
            sinkLayer.removeAnimation(forKey: "duckSink")
            sinkLayer.add(move, forKey: "duckSink")
        }
    }

    /// contentsOfFile, not UIImage(named:): the named
    /// cache would keep every style ever shown decoded
    /// (~0.65MB per cat front+back), so random-per-
    /// appear would end with all five resident. This
    /// way only the current cat's images live, held by
    /// frontImages/backImages and released in stop()
    /// on hide/teardown, relief via the existing
    /// trimMemory boundary.
    private static func loadImage(_ name: String) -> UIImage? {
        guard let path = Bundle.main.path(
            forResource: name, ofType: "png") else {
            return nil
        }
        return UIImage(contentsOfFile: path)
    }
}
