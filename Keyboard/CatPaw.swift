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

    var title: String {
        switch self {
        case .orange: return "橘猫"
        case .black: return "黑猫"
        case .white: return "白猫"
        case .calico: return "三花"
        case .gray: return "灰猫"
        }
    }

    static var saved: CatPawStyle {
        CatPawStyle(rawValue: Settings.catPawStyle) ?? .orange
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
/// Idle: 1.2s after the last press (or after
/// appearing) the cat sinks down behind the top key
/// row (user: hide behind the O/P keys, not at the
/// very top edge) -- the whole cat sinks 28pt at a
/// constant speed behind a FIXED clip line at y=57
/// (just above the top-row key faces, under the 54pt
/// top bar), so bell, chin, mouth, nose and eyes
/// submerge behind the keys one after another and
/// only the ear tips and forehead peek out above
/// O/P. The clip height must NOT animate: shrinking
/// it compressed every part's crossing into the last
/// frames and the body vanished in one jump (user
/// video). Arms fade with the sink. The next press
/// wakes it (head rises back through the same clip
/// line) and the pat proceeds in the same beat, so
/// typing never waits on the cat.
final class CatPawView: UIView {
    private(set) var style: CatPawStyle = .orange
    private var isRunning = false
    private var builtWidth: CGFloat = 0

    /// Stack, bottom to top: key flash, body (clipped),
    /// both arms, head + pupils (clipped). Body and
    /// head need separate clips because the arms draw
    /// between them yet hang below the duck clip line
    /// over the top row; the arm container is unclipped
    /// and fades out while ducked. All three sink/rise
    /// together, so the layers never separate.
    private let highlightLayer = CAShapeLayer()
    private let bodyClipView = UIView()
    private let bodySinkLayer = CALayer()
    private let bodyLayer = CALayer()
    private let armContainer = CALayer()
    /// Per arm: a container at the shoulder (rotation),
    /// a shaft layer (length scale) and a paw-tip layer
    /// (position along the arm, shape never stretches).
    private let armContainers = [CALayer(), CALayer()]
    private let shaftLayers = [CALayer(), CALayer()]
    private let pawLayers = [CALayer(), CALayer()]
    private let headClipView = UIView()
    private let headSinkLayer = CALayer()
    private let headLayer = CALayer()
    /// Pupils + highlights on tiny layers inside the
    /// head layer, so the head tilt carries them; a
    /// pat translates the group toward the pressed
    /// key -- the cat watches your finger.
    private let pupilGroup = CALayer()
    private let pupilLayer = CAShapeLayer()
    private let highlightDotLayer = CAShapeLayer()

    private let armAngleAnimation = CAKeyframeAnimation(
        keyPath: "transform.rotation.z")
    private let armLengthAnimation = CAKeyframeAnimation(
        keyPath: "transform.scale.y")
    private let pawPositionAnimation = CAKeyframeAnimation(
        keyPath: "position.y")
    private let pawScaleAnimation = CAKeyframeAnimation(
        keyPath: "transform.scale.y")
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

    private var gazeOffset: CGPoint = .zero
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

    // Geometry, fractions of the supplied artwork:
    // cat layer 712x739 displayed 48pt wide, shifted
    // down so the body sits flush on the O/P keys
    // instead of floating at the top edge (user
    // 2026-12-15); shoulders at (253, 642) / (459, 642);
    // neck pivot (356, 640) just under the collar; arm
    // 128x724, pivot (64, 110), sock line at y=520.
    // Only the below-pivot part is drawn (contentsRect
    // crops the top segment), so at wide swing angles
    // nothing pokes out the far side of the head; the
    // flat root stays buried under the head/collar.
    /// Perch anchor: the O/P key boundary (user
    /// 2026-12-15, moved from T/Y). Top row is ten
    /// equal keys with 6pt side margins and 5pt
    /// spacing, so the O/P boundary sits at
    /// 0.9 * width - 2.8; the plain 0.9 fraction is
    /// within a hair of it at any keyboard width and
    /// keeps the 48pt cat inside the right edge.
    /// Everything else (shoulders, neck, rest paws,
    /// duck clip) is anchor-relative and unchanged.
    private var centerX: CGFloat { bounds.width * 0.9 }
    private let catWidth: CGFloat = 48
    private let catYOffset: CGFloat = 12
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
    /// paw slightly squashed, total leg ~14pt below the
    /// shoulder, paws resting on the O/P key tops --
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
    /// Ducked: clip keeps only above this y visible --
    /// just above the top-row key faces (54pt top bar
    /// plus a hair), so the sunk head hides behind the
    /// O/P keys with ears peeking over them.
    private let duckMaskHeight: CGFloat = 57
    /// How far the cat sinks when ducked: with the
    /// 12pt downward shift, ear tips land ~40pt, eyes
    /// below the clip line, ears peeking over O/P.
    private let duckSink: CGFloat = 28
    private let idleDelay: TimeInterval = 1.2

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
        for animation in [armAngleAnimation,
                          armLengthAnimation,
                          pawPositionAnimation,
                          pawScaleAnimation,
                          headAngleAnimation] {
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
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if isRunning, bounds.width > 0,
           abs(bounds.width - builtWidth) > 1 {
            layoutCat()
        }
    }

    func start(style newStyle: CatPawStyle) {
        let styleChanged = newStyle != style
        style = newStyle
        isRunning = true
        isHidden = false
        if bodyLayer.contents == nil || styleChanged {
            bodyLayer.contents = Self.loadImage(
                "cat-\(style.rawValue)-body")?.cgImage
            headLayer.contents = Self.loadImage(
                "cat-\(style.rawValue)-head")?.cgImage
            let arm = Self.loadImage(
                "arm-\(style.rawValue)")?.cgImage
            for layer in shaftLayers + pawLayers {
                layer.contents = arm
            }
        }
        if bodyClipView.superview == nil {
            // Order is the stack: flash, body, arms,
            // head. Sublayer/subview adds interleave in
            // call order on the same parent layer.
            layer.addSublayer(highlightLayer)
            bodySinkLayer.addSublayer(bodyLayer)
            bodyClipView.layer.addSublayer(bodySinkLayer)
            addSubview(bodyClipView)
            for index in 0..<2 {
                armContainers[index].addSublayer(
                    shaftLayers[index])
                armContainers[index].addSublayer(
                    pawLayers[index])
                armContainer.addSublayer(armContainers[index])
            }
            layer.addSublayer(armContainer)
            pupilGroup.addSublayer(pupilLayer)
            pupilGroup.addSublayer(highlightDotLayer)
            headLayer.addSublayer(pupilGroup)
            headSinkLayer.addSublayer(headLayer)
            headClipView.layer.addSublayer(headSinkLayer)
            addSubview(headClipView)
        }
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
        armContainer.removeFromSuperlayer()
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
        headLayer.removeAllAnimations()
        headLayer.transform = CATransform3DIdentity
        headLayer.contents = nil
        headLayer.removeFromSuperlayer()
        headSinkLayer.removeAllAnimations()
        headSinkLayer.transform = CATransform3DIdentity
        headSinkLayer.removeFromSuperlayer()
        pupilGroup.removeAllAnimations()
        pupilGroup.transform = CATransform3DIdentity
        pupilGroup.removeFromSuperlayer()
        pupilLayer.removeFromSuperlayer()
        highlightDotLayer.removeFromSuperlayer()
        gazeOffset = .zero
        isDucked = false
        sinkOffset = 0
        builtWidth = 0
        isHidden = true
    }

    private func layoutCat() {
        builtWidth = bounds.width
        for clip in [bodyClipView, headClipView] {
            clip.frame = CGRect(
                x: 0, y: 0, width: bounds.width,
                height: duckMaskHeight)
            // The clip views NEVER move: transforming a
            // clip view moves its clipping window with
            // the cat, so the sunk cat stayed fully
            // visible sitting on the O/P keys instead
            // of submerging behind them (user screenshot
            // 2026-12-15). The sink lives on the inner
            // sink layers; the clip line stays at y=57.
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
        // pose splays slightly outward, paws on the
        // O/P key tops beside the bell.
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
        highlightLayer.fillColor = UIColor(
            red: 1.0, green: 0.45, blue: 0.62, alpha: 1).cgColor
        highlightLayer.opacity = 0
        layoutPupils()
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
        // Normalize by the longer side from the O/P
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
    func pat(keyFrame: CGRect) {
        guard isRunning, bounds.width > 0 else { return }
        // Wake first, same beat: the cat rises back
        // through the clip line while the pat proceeds.
        wake()
        scheduleIdle()
        if abs(bounds.width - builtWidth) > 1 { layoutCat() }
        patGeneration += 1
        let generation = patGeneration
        restoreWork?.cancel()

        let target = CGPoint(x: keyFrame.midX, y: keyFrame.midY)
        lookAt(keyCenter: target)
        let side: CGFloat = target.x < centerX ? -1 : 1
        let armIndex = side < 0 ? 0 : 1
        let container = armContainers[armIndex]
        let shaft = shaftLayers[armIndex]
        let paw = pawLayers[armIndex]
        let origin = shoulder(side: side)
        // Rotation.z turns the down vector to
        // (-sin, cos), so pointing at the key takes
        // theta = atan2(-dx, dy). No swing clamp: the
        // paw must reach far keys too, and the cropped
        // root stays buried under the head at any angle.
        let dx = target.x - origin.x
        let dy = target.y - origin.y
        let swing = atan2(-dx, dy)
        // Shaft stretches so the paw tip lands on the
        // key center; the paw itself never stretches.
        let reach = max(restLegLength, hypot(dx, dy))
        let shaftScale = max(restShaftScale,
            (reach - pawHeight) / shaftHeight)
        let pawY = shaftHeight * shaftScale
        // Redirect from the arm's actual presentation
        // values, not from rest or the last target:
        // restarting elsewhere made the hand teleport
        // (user 2026-12-15).
        let restAngle = -side * restSplay
        let startAngle = container.presentation()?
            .value(forKeyPath: "transform.rotation.z")
            as? CGFloat ?? restAngle
        let startScale = shaft.presentation()?
            .value(forKeyPath: "transform.scale.y")
            as? CGFloat ?? restShaftScale
        let startPawY = paw.presentation()?.position.y
            ?? shaftHeight * restShaftScale
        let startPawScale = paw.presentation()?
            .value(forKeyPath: "transform.scale.y")
            as? CGFloat ?? restPawScale
        armAngleAnimation.values = [
            startAngle, swing, swing, restAngle,
        ]
        armLengthAnimation.values = [
            startScale, shaftScale, shaftScale,
            restShaftScale,
        ]
        pawPositionAnimation.values = [
            startPawY, pawY, pawY,
            shaftHeight * restShaftScale,
        ]
        pawScaleAnimation.values = [
            startPawScale, 1, 1, restPawScale,
        ]
        container.transform = CATransform3DMakeRotation(
            restAngle, 0, 0, 1)
        container.removeAnimation(forKey: "patSwing")
        container.add(armAngleAnimation, forKey: "patSwing")
        shaft.transform = CATransform3DMakeScale(
            1, restShaftScale, 1)
        shaft.removeAnimation(forKey: "patLength")
        shaft.add(armLengthAnimation, forKey: "patLength")
        paw.position = CGPoint(
            x: 0, y: shaftHeight * restShaftScale)
        paw.transform = CATransform3DMakeScale(
            1, restPawScale, 1)
        paw.removeAnimation(forKey: "patPawY")
        paw.removeAnimation(forKey: "patPawScale")
        paw.add(pawPositionAnimation, forKey: "patPawY")
        paw.add(pawScaleAnimation, forKey: "patPawScale")
        // The other arm, if it was mid-pat from the
        // previous press, settles back to its short
        // rest leg instead of snapping.
        let otherIndex = 1 - armIndex
        let otherSide: CGFloat = side < 0 ? 1 : -1
        let other = armContainers[otherIndex]
        if other.animation(forKey: "patSwing") != nil {
            let returns = armReturnAnimations[otherIndex]
            let layers: [CALayer] = [
                other, shaftLayers[otherIndex],
                pawLayers[otherIndex], pawLayers[otherIndex],
            ]
            let froms: [CGFloat] = [
                other.presentation()?
                    .value(forKeyPath: "transform.rotation.z")
                    as? CGFloat ?? -otherSide * restSplay,
                shaftLayers[otherIndex].presentation()?
                    .value(forKeyPath: "transform.scale.y")
                    as? CGFloat ?? restShaftScale,
                pawLayers[otherIndex].presentation()?
                    .position.y
                    ?? shaftHeight * restShaftScale,
                pawLayers[otherIndex].presentation()?
                    .value(forKeyPath: "transform.scale.y")
                    as? CGFloat ?? restPawScale,
            ]
            let tos: [CGFloat] = [
                -otherSide * restSplay, restShaftScale,
                shaftHeight * restShaftScale, restPawScale,
            ]
            for i in 0..<4 {
                returns[i].fromValue = froms[i]
                returns[i].toValue = tos[i]
            }
            other.transform = CATransform3DMakeRotation(
                tos[0], 0, 0, 1)
            shaftLayers[otherIndex].transform =
                CATransform3DMakeScale(1, restShaftScale, 1)
            pawLayers[otherIndex].position = CGPoint(
                x: 0, y: tos[2])
            pawLayers[otherIndex].transform =
                CATransform3DMakeScale(1, restPawScale, 1)
            for key in ["patSwing", "patLength",
                        "patPawY", "patPawScale",
                        "patReturn"] {
                for layer in layers {
                    layer.removeAnimation(forKey: key)
                }
            }
            for i in 0..<4 {
                layers[i].add(returns[i],
                              forKey: "patReturn\(i)")
            }
        }
        // Head tilts around the neck toward the key,
        // proportional to horizontal distance. Positive
        // rotation.z tips the top of the head right.
        let tilt = max(-1, min(1,
            (target.x - centerX)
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
        // y=57 one after another (user 2026-12-15).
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
        // good -- cat sunk on O/P, hands never reach.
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
    /// separates, while the clip views stay fixed at
    /// y=57 -- that fixed clip line is what makes the
    /// parts submerge behind the O/P keys one after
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

    private static func loadImage(_ name: String) -> UIImage? {
        UIImage(named: name)
    }
}
