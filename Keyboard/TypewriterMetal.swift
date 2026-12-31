import QuartzCore
import UIKit
import simd

/// Layout snapshot the mechanism view hands
/// the engine: view-point key frames, 1:1
/// with the scene world (z=0 behind the
/// UIKit caps, so mechanism parts can never
/// paint over a key face -- the caps are
/// sibling views above the whole metal
/// layer).
struct TypewriterSceneLayout {
    var bounds: CGRect
    var keys: [(id: ObjectIdentifier, frame: CGRect)]
}

/// Real 3D typewriter mechanism on the
/// shared hand-written Metal renderer
/// (MetalScene.swift; SceneKit priced
/// +27-32MB on device and was abandoned).
/// This file is only the mechanism: node
/// construction, press animation, colours.
/// Renderer, pipeline, geometry and display
/// link are shared with the Christmas scene.
///
/// Structure (user-decided 2026-12-31, new
/// scheme, no longer following the
/// reference-video comb): every key carries
/// its own assembly inside its own column,
/// after the exploded diagram -- cap clip
/// under the round cap, key stem, U-fork
/// hinge (two prongs + bridge) on a pivot
/// pin, return spring (stacked coil rings),
/// pull link with riveted ends, hammer arm
/// + hammer head on a base bracket with
/// rivets. The space bar runs two assemblies
/// side by side. Parts live under the cap
/// and show in the row gap; nothing crosses
/// into a neighbouring column. Pressing
/// sinks clip+stem+fork, the spring
/// compresses, the fork turns on its pin,
/// the pull link re-aims and lifts the
/// hammer head; release springs back.
/// Motion math lives in
/// Shared/TypewriterLeverMath. Renders only
/// while animating.
final class TypewriterMetalEngine {
    private let layout: TypewriterSceneLayout
    private let renderer: MetalSceneRenderer
    private var root: MetalNode { renderer.root }

    private enum Mat: Int {
        case steel, link, plate, rivet, spring
    }

    /// One key's assembly. Local coords are
    /// world offsets from (key centre x, cap
    /// bottom): x right, y up, so a part
    /// `d` points below the cap sits at
    /// y = -d. `moving` (clip/stem/fork)
    /// sinks under press; `fork` turns on
    /// its pin; `spring` squashes from its
    /// base; `hammer` lifts about its pivot;
    /// `link` + end rivets re-aim between
    /// the fork lug and the hammer lug.
    private struct Assembly {
        var moving: MetalNode
        var fork: MetalNode
        var spring: MetalNode
        var hammer: MetalNode
        var link: MetalNode
        var linkRivets: [MetalNode]
    }
    private var assemblies:
        [ObjectIdentifier: [Assembly]] = [:]
    private var keyK: [ObjectIdentifier: Double] = [:]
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
        anims = []
        assemblies = [:]
        keyK = [:]
        pressedKeys = []
    }

    func updateColors() {
        func rgba(_ c: UIColor) -> SIMD4<Float> {
            var r: CGFloat = 0, g: CGFloat = 0
            var b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            return SIMD4(Float(r), Float(g),
                         Float(b), Float(a))
        }
        // Brushed steel, mid-tone (user
        // 2026-12-31: 1.0.141 all-black was
        // wrecked, callback to mid light steel
        // by day, mid grey standing out on the
        // charcoal night body). Ambient/key
        // sit between the pale and black
        // extremes; specular carries the metal
        // read on cylinders and pins.
        let night = KeyStyle.darkMode
        renderer.setMaterial(
            Mat.steel.rawValue,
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
            Mat.spring.rawValue,
            color: SIMD4(0.34, 0.35, 0.38, 1),
            specular: 0.8, exponent: 64)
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
        guard assemblies[id] != nil else { return }
        animate(tag: "key\(id)",
                from: keyK[id] ?? 0,
                pressed: pressed) { [weak self] k in
            guard let self else { return }
            self.keyK[id] = k
            self.apply(id, k: k)
        }
    }

    /// Press 0.09s ease-out-back, release
    /// 0.28s spring (durations in the shared
    /// math). The shared display link
    /// runs only while an animation is in
    /// flight (or one static frame is owed),
    /// then stops.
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

    /// One assembly under press travel k:
    /// clip/stem/fork sink, fork turns on its
    /// pin, spring compresses from its base,
    /// hammer arm lifts, pull link re-aims
    /// between its two riveted ends.
    private func apply(
        _ id: ObjectIdentifier, k: Double
    ) {
        guard let list = assemblies[id] else {
            return
        }
        let ends = TypewriterLeverMath
            .linkEndpoints(k: k)
        for asm in list {
            asm.moving.pos.y = -Float(
                TypewriterLeverMath.stemDrop(k: k))
            asm.fork.eulerZ = Float(
                TypewriterLeverMath.forkAngle(k: k))
            asm.spring.scale.y = Float(
                TypewriterLeverMath.springScaleY(k: k))
            asm.hammer.eulerZ = Float(
                TypewriterLeverMath.hammerAngle(k: k))
            // Link endpoints: view offsets
            // (y down) -> local (y up).
            let ax = Float(ends.a.x)
            let ay = -Float(ends.a.y)
            let bx = Float(ends.b.x)
            let by = -Float(ends.b.y)
            let dx = bx - ax
            let dy = by - ay
            let len = max(
                (dx * dx + dy * dy).squareRoot(), 1)
            asm.link.pos = SIMD3(
                (ax + bx) / 2, (ay + by) / 2, 1.5)
            asm.link.eulerZ = -atan2(dx, dy)
            asm.link.scale = SIMD3(3.4, len + 3, 1.5)
            if asm.linkRivets.count == 2 {
                asm.linkRivets[0].pos =
                    SIMD3(ax, ay, 2.4)
                asm.linkRivets[1].pos =
                    SIMD3(bx, by, 2.4)
            }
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
        assemblies = [:]
        keyK = [:]
        anims = []
        for key in layout.keys {
            // Space bar: two assemblies under
            // the wide cap, driven together.
            let centres: [CGFloat] =
                key.frame.width > 110
                ? [key.frame.midX
                       - key.frame.width * 0.28,
                   key.frame.midX
                       + key.frame.width * 0.28]
                : [key.frame.midX]
            var list: [Assembly] = []
            for cx in centres {
                list.append(buildAssembly(
                    cx: cx, frame: key.frame))
            }
            assemblies[key.id] = list
            apply(key.id, k: 0)
        }
    }

    /// Cap bottom in view points: round caps
    /// are ~cell-width circles centred in the
    /// cell, wide keys 36pt capsules.
    private func capBottom(_ frame: CGRect) -> CGFloat {
        let half = min(frame.width, 36) / 2
        return frame.midY + half - 1
    }

    private func buildAssembly(
        cx: CGFloat, frame: CGRect
    ) -> Assembly {
        let origin = root.add(MetalNode())
        origin.pos = SIMD3(
            wx(cx), wy(capBottom(frame)), 0)
        let wide = frame.width > 110

        // Moving group: cap clip, stem, fork.
        let moving = origin.add(MetalNode())
        let clip = moving.add(MetalNode(
            geo: .box, mat: Mat.plate.rawValue))
        clip.pos = SIMD3(0, -1.5, -1)
        clip.scale = SIMD3(wide ? 22 : 14, 4, 3)
        let stem = moving.add(MetalNode(
            geo: .cylinder, mat: Mat.steel.rawValue))
        stem.pos = SIMD3(0, -8, -1)
        stem.scale = SIMD3(2.2, 13, 2.2)
        // Pull-link lug on the stem's side.
        let lug = moving.add(MetalNode(
            geo: .box, mat: Mat.link.rawValue))
        lug.pos = SIMD3(5.5, -7, 0.5)
        lug.scale = SIMD3(4, 4, 2)

        // U-fork on its pivot pin (pin axis
        // toward viewer): two prongs + bridge,
        // turning as one about the pin.
        let fork = moving.add(MetalNode())
        fork.pos = SIMD3(0, -17, -1)
        for px: Float in [-4.5, 4.5] {
            let prong = fork.add(MetalNode(
                geo: .box, mat: Mat.steel.rawValue))
            prong.pos = SIMD3(px, 2.5, 0)
            prong.scale = SIMD3(3, 8, 2.4)
        }
        let bridge = fork.add(MetalNode(
            geo: .box, mat: Mat.steel.rawValue))
        bridge.pos = SIMD3(0, 5.5, 0)
        bridge.scale = SIMD3(12, 3, 2.4)
        let pin = fork.add(MetalNode(
            geo: .cylinder, mat: Mat.rivet.rawValue))
        pin.eulerX = Float.pi / 2
        pin.scale = SIMD3(1.7, 5, 1.7)

        // Return spring: coil rings stacked
        // beside the stem, squashing from the
        // base plate under press.
        let spring = origin.add(MetalNode())
        spring.pos = SIMD3(-6.5, -20, -2)
        for i in 0..<3 {
            let ring = spring.add(MetalNode(
                geo: .torus, mat: Mat.spring.rawValue))
            ring.pos = SIMD3(
                0, 2.2 + Float(i) * 3.4, 0)
            ring.scale = SIMD3(4.2, 1.7, 4.2)
        }

        // Hammer arm + head on the base pivot:
        // bent arm rising to the head block at
        // the key's right gap, attach lug where
        // the pull link lands.
        let hammer = origin.add(MetalNode())
        hammer.pos = SIMD3(-8, -21, -0.5)
        let arm = hammer.add(MetalNode(
            geo: .box, mat: Mat.link.rawValue))
        arm.pos = SIMD3(9, 6, 0)
        arm.eulerZ = -atan2(Float(18), Float(12))
        arm.scale = SIMD3(3.6, 23, 1.8)
        let head = hammer.add(MetalNode(
            geo: .box, mat: Mat.plate.rawValue))
        head.pos = SIMD3(18, 12, 0)
        head.scale = SIMD3(8, 6, 3.4)
        let pad = hammer.add(MetalNode(
            geo: .sphere, mat: Mat.rivet.rawValue))
        pad.pos = SIMD3(18, 15.2, 0)
        pad.scale = SIMD3(3.6, 2.0, 1.8)
        let hammerLug = hammer.add(MetalNode(
            geo: .box, mat: Mat.link.rawValue))
        hammerLug.pos = SIMD3(10, 8, 0.8)
        hammerLug.scale = SIMD3(4.5, 4.5, 2)

        // Pull link + its two end rivets
        // (re-aimed in apply).
        let link = origin.add(MetalNode(
            geo: .box, mat: Mat.link.rawValue))
        var rivets: [MetalNode] = []
        for _ in 0..<2 {
            let rivet = origin.add(MetalNode(
                geo: .sphere, mat: Mat.rivet.rawValue))
            rivet.scale = SIMD3(1.6, 1.6, 1.6)
            rivets.append(rivet)
        }

        // Base bracket: plate, pivot post,
        // rivets. Fixed to the body.
        let plate = origin.add(MetalNode(
            geo: .box, mat: Mat.plate.rawValue))
        plate.pos = SIMD3(0, -24.5, -3)
        plate.scale = SIMD3(wide ? 30 : 22, 3.5, 3)
        let post = origin.add(MetalNode(
            geo: .box, mat: Mat.plate.rawValue))
        post.pos = SIMD3(-8, -22, -2)
        post.scale = SIMD3(4.5, 7, 3)
        for rx: Float in [-8, 8] {
            let rivet = origin.add(MetalNode(
                geo: .sphere, mat: Mat.rivet.rawValue))
            rivet.pos = SIMD3(rx, -24.5, -1.2)
            rivet.scale = SIMD3(1.6, 1.6, 1.6)
        }

        return Assembly(
            moving: moving, fork: fork,
            spring: spring, hammer: hammer,
            link: link, linkRivets: rivets)
    }
}
