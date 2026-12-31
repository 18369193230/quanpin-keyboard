import QuartzCore
import UIKit
import simd

/// Layout snapshot the mechanism view hands the
/// engine: view-point geometry, 1:1 with the
/// scene world (z=0 is the strip plane, behind
/// the UIKit caps, so a strip can never paint
/// over a key face -- the caps are sibling
/// views above the whole metal layer).
/// bandStart/bandEnd bound the W-O strip band,
/// stripTopY is the flat-strip head top (in
/// the reserved strip above the Q row),
/// slotTopY the top of the slot holes behind
/// the heads (slots stand a little taller than
/// the heads), pivotY the common transverse
/// shaft axis hidden behind the space row,
/// rowPitch the cap-row pitch (key stem
/// length scale).
struct TypewriterSceneLayout {
    var bounds: CGRect
    var bandStart: CGFloat
    var bandEnd: CGFloat
    var stripTopY: CGFloat
    var slotTopY: CGFloat
    var pivotY: CGFloat
    var rowPitch: CGFloat
    var keys: [(id: ObjectIdentifier, frame: CGRect)]
    var spaceFrame: CGRect?
}

/// Real 3D typewriter linkage on the shared
/// hand-written Metal renderer (MetalScene.swift;
/// SceneKit priced +27-32MB on device and was
/// abandoned). This file is only the linkage:
/// node construction, press animation, colours.
/// Renderer, pipeline, geometry and display
/// link are shared with the Christmas scene.
///
/// Structure (user-corrected 2026-12-31,
/// reference videos + real typewriter force
/// path): 17 independent flat metal strips
/// (about 5pt wide, 2pt thick, not round rods)
/// stand vertical and parallel in the W-O
/// band, zero diagonals, zero crossings. Each
/// strip's own body carries two subtle S bends
/// (shape, not segmented hinges); its round
/// head rests in front of a dark vertical slot
/// hole in the body, the slot standing a
/// little taller than the head. No hairpin
/// loops, no hole rims, no joint balls. Every
/// strip foot rides the one common transverse
/// shaft hidden behind the space row -- feet
/// never show below the space row. Each key's
/// stem drops about one row from under its
/// cap and a short middle link (hidden pivots
/// both ends) connects the stem's lower end
/// to the nearest strip's mid-lower body,
/// visible in the row gaps. Pressing a key
/// sinks its stem, the link pushes the strip,
/// and the whole strip rotates about the
/// bottom shaft (horizontal left-right axis):
/// the head arcs into the body toward its
/// slot (true Z, press-in) and sinks a
/// touch, then springs back on release. The
/// space bar drives two small hinge groups
/// under it (mount plate, two rivets, centre
/// link, flat hook feet each side). Motion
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
        case strip, link, plate, rivet, slot, shadow
        case highlight, edge, slotRim
    }

    /// One flat strip pivoting on the common
    /// shaft: the node sits on the shaft axis,
    /// children are the S-bend box segments,
    /// head and foot collar in local coords.
    private struct Strip {
        var node: MetalNode
        var base: SIMD3<Float>
    }
    private var strips: [Strip] = []
    private var stripCenters: [CGFloat] = []
    private var stripK: [Int: Double] = [:]
    private var stripCounter =
        LeverRefCounter<Int>()
    private var keyStrip:
        [ObjectIdentifier: Int] = [:]

    /// Per-key stem + middle link. Points are
    /// view coords at rest; the link box is
    /// re-aimed between its two endpoints every
    /// animation frame (stem end sinks with the
    /// key, strip end rides the strip rotation).
    private struct KeyLink {
        var stem: MetalNode
        var stemBase: SIMD3<Float>
        var link: MetalNode
        var stemEnd: CGPoint
        var attach: CGPoint
        var stripIndex: Int
    }
    private var keyLinks:
        [ObjectIdentifier: KeyLink] = [:]
    private var keyK: [ObjectIdentifier: Double] = [:]

    /// Space hinge groups with their rest Y.
    /// applySpace must offset from the rest Y:
    /// writing an absolute -3k overwrote the
    /// build-time base and the whole group
    /// jumped to world y=0 behind the caps on
    /// press (device 2026-12-31: groups
    /// vanished, only strip-foot stubs left).
    private var spaceGroups:
        [(node: MetalNode, baseY: Float)] = []
    private var spaceHooks: [MetalNode] = []
    private var spaceLinks: [MetalNode] = []
    private var spaceK: Double = 0
    private var pressedKeys: Set<ObjectIdentifier> = []

    private struct Anim {
        var tag: String
        var from: Double
        var target: Double
        var pressed: Bool
        var start: CFTimeInterval
        var duration: Double
        var apply: (Double) -> Void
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
        strips = []
        stripCenters = []
        stripK = [:]
        stripCounter.reset()
        keyStrip = [:]
        keyLinks = [:]
        keyK = [:]
        spaceGroups = []
        spaceHooks = []
        spaceLinks = []
        pressedKeys = []
        isViable = false
    }

    func update(layout: TypewriterSceneLayout) {
        self.layout = layout
        stripK = [:]
        stripCounter.reset()
        keyStrip = [:]
        keyK = [:]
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
        // Brushed steel (user 2026-12-31: metal
        // feel wrong -- pale flat strips, black
        // hook heads). A flat front face under
        // Blinn shades uniformly, so diffuse
        // alone reads as plastic: ambient/key
        // come down so the mid-grey base stops
        // washing pale, specular goes sharper,
        // and the highlight/edge geometry bands
        // (buildNodes) carry the brushed read.
        // Night (charcoal body): lower ambient,
        // stronger key, sharper spec -- higher
        // contrast, highlight line crisper.
        let night = KeyStyle.darkMode
        renderer.setMaterial(
            Mat.strip.rawValue,
            color: rgba(KeyStyle.metalDarkColor),
            specular: night ? 0.9 : 0.75,
            exponent: night ? 72 : 52)
        renderer.setMaterial(
            Mat.link.rawValue,
            color: rgba(KeyStyle.metalColor),
            specular: night ? 0.9 : 0.8,
            exponent: night ? 72 : 56)
        renderer.setMaterial(
            Mat.plate.rawValue,
            color: rgba(KeyStyle.metalDarkColor),
            specular: night ? 0.65 : 0.55,
            exponent: night ? 44 : 36)
        renderer.setMaterial(
            Mat.rivet.rawValue,
            color: rgba(KeyStyle.holeRodColor),
            specular: 0.95, exponent: 80)
        renderer.setMaterial(
            Mat.highlight.rawValue,
            color: rgba(KeyStyle.rodHighlightColor),
            specular: 0.4, exponent: 24)
        renderer.setMaterial(
            Mat.edge.rawValue,
            color: SIMD4(0.02, 0.02, 0.025, 1),
            specular: 0.15, exponent: 12)
        // Slot near-black both modes; the steel
        // rim disc behind it keeps the hole
        // readable in the charcoal night body.
        renderer.setMaterial(
            Mat.slot.rawValue,
            color: SIMD4(0.02, 0.02, 0.025, 1),
            specular: 0, exponent: 1)
        renderer.setMaterial(
            Mat.slotRim.rawValue,
            color: rgba(KeyStyle.metalColor),
            specular: night ? 0.7 : 0.5,
            exponent: 40)
        renderer.setMaterial(
            Mat.shadow.rawValue,
            color: SIMD4(0, 0, 0, 1),
            specular: 0, exponent: 1)
        renderer.ambient = night ? 0.20 : 0.30
        renderer.keyIntensity = night ? 1.30 : 0.95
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
        // covers it as a KeyButton) drives its
        // two hinge groups only.
        if frame.width > 110 {
            animate(tag: "space", from: spaceK,
                    pressed: pressed) { [weak self] k in
                self?.spaceK = k
                self?.applySpace(k: k)
            }
            return
        }
        // The key stem sinks and the middle link
        // follows both ends.
        if keyLinks[id] != nil {
            animate(tag: "key\(id)",
                    from: keyK[id] ?? 0,
                    pressed: pressed) { [weak self] k in
                guard let self else { return }
                self.keyK[id] = k
                self.applyKey(id, k: k)
                self.applyLink(id)
            }
        }
        // The nearest strip rotates about the
        // common shaft. Two keys mapping to one
        // strip share it by reference count: it
        // falls back only when the last of them
        // releases.
        let index: Int?
        if pressed {
            index = TypewriterLeverMath
                .nearestCombIndex(
                    x: Double(frame.midX),
                    centers: stripCenters
                        .map { Double($0) })
            keyStrip[id] = index
        } else {
            index = keyStrip.removeValue(
                forKey: id)
        }
        guard let index,
              index < strips.count else { return }
        let crossed = pressed
            ? stripCounter.press(index)
            : stripCounter.release(index)
        guard crossed else { return }
        animate(tag: "strip\(index)",
                from: stripK[index] ?? 0,
                pressed: pressed) { [weak self] k in
            guard let self else { return }
            self.stripK[index] = k
            self.applyStrip(index, k: k)
            // Links riding this strip re-aim.
            for (keyID, link) in self.keyLinks
            where link.stripIndex == index {
                self.applyLink(keyID)
            }
        }
    }

    /// Press 0.17s soft ease-out-back, release
    /// 0.42s spring. The shared display link
    /// runs only while an animation is in flight
    /// (or one static frame is owed), then stops.
    private func animate(
        tag: String, from: Double, pressed: Bool,
        apply: @escaping (Double) -> Void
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
                anim.from + (anim.target - anim.from) * p)
            if u < 1 {
                remaining.append(anim)
            } else {
                anim.apply(anim.target)
            }
        }
        anims = remaining
        return !anims.isEmpty
    }

    /// Strip rotation about the common shaft:
    /// rigid body, head arcs INTO the body
    /// toward its slot under press (user
    /// 2026-12-31, reversing lift-out); a touch
    /// of root sink settles the head in.
    private func applyStrip(_ index: Int, k: Double) {
        guard index < strips.count else { return }
        let strip = strips[index]
        strip.node.eulerX = Float(
            TypewriterLeverMath.pivotAngle(k: k))
        strip.node.pos = SIMD3(
            strip.base.x,
            strip.base.y - Float(1.5 * k),
            strip.base.z)
    }

    /// Key stem under press: down 3pt, back
    /// 4pt, so the segment at the cap visibly
    /// works -- not just the cap sinking.
    private func applyKey(
        _ id: ObjectIdentifier, k: Double
    ) {
        guard let entry = keyLinks[id] else { return }
        entry.stem.pos = SIMD3(
            entry.stemBase.x,
            entry.stemBase.y - Float(3 * k),
            entry.stemBase.z - Float(4 * k))
    }

    /// Re-aim one middle link between its stem
    /// end (sinking with the key) and its strip
    /// attach point (riding the strip rotation
    /// about the shaft). Endpoints come from
    /// the shared math so the motion is the
    /// real force path, not a sticker.
    private func applyLink(_ id: ObjectIdentifier) {
        guard let entry = keyLinks[id] else { return }
        let ends = TypewriterLeverMath.linkEndpoints(
            stemEnd: (x: Double(entry.stemEnd.x),
                      y: Double(entry.stemEnd.y)),
            attach: (x: Double(entry.attach.x),
                     y: Double(entry.attach.y)),
            pivotY: Double(layout.pivotY),
            keyK: keyK[id] ?? 0,
            stripK: stripK[entry.stripIndex] ?? 0)
        let ax = wx(CGFloat(ends.a.x))
        let ay = wy(CGFloat(ends.a.y))
        let bx = wx(CGFloat(ends.b.x))
        let by = wy(CGFloat(ends.b.y))
        let dx = bx - ax
        let dy = by - ay
        let len = max((dx * dx + dy * dy)
            .squareRoot(), 1)
        entry.link.pos = SIMD3(
            (ax + bx) / 2, (ay + by) / 2,
            -1 + Float(ends.b.z) / 2)
        entry.link.eulerZ = -atan2(dx, dy)
        entry.link.scale = SIMD3(3.6, len + 3, 1.6)
    }

    /// Space hinge groups: plates press down
    /// with the bar, centre links swing, hook
    /// feet follow. Release overshoot swings
    /// a touch past rest.
    private func applySpace(k: Double) {
        let f = Float(k)
        for group in spaceGroups {
            group.node.pos.y = group.baseY - 3 * f
        }
        for hook in spaceHooks {
            hook.eulerX = 0.10 * f
        }
        for link in spaceLinks {
            link.eulerX = -0.07 * f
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

    /// Brushed-steel bands on a flat bar: a
    /// bright highlight strip down the left
    /// front and a deep edge strip down the
    /// right, as children in the bar's scaled
    /// local space (offsets/scales are
    /// fractions of the bar's own scale, so a
    /// re-aimed link keeps its bands). This
    /// geometry, not the shader, is what makes
    /// a flat face read as metal.
    private func addBands(to bar: MetalNode) {
        let hi = bar.add(MetalNode(
            geo: .box, mat: Mat.highlight.rawValue))
        hi.pos = SIMD3(-0.32, 0, 0.54)
        hi.scale = SIMD3(0.24, 0.98, 0.14)
        hi.alpha = 0.85
        let edge = bar.add(MetalNode(
            geo: .box, mat: Mat.edge.rawValue))
        edge.pos = SIMD3(0.37, 0, 0.54)
        edge.scale = SIMD3(0.18, 0.98, 0.14)
        edge.alpha = KeyStyle.darkMode ? 0.8 : 0.65
    }

    private func buildNodes() {
        root.children = []
        strips = []
        stripK = [:]
        stripCounter.reset()
        keyStrip = [:]
        keyLinks = [:]
        keyK = [:]
        spaceGroups = []
        spaceHooks = []
        spaceLinks = []

        stripCenters = TypewriterLeverMath
            .combCenters(
                count: TypewriterLeverMath.combCount,
                bandStart: Double(layout.bandStart),
                bandEnd: Double(layout.bandEnd))
            .map { CGFloat($0) }
        let points = TypewriterLeverMath.stripPoints(
            topY: Double(layout.stripTopY),
            pivotY: Double(layout.pivotY))

        // Slots first (behind everything): dark
        // vertical ellipses a little taller than
        // the strip heads resting in front.
        let slotH = layout.stripTopY
            - layout.slotTopY + 14
        for cx in stripCenters {
            // Machined steel rim just behind the
            // slot disc: separates hole from body
            // in both modes (charcoal at night).
            let rim = root.add(
                MetalNode(geo: .disc,
                          mat: Mat.slotRim.rawValue))
            rim.pos = SIMD3(
                wx(cx),
                wy(layout.slotTopY + slotH / 2),
                -6.5)
            rim.scale = SIMD3(
                5.5, Float(slotH / 2) + 0.9, 1)
            rim.alpha = KeyStyle.darkMode
                ? 0.85 : 0.6
            let slot = root.add(
                MetalNode(geo: .disc,
                          mat: Mat.slot.rawValue))
            slot.pos = SIMD3(
                wx(cx),
                wy(layout.slotTopY + slotH / 2),
                -6)
            slot.scale = SIMD3(
                4.6, Float(slotH / 2), 1)
            slot.shade = .unlit
            // Soft shadow strip on the back plane.
            let shadow = root.add(
                MetalNode(geo: .box,
                          mat: Mat.shadow.rawValue))
            shadow.pos = SIMD3(
                wx(cx) + 4,
                wy((layout.stripTopY
                    + layout.pivotY) / 2) - 4,
                -18)
            shadow.scale = SIMD3(
                4,
                Float(layout.pivotY
                      - layout.stripTopY),
                0.5)
            shadow.alpha = KeyStyle.darkMode
                ? 0.22 : 0.12
            shadow.shade = .unlit
        }

        // Common transverse shaft behind the
        // space row: every strip foot rides it.
        if let first = stripCenters.first,
           let last = stripCenters.last {
            let shaft = root.add(
                MetalNode(geo: .cylinder,
                          mat: Mat.plate.rawValue))
            shaft.pos = SIMD3(
                wx((first + last) / 2),
                wy(layout.pivotY), -3)
            shaft.eulerZ = Float.pi / 2
            shaft.scale = SIMD3(
                2.2, Float(last - first + 18), 2.2)
        }

        // Flat strips: pivot node on the shaft,
        // S-bend box segments + round head +
        // foot collar as children.
        for cx in stripCenters {
            let node = root.add(MetalNode())
            let base = SIMD3(
                wx(cx), wy(layout.pivotY), 0)
            node.pos = base
            for i in 1..<points.count {
                let a = points[i - 1]
                let b = points[i]
                // Local coords: y up from pivot.
                let ax = Float(a.x)
                let ay = Float(
                    Double(layout.pivotY) - a.y)
                let bx = Float(b.x)
                let by = Float(
                    Double(layout.pivotY) - b.y)
                let dx = bx - ax
                let dy = by - ay
                let len = (dx * dx + dy * dy)
                    .squareRoot()
                let seg = node.add(
                    MetalNode(geo: .box,
                              mat: Mat.strip.rawValue))
                seg.pos = SIMD3(
                    (ax + bx) / 2, (ay + by) / 2, 0)
                seg.eulerZ = -atan2(dx, dy)
                seg.scale = SIMD3(5, len + 2, 2)
                addBands(to: seg)
            }
            if let top = points.first {
                let head = node.add(
                    MetalNode(geo: .sphere,
                              mat: Mat.strip.rawValue))
                head.pos = SIMD3(
                    Float(top.x),
                    Float(Double(layout.pivotY)
                          - top.y) - 1,
                    0)
                head.scale = SIMD3(2.4, 2.6, 1.1)
            }
            let collar = node.add(
                MetalNode(geo: .cylinder,
                          mat: Mat.plate.rawValue))
            collar.eulerZ = Float.pi / 2
            collar.scale = SIMD3(3.4, 5.6, 3.4)
            strips.append(Strip(node: node,
                                base: base))
        }

        // Key stems + middle links (z=-2/-1,
        // behind the strips): stem drops about
        // one row from under the cap, link joins
        // its lower end to the nearest strip.
        for key in layout.keys
        where key.frame.width <= 110 {
            guard let index = TypewriterLeverMath
                .nearestCombIndex(
                    x: Double(key.frame.midX),
                    centers: stripCenters
                        .map { Double($0) })
            else { continue }
            let capBottom = key.frame.maxY - 3
            let stemLen = min(
                layout.rowPitch * 0.62,
                max(layout.pivotY - capBottom - 4, 8))
            let stemEndY = capBottom + stemLen
            let stem = root.add(
                MetalNode(geo: .box,
                          mat: Mat.strip.rawValue))
            let stemBase = SIMD3(
                wx(key.frame.midX),
                wy(capBottom + stemLen / 2), -2)
            stem.pos = stemBase
            stem.scale = SIMD3(
                4.2, Float(stemLen + 2), 1.8)
            addBands(to: stem)
            let attachY = min(
                max(stemEndY + 16,
                    layout.stripTopY + 60),
                layout.pivotY - 24)
            let attachX = stripCenters[index]
                + CGFloat(TypewriterLeverMath
                    .stripOffsetX(
                        atY: Double(attachY),
                        topY: Double(
                            layout.stripTopY),
                        pivotY: Double(
                            layout.pivotY)))
            let link = root.add(
                MetalNode(geo: .box,
                          mat: Mat.link.rawValue))
            addBands(to: link)
            keyLinks[key.id] = KeyLink(
                stem: stem,
                stemBase: stemBase,
                link: link,
                stemEnd: CGPoint(
                    x: key.frame.midX, y: stemEndY),
                attach: CGPoint(
                    x: attachX, y: attachY),
                stripIndex: index)
            applyLink(key.id)
        }

        buildSpaceGroups()
    }

    /// Two small hinge groups under the space
    /// bar (reference close-up): mount plate
    /// with two rivets, centre link segment,
    /// flat hook foot each side. Small and
    /// restrained; nothing else hangs below
    /// the space row.
    private func buildSpaceGroups() {
        guard let space = layout.spaceFrame else {
            return
        }
        let top = space.maxY - 1
        for fx in [space.midX - space.width * 0.28,
                   space.midX + space.width * 0.28] {
            let group = root.add(MetalNode())
            group.pos = SIMD3(wx(fx), wy(top), -1)
            spaceGroups.append(
                (node: group, baseY: wy(top)))
            let plate = group.add(
                MetalNode(geo: .box,
                          mat: Mat.plate.rawValue))
            plate.pos = SIMD3(0, -5.5, 0)
            plate.scale = SIMD3(34, 11, 2.5)
            addBands(to: plate)
            for rx: Float in [-11.5, 11.5] {
                let rivet = group.add(
                    MetalNode(geo: .sphere,
                              mat: Mat.rivet.rawValue))
                rivet.pos = SIMD3(rx, -5.5, 1.6)
                rivet.scale = SIMD3(1.7, 1.7, 1.7)
            }
            let link = group.add(MetalNode())
            link.pos = SIMD3(0, -11, 0.5)
            let linkBar = link.add(
                MetalNode(geo: .box,
                          mat: Mat.link.rawValue))
            linkBar.pos = SIMD3(0, -7, 0)
            linkBar.scale = SIMD3(7, 15, 2)
            addBands(to: linkBar)
            spaceLinks.append(link)
            for hx: Float in [-15, 15] {
                let hook = group.add(MetalNode())
                hook.pos = SIMD3(hx, 0, -0.5)
                let leg = hook.add(
                    MetalNode(geo: .box,
                              mat: Mat.strip.rawValue))
                leg.pos = SIMD3(0, -12, 0)
                leg.scale = SIMD3(4.5, 24, 1.8)
                addBands(to: leg)
                let tip = hook.add(
                    MetalNode(geo: .box,
                              mat: Mat.strip.rawValue))
                tip.pos = SIMD3(
                    hx < 0 ? 2.5 : -2.5, -24, 0)
                tip.scale = SIMD3(9, 4, 1.8)
                spaceHooks.append(hook)
            }
        }
    }
}
