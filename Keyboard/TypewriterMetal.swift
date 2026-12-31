import QuartzCore
import UIKit
import simd

/// Layout snapshot the mechanism view hands the
/// engine: view-point geometry, 1:1 with the
/// scene world (z=0 is the comb plane, behind
/// the UIKit caps, so a rod can never paint
/// over a key face -- the caps are sibling
/// views above the whole metal layer).
/// bandStart/bandEnd bound the W-O comb band,
/// combTopY is the hairpin bend top (in the
/// reserved strip above the Q row), footY the
/// bottom strip where every rod ends in a hook
/// foot, gapYs the row-gap centres where rod
/// hinge joints sit.
struct TypewriterSceneLayout {
    var bounds: CGRect
    var bandStart: CGFloat
    var bandEnd: CGFloat
    var combTopY: CGFloat
    var footY: CGFloat
    var gapYs: [CGFloat]
    var keys: [(id: ObjectIdentifier, frame: CGRect)]
    var spaceFrame: CGRect?
    var rodWidth: CGFloat
}

/// Real 3D typewriter linkage on the shared
/// hand-written Metal renderer (MetalScene.swift;
/// SceneKit priced +27-32MB on device and was
/// abandoned). This file is only the linkage:
/// node construction, press animation, colours.
/// Renderer, pipeline, geometry and display
/// link are shared with the Christmas scene.
///
/// Reference-video layout (user 2026-12-31,
/// 1:1): every rod vertical and parallel, zero
/// diagonals. A comb of ~17 thin hairpin rods
/// (inverted U: two legs ~3.8pt apart + small
/// bend on top) stands in the W-O band, bends
/// in the strip above the Q row, legs hanging
/// the full height behind the caps to hook feet
/// in the bottom strip, hinge joints where the
/// legs cross the row gaps. Every key (letters,
/// shift, delete, bottom row) owns one vertical
/// rod from under its cap straight down to the
/// bottom strip -- edge keys included, their
/// rods run in the side gaps and never dangle.
/// No holes, no fan, no shared diagonal levers.
/// Pressing a key sinks its own rod down/back
/// and lifts the nearest hairpin ~3pt with its
/// bend coming toward the viewer (true Z),
/// segments flexing foot-first with phase lag;
/// release springs back. The space bar
/// compresses its two spring hinges. Motion
/// math lives in Shared/TypewriterLeverMath.
/// Renders only while animating.
final class TypewriterMetalEngine: NSObject {
    /// False when Metal/shader/pipeline setup
    /// failed; the mechanism view then falls back
    /// to the 2D static drawing.
    private(set) var isViable = false

    private var layout: TypewriterSceneLayout
    private weak var host: UIView?
    private let renderer: MetalSceneRenderer
    private var root: MetalNode { renderer.root }

    private enum Mat: Int {
        case rod, joint, plate, coil, shadow
    }

    /// One comb hairpin: nested segment pivots
    /// foot to bend (pivots[0] is the root at
    /// the hook foot), flexed with phase lag.
    private struct Hairpin {
        var root: MetalNode
        var pivots: [MetalNode]
        var weights: [Double]
        var base: SIMD3<Float>
    }
    private var hairpins: [Hairpin] = []
    private var combCenters: [CGFloat] = []
    private var hairpinSegK: [Int: [Double]] = [:]
    private var hairpinCounter =
        LeverRefCounter<Int>()
    private var keyHairpin:
        [ObjectIdentifier: Int] = [:]
    private var keyRods:
        [ObjectIdentifier: (node: MetalNode,
                            base: SIMD3<Float>)] = [:]
    private var keyRodK: [ObjectIdentifier: Double] = [:]
    private var springPlates:
        [(node: MetalNode, base: SIMD3<Float>)] = []
    private var springCoils:
        [(node: MetalNode, base: SIMD3<Float>,
          centreX: Float)] = []
    private var springRivets:
        [(node: MetalNode, base: SIMD3<Float>,
          centreX: Float)] = []
    private var springHangers:
        [(node: MetalNode, base: SIMD3<Float>)] = []
    private var spaceK: Double = 0
    private var pressedKeys: Set<ObjectIdentifier> = []

    private struct Anim {
        var tag: String
        var from: Double
        var target: Double
        var pressed: Bool
        var start: CFTimeInterval
        var duration: Double
        var apply: (Double, Double) -> Void
    }
    private var anims: [Anim] = []

    init(layout: TypewriterSceneLayout, host: UIView) {
        self.layout = layout
        self.host = host
        renderer = MetalSceneRenderer(
            host: host, onTop: false)
        super.init()
        isViable = renderer.isViable
        guard isViable else { return }
        renderer.worldSize = layout.bounds.size
        renderer.onFirstFrame = {
            PerfLog.recordLifecycle(
                "typewriter3dFirstFrame")
        }
        renderer.onTick = { [weak self] now in
            self?.tick(now) ?? false
        }
        updateColors()
        buildNodes()
        renderer.requestFrame()
    }

    /// Full teardown via the shared renderer;
    /// the mechanism view logs the probe after.
    func teardown() {
        anims = []
        renderer.teardown()
        hairpins = []
        combCenters = []
        hairpinSegK = [:]
        hairpinCounter.reset()
        keyHairpin = [:]
        keyRods = [:]
        keyRodK = [:]
        springPlates = []
        springCoils = []
        springRivets = []
        springHangers = []
        pressedKeys = []
        isViable = false
    }

    func update(layout: TypewriterSceneLayout) {
        self.layout = layout
        hairpinSegK = [:]
        hairpinCounter.reset()
        keyHairpin = [:]
        keyRodK = [:]
        spaceK = 0
        anims = []
        pressedKeys = []
        renderer.worldSize = layout.bounds.size
        if let host {
            renderer.resize(to: host.bounds)
        }
        buildNodes()
        renderer.requestFrame()
    }

    func updateColors() {
        func rgba(_ c: UIColor) -> SIMD4<Float> {
            var r: CGFloat = 0, g: CGFloat = 0
            var b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            return SIMD4(Float(r), Float(g),
                         Float(b), Float(a))
        }
        // Body is light grey day and night
        // (reference), rods dark steel with a
        // metal specular in both modes.
        renderer.setMaterial(
            Mat.rod.rawValue,
            color: rgba(KeyStyle.metalDarkColor),
            specular: 0.55, exponent: 36)
        renderer.setMaterial(
            Mat.joint.rawValue,
            color: rgba(KeyStyle.metalColor),
            specular: 0.7, exponent: 48)
        renderer.setMaterial(
            Mat.plate.rawValue,
            color: rgba(KeyStyle.metalDarkColor),
            specular: 0.4, exponent: 24)
        renderer.setMaterial(
            Mat.coil.rawValue,
            color: rgba(KeyStyle.holeRodColor),
            specular: 0.65, exponent: 48)
        renderer.setMaterial(
            Mat.shadow.rawValue,
            color: SIMD4(0, 0, 0, 1),
            specular: 0, exponent: 1)
        renderer.ambient = 0.38
        renderer.keyIntensity = 1.15
        renderer.requestFrame()
    }

    // MARK: - Press motion

    func setPressed(id: ObjectIdentifier,
                    frame: CGRect, pressed: Bool) {
        if pressed {
            guard pressedKeys.insert(id).inserted
            else { return }
        } else {
            guard pressedKeys.remove(id) != nil
            else { return }
        }
        // Space bar (widest key; the press hook
        // covers it as a KeyButton) drives the
        // spring hinges only -- no rod, no lift.
        if frame.width > 110 {
            animate(tag: "space", from: spaceK,
                    pressed: pressed) { [weak self] k, _ in
                self?.spaceK = k
                self?.applySpace(k: k)
            }
            return
        }
        // The key's own vertical rod sinks down
        // and back under the press.
        if keyRods[id] != nil {
            animate(tag: "rod\(id)",
                    from: keyRodK[id] ?? 0,
                    pressed: pressed) { [weak self] k, _ in
                self?.keyRodK[id] = k
                self?.applyKeyRod(id, k: k)
            }
        }
        // The nearest comb hairpin lifts. Two
        // keys mapping to one hairpin share it
        // by reference count: it drops only when
        // the last of them releases.
        let index: Int?
        if pressed {
            index = TypewriterLeverMath
                .nearestCombIndex(
                    x: Double(frame.midX),
                    centers: combCenters
                        .map { Double($0) })
            keyHairpin[id] = index
        } else {
            index = keyHairpin.removeValue(
                forKey: id)
        }
        guard let index,
              index < hairpins.count else { return }
        let crossed = pressed
            ? hairpinCounter.press(index)
            : hairpinCounter.release(index)
        guard crossed else { return }
        let hairpin = hairpins[index]
        let fromSegs = hairpinSegK[index]
            ?? [Double](repeating: 0,
                         count: hairpin.pivots.count)
        let target = pressed ? 1.0 : 0.0
        animate(tag: "hairpin\(index)",
                from: fromSegs.first ?? 0,
                pressed: pressed) { [weak self] _, u in
            guard let self else { return }
            var segs: [Double] = []
            for i in 0..<hairpin.pivots.count {
                let phase = TypewriterLeverMath
                    .segmentPhase(
                        u, segment: i,
                        count: hairpin.pivots.count)
                let p = pressed
                    ? TypewriterLeverMath
                        .pressK(phase)
                    : 1 - TypewriterLeverMath
                        .releaseK(phase)
                let from = i < fromSegs.count
                    ? fromSegs[i] : 0
                segs.append(
                    from + (target - from) * p)
            }
            self.hairpinSegK[index] = segs
            self.applyHairpin(index, segK: segs)
        }
    }

    /// Press 0.17s soft ease-out-back, release
    /// 0.42s spring. The shared display link
    /// runs only while an animation is in flight
    /// (or one static frame is owed), then stops.
    private func animate(
        tag: String, from: Double, pressed: Bool,
        apply: @escaping (Double, Double) -> Void
    ) {
        anims.removeAll { $0.tag == tag }
        anims.append(Anim(
            tag: tag, from: from,
            target: pressed ? 1 : 0,
            pressed: pressed,
            start: CACurrentMediaTime(),
            duration: pressed ? 0.17 : 0.42,
            apply: apply))
        renderer.requestFrame()
    }

    private func tick(_ now: CFTimeInterval) -> Bool {
        var remaining: [Anim] = []
        for anim in anims {
            let u = min(
                (now - anim.start) / anim.duration, 1)
            let p = anim.pressed
                ? TypewriterLeverMath.pressK(u)
                : 1 - TypewriterLeverMath.releaseK(u)
            anim.apply(
                anim.from + (anim.target - anim.from) * p,
                u)
            if u < 1 {
                remaining.append(anim)
            } else {
                anim.apply(anim.target, 1)
            }
        }
        anims = remaining
        return !anims.isEmpty
    }

    /// Hairpin lift: whole rod rises ~3pt, each
    /// segment flexes toward the viewer (true Z)
    /// foot-first with phase lag, so the bend
    /// comes out toward the eye instead of the
    /// rod sliding as one stiff plank.
    private func applyHairpin(
        _ index: Int, segK: [Double]
    ) {
        guard index < hairpins.count else { return }
        let hairpin = hairpins[index]
        let topK = Float(segK.last ?? 0)
        hairpin.root.pos = SIMD3(
            hairpin.base.x,
            hairpin.base.y + 3 * topK,
            hairpin.base.z + 2 * topK)
        for (i, pivot) in hairpin.pivots.enumerated() {
            let k = i < segK.count ? segK[i] : 0
            pivot.eulerX = Float(
                0.11 * hairpin.weights[i] * k)
        }
    }

    /// Key rod under press: down 3pt, back 5pt,
    /// foot trailing further back (small x-axis
    /// flex), so the segment at the cap visibly
    /// works -- not just the cap sinking.
    private func applyKeyRod(
        _ id: ObjectIdentifier, k: Double
    ) {
        guard let entry = keyRods[id] else { return }
        entry.node.pos = SIMD3(
            entry.base.x,
            entry.base.y - Float(3 * k),
            entry.base.z - Float(5 * k))
        entry.node.eulerX = Float(0.05 * k)
    }

    /// Space springs: plates press down with the
    /// bar, coils compress (ring height squashes,
    /// pitch tightens to centre), hangers follow.
    /// Release overshoot stretches past rest.
    private func applySpace(k: Double) {
        let f = Float(k)
        for plate in springPlates {
            plate.node.pos = SIMD3(
                plate.base.x,
                plate.base.y - 3.2 * f,
                plate.base.z)
        }
        for coil in springCoils {
            coil.node.pos = SIMD3(
                coil.centreX
                    + (coil.base.x - coil.centreX)
                        * (1 - 0.16 * f),
                coil.base.y - 1.6 * f,
                coil.base.z)
            coil.node.scale = SIMD3(
                4.2, 4.2 * (1 - 0.30 * f), 4.2)
        }
        for rivet in springRivets {
            rivet.node.pos = SIMD3(
                rivet.centreX
                    + (rivet.base.x - rivet.centreX)
                        * (1 - 0.16 * f),
                rivet.base.y - 1.6 * f,
                rivet.base.z)
        }
        for hanger in springHangers {
            hanger.node.pos = SIMD3(
                hanger.base.x,
                hanger.base.y - 3.2 * f,
                hanger.base.z)
            hanger.node.scale.y = 22 * (1 - 0.12 * f)
        }
    }

    // MARK: - Scene construction

    private var worldW: CGFloat { layout.bounds.width }
    private var worldH: CGFloat { layout.bounds.height }
    private func wx(_ x: CGFloat) -> Float {
        Float(x - worldW / 2)
    }
    private func wy(_ y: CGFloat) -> Float {
        Float(worldH / 2 - y)
    }

    /// Small horizontal hook foot where a rod
    /// ends in the bottom strip.
    private func addHookFoot(
        to parent: MetalNode, rodR: Float
    ) {
        let hook = parent.add(
            MetalNode(geo: .cylinder,
                      mat: Mat.rod.rawValue))
        hook.pos = SIMD3(0, -1, 0)
        hook.eulerZ = Float.pi / 2
        hook.scale = SIMD3(rodR * 0.9, 5, rodR * 0.9)
        let knob = parent.add(
            MetalNode(geo: .sphere,
                      mat: Mat.joint.rawValue))
        knob.scale = SIMD3(1.7, 1.7, 1.7)
    }

    private func buildNodes() {
        root.children = []
        hairpins = []
        hairpinSegK = [:]
        hairpinCounter.reset()
        keyHairpin = [:]
        keyRods = [:]
        springPlates = []
        springCoils = []
        springRivets = []
        springHangers = []
        let rodR = Float(layout.rodWidth / 2)
        let gaps = layout.gapYs.map { Double($0) }

        // Key rods first (z=-2, behind the comb):
        // one vertical rod per key from under the
        // cap to the bottom strip, hinge joints
        // in the row gaps it crosses, hook foot.
        // Edge keys' rods run in the side gaps
        // the whole way down.
        for key in layout.keys
        where key.frame.width <= 110 {
            let topY = key.frame.maxY - 3
            let pieces = TypewriterLeverMath
                .verticalSegments(
                    topY: Double(topY),
                    bottomY: Double(layout.footY),
                    gapYs: gaps)
            guard !pieces.isEmpty else { continue }
            let node = root.add(MetalNode())
            let base = SIMD3(
                wx(key.frame.midX), wy(topY), -2)
            node.pos = base
            for (i, piece) in pieces.enumerated() {
                let len = CGFloat(piece.y1 - piece.y0)
                let cyl = node.add(
                    MetalNode(geo: .cylinder,
                              mat: Mat.rod.rawValue))
                cyl.pos = SIMD3(
                    0,
                    -Float((CGFloat(piece.y0)
                            + len / 2) - topY),
                    0)
                cyl.scale = SIMD3(
                    rodR, Float(len + 2), rodR)
                if i > 0 {
                    let joint = node.add(
                        MetalNode(
                            geo: .sphere,
                            mat: Mat.joint.rawValue))
                    joint.pos = SIMD3(
                        0,
                        -Float(CGFloat(piece.y0)
                               - topY),
                        0)
                    joint.scale = SIMD3(1.7, 1.7, 1.7)
                }
            }
            let foot = node.add(MetalNode())
            foot.pos = SIMD3(
                0, -Float(layout.footY - topY), 0)
            addHookFoot(to: foot, rodR: rodR)
            keyRods[key.id] = (node, base)
        }

        // Comb: ~17 hairpins in the W-O band.
        // Legs 3.8pt apart hang from the bend
        // (top in the strip above the Q row) to
        // hook feet in the bottom strip, segmented
        // at the row gaps with hinge joints; the
        // bend is a small semicircle of short
        // cylinders. Nested pivots foot to bend
        // carry the press flex.
        combCenters = TypewriterLeverMath
            .combCenters(
                count: TypewriterLeverMath.combCount,
                bandStart: Double(layout.bandStart),
                bandEnd: Double(layout.bandEnd))
            .map { CGFloat($0) }
        let legHalf: CGFloat = 1.9
        let bendCentreY = layout.combTopY + legHalf
        let pieces = TypewriterLeverMath
            .verticalSegments(
                topY: Double(bendCentreY),
                bottomY: Double(layout.footY),
                gapYs: gaps)
        for cx in combCenters {
            // Soft shadow strip on the back plane.
            let shadow = root.add(
                MetalNode(geo: .box,
                          mat: Mat.shadow.rawValue))
            shadow.pos = SIMD3(
                wx(cx) + 4,
                wy((bendCentreY + layout.footY) / 2)
                    - 4,
                -18)
            shadow.scale = SIMD3(
                3.4,
                Float(layout.footY - bendCentreY),
                0.5)
            shadow.alpha = 0.10
            shadow.shade = .unlit

            let hairpinRoot = root.add(MetalNode())
            let base = SIMD3(
                wx(cx), wy(layout.footY), 0)
            hairpinRoot.pos = base
            var pivots: [MetalNode] = []
            var parent = hairpinRoot
            // Pieces bottom to top; each pivot sits
            // at its piece's bottom end, the next
            // pivot one piece-length above it.
            for (i, piece) in pieces.reversed()
                .enumerated() {
                let len = CGFloat(piece.y1 - piece.y0)
                let pivot: MetalNode
                if i == 0 {
                    pivot = hairpinRoot
                } else {
                    pivot = parent.add(MetalNode())
                    let prevLen = CGFloat(
                        pieces[pieces.count - i].y1
                            - pieces[pieces.count - i].y0)
                    pivot.pos = SIMD3(
                        0, Float(prevLen), 0)
                }
                pivots.append(pivot)
                for side in [-legHalf, legHalf] {
                    let leg = pivot.add(
                        MetalNode(
                            geo: .cylinder,
                            mat: Mat.rod.rawValue))
                    leg.pos = SIMD3(
                        Float(side), Float(len / 2), 0)
                    leg.scale = SIMD3(
                        rodR, Float(len + 2), rodR)
                }
                if i > 0 {
                    // Hinge joints in the row gap.
                    for side in [-legHalf, legHalf] {
                        let joint = pivot.add(
                            MetalNode(
                                geo: .sphere,
                                mat: Mat.joint
                                    .rawValue))
                        joint.pos = SIMD3(
                            Float(side), 0, 0)
                        joint.scale = SIMD3(
                            1.6, 1.6, 1.6)
                    }
                }
                parent = pivot
            }
            addHookFoot(to: hairpinRoot, rodR: rodR)
            // Bend: semicircle arc over the top
            // pivot (which sits at bendCentreY).
            let bend = parent.add(MetalNode())
            let topLen = CGFloat(
                pieces.first.map { $0.y1 - $0.y0 }
                    ?? 0)
            bend.pos = SIMD3(0, Float(topLen), 0)
            let arcSteps = 4
            var prev = SIMD2<Float>(
                -Float(legHalf), 0)
            for step in 1...arcSteps {
                let theta = Double.pi
                    * (1 - Double(step)
                        / Double(arcSteps))
                let point = SIMD2<Float>(
                    Float(Double(legHalf)
                          * cos(theta)),
                    Float(Double(legHalf)
                          * sin(theta)))
                let dx = point.x - prev.x
                let dy = point.y - prev.y
                let segLen = (dx * dx + dy * dy)
                    .squareRoot()
                let cyl = bend.add(
                    MetalNode(geo: .cylinder,
                              mat: Mat.rod.rawValue))
                cyl.pos = SIMD3(
                    (prev.x + point.x) / 2,
                    (prev.y + point.y) / 2, 0)
                cyl.eulerZ = -atan2(dx, dy)
                cyl.scale = SIMD3(
                    rodR, segLen + 1.2, rodR)
                prev = point
            }
            hairpins.append(Hairpin(
                root: hairpinRoot,
                pivots: pivots,
                weights: TypewriterLeverMath
                    .segmentWeights(
                        count: pivots.count),
                base: base))
        }

        buildSprings(rodR: rodR)
    }

    private func buildSprings(rodR: Float) {
        guard let space = layout.spaceFrame else {
            return
        }
        let top = space.maxY - 2
        for fx in [space.midX - space.width * 0.28,
                   space.midX + space.width * 0.28] {
            let plate = root.add(
                MetalNode(geo: .box, mat: Mat.plate.rawValue))
            plate.pos = SIMD3(wx(fx),
                              wy(top + 6.5), -2)
            plate.scale = SIMD3(28, 13, 2.5)
            springPlates.append((plate, plate.pos))
            for i in 0..<5 {
                let coil = root.add(
                    MetalNode(geo: .torus, mat: Mat.coil.rawValue))
                coil.pos = SIMD3(
                    wx(fx - 8 + CGFloat(i) * 4),
                    wy(top + 6.5), 0.5)
                coil.eulerZ = Float.pi / 2
                coil.scale = SIMD3(4.2, 4.2, 4.2)
                springCoils.append(
                    (coil, coil.pos, wx(fx)))
            }
            for rx in [fx - 11.5, fx + 11.5] {
                let rivet = root.add(
                    MetalNode(geo: .sphere, mat: Mat.coil.rawValue))
                rivet.pos = SIMD3(
                    wx(rx), wy(top + 6.5), 0.5)
                rivet.scale = SIMD3(1.6, 1.6, 1.6)
                springRivets.append(
                    (rivet, rivet.pos, wx(fx)))
            }
            for hx in [fx - 17, fx + 17] {
                let hanger = root.add(
                    MetalNode(geo: .cylinder, mat: Mat.rod.rawValue))
                hanger.pos = SIMD3(
                    wx(hx), wy(top + 11), -2)
                hanger.scale = SIMD3(rodR, 22, rodR)
                springHangers.append(
                    (hanger, hanger.pos))
            }
        }
    }

}
