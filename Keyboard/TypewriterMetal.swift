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
/// joined by a Q/A-style hinge at the GH
/// home row (front/back ears, pin toward
/// the viewer, rivet caps -- user
/// 2026-12-31); its round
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
    /// Per-strip back-plane shadow, aligned
    /// 1:1 with strips; applyStrip moves it
    /// with the press (user 2026-12-31:
    /// shadow must follow the action).
    private var stripShadows:
        [(node: MetalNode, cx: CGFloat,
          factor: Float)] = []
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
        /// Every key: second straight segment
        /// + hinge at the elbow -- straight
        /// down, then straight across, never
        /// a diagonal bend (user 2026-12-31:
        /// the bend under R).
        var link2: MetalNode
        var hinge: MetalNode
        /// First-row long rod: extra hinge
        /// mid vertical run (user
        /// 2026-12-31, E key rod too long).
        var midHinge: MetalNode?
    }
    private var keyLinks:
        [ObjectIdentifier: KeyLink] = [:]
    /// Z/M: no visible stem/link (the pile
    /// between Z-123 / M-return goes, user
    /// 2026-12-31) but the press still drives
    /// its bound strip through this map.
    private var keyStripIndex:
        [ObjectIdentifier: Int] = [:]
    /// Every key id the scene was built
    /// against; a press from an unknown id
    /// means the panel was rebuilt under
    /// the scene and bindings are stale.
    private var knownKeyIDs:
        Set<ObjectIdentifier> = []
    func hasKey(_ id: ObjectIdentifier) -> Bool {
        knownKeyIDs.contains(id)
    }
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
        stripShadows = []
        stripK = [:]
        stripCounter.reset()
        keyStrip = [:]
        keyLinks = [:]
        keyStripIndex = [:]
        knownKeyIDs = []
        keyK = [:]
        spaceGroups = []
        spaceHooks = []
        spaceLinks = []
    }

    func updateColors() {
        // Brushed steel, one parameter table
        // for day/night (night: lower ambient,
        // stronger key, sharper spec -- higher
        // contrast on the charcoal body).
        // (mat, colour, spec day/night,
        // exponent day/night)
        let night = KeyStyle.darkMode
        // Spec/exponent per material from
        // theme params (<mat>Spec[Night] /
        // <mat>Exp[Night]); defaults are the
        // built-in values, so no pack = no
        // visual change. Edge/slot/rim
        // colours come from the palette
        // (rodEdge3D/slot/slotRim, *Dark at
        // night, alpha honoured); fallbacks
        // are the built-in day/night values.
        let table: [(Mat, SIMD4<Float>,
                     Float, Float, Float, Float)] = [
            (.strip, KeyStyle.metalDarkColor.simd4,
             Float(KeyStyle.param("stripSpec", 0.6)),
             Float(KeyStyle.param(
                 "stripSpecNight", 0.7)),
             Float(KeyStyle.param("stripExp", 44)),
             Float(KeyStyle.param(
                 "stripExpNight", 56))),
            (.link, KeyStyle.metalColor.simd4,
             Float(KeyStyle.param("linkSpec", 0.65)),
             Float(KeyStyle.param(
                 "linkSpecNight", 0.7)),
             Float(KeyStyle.param("linkExp", 48)),
             Float(KeyStyle.param(
                 "linkExpNight", 56))),
            (.plate, KeyStyle.metalDarkColor.simd4,
             Float(KeyStyle.param("plateSpec", 0.55)),
             Float(KeyStyle.param(
                 "plateSpecNight", 0.65)),
             Float(KeyStyle.param("plateExp", 36)),
             Float(KeyStyle.param(
                 "plateExpNight", 44))),
            (.rivet, KeyStyle.holeRodColor.simd4,
             Float(KeyStyle.param("rivetSpec", 0.95)),
             Float(KeyStyle.param(
                 "rivetSpecNight", 0.95)),
             Float(KeyStyle.param("rivetExp", 80)),
             Float(KeyStyle.param(
                 "rivetExpNight", 80))),
            (.highlight,
             KeyStyle.rodHighlightColor.simd4,
             Float(KeyStyle.param(
                 "highlightSpec", 0.4)),
             Float(KeyStyle.param(
                 "highlightSpecNight", 0.4)),
             Float(KeyStyle.param(
                 "highlightExp", 24)),
             Float(KeyStyle.param(
                 "highlightExpNight", 24))),
            (.edge, KeyStyle.themed(
                "rodEdge3D", night
                    ? UIColor(red: 0.30, green: 0.31,
                              blue: 0.34, alpha: 1)
                    : UIColor(red: 0.55, green: 0.56,
                              blue: 0.59,
                              alpha: 1)).simd4,
             Float(KeyStyle.param("edgeSpec", 0.15)),
             Float(KeyStyle.param(
                 "edgeSpecNight", 0.15)),
             Float(KeyStyle.param("edgeExp", 12)),
             Float(KeyStyle.param(
                 "edgeExpNight", 12))),
            // Day slot/rim lifted (user
            // 2026-12-31: holes too black):
            // slot diffuse-rendered ~0.34,
            // still far below the ~0.91 body
            // and the ~0.68 rod, so it reads
            // as a hole with the head sinking
            // in front of it. Night untouched.
            (.slot, KeyStyle.themed(
                "slot", night
                    ? UIColor(red: 0.08, green: 0.085,
                              blue: 0.095, alpha: 1)
                    : UIColor(red: 0.26, green: 0.265,
                              blue: 0.285,
                              alpha: 1)).simd4,
             Float(KeyStyle.param("slotSpec", 0)),
             Float(KeyStyle.param(
                 "slotSpecNight", 0)),
             Float(KeyStyle.param("slotExp", 1)),
             Float(KeyStyle.param(
                 "slotExpNight", 1))),
            (.slotRim, KeyStyle.themed(
                "slotRim", night
                    ? UIColor(red: 0.22, green: 0.23,
                              blue: 0.25, alpha: 0.45)
                    : UIColor(red: 0.38, green: 0.39,
                              blue: 0.41,
                              alpha: 0.50)).simd4,
             Float(KeyStyle.param(
                 "slotRimSpec", 0.3)),
             Float(KeyStyle.param(
                 "slotRimSpecNight", 0.25)),
             Float(KeyStyle.param(
                 "slotRimExp", 40)),
             Float(KeyStyle.param(
                 "slotRimExpNight", 40))),
            (.shadow, SIMD4(0, 0, 0, night
                ? Float(KeyStyle.param(
                    "shadowAlphaNight", 0.22))
                : Float(KeyStyle.param(
                    "shadowAlphaDay", 0.18))),
             Float(KeyStyle.param("shadowSpec", 0)),
             Float(KeyStyle.param(
                 "shadowSpecNight", 0)),
             Float(KeyStyle.param("shadowExp", 1)),
             Float(KeyStyle.param(
                 "shadowExpNight", 1))),
        ]
        for (mat, color, specDay, specNight,
             expDay, expNight) in table {
            renderer.setMaterial(
                mat.rawValue, color: color,
                specular: night ? specNight : specDay,
                exponent: night ? expNight : expDay)
        }
        // Day ambient/key lower than the
        // first cut: at 0.34/1.05 the lit
        // rod face landed ~0.71 grey on the
        // ~0.91-0.97 day body and press
        // motion read as nothing, while at
        // night ~0.81 on charcoal 0.12 was
        // obvious (user 2026-12-31: Q/P top
        // rods move at night, not by day).
        // 0.30/0.80 with the day rod base
        // lifted to 0.52 (user 2026-12-31:
        // day linkage too black) puts the
        // diffuse-rendered rod ~0.68: mid
        // light steel, still clear of the
        // ~0.91 body (the ~0.71 washout
        // that hid Q/P motion is not
        // repeated), not the black of
        // 1.0.141.
        // Silver rods by day (user
        // 2027-01-01: still black): day
        // light lifted so the 0.85 base
        // renders silver, not charcoal.
        renderer.ambient = night
            ? Float(KeyStyle.param(
                "ambientNight", 0.27))
            : Float(KeyStyle.param(
                "ambientDay", 0.48))
        renderer.keyIntensity = night
            ? Float(KeyStyle.param(
                "keyNight", 1.18))
            : Float(KeyStyle.param(
                "keyDay", 0.95))
        renderer.requestFrame()
    }

    // MARK: - Press motion

    func setPressed(id: ObjectIdentifier,
                    frame: CGRect, pressed: Bool) {
        // Self-heal a lost release (user
        // 2026-12-31: P occasionally did not
        // move, letter still typed): if this
        // key is already recorded pressed,
        // its release never arrived (panel
        // switch / hide / rebuild swallowed
        // it) and the old guard swallowed
        // every later press while the strip
        // sat sunk. Release the stale press
        // first, then press fresh -- the
        // counter stays balanced and the
        // press always animates.
        if pressed, pressedKeys.contains(id) {
            PerfLog.recordCounter("twRepressHeal")
            setPressed(id: id, frame: frame,
                       pressed: false)
        }
        if pressed {
            guard pressedKeys.insert(id).inserted
            else { return }
        } else {
            guard pressedKeys.remove(id) != nil
            else { return }
        }
        // Space bar drives its two hinge
        // groups and only the middle top
        // rod (user 2027-01-01: two rods
        // moving for space is wrong).
        if frame.width > 110 {
            animate(tag: "space", from: spaceK,
                    pressed: pressed) { [weak self] k in
                self?.spaceK = k
                self?.applySpace(k: k)
            }
            if let index = stripCenters.indices
                .min(by: {
                    abs(stripCenters[$0]
                        - frame.midX)
                        < abs(stripCenters[$1]
                              - frame.midX)
                }) {
                driveStrip(index,
                           pressed: pressed)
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
        // Only keys with a built link (or a
        // Z/M strip binding) drive a strip,
        // via that link's own strip. Every
        // letter-panel key now has one
        // (full-key audit, user 2026-12-31:
        // comma/function keys included);
        // the counter is balanced by the
        // press/release pairing plus the
        // lost-release self-heal above, so
        // a swallowed release can no longer
        // stick a strip (the old strip-0
        // wedge that stopped Q).
        let index: Int?
        if pressed {
            // Geometry fallback (user
            // 2027-01-01: Q rod still dead
            // while W/A move the same strip):
            // a press with no built link
            // drives the nearest strip by
            // frame, so no key can silently
            // miss its rod.
            // Press-time geometry always wins
            // (Q rod dead in 1.0.153: build-
            // time binding pointed elsewhere).
            index = TypewriterLeverMath
                .nearestCombIndex(
                    x: Double(frame.midX),
                    centers: stripCenters
                        .map { Double($0) })
            if keyLinks[id] == nil,
               keyStripIndex[id] == nil {
                PerfLog.recordCounter(
                    "twPressNoLink")
            }
            keyStrip[id] = index
        } else {
            index = keyStrip.removeValue(
                forKey: id)
        }
        guard let index else { return }
        driveStrip(index, pressed: pressed)
    }

    /// One strip press/release through the
    /// shared reference counter (letter keys
    /// and the space hinge groups alike).
    private func driveStrip(_ index: Int,
                            pressed: Bool) {
        guard index < strips.count else { return }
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
            strip.base.y - Float(
                TypewriterLeverMath.stripSink * k),
            strip.base.z)
        strip.upper.eulerX = Float(
            TypewriterLeverMath
                .upperHingeAngle(k: k))
        // Cancel the perspective shrink of
        // the pressing head (side strips
        // drifted ~3.1pt toward centre,
        // reading as running sideways, user
        // 2026-12-31): tilt about the foot
        // so the head sinks purely vertical
        // on screen. Same camera dist as
        // backFactor / MetalScene.
        let height = Double(layout.pivotY
                            - layout.stripTopY)
        let headZ = TypewriterLeverMath
            .headArc(height: height, k: k).z
            + Double(layout.hingeY
                     - layout.stripTopY)
            * sin(TypewriterLeverMath
                .upperHingeAngle(k: k))
        let dist = Double(layout.bounds.height) / 2
            / tan(17 * Double.pi / 180)
        strip.node.eulerZ = Float(
            TypewriterLeverMath.stripTilt(
                baseX: Double(strip.base.x),
                headZ: headZ, dist: dist,
                height: height))
        // Shadow by physical projection
        // (user 2026-12-31: not darkening):
        // fixed key light casts the strip
        // onto the back plane; endpoints
        // from the shared math, alpha
        // constant. Screen endpoints are
        // converted to back-plane world
        // coords with the same perspective
        // inverse factor as the slots, so
        // the displayed shadow is exactly
        // the projected one.
        if index < stripShadows.count {
            let sh = stripShadows[index]
            let ends = TypewriterLeverMath
                .shadowEndpoints(
                    cx: Double(sh.cx),
                    topY: Double(layout.stripTopY),
                    hingeY: Double(layout.hingeY),
                    pivotY: Double(layout.pivotY),
                    k: k)
            let midX = CGFloat(
                (ends.top.x + ends.bottom.x) / 2)
            let midY = CGFloat(
                (ends.top.y + ends.bottom.y) / 2)
            let dx = Float(
                ends.top.x - ends.bottom.x)
            let dy = Float(
                ends.bottom.y - ends.top.y)
            let len = (dx * dx + dy * dy)
                .squareRoot()
            sh.node.pos = SIMD3(
                wx(midX) * sh.factor,
                wy(midY) * sh.factor,
                Float(TypewriterLeverMath
                    .shadowPlaneZ))
            sh.node.scale = SIMD3(
                Float(KeyStyle.param(
                    "shadowWidth", 3.2)) * sh.factor,
                len * sh.factor,
                Float(KeyStyle.param(
                    "shadowDepth", 0.5)))
            // Box local +Y toward the top
            // endpoint: rotation maps
            // (0,1) to (-sin, cos).
            sh.node.eulerZ = atan2(-dx, dy)
            sh.node.alpha = 1
        }
    }

    /// Key stem under press: down 3pt, back
    /// 4pt, so the segment at the cap visibly
    /// works -- not just the cap sinking.
    private func applyKey(
        _ id: ObjectIdentifier, k: Double
    ) {
        guard let entry = keyLinks[id] else { return }
        // x compensated for the z press-back
        // perspective shrink (edge stems
        // drifted ~1.8pt toward centre);
        // screen x stays put, sink is pure
        // vertical (user 2026-12-31).
        let z = entry.stemBase.z
            - Float(KeyStyle.param(
                "stemBack", 4) * CGFloat(k))
        entry.stem.pos = SIMD3(
            entry.stemBase.x * backFactor(z: z)
                / backFactor(z: entry.stemBase.z),
            entry.stemBase.y
                - Float(KeyStyle.param(
                    "stemSink", 3) * CGFloat(k)), z)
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
            // Centre x compensated for the
            // link plane's press-in shrink,
            // same as the stem: no sideways
            // drift on screen.
            let linkZ = Float(KeyStyle.param(
                "linkZ", -1))
            let z = linkZ + Float(ends.b.z) / 2
            node.pos = SIMD3(
                (px + qx) / 2 * backFactor(z: z)
                    / backFactor(z: linkZ),
                (py + qy) / 2, z)
            node.eulerZ = -atan2(dx, dy)
            node.scale = SIMD3(
                Float(KeyStyle.param(
                    "linkWidth", 2.9)),
                len + Float(KeyStyle.param(
                    "linkExtraLength", 3)),
                Float(KeyStyle.param(
                    "linkThickness", 1.6)))
        }
        // Straight down, hinge, straight
        // across -- no diagonal at any press
        // travel: the elbow rides the strip
        // attach height exactly (an extra
        // 2.5pt key sink vs the strip's 4pt
        // sink tilted the horizontal run,
        // worst on short runs like U/T --
        // user 2026-12-31 global audit).
        let k = keyK[id] ?? 0
        let elbow = TypewriterLeverMath
            .edgeHingeElbow(
                stemEnd: ends.a,
                attach: (x: ends.b.x,
                         y: ends.b.y))
        aim(entry.link, ends.a, elbow)
        aim(entry.link2, elbow,
            (x: ends.b.x, y: ends.b.y))
        let linkZ = Float(KeyStyle.param(
            "linkZ", -1))
        let hingeZ = linkZ + Float(ends.b.z) / 2
            - Float(KeyStyle.param(
                "linkHingeBack", 3) * CGFloat(k))
        entry.hinge.pos = SIMD3(
            wx(CGFloat(elbow.x))
                * backFactor(z: hingeZ)
                / backFactor(z: linkZ),
            wy(CGFloat(elbow.y)), hingeZ)
        if let mid = entry.midHinge {
            // Mid vertical run, sinks with key.
            let midZ = linkZ
                - Float(KeyStyle.param(
                    "midHingeBack", 2) * CGFloat(k))
            mid.pos = SIMD3(
                wx(CGFloat(ends.a.x))
                    * backFactor(z: midZ)
                    / backFactor(z: linkZ),
                wy(CGFloat(
                    (ends.a.y + elbow.y) / 2)),
                midZ)
        }
    }

    /// Space hinge groups: plates press down
    /// with the bar, centre links swing, hook
    /// feet follow. Release overshoot swings
    /// a touch past rest.
    private func applySpace(k: Double) {
        let f = Float(k)
        for group in spaceGroups {
            group.node.pos.y = group.baseY
                - Float(KeyStyle.param(
                    "spaceSink", 3)) * f
        }
        for hook in spaceHooks {
            hook.eulerX = Float(KeyStyle.param(
                "spaceHookAngle", 0.10)) * f
        }
        for link in spaceLinks {
            link.eulerX = Float(KeyStyle.param(
                "spaceLinkAngle", -0.07)) * f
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
    /// Perspective compensation for back
    /// planes: the camera (MetalScene
    /// viewProjMatrix, 17-degree half-fov,
    /// dist = worldH/2/tan) shrinks a point
    /// at z<0 toward screen centre by
    /// dist/(dist-z), so a slot built at
    /// the rod's own x landed up to ~3.5pt
    /// inboard of its rod at the band
    /// edges (user 2026-12-31: holes not
    /// aligned with the top rods). Scale
    /// back-plane x and size by the inverse
    /// so slot/rim/shadow screen-centre on
    /// the same stripCenters x as the rod.
    private func backFactor(z: Float) -> Float {
        let dist = Float(worldH / 2)
            / tan(Float(17) * Float.pi / 180)
        return (dist - z) / dist
    }
    private func backX(
        _ x: CGFloat, z: Float
    ) -> Float {
        wx(x) * backFactor(z: z)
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
        // Band offsets/scales are fractions
        // of the bar's own scale (see above).
        let bandH = Float(KeyStyle.param(
            "bandHeight", 0.98))
        let bandD = Float(KeyStyle.param(
            "bandDepth", 0.14))
        let hi = bar.add(MetalNode(
            geo: .box, mat: Mat.highlight.rawValue))
        hi.pos = SIMD3(
            Float(KeyStyle.param("bandHiX", -0.32)),
            0,
            Float(KeyStyle.param("bandHiZ", 0.54)))
        hi.scale = SIMD3(
            Float(KeyStyle.param("bandHiW", 0.18)),
            bandH, bandD)
        hi.alpha = Float(KeyStyle.param(
            "bandHiAlpha", 0.50))
        let edge = bar.add(MetalNode(
            geo: .box, mat: Mat.edge.rawValue))
        edge.pos = SIMD3(
            Float(KeyStyle.param(
                "bandEdgeX", 0.37)),
            0,
            Float(KeyStyle.param(
                "bandEdgeZ", 0.54)))
        edge.scale = SIMD3(
            Float(KeyStyle.param(
                "bandEdgeW", 0.14)),
            bandH, bandD)
        edge.alpha = KeyStyle.darkMode
            ? Float(KeyStyle.param(
                "bandEdgeAlphaNight", 0.5))
            : Float(KeyStyle.param(
                "bandEdgeAlphaDay", 0.45))
    }

    /// Q/A-style hinge hardware at height
    /// y: twin ears front/back, pin along z
    /// (in-plane rotation axis), rivet caps.
    /// One builder for the GH strip hinge
    /// and the Q/A, P/L elbow hinge.
    private func addHinge(
        to parent: MetalNode, y: Float
    ) {
        let earSize = Float(KeyStyle.param(
            "earSize", 5.8))
        let earZ = Float(KeyStyle.param(
            "earZ", 1.8))
        let pinRadius = Float(KeyStyle.param(
            "pinRadius", 1.6))
        let capZ = Float(KeyStyle.param(
            "rivetCapZ", 2.6))
        let capScale = Float(KeyStyle.param(
            "rivetCapScale", 1.7))
        for ez: Float in [-earZ, earZ] {
            let ear = parent.add(
                MetalNode(geo: .box,
                          mat: Mat.plate.rawValue))
            ear.pos = SIMD3(0, y, ez)
            ear.scale = SIMD3(
                earSize, earSize,
                Float(KeyStyle.param(
                    "earThickness", 1.4)))
        }
        let pin = parent.add(
            MetalNode(geo: .cylinder,
                      mat: Mat.rivet.rawValue))
        pin.pos = SIMD3(0, y, 0)
        pin.eulerX = Float.pi / 2
        pin.scale = SIMD3(
            pinRadius,
            Float(KeyStyle.param(
                "pinLength", 5)),
            pinRadius)
        for cz: Float in [-capZ, capZ] {
            let cap = parent.add(
                MetalNode(geo: .sphere,
                          mat: Mat.rivet.rawValue))
            cap.pos = SIMD3(0, y, cz)
            cap.scale = SIMD3(
                capScale, capScale, capScale)
        }
    }

    private func buildNodes() {
        root.children = []
        resetNodes()
        knownKeyIDs = Set(layout.keys.map(\.id))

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

        // Slots first (behind everything):
        // capsule-shaped holes (user
        // 2027-01-01: capsule slot + silver
        // rods, nothing else): straight
        // sides with semicircular ends,
        // box + two end discs, 9 wide,
        // 24 tall, top anchored as before.
        // Slot plane well behind the
        // pressed head (press-in arc
        // reaches z~-11) so the sinking
        // head stays visible.
        let slotH = layout.stripTopY
            - layout.slotTopY
            + KeyStyle.param("slotExtraHeight", 8.7)
        let slotEndRatio = Float(KeyStyle.param(
            "slotEndRatio", 0.67))
        for cx in stripCenters {
            func capsule(
                mat: Int, halfW: Float,
                halfH: Float, z: Float
            ) {
                let f = backFactor(z: z)
                let cy = layout.slotTopY
                    + slotH / 2
                let straight = max(
                    0, halfH - halfW)
                let body = root.add(MetalNode(
                    geo: .box, mat: mat))
                body.pos = SIMD3(
                    backX(cx, z: z), wy(cy), z)
                body.scale = SIMD3(
                    halfW, straight, 1) * f
                body.shade = .unlit
                for sgn: Float in [-1, 1] {
                    let cap = root.add(MetalNode(
                        geo: .disc, mat: mat))
                    cap.pos = SIMD3(
                        backX(cx, z: z),
                        wy(cy) + sgn * straight
                            * f, z)
                    // Ends narrowed to the
                    // middle's visible width
                    // (user 2027-01-01).
                    cap.scale = SIMD3(
                        halfW * slotEndRatio,
                        halfW, 1) * f
                    cap.shade = .discAA
                }
            }
            capsule(mat: Mat.slotRim.rawValue,
                    halfW: Float(KeyStyle.param(
                        "rimHalfWidth", 5.1)),
                    halfH: Float(slotH / 2)
                        + Float(KeyStyle.param(
                            "rimExtra", 0.6)),
                    z: Float(KeyStyle.param(
                        "slotRimZ", -12.5)))
            capsule(mat: Mat.slot.rawValue,
                    halfW: Float(KeyStyle.param(
                        "slotHalfWidth", 4.5)),
                    halfH: Float(slotH / 2),
                    z: Float(KeyStyle.param(
                        "slotZ", -12)))
            // Soft shadow strip on the back
            // plane; position/length/tilt
            // set by applyStrip's physical
            // projection (rest pose applied
            // once the strips exist).
            let shadow = root.add(
                MetalNode(geo: .box,
                          mat: Mat.shadow.rawValue))
            shadow.shade = .unlit
            stripShadows.append(
                (node: shadow, cx: cx,
                 factor: backFactor(z: -18)))
        }

        // Common transverse shaft behind the
        // space row: every strip foot rides it.
        if let first = stripCenters.first,
           let last = stripCenters.last {
            let shaft = root.add(
                MetalNode(geo: .cylinder,
                          mat: Mat.plate.rawValue))
            let shaftRadius = Float(
                KeyStyle.param("shaftRadius", 2.2))
            shaft.pos = SIMD3(
                wx((first + last) / 2),
                wy(layout.pivotY),
                Float(KeyStyle.param(
                    "shaftZ", -3)))
            shaft.eulerZ = Float.pi / 2
            shaft.scale = SIMD3(
                shaftRadius,
                Float(last - first
                    + KeyStyle.param(
                        "shaftExtra", 18)),
                shaftRadius)
        }

        // Flat strips: pivot node on the shaft,
        // two straight rigid segments joined by
        // a Q/A-style hinge at the GH row:
        // front/back ear plates, pin toward the
        // viewer (same axis as the Q/A elbow
        // hinge), rivet caps -- NOT the old
        // side-ear cross-pin style (user
        // 2026-12-31). Upper segment is its own
        // pivot at the hinge.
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
                let seg = parent.add(
                    MetalNode(geo: .box,
                              mat: Mat.strip.rawValue))
                seg.pos = SIMD3(0, (ay + by) / 2, 0)
                seg.scale = SIMD3(
                    Float(KeyStyle.param(
                        "stripWidth", 4)),
                    abs(by - ay)
                        + Float(KeyStyle.param(
                            "stripExtraLength", 2)),
                    Float(KeyStyle.param(
                        "stripThickness", 2)))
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
                          - top.y) - hingeLocalY
                        + Float(KeyStyle.param(
                            "headDrop", -3.5)),
                    0)
                head.scale = SIMD3(
                    Float(KeyStyle.param(
                        "headScaleX", 2.2)),
                    Float(KeyStyle.param(
                        "headScaleY", 4.0)),
                    Float(KeyStyle.param(
                        "headScaleZ", 1.1)))
            }
            addHinge(to: node, y: hingeLocalY)
            let collar = node.add(
                MetalNode(geo: .cylinder,
                          mat: Mat.plate.rawValue))
            collar.eulerZ = Float.pi / 2
            let collarW = Float(KeyStyle.param(
                "collarW", 3.4))
            collar.scale = SIMD3(
                collarW,
                Float(KeyStyle.param(
                    "collarH", 4.6)),
                collarW)
            strips.append(Strip(node: node,
                                base: base,
                                upper: upper))
        }
        // Rest-pose shadows from the same
        // projection applyStrip uses.
        for i in strips.indices {
            applyStrip(i, k: 0)
        }

        // Key roles (edge Q/P A/L +
        // shift/delete + bottom row, bare
        // Z/M): shared geometry math, same
        // as 2D fallback. Every key drives
        // a strip (full-key audit).
        let roles = TypewriterLeverMath.keyRoles(
            frames: layout.keys.map {
                (x: Double($0.frame.midX),
                 y: Double($0.frame.midY),
                 w: Double($0.frame.width))
            })
        let edgeIDs = Set(
            roles.edge.map { layout.keys[$0].id })
        let skipIDs = Set(
            roles.skip.map { layout.keys[$0].id })
        let bareIDs = Set(
            roles.bare.map { layout.keys[$0].id })
        let topRowMidY = layout.keys
            .filter { $0.frame.width <= 110 }
            .map(\.frame.midY).min() ?? 0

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
            if bareIDs.contains(key.id) {
                keyStripIndex[key.id] = index
                continue
            }
            let capBottom = key.frame.maxY
                - KeyStyle.param("stemTopInset", 3)
            let isEdge = edgeIDs.contains(key.id)
            let stemLen = isEdge
                ? KeyStyle.param("stemEdgeLength", 4)
                : min(
                    layout.rowPitch
                        * KeyStyle.param(
                            "stemPitchRatio", 0.62),
                    max(layout.pivotY - capBottom
                        - KeyStyle.param(
                            "stemPivotInset", 4),
                        KeyStyle.param(
                            "stemMinLength", 8)))
            let stemEndY = capBottom + stemLen
            let stem = root.add(
                MetalNode(geo: .box,
                          mat: Mat.strip.rawValue))
            let stemBase = SIMD3(
                wx(key.frame.midX),
                wy(capBottom + stemLen / 2),
                Float(KeyStyle.param("stemZ", -2)))
            stem.pos = stemBase
            stem.scale = SIMD3(
                Float(KeyStyle.param(
                    "stemWidth", 3.4)),
                Float(stemLen + KeyStyle.param(
                    "stemExtraLength", 2)),
                Float(KeyStyle.param(
                    "stemThickness", 1.8)))
            addBands(to: stem)
            // Edge attach in the row gap;
            // bottom-row keys clamp to
            // pivot-24 (the row3/4 gap) --
            // their own gap is below the
            // shaft, where no strip exists
            // to attach to.
            let attachY = isEdge
                ? min(CGFloat(TypewriterLeverMath
                    .edgeAttachY(
                        capBottom: Double(capBottom))),
                    layout.pivotY
                        - KeyStyle.param(
                            "edgeAttachPivotInset", 24))
                : CGFloat(TypewriterLeverMath
                    .attachY(
                        stemEndY: Double(stemEndY),
                        stripTopY: Double(
                            layout.stripTopY),
                        pivotY: Double(
                            layout.pivotY)))
            let attachX = stripCenters[index]
            let link = root.add(
                MetalNode(geo: .box,
                          mat: Mat.link.rawValue))
            addBands(to: link)
            let link2 = root.add(
                MetalNode(geo: .box,
                          mat: Mat.link.rawValue))
            addBands(to: link2)
            let hinge = root.add(MetalNode())
            addHinge(to: hinge, y: 0)
            var midHinge: MetalNode?
            if abs(key.frame.midY - topRowMidY)
                < 10, !isEdge {
                let group = root.add(MetalNode())
                addHinge(to: group, y: 0)
                midHinge = group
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
                hinge: hinge,
                midHinge: midHinge)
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
        // Space-group params (spacePlateW
        // etc.) are in group-local units,
        // BEFORE spaceGroupScale: defaults
        // below are this file's original
        // child values (plate 23.8 wide
        // inside a 0.7-scaled group, so
        // 16.66pt on screen). The 2D
        // fallback reads the SAME param
        // names and multiplies by
        // spaceGroupScale to get its
        // effective pt values -- one theme
        // value drives both, converted by
        // spaceGroupScale. Do not "fix"
        // the defaults to the on-screen
        // sizes here or the group scale
        // would apply twice.
        let top = space.maxY
            - KeyStyle.param("spaceTopInset", 1)
        let spread = space.width
            * KeyStyle.param(
                "spaceGroupSpread", 0.196)
        let groupScale = Float(KeyStyle.param(
            "spaceGroupScale", 0.7))
        let rivetX = Float(KeyStyle.param(
            "spaceRivetX", 8.05))
        let rivetScale = Float(KeyStyle.param(
            "spaceRivetScale", 1.19))
        let hookX = Float(KeyStyle.param(
            "spaceHookX", 10.5))
        let hookThick = Float(KeyStyle.param(
            "spaceHookThickness", 1.26))
        let tipX = Float(KeyStyle.param(
            "spaceHookTipX", 1.75))
        for fx in [space.midX - spread,
                   space.midX + spread] {
            let group = root.add(MetalNode())
            group.pos = SIMD3(
                wx(fx), wy(top),
                Float(KeyStyle.param(
                    "spaceGroupZ", -1)))
            // Keys shifted down 12; hinge
            // group back to the small 0.7
            // size (user 2026-12-31: enlarge
            // the keys, not the hinges).
            group.scale = SIMD3(
                groupScale, groupScale, groupScale)
            spaceGroups.append(
                (node: group, baseY: wy(top)))
            let plate = group.add(
                MetalNode(geo: .box,
                          mat: Mat.plate.rawValue))
            plate.pos = SIMD3(
                0,
                Float(KeyStyle.param(
                    "spacePlateY", -3.85)), 0)
            plate.scale = SIMD3(
                Float(KeyStyle.param(
                    "spacePlateW", 16.66))
                    / KeyStyle.param(
                        "spaceGroupScale", 0.7)),
                Float(KeyStyle.param(
                    "spacePlateH", 5.39))
                    / KeyStyle.param(
                        "spaceGroupScale", 0.7)),
                Float(KeyStyle.param(
                    "spacePlateThickness", 1.75)))
            addBands(to: plate)
            for rx: Float in [-rivetX, rivetX] {
                let rivet = group.add(
                    MetalNode(geo: .sphere,
                              mat: Mat.rivet.rawValue))
                rivet.pos = SIMD3(
                    rx,
                    Float(KeyStyle.param(
                        "spaceRivetY", -3.85)),
                    Float(KeyStyle.param(
                        "spaceRivetZ", 1.12)))
                rivet.scale = SIMD3(
                    rivetScale, rivetScale,
                    rivetScale)
            }
            let link = group.add(MetalNode())
            link.pos = SIMD3(
                0,
                Float(KeyStyle.param(
                    "spaceLinkY", -7.7)),
                Float(KeyStyle.param(
                    "spaceLinkZ", 0.5)))
            let linkBar = link.add(
                MetalNode(geo: .box,
                          mat: Mat.link.rawValue))
            linkBar.pos = SIMD3(
                0,
                Float(KeyStyle.param(
                    "spaceLinkBarY", -4.9)), 0)
            linkBar.scale = SIMD3(
                Float(KeyStyle.param(
                    "spaceLinkW", 4.9)),
                Float(KeyStyle.param(
                    "spaceLinkH", 10.5)),
                Float(KeyStyle.param(
                    "spaceLinkThickness", 1.4)))
            addBands(to: linkBar)
            spaceLinks.append(link)
            for hx: Float in [-hookX, hookX] {
                let hook = group.add(MetalNode())
                hook.pos = SIMD3(
                    hx, 0,
                    Float(KeyStyle.param(
                        "spaceHookZ", -0.5)))
                let leg = hook.add(
                    MetalNode(geo: .box,
                              mat: Mat.strip.rawValue))
                leg.pos = SIMD3(
                    0,
                    Float(KeyStyle.param(
                        "spaceHookLegY", -8.4)), 0)
                leg.scale = SIMD3(
                    Float(KeyStyle.param(
                        "spaceHookLegW", 3.15)),
                    Float(KeyStyle.param(
                        "spaceHookLegH", 16.8)),
                    hookThick)
                addBands(to: leg)
                let tip = hook.add(
                    MetalNode(geo: .box,
                              mat: Mat.strip.rawValue))
                tip.pos = SIMD3(
                    hx < 0 ? tipX : -tipX,
                    Float(KeyStyle.param(
                        "spaceHookTipY", -16.8)), 0)
                tip.scale = SIMD3(
                    Float(KeyStyle.param(
                        "spaceHookTipW", 6.3)),
                    Float(KeyStyle.param(
                        "spaceHookTipH", 2.8)),
                    hookThick)
                spaceHooks.append(hook)
            }
        }
    }
}
