import QuartzCore
import UIKit
import simd

/// Christmas true-3D decor overlay (user
/// 2026-12-31: same engine treatment as the
/// typewriter linkage). Snow piles and bulbs
/// are real geometry on the shared Metal
/// renderer (MetalScene.swift), in a
/// non-interactive overlay ABOVE the caps --
/// snow sits on the cap top edge and bulb
/// light washes the key face, neither works
/// from the typewriter's underlay slot.
/// Glyph centres stay clear: mounds hug the
/// top edge, glow is a soft disc centred on
/// the bulb at the cap corner.
///
/// Day: seeded snow mounds per key (density /
/// thickness from the pack's snow decor),
/// press shatters the pile into a pooled
/// particle burst and the pile sinks, then
/// re-accumulates smoothly on release.
/// Night: one bulb per key, press fires a
/// keyboard-wide light wave -- neighbours
/// light ring by ring by distance and fade
/// in the same order (middle strength, the
/// 1.0.129-too-strong / 1.0.130-too-weak
/// lesson). Leaves, frost, cat hat, tree icon
/// and the four candy glyphs stay 2D decor.
/// Falling snow also runs here (user
/// 2026-12-31): three depth lanes of flipping
/// flakes on the shared renderer while the
/// falling-leaves switch is on, replacing the
/// 2D falling layer (the controller hides it
/// only while this scene truly has flakes up,
/// so a 3D fallback never leaves no snow).
/// While this scene is up it suppresses the
/// 2D snow/bulb on the keys it covers so
/// nothing double-draws, and teardown (theme
/// switch, memory pressure, low headroom)
/// restores full 2D decor. Mounted in the
/// letters panel, full keyboard and nine-grid
/// alike; numbers/symbols panels keep 2D.
final class ChristmasSceneView: UIView {
    private var renderer: MetalSceneRenderer?
    private var signature = 0
    private var building = false
    private var ensureScheduled = false
    private var suppressUntil = Date.distantPast
    private var keyFrames:
        [ObjectIdentifier: CGRect] = [:]
    private var coveredKeys: [UIView] = []

    private struct Entry {
        var frame: CGRect
        var seed: UInt64
        var mounds: [MetalNode] = []
        var moundBase: [(pos: SIMD3<Float>,
                         scale: SIMD3<Float>)] = []
        var bulb: MetalNode?
        var halo: MetalNode?
        var glow: MetalNode?
        var glowRadius: Float = 20
    }
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var pressedKeys: Set<ObjectIdentifier> = []
    private var pileScale: [ObjectIdentifier: Double] = [:]
    private var releaseTime:
        [ObjectIdentifier: CFTimeInterval] = [:]
    private var burstCount: [ObjectIdentifier: Int] = [:]

    private struct ParticleState {
        var node: MetalNode
        var spec: ChristmasMath.Particle
        var origin: SIMD3<Float>
        var start: CFTimeInterval
    }
    private var particlePool: [MetalNode] = []
    private var particles: [ParticleState] = []
    private var waves: [(origin: CGPoint,
                         start: CFTimeInterval)] = []
    private var flakeNodes: [(node: MetalNode,
                              spec: ChristmasMath
                                  .Flake)] = []

    /// Fired when 3D snowfall starts/stops
    /// being up, so the controller can hide /
    /// restore the 2D falling layer.
    var onSnowfallStateChanged: (() -> Void)?

    /// Falling snow wanted: Christmas theme
    /// plus the falling-leaves switch (the
    /// switch is the user's one control for
    /// falling decor; typewriter forbids it
    /// via `themed` already).
    private var snowfallWanted: Bool {
        themed && Settings.fallingLeaves
    }

    /// True only while flakes are actually
    /// rendering in 3D. Any fallback (Metal
    /// failure, low headroom, cooldown, not
    /// built yet) reads false and the 2D
    /// snowfall layer carries on.
    var snowfall3DActive: Bool {
        renderer != nil && snowfallWanted
            && !flakeNodes.isEmpty
    }

    private enum Mat: Int {
        case snow = 1, particle = 2, socket = 3
        case snowShadow = 4
        case flake = 5, flakeShade = 6
        // Per-key bulb materials start here;
        // whole-key glow gets its own range
        // so it can run desaturated while
        // the bulb itself stays vivid.
        case bulbBase = 100
        case glowBase = 300
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        KeyStyle.addPressObserver(
            owner: ObjectIdentifier(self)
        ) { [weak self] key, pressed in
            self?.setPressed(key: key,
                             pressed: pressed)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        KeyStyle.removePressObserver(
            owner: ObjectIdentifier(self))
        clearSuppression()
    }

    /// 3D decor applies when a decor theme
    /// declares snow or bulb (Christmas built-in
    /// or a pushed pack with the same elements)
    /// and the typewriter mechanism is not up.
    private var themed: Bool {
        KeyStyle.hasDecor && !KeyStyle.typewriter
            && (KeyStyle.decor("snow") != nil
                || KeyStyle.decor("bulb") != nil)
    }

    func refresh() {
        if !themed {
            teardownEngine(probe: true, cooldown: 0)
            isHidden = true
            return
        }
        isHidden = false
        ensureEngine()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard themed else { return }
        collectFrames()
        ensureEngine()
        if renderer == nil {
            // Key frames may not be laid out yet
            // on the first pass; retry next
            // runloop instead of waiting for the
            // next appearance refresh.
            scheduleEnsureEngine()
        }
    }

    // MARK: - Lifecycle (typewriter口径)

    private func ensureEngine() {
        guard themed, !building,
              bounds.width > 100, bounds.height > 100,
              keyFrames.count > 8
        else { return }
        let sig = layoutSignature()
        if let renderer {
            if sig != signature {
                signature = sig
                renderer.worldSize = bounds.size
                renderer.resize(to: bounds)
                buildNodes()
                applySuppression()
                renderer.setPreferredFPS(
                    snowfallWanted ? 30 : 60)
                renderer.requestFrame()
                onSnowfallStateChanged?()
            }
            return
        }
        guard Date() >= suppressUntil,
              PerfLog.availMB() > 56 else { return }
        building = true
        PerfLog.recordLifecycle(
            "christmas3dBuildStart")
        let built = MetalSceneRenderer(
            host: self, onTop: true)
        guard built.isViable else {
            // Metal setup failed: full 2D decor
            // carries the theme, retry later.
            built.teardown()
            suppressUntil =
                Date().addingTimeInterval(60)
            building = false
            clearSuppression()
            onSnowfallStateChanged?()
            return
        }
        renderer = built
        signature = sig
        built.worldSize = bounds.size
        built.onFirstFrame = {
            PerfLog.recordLifecycle(
                "christmas3dFirstFrame")
        }
        built.onTick = { [weak self] now in
            self?.tick(now) ?? false
        }
        buildNodes()
        applySuppression()
        building = false
        built.setPreferredFPS(
            snowfallWanted ? 30 : 60)
        built.requestFrame()
        onSnowfallStateChanged?()
    }

    private func scheduleEnsureEngine() {
        guard !ensureScheduled else { return }
        ensureScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.ensureScheduled = false
            self.collectFrames()
            self.ensureEngine()
        }
    }

    private func teardownEngine(probe: Bool,
                                cooldown: TimeInterval) {
        guard let renderer else {
            clearSuppression()
            return
        }
        renderer.teardown()
        self.renderer = nil
        signature = 0
        entries = [:]
        particles = []
        particlePool = []
        flakeNodes = []
        waves = []
        pressedKeys = []
        pileScale = [:]
        releaseTime = [:]
        if cooldown > 0 {
            suppressUntil =
                Date().addingTimeInterval(cooldown)
        }
        clearSuppression()
        if probe {
            PerfLog.recordLifecycle(
                "christmas3dTeardown")
        }
        // 2D snowfall resumes if still wanted.
        onSnowfallStateChanged?()
    }

    /// Memory warning / pressure (trimMemory
    /// full branch): shed the scene, 2D decor
    /// resumes, rebuild suppressed 60s. Hide
    /// needs no branch: the view tree dies with
    /// the keyboard and rebuilds on appear.
    func teardownForMemoryPressure() {
        teardownEngine(probe: true, cooldown: 60)
    }

    /// Covered / off-panel pause, mirroring
    /// the 2D falling layer: snowfall must
    /// not render unseen. Resume re-arms the
    /// link when flakes are up.
    func setPaused(_ paused: Bool) {
        renderer?.setPaused(paused)
        if !paused, snowfall3DActive {
            renderer?.requestFrame()
        }
    }

    // MARK: - 2D decor suppression

    private func applySuppression() {
        for key in coveredKeys {
            if let button = key as? KeyButton {
                button.suppressSnowBulbDecor = true
            } else if let delete = key as? DeleteKey {
                delete.suppressSnowBulbDecor = true
            }
        }
    }

    private func clearSuppression() {
        for key in coveredKeys {
            if let button = key as? KeyButton {
                button.suppressSnowBulbDecor = false
            } else if let delete = key as? DeleteKey {
                delete.suppressSnowBulbDecor = false
            }
        }
    }

    // MARK: - Geometry collection

    private func collectFrames() {
        guard let container = superview else { return }
        var frames: [ObjectIdentifier: CGRect] = [:]
        var covered: [UIView] = []
        func walk(_ view: UIView) {
            if view === self { return }
            let isKey = view is KeyButton
                || view is DeleteKey
            if isKey {
                if let button = view as? KeyButton,
                   button.chromeHidden {
                    // Nine-grid L-return segments:
                    // no cap of their own, no snow.
                } else {
                    let f = view.convert(
                        view.bounds, to: self)
                    if f.width > 20, f.height > 20,
                       f.intersects(bounds) {
                        frames[ObjectIdentifier(view)] = f
                        covered.append(view)
                    }
                }
            }
            view.subviews.forEach(walk)
        }
        walk(container)
        guard frames.count > 8 else { return }
        keyFrames = frames
        coveredKeys = covered
    }

    private func layoutSignature() -> Int {
        var hash = Int(bounds.width) &* 131
            &+ Int(bounds.height)
        hash = hash &* 131
            &+ (KeyStyle.darkMode ? 1 : 0)
        // Falling-snow switch: toggling it
        // rebuilds with / without flakes.
        hash = hash &* 131
            &+ (Settings.fallingLeaves ? 1 : 0)
        // Pack-driven snow params / version: a
        // pushed pack update must rebuild piles.
        let snow = KeyStyle.decor("snow")
        hash = hash &* 131 &+ Int(
            (snow?.param("density", 0.62) ?? 0) * 100)
        hash = hash &* 131 &+ Int(
            (snow?.param("thickness", 6) ?? 0) * 10)
        for byte in (KeyStyle.palette?.version
            ?? "").utf8 {
            hash = hash &* 131 &+ Int(byte)
        }
        for (id, frame) in keyFrames.sorted(by: {
            if abs($0.value.midY - $1.value.midY) > 1 {
                return $0.value.midY < $1.value.midY
            }
            return $0.value.midX < $1.value.midX
        }) {
            _ = id
            hash = hash &* 131
                &+ Int(frame.midX.rounded())
            hash = hash &* 131
                &+ Int(frame.midY.rounded())
            hash = hash &* 131
                &+ Int(frame.width.rounded())
        }
        return hash
    }

    // MARK: - Scene construction

    private func wx(_ x: CGFloat) -> Float {
        Float(x - bounds.width / 2)
    }
    private func wy(_ y: CGFloat) -> Float {
        Float(bounds.height / 2 - y)
    }

    private func buildNodes() {
        guard let renderer else { return }
        renderer.root.children = []
        entries = [:]
        particles = []
        particlePool = []
        flakeNodes = []
        waves = []
        let dark = KeyStyle.darkMode
        // Stronger key light / lower ambient
        // than the first cut: snow needs real
        // top-vs-side shading to read as volume
        // (device video 2026-12-31: flat smear).
        renderer.ambient = dark ? 0.34 : 0.46
        renderer.keyIntensity = dark ? 0.85 : 1.05

        let snowDecor = KeyStyle.decor("snow")
        let snowOn = snowDecor?.showsIn(
            dark: dark, defaultMode: 0) ?? false
        let bulbDecor = KeyStyle.decor("bulb")
        let bulbOn = bulbDecor?.showsIn(
            dark: dark, defaultMode: 1) ?? false
        let density = snowDecor?.param(
            "density", 0.62) ?? 0.62
        let thickness = snowDecor?.param(
            "thickness", 6) ?? 6
        var snowColor = SIMD4<Float>(1, 1, 1, 1)
        if let hex = snowDecor?.colors?.first,
           let (r, g, b) = ThemePack.rgb(hex) {
            snowColor = SIMD4(
                Float(r), Float(g), Float(b), 1)
        }
        renderer.setMaterial(
            Mat.snow.rawValue, color: snowColor,
            specular: 0.35, exponent: 18)
        renderer.setMaterial(
            Mat.particle.rawValue, color: snowColor,
            specular: 0.2, exponent: 10)
        // Pale grey-blue snow shade for pile
        // bases and contact shadow: barely
        // tinted, near snow brightness (user
        // 2026-12-31: saturated blue base
        // glowed like a cloud band).
        renderer.setMaterial(
            Mat.snowShadow.rawValue,
            color: SIMD4(0.83, 0.87, 0.92, 1),
            specular: 0.1, exponent: 8)
        renderer.setMaterial(
            Mat.socket.rawValue,
            color: SIMD4(0.22, 0.22, 0.24, 1),
            specular: 0.4, exponent: 24)
        // Falling flakes: day white with a
        // blue-grey shaded face, night warm
        // white as if catching the bulb light,
        // kept dim so it never glares.
        renderer.setMaterial(
            Mat.flake.rawValue,
            color: dark
                ? SIMD4(1, 0.93, 0.84, 1)
                : SIMD4(1, 1, 1, 1),
            specular: 0.2, exponent: 10)
        renderer.setMaterial(
            Mat.flakeShade.rawValue,
            color: dark
                ? SIMD4(0.82, 0.75, 0.66, 1)
                : SIMD4(0.70, 0.81, 0.95, 1),
            specular: 0.1, exponent: 8)

        // Stable per-key order for material ids.
        let sorted = keyFrames.sorted {
            if abs($0.value.midY - $1.value.midY) > 10 {
                return $0.value.midY < $1.value.midY
            }
            return $0.value.midX < $1.value.midX
        }
        for (index, pair) in sorted.enumerated() {
            let (id, frame) = pair
            let title = coveredKeys.first {
                ObjectIdentifier($0) == id
            }.flatMap {
                ($0 as? KeyButton)?.titleText
            } ?? "delete"
            let seed = ChristmasMath.seed(
                title: title,
                width: Double(frame.width))
            var entry = Entry(frame: frame, seed: seed)

            if snowOn {
                let spread = min(frame.width, 110)
                let mounds = ChristmasMath.snowMounds(
                    seed: seed, density: density,
                    thickness: thickness)
                if !mounds.isEmpty {
                    // Soft contact shadow on the
                    // cap face under the pile.
                    let shadow = renderer.root.add(
                        MetalNode(
                            geo: .disc,
                            mat: Mat.snowShadow
                                .rawValue))
                    shadow.pos = SIMD3(
                        wx(frame.midX),
                        wy(frame.minY + 8), 3)
                    shadow.scale = SIMD3(
                        Float(spread) * 0.34,
                        5, 1)
                    shadow.alpha = 0.22
                    shadow.shade = .glow
                }
                for mound in mounds {
                    // Three stacked spheres per
                    // mound, round bun proportions
                    // (height comparable to width,
                    // not a flat cloud slice),
                    // inside the top edge, glyph
                    // centre left clear.
                    let rx = Float(
                        mound.radiusFrac
                            * Double(spread))
                    let h = Float(mound.height)
                    let cx = wx(frame.midX + CGFloat(
                        mound.xFrac
                            * Double(spread)))
                    let layers: [(
                        mat: Int, wide: Float,
                        tall: Float, lift: Float
                    )] = [
                        (Mat.snowShadow.rawValue,
                         0.92, 0.38, 0),
                        (Mat.snow.rawValue,
                         0.78, 0.42, 0.45),
                        (Mat.snow.rawValue,
                         0.5, 0.36, 0.82),
                    ]
                    for layer in layers {
                        let node = renderer.root.add(
                            MetalNode(
                                geo: .sphere,
                                mat: layer.mat))
                        let pos = SIMD3<Float>(
                            cx,
                            wy(frame.minY + 5
                                - CGFloat(
                                    h * layer.lift)),
                            7)
                        let scale = SIMD3<Float>(
                            rx * layer.wide,
                            h * layer.tall,
                            rx * layer.wide * 0.72)
                        node.pos = pos
                        node.scale = scale
                        entry.mounds.append(node)
                        entry.moundBase.append(
                            (pos, scale))
                    }
                }
            }

            if bulbOn {
                let hsb = ChristmasMath.bulbHSB(
                    seed: seed)
                let color = UIColor(
                    hue: CGFloat(hsb.hue),
                    saturation: CGFloat(
                        hsb.saturation),
                    brightness: CGFloat(
                        hsb.brightness),
                    alpha: 1)
                var r: CGFloat = 0, g: CGFloat = 0
                var b: CGFloat = 0, a: CGFloat = 0
                color.getRed(
                    &r, green: &g, blue: &b, alpha: &a)
                let rgba = SIMD4<Float>(
                    Float(r), Float(g), Float(b), 1)
                let matId = Mat.bulbBase.rawValue
                    + index
                renderer.setMaterial(
                    matId, color: rgba,
                    specular: 0.9, exponent: 64)
                // Whole-key wash runs desaturated
                // (mixed toward pale grey) so a
                // lit row reads as coloured light
                // on dark caps, not a rainbow
                // light box (user 2026-12-31).
                let wash = SIMD4<Float>(
                    rgba.x * 0.55 + 0.34,
                    rgba.y * 0.55 + 0.34,
                    rgba.z * 0.55 + 0.36, 1)
                let glowMatId = Mat.glowBase
                    .rawValue + index
                renderer.setMaterial(
                    glowMatId, color: wash,
                    specular: 0.2, exponent: 8)
                let cx = frame.maxX - 10
                let socket = renderer.root.add(
                    MetalNode(
                        geo: .cylinder,
                        mat: Mat.socket.rawValue))
                socket.pos = SIMD3(
                    wx(cx), wy(frame.minY + 3), 7)
                socket.scale = SIMD3(2.6, 4.2, 2.6)
                let bulb = renderer.root.add(
                    MetalNode(geo: .sphere, mat: matId))
                bulb.pos = SIMD3(
                    wx(cx), wy(frame.minY + 12), 9)
                // ~6.8pt diameter bulb (user
                // 2026-12-31: 9.2pt too big, first
                // cut 6pt too speck-like; halo
                // carries the rest), near-opaque.
                bulb.scale = SIMD3(3.4, 4.0, 3.4)
                bulb.alpha = 0.88
                entry.bulb = bulb
                // Standing halo so the bulb reads
                // as a light source at rest.
                let halo = renderer.root.add(
                    MetalNode(geo: .disc, mat: matId))
                halo.pos = SIMD3(
                    wx(cx), wy(frame.minY + 12),
                    5 + Float(index) * 0.02)
                halo.scale = SIMD3(11, 11, 1)
                halo.alpha = 0.28
                halo.shade = .glow
                entry.halo = halo
                let glow = renderer.root.add(
                    MetalNode(
                        geo: .disc, mat: glowMatId))
                // Whole-key wash: disc centred on
                // the key, radius covering the
                // full cap (was centred on the
                // bulb corner and fell off before
                // reaching the glyph).
                let radius = Float(min(
                    max(frame.width, frame.height)
                        * 0.95, 64))
                // Stagger depth per key so
                // overlapping glows blend instead
                // of depth-rejecting each other.
                glow.pos = SIMD3(
                    wx(frame.midX), wy(frame.midY),
                    4 + Float(index) * 0.02)
                glow.scale = SIMD3(radius, radius, 1)
                glow.alpha = 0
                glow.shade = .glow
                entry.glow = glow
                entry.glowRadius = radius
            }
            entries[id] = entry
        }

        // Instance budget: static decor is
        // placed; flakes and the burst pool
        // split what remains under the ceiling
        // (over it the renderer drops the whole
        // frame, so this is a hard budget).
        let staticCount = renderer.root.children
            .filter { $0.geo != nil }.count
        let budget = ChristmasMath.snowfallBudget(
            staticCount: staticCount,
            ceiling: MetalSceneRenderer
                .maxInstances)

        // Falling snowfall: three depth lanes
        // of soft discs flipping about their
        // horizontal axis (tick drives them;
        // positions are a pure function of
        // time, wrapping at the bounds).
        if snowfallWanted, budget.flakes > 0 {
            let specs = ChristmasMath
                .snowfallFlakes(total: budget.flakes)
            for spec in specs {
                let node = renderer.root.add(
                    MetalNode(
                        geo: .disc,
                        mat: spec.shaded
                            ? Mat.flakeShade.rawValue
                            : Mat.flake.rawValue))
                let radius = Float(spec.diameter) / 2
                node.scale = SIMD3(radius, radius, 1)
                node.shade = .glow
                flakeNodes.append((node, spec))
            }
            updateFlakes(CACurrentMediaTime())
        }

        // Particle pool: fixed nodes, reused for
        // every burst, no per-press allocation.
        // Inactive particles carry no geometry so
        // they cost no instance; the pool size
        // is the budget remainder so a burst
        // storm can never push the frame over
        // the instance ceiling either.
        if snowOn {
            for _ in 0..<budget.particlePool {
                let node = renderer.root.add(
                    MetalNode())
                node.mat = Mat.particle.rawValue
                node.alpha = 0
                particlePool.append(node)
            }
        }
    }

    /// Place every flake for time `now`.
    /// Flip is a real rotation about the
    /// horizontal axis (the disc foreshortens
    /// edge-on) and alpha follows the flip
    /// brightness, so flakes flash and dim
    /// as they tumble.
    private func updateFlakes(
        _ now: CFTimeInterval
    ) {
        let width = Double(bounds.width)
        let height = Double(bounds.height)
        let dim = KeyStyle.darkMode ? 0.82 : 1.0
        for (node, spec) in flakeNodes {
            let state = ChristmasMath.flakeState(
                spec, time: now,
                width: width, height: height)
            let lane = ChristmasMath
                .flakeLanes[spec.lane]
            node.pos = SIMD3(
                wx(CGFloat(state.x)),
                wy(CGFloat(state.y)),
                Float(lane.z))
            node.eulerX = Float(state.flip)
            node.eulerZ = Float(state.spinAngle)
            let alpha = lane.alpha
                * state.brightness * dim
            node.alpha = Float(alpha)
        }
    }

    // MARK: - Press motion

    private func setPressed(key: UIView,
                            pressed: Bool) {
        guard themed else { return }
        let id = ObjectIdentifier(key)
        if keyFrames[id] == nil {
            collectFrames()
        }
        guard let frame = keyFrames[id] else {
            return
        }
        ensureEngine()
        guard renderer != nil,
              entries[id] != nil else { return }
        if pressed {
            guard pressedKeys.insert(id).inserted
            else { return }
            releaseTime[id] = nil
            firePress(id: id, frame: frame)
        } else {
            guard pressedKeys.remove(id) != nil
            else { return }
            releaseTime[id] = CACurrentMediaTime()
        }
        renderer?.requestFrame()
    }

    private func firePress(id: ObjectIdentifier,
                           frame: CGRect) {
        guard let entry = entries[id] else { return }
        let now = CACurrentMediaTime()
        // Night: keyboard-wide light wave from
        // this key. Cap concurrent waves so fast
        // typing cannot stack light washes.
        if entry.bulb != nil {
            waves.append((
                origin: CGPoint(
                    x: frame.midX, y: frame.midY),
                start: now))
            if waves.count > 6 {
                waves.removeFirst(
                    waves.count - 6)
            }
        }
        // Day: snow shatter burst from the pile.
        if !entry.mounds.isEmpty {
            let burst = (burstCount[id] ?? 0) + 1
            burstCount[id] = burst
            let specs = ChristmasMath.burstParticles(
                seed: entry.seed, burst: burst,
                count: 30)
            let spread = Double(
                min(frame.width, 110))
            for spec in specs {
                let node: MetalNode
                if let free = particlePool.first(
                    where: { $0.geo == nil }) {
                    node = free
                } else if let oldest = particles.first {
                    // Pool exhausted: recycle the
                    // oldest live particle.
                    node = oldest.node
                    particles.removeFirst()
                } else {
                    break
                }
                node.geo = .sphere
                let origin = SIMD3<Float>(
                    wx(frame.midX + CGFloat(
                        spec.dx * spread)),
                    wy(frame.minY - 2
                        + CGFloat(spec.dy)),
                    10)
                node.pos = origin
                let r = Float(spec.radius)
                node.scale = SIMD3(r, r, r)
                node.alpha = 1
                particles.append(ParticleState(
                    node: node, spec: spec,
                    origin: origin, start: now))
            }
        }
    }

    /// Per-frame update: particles integrate,
    /// glow waves sweep, piles sink/recover.
    /// Returns true while anything still moves.
    private func tick(_ now: CFTimeInterval) -> Bool {
        var active = false

        // Snowfall is continuous while wanted:
        // the link stays up at 30fps (set in
        // ensureEngine) and flakes wrap by
        // pure time function, no allocation.
        if !flakeNodes.isEmpty {
            active = true
            updateFlakes(now)
        }

        if !particles.isEmpty {
            active = true
            particles = particles.filter { p in
                let age = now - p.start
                let state = ChristmasMath
                    .particleState(p.spec, age: age)
                if state.alpha <= 0 {
                    p.node.geo = nil
                    p.node.alpha = 0
                    return false
                }
                p.node.pos = SIMD3(
                    p.origin.x + Float(state.x),
                    p.origin.y - Float(state.y),
                    p.origin.z + Float(state.z))
                p.node.alpha = Float(state.alpha)
                return true
            }
        }

        waves = waves.filter {
            now - $0.start < 2.2
        }
        if !waves.isEmpty {
            active = true
        }
        for (id, entry) in entries {
            // Bulb/glow level from all live waves.
            if let bulb = entry.bulb,
               let glow = entry.glow {
                var level = 0.0
                for wave in waves {
                    let dx = Double(
                        entry.frame.midX - wave.origin.x)
                    let dy = Double(
                        entry.frame.midY - wave.origin.y)
                    let dist = (dx * dx + dy * dy)
                        .squareRoot()
                    let age = now - wave.start
                        - ChristmasMath.waveDelay(
                            distance: dist)
                    if age < 0 { continue }
                    let u = age / 1.15
                    if u > 1 { continue }
                    let strength = ChristmasMath
                        .waveStrength(distance: dist)
                    level = max(
                        level,
                        strength
                            * ChristmasMath
                                .glowEnvelope(u))
                }
                let f = Float(level)
                let norm = min(f / 0.62, 1)
                bulb.alpha = 0.88 + 0.12 * norm
                let pulse = 1 + 0.3 * norm
                bulb.scale = SIMD3(
                    3.4 * pulse, 4.0 * pulse,
                    3.4 * pulse)
                if let halo = entry.halo {
                    halo.alpha = 0.28 + 0.32 * norm
                    let hr = 11 + 6 * norm
                    halo.scale = SIMD3(hr, hr, 1)
                }
                // Middle gear (user 2026-12-31:
                // invisible, then rainbow light
                // box; settle between): pressed
                // key wash peaks ~0.5 alpha in a
                // desaturated colour, neighbours
                // ring by ring, caps dark at
                // rest.
                glow.alpha = 0.8 * f
                let grow = entry.glowRadius
                    * (0.6 + 0.4 * norm)
                glow.scale = SIMD3(grow, grow, 1)
            }

            // Pile sink on press, smooth
            // re-accumulation after release.
            if !entry.mounds.isEmpty {
                let current = pileScale[id] ?? 1
                var next = current
                if pressedKeys.contains(id) {
                    next = max(0.28, current - 0.12)
                } else if let released =
                    releaseTime[id] {
                    let u = (now - released) / 1.4
                    next = ChristmasMath
                        .pileRecovery(u)
                    if u >= 1 {
                        releaseTime[id] = nil
                        next = 1
                    }
                }
                if next != current {
                    active = true
                    pileScale[id] = next
                    for (i, mound)
                        in entry.mounds.enumerated() {
                        let base = entry.moundBase[i]
                        mound.scale = SIMD3(
                            base.scale.x,
                            base.scale.y
                                * Float(next),
                            base.scale.z)
                        mound.pos = SIMD3(
                            base.pos.x,
                            base.pos.y
                                - base.scale.y
                                    * Float(1 - next),
                            base.pos.z)
                    }
                }
            }
        }
        return active
    }
}
