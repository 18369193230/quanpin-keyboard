import QuartzCore
import UIKit
import simd

/// Layout snapshot the mechanism view hands the
/// engine: view-point geometry, 1:1 with the
/// scene world (z=0 is the rod plane, behind the
/// UIKit caps, so a rod can never paint over a
/// key face -- the caps are sibling views above
/// the whole metal layer). bandStart/bandEnd
/// bound the W-O hole band; gapYs are the
/// row-gap centres where lever hinges sit.
struct TypewriterSceneLayout {
    var bounds: CGRect
    var bandStart: CGFloat
    var bandEnd: CGFloat
    var holeY: CGFloat
    var bottomRowY: CGFloat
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
/// Type-basket fan layout: every letter key plus
/// shift and delete owns one lever, from its
/// foot joint behind the cap, through hinge
/// segments at the row gaps, fanning inward to
/// its own hole in the W-O band. Press that key
/// and that lever's head lifts out of that hole
/// toward the viewer while the foot presses
/// down and back; segments flex foot-first with
/// phase lag. Bottom-row keys keep a plain
/// stem; the space bar compresses its springs.
/// Motion math lives in Shared/TypewriterLeverMath.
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
        case rod, head, rim, bore, plate, coil,
             shadow
    }

    private struct Lever {
        var pivots: [MetalNode]
        var weights: [Double]
        var totalAngle: Double
        var footBase: SIMD3<Float>
        var footBack: Float
        var topCylinder: MetalNode
        var topSegLen: CGFloat
        var topDirX: Float
        var topDirY: Float
        var head: MetalNode
        var headBase: SIMD3<Float>
        var headShadow: MetalNode
        var extensionPt: CGFloat
    }
    private var levers: [ObjectIdentifier: Lever] = [:]
    private var leverSegK:
        [ObjectIdentifier: [Double]] = [:]
    private var stemNodes:
        [ObjectIdentifier: (node: MetalNode,
                            base: SIMD3<Float>)] = [:]
    private var stemK: [ObjectIdentifier: Double] = [:]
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
        levers = [:]
        leverSegK = [:]
        stemNodes = [:]
        springPlates = []
        springCoils = []
        springRivets = []
        springHangers = []
        pressedKeys = []
        isViable = false
    }

    func update(layout: TypewriterSceneLayout) {
        self.layout = layout
        leverSegK = [:]
        stemK = [:]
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
        renderer.setMaterial(
            Mat.rod.rawValue,
            color: rgba(KeyStyle.metalDarkColor),
            specular: 0.55, exponent: 36)
        renderer.setMaterial(
            Mat.head.rawValue,
            color: rgba(KeyStyle.metalLightColor),
            specular: 0.85, exponent: 64)
        renderer.setMaterial(
            Mat.rim.rawValue,
            color: rgba(KeyStyle.metalColor),
            specular: 0.7, exponent: 48)
        renderer.setMaterial(
            Mat.bore.rawValue,
            color: rgba(UIColor(
                white: KeyStyle.darkMode ? 0.02 : 0.10,
                alpha: 1)),
            specular: 0.05, exponent: 4)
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
        renderer.ambient =
            KeyStyle.darkMode ? 0.30 : 0.38
        renderer.keyIntensity =
            KeyStyle.darkMode ? 0.95 : 1.15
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
        // Space bar (widest key; the lever hook
        // covers it as a KeyButton) drives the
        // spring hinges only -- no rod head.
        if frame.width > 100 {
            animate(tag: "space", from: spaceK,
                    pressed: pressed) { [weak self] k, _ in
                self?.spaceK = k
                self?.applySpace(k: k)
            }
            return
        }
        if let lever = levers[id] {
            let fromSegs = leverSegK[id]
                ?? [Double](repeating: 0,
                             count: lever.pivots.count)
            let target = pressed ? 1.0 : 0.0
            animate(tag: "key\(id)",
                    from: fromSegs.first ?? 0,
                    pressed: pressed) { [weak self] _, u in
                guard let self else { return }
                var segs: [Double] = []
                for i in 0..<lever.pivots.count {
                    let phase = TypewriterLeverMath
                        .segmentPhase(
                            u, segment: i,
                            count: lever.pivots.count)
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
                self.leverSegK[id] = segs
                self.applyLever(id, segK: segs)
            }
            return
        }
        if stemNodes[id] != nil {
            animate(tag: "key\(id)",
                    from: stemK[id] ?? 0,
                    pressed: pressed) { [weak self] k, _ in
                self?.stemK[id] = k
                self?.applyStem(id, k: k)
            }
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

    private func applyLever(
        _ id: ObjectIdentifier, segK: [Double]
    ) {
        guard let lever = levers[id] else { return }
        let footK = Float(segK.first ?? 0)
        lever.pivots[0].pos = SIMD3(
            lever.footBase.x,
            lever.footBase.y - 3 * footK,
            lever.footBase.z
                + lever.footBack * footK)
        for (i, pivot) in lever.pivots.enumerated() {
            let k = i < segK.count ? segK[i] : 0
            pivot.eulerX = Float(
                lever.totalAngle
                    * lever.weights[i] * k)
        }
        // Top segment telescopes out of its hinge
        // guide: head rises toward the viewer
        // instead of foreshortening down. Its
        // shadow grows and fades as it lifts.
        let topK = segK.last ?? 0
        let ext = lever.extensionPt * CGFloat(topK)
        let len = lever.topSegLen
        let scale = Float((len + ext) / len)
        lever.head.pos = lever.headBase * scale
        lever.topCylinder.scale.y =
            Float(len + 3 + ext)
        lever.topCylinder.pos = SIMD3(
            lever.topDirX * Float((len + ext) / 2),
            lever.topDirY * Float((len + ext) / 2),
            0)
        let shadowR = Float(4 + 3 * topK)
        lever.headShadow.scale =
            SIMD3(shadowR, shadowR, 1)
        lever.headShadow.alpha =
            Float(0.30 - 0.12 * topK)
    }

    private func applyStem(
        _ id: ObjectIdentifier, k: Double
    ) {
        guard let entry = stemNodes[id] else { return }
        entry.node.pos = SIMD3(
            entry.base.x,
            entry.base.y - Float(3.5 * k),
            entry.base.z - Float(4 * k))
        entry.node.eulerX = Float(0.14 * k)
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

    private func buildNodes() {
        root.children = []
        levers = [:]
        stemNodes = [:]
        springPlates = []
        springCoils = []
        springRivets = []
        springHangers = []
        let rodR = Float(layout.rodWidth / 2)

        // Lever keys: letter rows + shift + delete
        // (above the bottom row, space excluded by
        // width). Sorted by midX so hole order
        // matches key order and rods never cross;
        // ties (A over shift) upper key first.
        let leverKeys = layout.keys
            .filter {
                $0.frame.width <= 100
                    && $0.frame.midY
                        < layout.bottomRowY - 10
            }
            .sorted {
                if abs($0.frame.midX
                       - $1.frame.midX) > 1 {
                    return $0.frame.midX
                        < $1.frame.midX
                }
                return $0.frame.midY < $1.frame.midY
            }
        let holes = TypewriterLeverMath
            .holePositions(
                count: leverKeys.count,
                bandStart: Double(layout.bandStart),
                bandEnd: Double(layout.bandEnd))

        for (index, key) in leverKeys.enumerated() {
            let holeX = CGFloat(holes[index])
            // Hole: bore disc + rim torus, sized to
            // the ~9.3pt hole pitch (rim outer
            // diameter 8.2, bore 6.4, head 4.4).
            let bore = root.add(MetalNode(geo: .disc, mat: Mat.bore.rawValue))
            bore.pos = SIMD3(wx(holeX),
                             wy(layout.holeY), -1.6)
            bore.scale = SIMD3(3.2, 3.2, 1)
            let rim = root.add(MetalNode(geo: .torus, mat: Mat.rim.rawValue))
            rim.pos = SIMD3(wx(holeX),
                            wy(layout.holeY), -0.6)
            rim.eulerX = Float.pi / 2
            rim.scale = SIMD3(3.4, 3.4, 3.4)

            let footY = key.frame.maxY + 5
            // Rod shadow on the back plane, offset
            // down-right; head shadow grows/fades
            // with lift in applyLever.
            let shadowLen = Float(
                (footY - layout.holeY) * 1.02)
            let rodShadow = root.add(
                MetalNode(geo: .box, mat: Mat.shadow.rawValue))
            rodShadow.pos = SIMD3(
                wx((key.frame.midX + holeX) / 2) + 5,
                wy((footY + layout.holeY) / 2) - 5,
                -18)
            rodShadow.eulerZ = Float(-atan2(
                Double(holeX - key.frame.midX),
                Double(footY - layout.holeY)))
            rodShadow.scale = SIMD3(2, shadowLen, 0.5)
            rodShadow.alpha = 0.16
            rodShadow.shade = .unlit
            let headShadow = root.add(
                MetalNode(geo: .disc, mat: Mat.shadow.rawValue))
            headShadow.pos = SIMD3(
                wx(holeX) + 4, wy(layout.holeY) - 6,
                -18)
            headShadow.scale = SIMD3(4, 4, 1)
            headShadow.alpha = 0.30
            headShadow.shade = .unlit

            let points = TypewriterLeverMath
                .leverPoints(
                    footX: Double(key.frame.midX),
                    footY: Double(footY),
                    holeX: Double(holeX),
                    holeY: Double(layout.holeY),
                    gapYs: layout.gapYs
                        .map { Double($0) })
            // Nested hinge pivots foot to head. The
            // next pivot sits at the segment vector
            // in the pivot frame, so press rotation
            // (x) composes with the cylinder's fan
            // lean (z) without skew.
            var pivots: [MetalNode] = []
            var parent = root
            var topCylinder = MetalNode()
            var topSegLen: CGFloat = 1
            var topDirX: Float = 0
            var topDirY: Float = 1
            var headBase = SIMD3<Float>(0, 0, 0)
            for i in 0..<(points.count - 1) {
                let p0 = points[i]
                let p1 = points[i + 1]
                let pivot = parent.add(MetalNode())
                if i == 0 {
                    pivot.pos = SIMD3(
                        wx(CGFloat(p0.x)),
                        wy(CGFloat(p0.y)), 0)
                } else {
                    let prev = points[i - 1]
                    pivot.pos = SIMD3(
                        Float(p0.x - prev.x),
                        Float(prev.y - p0.y), 0)
                }
                pivots.append(pivot)
                let joint = pivot.add(
                    MetalNode(geo: .sphere, mat: Mat.rim.rawValue))
                joint.scale = SIMD3(2.1, 2.1, 2.1)
                let dx = CGFloat(p1.x - p0.x)
                let dy = CGFloat(p0.y - p1.y)
                let segLen = (dx * dx + dy * dy)
                    .squareRoot()
                let cyl = pivot.add(
                    MetalNode(geo: .cylinder, mat: Mat.rod.rawValue))
                cyl.pos = SIMD3(Float(dx / 2),
                                Float(dy / 2), 0)
                cyl.eulerZ = Float(
                    -atan2(Double(dx), Double(dy)))
                cyl.scale = SIMD3(
                    rodR, Float(segLen + 3), rodR)
                if i == points.count - 2 {
                    topCylinder = cyl
                    topSegLen = segLen
                    topDirX = Float(dx / segLen)
                    topDirY = Float(dy / segLen)
                    headBase = SIMD3(
                        Float(dx), Float(dy), 0)
                }
                parent = pivot
            }
            let head = parent.add(
                MetalNode(geo: .sphere, mat: Mat.head.rawValue))
            head.pos = headBase
            head.scale = SIMD3(2.2, 2.2, 2.2)
            // Shorter levers (top row) flex through
            // a larger angle so every head lifts a
            // comparable amount out of its hole.
            let totalDy = max(footY - layout.holeY, 1)
            let totalAngle = min(
                max(48 / Double(totalDy), 0.26), 0.48)
            levers[key.id] = Lever(
                pivots: pivots,
                weights: TypewriterLeverMath
                    .segmentWeights(count: pivots.count),
                totalAngle: totalAngle,
                footBase: pivots[0].pos,
                footBack: Float(
                    -min(max(totalDy * 0.06, 6), 10)),
                topCylinder: topCylinder,
                topSegLen: topSegLen,
                topDirX: topDirX,
                topDirY: topDirY,
                head: head,
                headBase: headBase,
                headShadow: headShadow,
                extensionPt: min(
                    max(1100 / totalDy, 13), 17))
        }

        // Bottom-row function keys: plain stem
        // behind the cap, no hole of their own.
        for key in layout.keys
        where key.frame.width <= 100
            && key.frame.midY
                >= layout.bottomRowY - 10 {
            let length = key.frame.height + 12
            let pivot = root.add(MetalNode())
            let base = SIMD3(
                wx(key.frame.midX),
                wy(key.frame.minY - 7), -3)
            pivot.pos = base
            let stem = pivot.add(
                MetalNode(geo: .cylinder, mat: Mat.rod.rawValue))
            let r = max(rodR * 0.92, 0.7)
            stem.pos = SIMD3(0, -Float(length / 2), 0)
            stem.scale = SIMD3(r, Float(length), r)
            let joint = pivot.add(
                MetalNode(geo: .sphere, mat: Mat.rim.rawValue))
            joint.pos = SIMD3(0, -Float(length), 0)
            joint.scale = SIMD3(2.1, 2.1, 2.1)
            stemNodes[key.id] = (pivot, base)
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
