import Metal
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

/// Real 3D typewriter linkage on a hand-written
/// Metal renderer. SceneKit was prototyped first
/// and priced on device (2026-12-31 probes:
/// +27-32MB, over the 20MB gate), so the scene
/// moved to instanced unit geometry with one
/// Blinn pipeline: a few hundred instances,
/// contentsScale 2, two drawables, depth16, no
/// MSAA, no shadow map (shadow geometry on the
/// back plane instead). Target increment <8MB;
/// the same three probes measure it.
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
/// Motion math lives in Shared/TypewriterLeverMath;
/// this file only turns node transforms into
/// instances. Renders only while animating.
final class TypewriterMetalEngine: NSObject {
    /// False when Metal/shader/pipeline setup
    /// failed; the mechanism view then falls back
    /// to the 2D static drawing.
    private(set) var isViable = false

    private var layout: TypewriterSceneLayout
    private weak var host: UIView?
    private let metalLayer = CAMetalLayer()
    private var device: MTLDevice?
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var depthState: MTLDepthStencilState?
    private var depthTexture: MTLTexture?
    private var vertexBuffers: [Geo: MTLBuffer] = [:]
    private var indexBuffers: [Geo: MTLBuffer] = [:]
    private var indexCounts: [Geo: Int] = [:]
    private var instanceBuffers: [MTLBuffer] = []
    private var instanceSlot = 0
    private let frameSemaphore =
        DispatchSemaphore(value: 2)
    private var displayLink: CADisplayLink?
    private var firstFrameLogged = false

    private enum Geo: CaseIterable {
        case cylinder, sphere, torus, box, disc
    }
    private enum Mat: Int, CaseIterable {
        case rod, head, rim, bore, plate, coil,
             shadow
    }
    private var matColor: [Mat: SIMD4<Float>] = [:]
    private var matParams: [Mat: SIMD4<Float>] = [:]
    private var ambient: Float = 0.38
    private var keyIntensity: Float = 1.15

    /// Minimal scene node: transform + optional
    /// unit geometry. World matrices are composed
    /// per frame; a few hundred nodes is nothing.
    private final class Node {
        var pos = SIMD3<Float>(0, 0, 0)
        var eulerX: Float = 0
        var eulerZ: Float = 0
        var scale = SIMD3<Float>(1, 1, 1)
        var geo: Geo?
        var mat: Mat = .rod
        var alpha: Float = 1
        var unlit = false
        var children: [Node] = []
        init() {}
        init(geo: Geo, mat: Mat) {
            self.geo = geo
            self.mat = mat
        }
        @discardableResult
        func add(_ child: Node) -> Node {
            children.append(child)
            return child
        }
    }
    private let root = Node()

    private struct Lever {
        var pivots: [Node]
        var weights: [Double]
        var totalAngle: Double
        var footBase: SIMD3<Float>
        var footBack: Float
        var topCylinder: Node
        var topSegLen: CGFloat
        var topDirX: Float
        var topDirY: Float
        var head: Node
        var headBase: SIMD3<Float>
        var headShadow: Node
        var extensionPt: CGFloat
    }
    private var levers: [ObjectIdentifier: Lever] = [:]
    private var leverSegK:
        [ObjectIdentifier: [Double]] = [:]
    private var stemNodes:
        [ObjectIdentifier: (node: Node,
                            base: SIMD3<Float>)] = [:]
    private var stemK: [ObjectIdentifier: Double] = [:]
    private var springPlates:
        [(node: Node, base: SIMD3<Float>)] = []
    private var springCoils:
        [(node: Node, base: SIMD3<Float>,
          centreX: Float)] = []
    private var springRivets:
        [(node: Node, base: SIMD3<Float>,
          centreX: Float)] = []
    private var springHangers:
        [(node: Node, base: SIMD3<Float>)] = []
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
        super.init()
        metalLayer.frame = host.bounds
        metalLayer.contentsScale = 2
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = false
        metalLayer.backgroundColor =
            UIColor.clear.cgColor
        if #available(iOS 17.0, *) {
            metalLayer.maximumDrawableCount = 2
        }
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue()
        else { return }
        self.device = device
        self.queue = queue
        metalLayer.device = device
        do {
            let library = try device.makeLibrary(
                source: Self.shaderSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction =
                library.makeFunction(name: "twVertex")
            desc.fragmentFunction =
                library.makeFunction(name: "twFragment")
            desc.colorAttachments[0].pixelFormat =
                .bgra8Unorm
            desc.colorAttachments[0]
                .isBlendingEnabled = true
            desc.colorAttachments[0].rgbBlendOperation =
                .add
            desc.colorAttachments[0]
                .alphaBlendOperation = .add
            desc.colorAttachments[0]
                .sourceRGBBlendFactor = .one
            desc.colorAttachments[0]
                .destinationRGBBlendFactor =
                .oneMinusSourceAlpha
            desc.colorAttachments[0]
                .sourceAlphaBlendFactor = .one
            desc.colorAttachments[0]
                .destinationAlphaBlendFactor =
                .oneMinusSourceAlpha
            desc.depthAttachmentPixelFormat =
                .depth16Unorm
            let vdesc = MTLVertexDescriptor()
            vdesc.attributes[0].format = .float3
            vdesc.attributes[0].offset = 0
            vdesc.attributes[0].bufferIndex = 0
            vdesc.attributes[1].format = .float3
            vdesc.attributes[1].offset = 16
            vdesc.attributes[1].bufferIndex = 0
            vdesc.layouts[0].stride = 32
            desc.vertexDescriptor = vdesc
            pipeline = try device
                .makeRenderPipelineState(descriptor: desc)
        } catch {
            return
        }
        let ddesc = MTLDepthStencilDescriptor()
        ddesc.depthCompareFunction = .less
        ddesc.isDepthWriteEnabled = true
        depthState = device
            .makeDepthStencilState(descriptor: ddesc)
        buildGeometryBuffers(device: device)
        // Instance ring: 2 slots matching the
        // drawable count, 512 instances each.
        for _ in 0..<2 {
            if let buf = device.makeBuffer(
                length: 512 * 96,
                options: .storageModeShared) {
                instanceBuffers.append(buf)
            }
        }
        guard pipeline != nil, depthState != nil,
              instanceBuffers.count == 2,
              vertexBuffers.count == Geo.allCases.count
        else { return }
        isViable = true
        updateColors()
        buildNodes()
        host.layer.insertSublayer(metalLayer, at: 0)
        requestFrame()
    }

    /// Full teardown: layer, device, pipeline,
    /// buffers and nodes all dropped so the GPU
    /// memory can actually return. The mechanism
    /// view logs the probe after this.
    func teardown() {
        displayLink?.invalidate()
        displayLink = nil
        anims = []
        metalLayer.removeFromSuperlayer()
        metalLayer.device = nil
        depthTexture = nil
        vertexBuffers = [:]
        indexBuffers = [:]
        instanceBuffers = []
        pipeline = nil
        depthState = nil
        queue = nil
        device = nil
        root.children = []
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
        if let host {
            metalLayer.frame = host.bounds
        }
        depthTexture = nil
        buildNodes()
        requestFrame()
    }

    func updateColors() {
        func rgba(_ c: UIColor) -> SIMD4<Float> {
            var r: CGFloat = 0, g: CGFloat = 0
            var b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            return SIMD4(Float(r), Float(g),
                         Float(b), Float(a))
        }
        matColor[.rod] = rgba(KeyStyle.metalDarkColor)
        matColor[.head] = rgba(KeyStyle.metalLightColor)
        matColor[.rim] = rgba(KeyStyle.metalColor)
        matColor[.bore] = rgba(UIColor(
            white: KeyStyle.darkMode ? 0.02 : 0.10,
            alpha: 1))
        matColor[.plate] = rgba(KeyStyle.metalDarkColor)
        matColor[.coil] = rgba(KeyStyle.holeRodColor)
        matColor[.shadow] = SIMD4(0, 0, 0, 1)
        // params: specular strength, Blinn exponent
        matParams[.rod] = SIMD4(0.55, 36, 0, 0)
        matParams[.head] = SIMD4(0.85, 64, 0, 0)
        matParams[.rim] = SIMD4(0.7, 48, 0, 0)
        matParams[.bore] = SIMD4(0.05, 4, 0, 0)
        matParams[.plate] = SIMD4(0.4, 24, 0, 0)
        matParams[.coil] = SIMD4(0.65, 48, 0, 0)
        matParams[.shadow] = SIMD4(0, 1, 1, 0)
        ambient = KeyStyle.darkMode ? 0.30 : 0.38
        keyIntensity = KeyStyle.darkMode ? 0.95 : 1.15
        requestFrame()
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
    /// 0.42s spring. Display link runs only while
    /// an animation is in flight (or one static
    /// frame is owed), then stops.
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
        requestFrame()
    }

    private func requestFrame() {
        guard isViable, displayLink == nil else {
            return
        }
        let link = CADisplayLink(
            target: self,
            selector: #selector(tick))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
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
        render()
        if anims.isEmpty {
            displayLink?.invalidate()
            displayLink = nil
        }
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
            let bore = root.add(Node(geo: .disc,
                                     mat: .bore))
            bore.pos = SIMD3(wx(holeX),
                             wy(layout.holeY), -1.6)
            bore.scale = SIMD3(3.2, 3.2, 1)
            let rim = root.add(Node(geo: .torus,
                                    mat: .rim))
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
                Node(geo: .box, mat: .shadow))
            rodShadow.pos = SIMD3(
                wx((key.frame.midX + holeX) / 2) + 5,
                wy((footY + layout.holeY) / 2) - 5,
                -18)
            rodShadow.eulerZ = Float(-atan2(
                Double(holeX - key.frame.midX),
                Double(footY - layout.holeY)))
            rodShadow.scale = SIMD3(2, shadowLen, 0.5)
            rodShadow.alpha = 0.16
            rodShadow.unlit = true
            let headShadow = root.add(
                Node(geo: .disc, mat: .shadow))
            headShadow.pos = SIMD3(
                wx(holeX) + 4, wy(layout.holeY) - 6,
                -18)
            headShadow.scale = SIMD3(4, 4, 1)
            headShadow.alpha = 0.30
            headShadow.unlit = true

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
            var pivots: [Node] = []
            var parent = root
            var topCylinder = Node()
            var topSegLen: CGFloat = 1
            var topDirX: Float = 0
            var topDirY: Float = 1
            var headBase = SIMD3<Float>(0, 0, 0)
            for i in 0..<(points.count - 1) {
                let p0 = points[i]
                let p1 = points[i + 1]
                let pivot = parent.add(Node())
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
                    Node(geo: .sphere, mat: .rim))
                joint.scale = SIMD3(2.1, 2.1, 2.1)
                let dx = CGFloat(p1.x - p0.x)
                let dy = CGFloat(p0.y - p1.y)
                let segLen = (dx * dx + dy * dy)
                    .squareRoot()
                let cyl = pivot.add(
                    Node(geo: .cylinder, mat: .rod))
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
                Node(geo: .sphere, mat: .head))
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
            let pivot = root.add(Node())
            let base = SIMD3(
                wx(key.frame.midX),
                wy(key.frame.minY - 7), -3)
            pivot.pos = base
            let stem = pivot.add(
                Node(geo: .cylinder, mat: .rod))
            let r = max(rodR * 0.92, 0.7)
            stem.pos = SIMD3(0, -Float(length / 2), 0)
            stem.scale = SIMD3(r, Float(length), r)
            let joint = pivot.add(
                Node(geo: .sphere, mat: .rim))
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
                Node(geo: .box, mat: .plate))
            plate.pos = SIMD3(wx(fx),
                              wy(top + 6.5), -2)
            plate.scale = SIMD3(28, 13, 2.5)
            springPlates.append((plate, plate.pos))
            for i in 0..<5 {
                let coil = root.add(
                    Node(geo: .torus, mat: .coil))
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
                    Node(geo: .sphere, mat: .coil))
                rivet.pos = SIMD3(
                    wx(rx), wy(top + 6.5), 0.5)
                rivet.scale = SIMD3(1.6, 1.6, 1.6)
                springRivets.append(
                    (rivet, rivet.pos, wx(fx)))
            }
            for hx in [fx - 17, fx + 17] {
                let hanger = root.add(
                    Node(geo: .cylinder, mat: .rod))
                hanger.pos = SIMD3(
                    wx(hx), wy(top + 11), -2)
                hanger.scale = SIMD3(rodR, 22, rodR)
                springHangers.append(
                    (hanger, hanger.pos))
            }
        }
    }

    // MARK: - Rendering

    private struct Instance {
        var model: simd_float4x4
        var color: SIMD4<Float>
        var params: SIMD4<Float>
    }
    private struct Uniforms {
        var viewProj: simd_float4x4
        var lightDir: SIMD4<Float>
        var fillDir: SIMD4<Float>
        var camPos: SIMD4<Float>
    }

    private func nodeMatrix(_ node: Node)
        -> simd_float4x4 {
        let cx = cos(node.eulerX)
        let sx = sin(node.eulerX)
        let cz = cos(node.eulerZ)
        let sz = sin(node.eulerZ)
        // T * Rx * Rz * S, column-major.
        let s = node.scale
        return simd_float4x4(columns: (
            SIMD4(cz * s.x, cx * sz * s.x,
                  sx * sz * s.x, 0),
            SIMD4(-sz * s.y, cx * cz * s.y,
                  sx * cz * s.y, 0),
            SIMD4(0, -sx * s.z, cx * s.z, 0),
            SIMD4(node.pos.x, node.pos.y,
                  node.pos.z, 1)))
    }

    private func collectInstances(
        _ node: Node, parent: simd_float4x4,
        into groups: inout [Geo: [Instance]]
    ) {
        let world = simd_mul(parent, nodeMatrix(node))
        if let geo = node.geo {
            var color = matColor[node.mat]
                ?? SIMD4(1, 0, 1, 1)
            color.w *= node.alpha
            var params = matParams[node.mat]
                ?? SIMD4(0, 1, 0, 0)
            if node.unlit { params.z = 1 }
            groups[geo, default: []].append(Instance(
                model: world, color: color,
                params: params))
        }
        for child in node.children {
            collectInstances(child, parent: world,
                             into: &groups)
        }
    }

    private func viewProjMatrix() -> simd_float4x4 {
        let dist = Float(worldH / 2)
            / tan(Float(17) * Float.pi / 180)
        let eye = SIMD3<Float>(
            0, Float(worldH * 0.045), dist)
        let forward = simd_normalize(-eye)
        let right = simd_normalize(simd_cross(
            forward, SIMD3<Float>(0, 1, 0)))
        let up = simd_cross(right, forward)
        let view = simd_float4x4(columns: (
            SIMD4(right.x, up.x, -forward.x, 0),
            SIMD4(right.y, up.y, -forward.y, 0),
            SIMD4(right.z, up.z, -forward.z, 0),
            SIMD4(-simd_dot(right, eye),
                  -simd_dot(up, eye),
                  simd_dot(forward, eye), 1)))
        let aspect = Float(worldW / max(worldH, 1))
        let f = 1 / tan(Float(17) * Float.pi / 180)
        let near: Float = 20
        let far: Float = 1600
        let proj = simd_float4x4(columns: (
            SIMD4(f / aspect, 0, 0, 0),
            SIMD4(0, f, 0, 0),
            SIMD4(0, 0, far / (near - far), -1),
            SIMD4(0, 0,
                  near * far / (near - far), 0)))
        return simd_mul(proj, view)
    }

    private func render() {
        guard isViable, let device, let queue,
              let pipeline, let depthState,
              let drawable = metalLayer.nextDrawable()
        else { return }
        let size = drawable.texture
        if depthTexture == nil
            || depthTexture?.width != size.width
            || depthTexture?.height != size.height {
            let ddesc = MTLTextureDescriptor
                .texture2DDescriptor(
                    pixelFormat: .depth16Unorm,
                    width: size.width,
                    height: size.height,
                    mipmapped: false)
            ddesc.usage = .renderTarget
            ddesc.storageMode = .private
            depthTexture = device
                .makeTexture(descriptor: ddesc)
        }
        guard let depthTexture else { return }
        var groups: [Geo: [Instance]] = [:]
        collectInstances(
            root,
            parent: matrix_identity_float4x4,
            into: &groups)
        let total = groups.values
            .reduce(0) { $0 + $1.count }
        guard total <= 512 else { return }

        frameSemaphore.wait()
        let slot = instanceSlot
        instanceSlot = (instanceSlot + 1)
            % instanceBuffers.count
        let instanceBuffer = instanceBuffers[slot]
        var offset = 0
        var draws: [(Geo, Int, Int)] = []
        for geo in Geo.allCases {
            guard let instances = groups[geo],
                  !instances.isEmpty else { continue }
            let bytes = instances.count * 96
            instances.withUnsafeBytes { raw in
                instanceBuffer.contents()
                    .advanced(by: offset)
                    .copyMemory(
                        from: raw.baseAddress!,
                        byteCount: bytes)
            }
            draws.append((geo, offset, instances.count))
            offset += bytes
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture =
            drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor =
            MTLClearColor(red: 0, green: 0,
                          blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depthTexture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare

        guard let cmd = queue.makeCommandBuffer(),
              let enc = cmd
                .makeRenderCommandEncoder(
                    descriptor: pass)
        else {
            frameSemaphore.signal()
            return
        }
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(depthState)
        enc.setCullMode(.none)
        let dist = Float(worldH / 2)
            / tan(Float(17) * Float.pi / 180)
        var uniforms = Uniforms(
            viewProj: viewProjMatrix(),
            lightDir: SIMD4(
                simd_normalize(
                    SIMD3<Float>(-70, 110, 460)),
                keyIntensity),
            fillDir: SIMD4(
                simd_normalize(
                    SIMD3<Float>(180, -40, 380)),
                0.26),
            camPos: SIMD4(
                0, Float(worldH * 0.045), dist,
                ambient))
        enc.setVertexBytes(
            &uniforms, length: MemoryLayout<Uniforms>
                .stride, index: 2)
        enc.setFragmentBytes(
            &uniforms, length: MemoryLayout<Uniforms>
                .stride, index: 2)
        for (geo, byteOffset, count) in draws {
            guard let vb = vertexBuffers[geo],
                  let ib = indexBuffers[geo],
                  let indexCount = indexCounts[geo]
            else { continue }
            enc.setVertexBuffer(vb, offset: 0, index: 0)
            enc.setVertexBuffer(
                instanceBuffer, offset: byteOffset,
                index: 1)
            enc.drawIndexedPrimitives(
                type: .triangle,
                indexCount: indexCount,
                indexType: .uint16,
                indexBuffer: ib,
                indexBufferOffset: 0,
                instanceCount: count)
        }
        enc.endEncoding()
        let sem = frameSemaphore
        cmd.addCompletedHandler { _ in sem.signal() }
        cmd.present(drawable)
        cmd.commit()
        if !firstFrameLogged {
            firstFrameLogged = true
            PerfLog.recordLifecycle(
                "typewriter3dFirstFrame")
        }
    }

    // MARK: - Unit geometry

    private struct Vertex {
        var pos: SIMD3<Float>
        var normal: SIMD3<Float>
    }

    private func buildGeometryBuffers(
        device: MTLDevice
    ) {
        for geo in Geo.allCases {
            let (verts, indices) = Self.geometry(geo)
            guard let vb = device.makeBuffer(
                    bytes: verts,
                    length: verts.count * 32,
                    options: .storageModeShared),
                  let ib = device.makeBuffer(
                    bytes: indices,
                    length: indices.count * 2,
                    options: .storageModeShared)
            else { continue }
            vertexBuffers[geo] = vb
            indexBuffers[geo] = ib
            indexCounts[geo] = indices.count
        }
    }

    private static func geometry(
        _ geo: Geo
    ) -> ([Vertex], [UInt16]) {
        var verts: [Vertex] = []
        var indices: [UInt16] = []
        func add(_ p: SIMD3<Float>,
                 _ n: SIMD3<Float>) -> UInt16 {
            verts.append(Vertex(pos: p, normal: n))
            return UInt16(verts.count - 1)
        }
        func tri(_ a: UInt16, _ b: UInt16,
                 _ c: UInt16) {
            indices.append(contentsOf: [a, b, c])
        }
        func quad(_ a: UInt16, _ b: UInt16,
                  _ c: UInt16, _ d: UInt16) {
            tri(a, b, c)
            tri(a, c, d)
        }
        switch geo {
        case .cylinder:
            // Unit radius, unit height, axis Y.
            let seg = 12
            var top: [UInt16] = []
            var bottom: [UInt16] = []
            for i in 0...seg {
                let a = Float(i) / Float(seg)
                    * 2 * Float.pi
                let n = SIMD3<Float>(cos(a), 0, sin(a))
                top.append(add(
                    SIMD3(n.x, 0.5, n.z), n))
                bottom.append(add(
                    SIMD3(n.x, -0.5, n.z), n))
            }
            for i in 0..<seg {
                quad(bottom[i], bottom[i + 1],
                     top[i + 1], top[i])
            }
            let tc = add(SIMD3(0, 0.5, 0),
                         SIMD3(0, 1, 0))
            let bc = add(SIMD3(0, -0.5, 0),
                         SIMD3(0, -1, 0))
            for i in 0..<seg {
                tri(tc, top[i], top[i + 1])
                tri(bc, bottom[i + 1], bottom[i])
            }
        case .sphere:
            let lat = 12
            let lon = 16
            var grid: [[UInt16]] = []
            for i in 0...lat {
                let phi = Float(i) / Float(lat)
                    * Float.pi
                var row: [UInt16] = []
                for j in 0...lon {
                    let theta = Float(j) / Float(lon)
                        * 2 * Float.pi
                    let p = SIMD3<Float>(
                        sin(phi) * cos(theta),
                        cos(phi),
                        sin(phi) * sin(theta))
                    row.append(add(p, p))
                }
                grid.append(row)
            }
            for i in 0..<lat {
                for j in 0..<lon {
                    quad(grid[i][j], grid[i][j + 1],
                         grid[i + 1][j + 1],
                         grid[i + 1][j])
                }
            }
        case .torus:
            // Ring radius 1 in XZ plane, pipe 0.2.
            let ringSeg = 20
            let pipeSeg = 8
            var grid: [[UInt16]] = []
            for i in 0...ringSeg {
                let a = Float(i) / Float(ringSeg)
                    * 2 * Float.pi
                let centre = SIMD3<Float>(
                    cos(a), 0, sin(a))
                var row: [UInt16] = []
                for j in 0...pipeSeg {
                    let b = Float(j) / Float(pipeSeg)
                        * 2 * Float.pi
                    let n = SIMD3<Float>(
                        cos(b) * cos(a), sin(b),
                        cos(b) * sin(a))
                    row.append(add(
                        centre + n * 0.2, n))
                }
                grid.append(row)
            }
            for i in 0..<ringSeg {
                for j in 0..<pipeSeg {
                    quad(grid[i][j], grid[i][j + 1],
                         grid[i + 1][j + 1],
                         grid[i + 1][j])
                }
            }
        case .box:
            let faces: [(SIMD3<Float>,
                         [SIMD3<Float>])] = [
                (SIMD3(0, 0, 1),
                 [SIMD3(-0.5, -0.5, 0.5),
                  SIMD3(0.5, -0.5, 0.5),
                  SIMD3(0.5, 0.5, 0.5),
                  SIMD3(-0.5, 0.5, 0.5)]),
                (SIMD3(0, 0, -1),
                 [SIMD3(0.5, -0.5, -0.5),
                  SIMD3(-0.5, -0.5, -0.5),
                  SIMD3(-0.5, 0.5, -0.5),
                  SIMD3(0.5, 0.5, -0.5)]),
                (SIMD3(1, 0, 0),
                 [SIMD3(0.5, -0.5, 0.5),
                  SIMD3(0.5, -0.5, -0.5),
                  SIMD3(0.5, 0.5, -0.5),
                  SIMD3(0.5, 0.5, 0.5)]),
                (SIMD3(-1, 0, 0),
                 [SIMD3(-0.5, -0.5, -0.5),
                  SIMD3(-0.5, -0.5, 0.5),
                  SIMD3(-0.5, 0.5, 0.5),
                  SIMD3(-0.5, 0.5, -0.5)]),
                (SIMD3(0, 1, 0),
                 [SIMD3(-0.5, 0.5, 0.5),
                  SIMD3(0.5, 0.5, 0.5),
                  SIMD3(0.5, 0.5, -0.5),
                  SIMD3(-0.5, 0.5, -0.5)]),
                (SIMD3(0, -1, 0),
                 [SIMD3(-0.5, -0.5, -0.5),
                  SIMD3(0.5, -0.5, -0.5),
                  SIMD3(0.5, -0.5, 0.5),
                  SIMD3(-0.5, -0.5, 0.5)]),
            ]
            for (normal, corners) in faces {
                let ids = corners.map {
                    add($0, normal)
                }
                quad(ids[0], ids[1], ids[2], ids[3])
            }
        case .disc:
            let seg = 24
            let centre = add(SIMD3(0, 0, 0),
                             SIMD3(0, 0, 1))
            var rim: [UInt16] = []
            for i in 0...seg {
                let a = Float(i) / Float(seg)
                    * 2 * Float.pi
                rim.append(add(
                    SIMD3(cos(a), sin(a), 0),
                    SIMD3(0, 0, 1)))
            }
            for i in 0..<seg {
                tri(centre, rim[i], rim[i + 1])
            }
        }
        return (verts, indices)
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexIn {
        float3 pos [[attribute(0)]];
        float3 normal [[attribute(1)]];
    };
    struct Instance {
        float4x4 model;
        float4 color;
        float4 params;
    };
    struct Uniforms {
        float4x4 viewProj;
        float4 lightDir;
        float4 fillDir;
        float4 camPos;
    };
    struct VertexOut {
        float4 clip [[position]];
        float3 worldPos;
        float3 normal;
        float4 color;
        float4 params;
    };

    vertex VertexOut twVertex(
        VertexIn in [[stage_in]],
        const device Instance *instances
            [[buffer(1)]],
        constant Uniforms &u [[buffer(2)]],
        uint iid [[instance_id]])
    {
        Instance inst = instances[iid];
        float4 world = inst.model
            * float4(in.pos, 1.0);
        VertexOut out;
        out.clip = u.viewProj * world;
        out.worldPos = world.xyz;
        float3x3 nm = float3x3(
            inst.model[0].xyz, inst.model[1].xyz,
            inst.model[2].xyz);
        out.normal = normalize(nm * in.normal);
        out.color = inst.color;
        out.params = inst.params;
        return out;
    }

    fragment float4 twFragment(
        VertexOut in [[stage_in]],
        constant Uniforms &u [[buffer(2)]])
    {
        float alpha = in.color.a;
        if (in.params.z > 0.5) {
            return float4(in.color.rgb * alpha,
                          alpha);
        }
        float3 n = normalize(in.normal);
        float3 l = normalize(u.lightDir.xyz);
        float3 fill = normalize(u.fillDir.xyz);
        float3 v = normalize(
            u.camPos.xyz - in.worldPos);
        float diffuse = u.camPos.w
            + u.lightDir.w
                * max(dot(n, l), 0.0)
            + u.fillDir.w
                * max(dot(n, fill), 0.0);
        float3 h = normalize(l + v);
        float spec = in.params.x
            * pow(max(dot(n, h), 0.0),
                  in.params.y);
        float3 rgb = in.color.rgb * diffuse
            + spec;
        return float4(rgb * alpha, alpha);
    }
    """
}
