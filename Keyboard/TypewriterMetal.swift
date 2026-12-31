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
    var hingeY: CGFloat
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
/// strip is two straight rigid segments
/// joined by a small hinge at the GH home
/// row (pin + twin ears; the rod itself
/// never bends -- user 2026-12-31); its round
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
final class TypewriterMetalEngine {
    private let layout: TypewriterSceneLayout
    private let renderer: MetalSceneRenderer
    private var root: MetalNode { renderer.root }

    private enum Mat: Int {
        case strip, link, plate, rivet, slot, shadow
        case highlight, edge, slotRim
    }

    /// One flat strip pivoting on the common
    /// shaft: the node sits on the shaft axis,
    /// children are the hinged segments,
    /// head and foot collar in local coords.
    private struct Strip {
        var node: MetalNode
        var base: SIMD3<Float>
        /// Upper segment pivot at the GH-row
        /// hinge: extra press-in rotation so
        /// the hinge visibly works.
        var upper: MetalNode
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
        /// Edge keys (Q/A, P/L) only: second
        /// straight segment + hinge group at
        /// the elbow, so the link never runs
        /// as one crooked diagonal.
        var link2: MetalNode?
        var hinge: MetalNode?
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

    /// Renderer lifecycle (build/probes/
    /// teardown) is the shared ThemeSceneHost's;
    /// this engine only wires tick + geometry
    /// onto the viable renderer it is handed.
    init(renderer: MetalSceneRenderer,
         layout: TypewriterSceneLayout) {
        self.renderer = renderer
        self.layout = layout
        renderer.onTick = { [weak self] now in
            self?.tick(now) ?? false
        }
        updateColors()
        buildNodes()
        renderer.requestFrame()
    }

    /// Drop scene state on host teardown (the
    /// host sheds the renderer itself).
    func clearState() {
        resetNodes()
        stripCenters = []
        pressedKeys = []
    }

    private func resetNodes() {
        anims = []
        strips = []
        stripK = [:]
        stripCounter.reset()
        keyStrip = [:]
        keyLinks = [:]
        keyK = [:]
        spaceGroups = []
        spaceHooks = []
        spaceLinks = []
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
            specular: night ? 0.7 : 0.6,
            exponent: night ? 56 : 44)
        renderer.setMaterial(
            Mat.link.rawValue,
            color: rgba(KeyStyle.metalColor),
            specular: night ? 0.7 : 0.65,
            exponent: night ? 56 : 48)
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
            color: SIMD4(0.30, 0.31, 0.34, 1),
            specular: 0.15, exponent: 12)
        // Slot near-black both modes; the steel
        // rim disc behind it keeps the hole
        // readable in the charcoal night body.
        renderer.setMaterial(
            Mat.slot.rawValue,
            color: night
                ? SIMD4(0.08, 0.085, 0.095, 1)
                : SIMD4(0.16, 0.165, 0.18, 1),
            specular: 0, exponent: 1)
        renderer.setMaterial(
            Mat.slotRim.rawValue,
            color: night
                ? SIMD4(0.22, 0.23, 0.25, 0.45)
                : SIMD4(0.30, 0.31, 0.33, 0.50),
            specular: night ? 0.25 : 0.3,
            exponent: 40)
        renderer.setMaterial(
            Mat.shadow.rawValue,
            color: SIMD4(0, 0, 0, 1),
            specular: 0, exponent: 1)
        renderer.ambient = night ? 0.27 : 0.34
        renderer.keyIntensity = night ? 1.18 : 1.05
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
        // Only keys with a built link drive a
        // strip, via that link's own strip:
        // shift/delete/bottom-row keys have no
        // link (blob removed, user 2026-12-31)
        // and must not touch the strip counter
        // -- a lost release from one of them
        // stuck strip 0 and Q stopped moving.
        let index: Int?
        if pressed {
            index = keyLinks[id]?.stripIndex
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

    /// Press 0.09s soft ease-out-back, release
    /// 0.28s spring (follow-the-finger, user
    /// 2026-12-31). The shared display link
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
            duration: pressed
                ? TypewriterLeverMath.pressDuration
                : TypewriterLeverMath.releaseDuration,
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
        strip.upper.eulerX = Float(-0.035 * k)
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
        func aim(
            _ node: MetalNode,
            _ p: (x: Double, y: Double),
            _ q: (x: Double, y: Double)
        ) {
            let px = wx(CGFloat(p.x))
            let py = wy(CGFloat(p.y))
            let qx = wx(CGFloat(q.x))
            let qy = wy(CGFloat(q.y))
            let dx = qx - px
            let dy = qy - py
            let len = max((dx * dx + dy * dy)
                .squareRoot(), 1)
            node.pos = SIMD3(
                (px + qx) / 2, (py + qy) / 2,
                -1 + Float(ends.b.z) / 2)
            node.eulerZ = -atan2(dx, dy)
            node.scale = SIMD3(3.6, len + 3, 1.6)
        }
        if let link2 = entry.link2,
           let hinge = entry.hinge {
            // Q/A, P/L: straight down, hinge,
            // straight across -- no diagonal.
            // Elbow sinks extra with the key so
            // the hinge visibly works in plane
            // (Q/P links are near-horizontal:
            // arc motion alone read as no rod
            // movement, user 2026-12-31).
            let k = keyK[id] ?? 0
            let base = TypewriterLeverMath
                .edgeHingeElbow(
                    stemEnd: ends.a,
                    attach: (x: ends.b.x,
                             y: ends.b.y))
            let elbow = (x: base.x,
                         y: base.y + 5 * k)
            aim(entry.link, ends.a, elbow)
            aim(link2, elbow,
                (x: ends.b.x, y: ends.b.y))
            hinge.pos = SIMD3(
                wx(CGFloat(elbow.x)),
                wy(CGFloat(elbow.y)),
                -1 + Float(ends.b.z) / 2
                    - Float(3 * k))
        } else {
            aim(entry.link, ends.a,
                (x: ends.b.x, y: ends.b.y))
        }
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
        hi.scale = SIMD3(0.18, 0.98, 0.14)
        hi.alpha = 0.50
        let edge = bar.add(MetalNode(
            geo: .box, mat: Mat.edge.rawValue))
        edge.pos = SIMD3(0.37, 0, 0.54)
        edge.scale = SIMD3(0.14, 0.98, 0.14)
        edge.alpha = KeyStyle.darkMode ? 0.5 : 0.45
    }

    private func buildNodes() {
        root.children = []
        resetNodes()

        stripCenters = TypewriterLeverMath
            .combCenters(
                count: TypewriterLeverMath.combCount,
                bandStart: Double(layout.bandStart),
                bandEnd: Double(layout.bandEnd))
            .map { CGFloat($0) }
        let points = TypewriterLeverMath.stripPoints(
            topY: Double(layout.stripTopY),
            pivotY: Double(layout.pivotY),
            hingeY: Double(layout.hingeY))

        // Slots first (behind everything): dark
        // vertical ellipses a little taller than
        // the strip heads resting in front.
        let slotH = layout.stripTopY
            - layout.slotTopY + 22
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
                6.6, Float(slotH / 2) + 0.9, 1)
            rim.alpha = KeyStyle.darkMode
                ? 0.45 : 0.5
            rim.shade = .discAA
            let slot = root.add(
                MetalNode(geo: .disc,
                          mat: Mat.slot.rawValue))
            slot.pos = SIMD3(
                wx(cx),
                wy(layout.slotTopY + slotH / 2),
                -6)
            slot.scale = SIMD3(
                5.75, Float(slotH / 2), 1)
            slot.shade = .discAA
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
        // two straight rigid segments joined by
        // a small hinge at the GH row (twin ear
        // plates + cross pin + rivet caps), round
        // head + foot collar. Upper segment is
        // its own pivot at the hinge.
        let hingeLocalY = Float(
            Double(layout.pivotY) - points[1].y)
        for cx in stripCenters {
            let node = root.add(MetalNode())
            let base = SIMD3(
                wx(cx), wy(layout.pivotY), 0)
            node.pos = base
            func segment(
                _ parent: MetalNode,
                _ a: (x: Double, y: Double),
                _ b: (x: Double, y: Double),
                yOffset: Float
            ) {
                let ay = Float(
                    Double(layout.pivotY) - a.y)
                    - yOffset
                let by = Float(
                    Double(layout.pivotY) - b.y)
                    - yOffset
                let len = abs(by - ay)
                let seg = parent.add(
                    MetalNode(geo: .box,
                              mat: Mat.strip.rawValue))
                seg.pos = SIMD3(0, (ay + by) / 2, 0)
                seg.scale = SIMD3(5, len + 2, 2)
                addBands(to: seg)
            }
            // Lower segment: hinge to foot.
            segment(node, points[1], points[2],
                    yOffset: 0)
            // Upper segment pivot at the hinge.
            let upper = node.add(MetalNode())
            upper.pos = SIMD3(0, hingeLocalY, 0)
            segment(upper, points[0], points[1],
                    yOffset: hingeLocalY)
            if let top = points.first {
                let head = upper.add(
                    MetalNode(geo: .sphere,
                              mat: Mat.strip.rawValue))
                head.pos = SIMD3(
                    0,
                    Float(Double(layout.pivotY)
                          - top.y) - hingeLocalY - 3.5,
                    0)
                head.scale = SIMD3(2.6, 4.5, 1.1)
            }
            // Hinge hardware at the GH row: twin
            // ears flanking the strip, cross pin
            // (axis left-right, the press-in
            // rotation axis), rivet caps.
            for ex: Float in [-3.4, 3.4] {
                let ear = node.add(
                    MetalNode(geo: .box,
                              mat: Mat.plate.rawValue))
                ear.pos = SIMD3(ex, hingeLocalY, 0)
                ear.scale = SIMD3(1.8, 9, 2.6)
            }
            let pin = node.add(
                MetalNode(geo: .cylinder,
                          mat: Mat.rivet.rawValue))
            pin.pos = SIMD3(0, hingeLocalY, 0)
            pin.eulerZ = Float.pi / 2
            pin.scale = SIMD3(1.6, 8.6, 1.6)
            for rx: Float in [-4.3, 4.3] {
                let cap = node.add(
                    MetalNode(geo: .sphere,
                              mat: Mat.rivet.rawValue))
                cap.pos = SIMD3(rx, hingeLocalY, 0)
                cap.scale = SIMD3(1.7, 1.7, 1.7)
            }
            let collar = node.add(
                MetalNode(geo: .cylinder,
                          mat: Mat.plate.rawValue))
            collar.eulerZ = Float.pi / 2
            collar.scale = SIMD3(3.4, 5.6, 3.4)
            strips.append(Strip(node: node,
                                base: base,
                                upper: upper))
        }

        // Edge keys of the top two rows (Q/P,
        // A/L): their links hinge at an elbow
        // instead of running crooked diagonals
        // to the band-end strips.
        var edgeIDs: Set<ObjectIdentifier> = []
        let letterKeys = layout.keys
            .filter { $0.frame.width <= 110 }
            .sorted { $0.frame.midY < $1.frame.midY }
        var rowMids: [CGFloat] = []
        for key in letterKeys
        where !rowMids.contains(where: {
            abs($0 - key.frame.midY) < 10
        }) {
            rowMids.append(key.frame.midY)
        }
        for rowMid in rowMids.prefix(2) {
            let row = letterKeys.filter {
                abs($0.frame.midY - rowMid) < 10
            }
            if let left = row.min(by: {
                $0.frame.midX < $1.frame.midX
            }) { edgeIDs.insert(left.id) }
            if let right = row.max(by: {
                $0.frame.midX < $1.frame.midX
            }) { edgeIDs.insert(right.id) }
        }

        // Shift/delete (third row outermost):
        // no stem/link -- the blob between
        // shift-Z and delete-M goes (user
        // 2026-12-31).
        var skipIDs: Set<ObjectIdentifier> = []
        if rowMids.count > 2 {
            let row = letterKeys.filter {
                abs($0.frame.midY - rowMids[2]) < 10
            }
            if let left = row.min(by: {
                $0.frame.midX < $1.frame.midX
            }) { skipIDs.insert(left.id) }
            if let right = row.max(by: {
                $0.frame.midX < $1.frame.midX
            }) { skipIDs.insert(right.id) }
        }

        // Key stems + middle links (z=-2/-1,
        // behind the strips): stem drops about
        // one row from under the cap, link joins
        // its lower end to the nearest strip.
        for key in layout.keys
        where key.frame.width <= 110
            && !skipIDs.contains(key.id) {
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
            var link2: MetalNode?
            var hinge: MetalNode?
            if edgeIDs.contains(key.id) {
                let second = root.add(
                    MetalNode(geo: .box,
                              mat: Mat.link.rawValue))
                addBands(to: second)
                link2 = second
                // Elbow hinge: twin ears front/
                // back, pin along z (the in-plane
                // rotation axis), rivet caps.
                let group = root.add(MetalNode())
                for ez: Float in [-1.8, 1.8] {
                    let ear = group.add(
                        MetalNode(
                            geo: .box,
                            mat: Mat.plate.rawValue))
                    ear.pos = SIMD3(0, 0, ez)
                    ear.scale = SIMD3(7, 7, 1.4)
                }
                let pin = group.add(
                    MetalNode(geo: .cylinder,
                              mat: Mat.rivet.rawValue))
                pin.eulerX = Float.pi / 2
                pin.scale = SIMD3(1.6, 5, 1.6)
                for cz: Float in [-2.6, 2.6] {
                    let cap = group.add(
                        MetalNode(
                            geo: .sphere,
                            mat: Mat.rivet.rawValue))
                    cap.pos = SIMD3(0, 0, cz)
                    cap.scale = SIMD3(1.7, 1.7, 1.7)
                }
                hinge = group
            }
            keyLinks[key.id] = KeyLink(
                stem: stem,
                stemBase: stemBase,
                link: link,
                stemEnd: CGPoint(
                    x: key.frame.midX, y: stemEndY),
                attach: CGPoint(
                    x: attachX, y: attachY),
                stripIndex: index,
                link2: link2,
                hinge: hinge)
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
        for fx in [space.midX - space.width * 0.196,
                   space.midX + space.width * 0.196] {
            let group = root.add(MetalNode())
            group.pos = SIMD3(wx(fx), wy(top), -1)
            spaceGroups.append(
                (node: group, baseY: wy(top)))
            let plate = group.add(
                MetalNode(geo: .box,
                          mat: Mat.plate.rawValue))
            plate.pos = SIMD3(0, -3.85, 0)
            plate.scale = SIMD3(23.8, 7.7, 1.75)
            addBands(to: plate)
            for rx: Float in [-8.05, 8.05] {
                let rivet = group.add(
                    MetalNode(geo: .sphere,
                              mat: Mat.rivet.rawValue))
                rivet.pos = SIMD3(rx, -3.85, 1.12)
                rivet.scale = SIMD3(1.19, 1.19, 1.19)
            }
            let link = group.add(MetalNode())
            link.pos = SIMD3(0, -7.7, 0.5)
            let linkBar = link.add(
                MetalNode(geo: .box,
                          mat: Mat.link.rawValue))
            linkBar.pos = SIMD3(0, -4.9, 0)
            linkBar.scale = SIMD3(4.9, 10.5, 1.4)
            addBands(to: linkBar)
            spaceLinks.append(link)
            for hx: Float in [-10.5, 10.5] {
                let hook = group.add(MetalNode())
                hook.pos = SIMD3(hx, 0, -0.5)
                let leg = hook.add(
                    MetalNode(geo: .box,
                              mat: Mat.strip.rawValue))
                leg.pos = SIMD3(0, -8.4, 0)
                leg.scale = SIMD3(3.15, 16.8, 1.26)
                addBands(to: leg)
                let tip = hook.add(
                    MetalNode(geo: .box,
                              mat: Mat.strip.rawValue))
                tip.pos = SIMD3(
                    hx < 0 ? 1.75 : -1.75, -16.8, 0)
                tip.scale = SIMD3(6.3, 2.8, 1.26)
                spaceHooks.append(hook)
            }
        }
    }
}
