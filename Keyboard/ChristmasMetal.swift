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
/// and the four candy glyphs stay 2D decor;
/// while this scene is up it suppresses the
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

    private enum Mat: Int {
        case snow = 1, particle = 2, socket = 3
        // Per-key bulb/glow materials start here.
        case bulbBase = 100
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
                renderer.requestFrame()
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
        built.requestFrame()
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
    }

    /// Memory warning / pressure (trimMemory
    /// full branch): shed the scene, 2D decor
    /// resumes, rebuild suppressed 60s. Hide
    /// needs no branch: the view tree dies with
    /// the keyboard and rebuilds on appear.
    func teardownForMemoryPressure() {
        teardownEngine(probe: true, cooldown: 60)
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
        waves = []
        let dark = KeyStyle.darkMode
        renderer.ambient = dark ? 0.42 : 0.58
        renderer.keyIntensity = dark ? 0.7 : 0.72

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
        renderer.setMaterial(
            Mat.socket.rawValue,
            color: SIMD4(0.22, 0.22, 0.24, 1),
            specular: 0.4, exponent: 24)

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
                for mound in mounds {
                    let node = renderer.root.add(
                        MetalNode(
                            geo: .sphere,
                            mat: Mat.snow.rawValue))
                    let rx = Float(
                        mound.radiusFrac
                            * Double(spread))
                    let h = Float(mound.height)
                    let pos = SIMD3<Float>(
                        wx(frame.midX + CGFloat(
                            mound.xFrac
                                * Double(spread))),
                        wy(frame.minY + 3),
                        6)
                    let scale = SIMD3<Float>(
                        rx, h, rx * 0.72)
                    node.pos = pos
                    node.scale = scale
                    entry.mounds.append(node)
                    entry.moundBase.append((pos, scale))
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
                let cx = frame.maxX - 8
                let socket = renderer.root.add(
                    MetalNode(
                        geo: .cylinder,
                        mat: Mat.socket.rawValue))
                socket.pos = SIMD3(
                    wx(cx), wy(frame.minY + 3), 7)
                socket.scale = SIMD3(1.9, 3.2, 1.9)
                let bulb = renderer.root.add(
                    MetalNode(geo: .sphere, mat: matId))
                bulb.pos = SIMD3(
                    wx(cx), wy(frame.minY + 10), 8)
                bulb.scale = SIMD3(3.1, 3.9, 3.1)
                bulb.alpha = 0.62
                entry.bulb = bulb
                let glow = renderer.root.add(
                    MetalNode(geo: .disc, mat: matId))
                let radius = Float(
                    min(frame.width, 46) * 0.95)
                // Stagger depth per key so
                // overlapping glows blend instead
                // of depth-rejecting each other.
                glow.pos = SIMD3(
                    wx(cx), wy(frame.minY + 12),
                    4 + Float(index) * 0.02)
                glow.scale = SIMD3(radius, radius, 1)
                glow.alpha = 0
                glow.shade = .glow
                entry.glow = glow
                entry.glowRadius = radius
            }
            entries[id] = entry
        }

        // Particle pool: fixed nodes, reused for
        // every burst, no per-press allocation.
        // Inactive particles carry no geometry so
        // they cost no instance.
        if snowOn {
            for _ in 0..<240 {
                let node = renderer.root.add(
                    MetalNode())
                node.mat = Mat.particle.rawValue
                node.alpha = 0
                particlePool.append(node)
            }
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
                count: 14)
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
                    wy(frame.minY + 2
                        + CGFloat(spec.dy)),
                    9)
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
            now - $0.start < 1.6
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
                    let u = age / 0.85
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
                bulb.alpha = 0.62 + 0.38 * min(f / 0.65, 1)
                let pulse = 1 + 0.28 * min(f / 0.65, 1)
                bulb.scale = SIMD3(
                    3.1 * pulse, 3.9 * pulse,
                    3.1 * pulse)
                // Middle strength: pressed key peak
                // glow alpha ~0.42, neighbours fall
                // off by ring, never a full wash.
                glow.alpha = 0.65 * f
                let grow = entry.glowRadius
                    * (0.55 + 0.45 * min(f / 0.65, 1))
                glow.scale = SIMD3(grow, grow, 1)
            }

            // Pile sink on press, smooth
            // re-accumulation after release.
            if !entry.mounds.isEmpty {
                let current = pileScale[id] ?? 1
                var next = current
                if pressedKeys.contains(id) {
                    next = max(0.45, current - 0.09)
                } else if let released =
                    releaseTime[id] {
                    let u = (now - released) / 0.9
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
                                    * Float(1 - next)
                                    * 0.5,
                            base.pos.z)
                    }
                }
            }
        }
        return active
    }
}
