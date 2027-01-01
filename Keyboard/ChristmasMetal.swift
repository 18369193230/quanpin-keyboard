import QuartzCore
import UIKit
import simd

/// Christmas true-3D decor overlay (user
/// 2026-12-31: same engine treatment as the
/// typewriter linkage). Snow piles and bulbs
/// are real geometry on the shared Metal
/// renderer (MetalScene.swift), in a
/// non-interactive scene whose slot flips
/// by mode: by day it sits ABOVE the caps
/// (snow piles on the cap top); by night
/// it drops BEHIND the key stack carrying
/// ONLY halo + glow, so the light shines
/// through the Liquid Glass while the
/// bulb body/socket/core and the random
/// motifs stay 2D ABOVE the glass, sharp
/// (two-part split, user 2026-12-31:
/// whole scene under the keys blurred
/// bulb + motifs into colour blobs).
/// Glyphs stay on the cap face above all
/// decor, fully readable.
/// Glyph centres stay clear: mounds hug the
/// top edge, glow is a soft disc centred on
/// the bulb at the cap corner.
///
/// Day: seeded snow mounds per key (density /
/// thickness from the pack's snow decor),
/// press shatters the pile into a pooled
/// particle burst and the pile sinks, then
/// re-accumulates smoothly on release.
/// Night: one ~8pt bulb per key drawn
/// 2D above the glass (body + socket +
/// filament core, Keys.swift), dark and
/// unlit at rest but recognisably a bulb;
/// this scene supplies only its halo/glow
/// under the glass. Press lights only
/// that key's bulb: a point source inside
/// the glass, brightest at the bulb, steep
/// falloff contained in the key, no rim
/// ring in any state (user 2026-12-31).
/// Day frost keys (~15%, same seed roll
/// as the 2D frost cracks) carry a real
/// shard layer: thin ice-glass fragments
/// with gaps between them on the cap face;
/// press shatters them outward tumbling
/// under gravity, release regrows the
/// layer over ~0.8s (user 2027-01-01:
/// real shatter, not drawn cracks).
/// Light spills onto the side of each
/// neighbour facing the source, back
/// side dark; neighbours do not light
/// their own bulbs. Leaves,
/// frost, cat hat, tree icon
/// and the four candy glyphs stay 2D decor.
/// Falling decor also runs here (user
/// 2026-12-31): the falling-leaves effect,
/// every style (snow/maple/ginkgo/sakura/
/// willow/mixed), is this scene's three
/// depth lanes of flipping flakes on the
/// shared renderer in every theme, day and
/// night -- Christmas snow is the standard,
/// not a Christmas-only set. Sole exception:
/// the typewriter theme, where falling
/// decor never runs. The 2D falling layer
/// is fallback only (controller hides it
/// while this scene truly has flakes up).
/// While this scene is up it suppresses the
/// 2D snow/glow on the keys it covers so
/// nothing double-draws (bulb body/motifs
/// stay 2D above glass), teardown (theme
/// switch, memory pressure, low headroom)
/// restores full 2D decor. Mounted in the
/// letters panel, full keyboard and nine-grid
/// alike; numbers/symbols panels keep 2D.
final class ChristmasSceneView: UIView {
    private let host = ThemeSceneHost(
        probePrefix: "christmas3d", onTop: true)
    private var renderer: MetalSceneRenderer? {
        host.renderer
    }
    private var keyFrames:
        [ObjectIdentifier: CGRect] = [:]
    private var coveredKeys: [UIView] = []

    private struct Entry {
        var frame: CGRect
        var seed: UInt64
        var mounds: [MetalNode] = []
        var moundBase: [(pos: SIMD3<Float>,
                         scale: SIMD3<Float>)] = []
        // Melt drip per snow key, animated
        // by tick (form/hang/detach/fall).
        var drips: [MetalNode] = []
        var dripBase: [(pos: SIMD3<Float>,
                        scale: SIMD3<Float>)] = []
        // One bulb per key, three on the
        // wide bottom keys (space/123/
        // return, user 2026-12-31).
        var halos: [MetalNode] = []
        var glows: [MetalNode] = []
        var bulbPoints: [CGPoint] = []
        var glowMatIds: [Int] = []
        var bulbMatIds: [Int] = []
        var bulbColors: [SIMD4<Float>] = []
        var washes: [SIMD4<Float>] = []
        // Frost shard layer (day only):
        // base transform + fly-out vector
        // per fragment, tick-animated.
        var shards: [(node: MetalNode,
                      pos: SIMD3<Float>,
                      scale: SIMD3<Float>,
                      rotZ: Float,
                      vel: SIMD3<Float>,
                      spin: Float)] = []
    }
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var pressedKeys: Set<ObjectIdentifier> = []
    private var pileScale: [ObjectIdentifier: Double] = [:]
    private var releaseTime:
        [ObjectIdentifier: CFTimeInterval] = [:]
    private var burstCount: [ObjectIdentifier: Int] = [:]
    private var pressTime:
        [ObjectIdentifier: CFTimeInterval] = [:]

    private struct ParticleState {
        var node: MetalNode
        var spec: ChristmasMath.Particle
        var origin: SIMD3<Float>
        var originY: Double
        var start: CFTimeInterval
        // Music-box flurry flakes reuse the
        // pool; frame set = flurry, nil =
        // shatter burst.
        var flurry: ChristmasMath.Flurry?
        var frame: CGRect?
    }
    private var particlePool: [MetalNode] = []
    private var particles: [ParticleState] = []
    private var waves: [(source: ObjectIdentifier,
                         origin: CGPoint,
                         wash: SIMD4<Float>,
                         start: CFTimeInterval)] = []
    private var flakeNodes: [(node: MetalNode,
                              spec: ChristmasMath
                                  .Flake,
                              alpha: Float)] = []

    /// Fired when 3D falling decor starts/
    /// stops being up, so the controller can
    /// hide / restore the 2D falling layer.
    var onFallingStateChanged: (() -> Void)?

    /// Falling decor wanted: the falling-
    /// leaves switch, any style, any theme,
    /// day or night (user 2026-12-31) --
    /// except typewriter, where the effect
    /// stays off entirely (user 2026-12-31).
    private var fallingWanted: Bool {
        Settings.fallingLeaves
            && !KeyStyle.typewriter
    }

    /// Scene lives for Christmas decor, for
    /// falling decor, or both.
    private var active: Bool {
        themed || fallingWanted
    }

    /// True only while flakes are actually
    /// rendering in 3D. Any fallback (Metal
    /// failure, low headroom, cooldown, not
    /// built yet) reads false and the 2D
    /// falling layer carries on.
    var falling3DActive: Bool {
        renderer != nil && fallingWanted
            && !flakeNodes.isEmpty
    }

    private enum Mat: Int {
        case snow = 1, particle = 2
        case melt = 4
        case flake = 5, flakeShade = 6
        case snowShade = 7
        case frost = 8
        // Per-key halo materials start here;
        // whole-key glow gets its own range
        // so it can run desaturated while
        // the halo stays vivid.
        case bulbBase = 100
        case glowBase = 300
        // Falling-style palettes: one range
        // per concrete style, 4 colours each.
        case fallingBase = 500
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
        setSuppression(false)
    }

    private var themed: Bool {
        KeyStyle.christmasDecor
    }

    /// Christmas day: scene above caps
    /// (snow on top). Christmas night:
    /// scene behind the key stack, halo/
    /// glow (and falling flakes) through
    /// glass; bulb body/motifs are 2D above
    /// it. Falling-only scenes (any other
    /// theme) always sit above the caps,
    /// day and night. Sibling order only.
    private func applyLayerSlot() {
        guard let superview else { return }
        if themed && KeyStyle.darkMode {
            superview.sendSubviewToBack(self)
        } else {
            superview.bringSubviewToFront(self)
        }
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        applyLayerSlot()
    }

    func refresh() {
        applyLayerSlot()
        if !active {
            teardownEngine(probe: true, cooldown: 0)
            isHidden = true
            return
        }
        isHidden = false
        ensureEngine()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard active else { return }
        if themed { collectFrames() }
        ensureEngine()
        if renderer == nil {
            // Key frames may not be laid out yet
            // on the first pass; retry next
            // runloop instead of waiting for the
            // next appearance refresh.
            scheduleEnsureEngine()
        }
    }

    // MARK: - Lifecycle (shared host)

    private func ensureEngine() {
        // Falling-only scenes need no key
        // frames; Christmas decor does.
        guard active,
              bounds.width > 100, bounds.height > 100,
              !themed || keyFrames.count > 8
        else { return }
        host.ensure(
            host: self, signature: layoutSignature(),
            // 30fps ambient (melt breathing /
            // falling flakes; press boosts to
            // panel rate). Christmas night
            // keeps 60 for bulb-glow tracking;
            // falling-only nights stay 30.
            fps: themed && KeyStyle.darkMode
                ? 60 : 30,
            build: { [weak self] renderer in
                guard let self else { return }
                renderer.onTick = { [weak self] now in
                    self?.tick(now) ?? false
                }
                buildNodes()
                // Suppression is Christmas-only;
                // falling-only scenes cover no
                // key decor.
                setSuppression(themed)
            },
            onChanged: { [weak self] in
                self?.onFallingStateChanged?()
            },
            onFailure: { [weak self] in
                self?.setSuppression(false)
                self?.onFallingStateChanged?()
            })
    }

    private func scheduleEnsureEngine() {
        host.scheduleEnsure { [weak self] in
            guard let self else { return }
            if themed { collectFrames() }
            ensureEngine()
        }
    }

    private func teardownEngine(probe: Bool,
                                cooldown: TimeInterval) {
        host.teardown(
            probe: probe, cooldown: cooldown,
            clear: { [weak self] in
                guard let self else { return }
                clearNodes()
                pressedKeys = []
                pileScale = [:]
                releaseTime = [:]
                pressTime = [:]
                setSuppression(false)
            },
            onChanged: { [weak self] in
                // 2D snowfall resumes if wanted.
                self?.onFallingStateChanged?()
            },
            onAbsent: { [weak self] in
                self?.setSuppression(false)
            })
    }

    func teardownForMemoryPressure() {
        teardownEngine(probe: true, cooldown: 60)
    }

    func setPaused(_ paused: Bool) {
        host.setPaused(
            paused,
            resumeFrame: falling3DActive
                || (themed && !KeyStyle.darkMode))
    }

    // MARK: - 2D decor suppression

    private func setSuppression(_ on: Bool) {
        for key in coveredKeys {
            if let button = key as? KeyButton {
                button.suppressSnowGlowDecor = on
            } else if let delete = key as? DeleteKey {
                delete.suppressSnowGlowDecor = on
            }
        }
    }
    // MARK: - Geometry collection

    private func collectFrames() {
        guard let container = superview else { return }
        // Nine-grid L-return segments have no
        // cap of their own: no snow on them.
        let found = ThemeSceneHost.keyFrames(
            in: container, excluding: self,
            convertTo: self
        ).filter { entry in
            if let button = entry.view as? KeyButton,
               button.chromeHidden {
                return false
            }
            let f = entry.frame
            return f.width > 20 && f.height > 20
                && f.intersects(bounds)
        }
        guard found.count > 8 else { return }
        keyFrames = Dictionary(
            uniqueKeysWithValues: found.map {
                (ObjectIdentifier($0.view), $0.frame)
            })
        coveredKeys = found.map { $0.view }
    }

    private func layoutSignature() -> Int {
        // Theme, falling switch/style, dark
        // mode and pack snow params/version
        // all rebuild or tear down.
        let snow = KeyStyle.decor("snow")
        var values = [
            Int(bounds.width), Int(bounds.height),
            themed ? 1 : 0,
            fallingWanted ? 1 : 0,
            KeyStyle.darkMode ? 1 : 0,
            Int((snow?.param("density", 0.62)
                ?? 0) * 100),
            Int((snow?.param("thickness", 6)
                ?? 0) * 10),
        ]
        values += (KeyStyle.palette?.version
            ?? "").utf8.map { Int($0) }
        values += FallingLeavesStyle.saved
            .rawValue.utf8.map { Int($0) }
        // Key frames only shape Christmas
        // decor; falling-only scenes must not
        // rebuild when keys move.
        let frames = (themed
            ? Array(keyFrames.values) : []).sorted {
            if abs($0.midY - $1.midY) > 1 {
                return $0.midY < $1.midY
            }
            return $0.midX < $1.midX
        }
        return ThemeSceneHost.signature(
            values, frames: frames)
    }

    // MARK: - Scene construction

    private func wx(_ x: CGFloat) -> Float {
        Float(x - bounds.width / 2)
    }
    private func wy(_ y: CGFloat) -> Float {
        Float(bounds.height / 2 - y)
    }

    private func clearNodes() {
        entries = [:]
        particles = []
        particlePool = []
        flakeNodes = []
        waves = []
    }

    private func buildNodes() {
        guard let renderer else { return }
        renderer.root.children = []
        clearNodes()
        let dark = KeyStyle.darkMode
        // Stronger key light / lower ambient
        // than the first cut: snow needs real
        // top-vs-side shading to read as volume
        // (device video 2026-12-31: flat smear).
        // Day snow must read white all over:
        // high ambient + soft key keeps the
        // diffuse near 1 on every face. The
        // old 0.46/1.05 split left top-facing
        // wide-key mounds at ~0.7 = grey lumps
        // (user 2026-12-31 device screenshot).
        renderer.ambient = dark ? 0.34 : 0.72
        renderer.keyIntensity = dark ? 0.85 : 0.55

        let snowDecor = KeyStyle.decor("snow")
        let snowOn = themed && (snowDecor?.showsIn(
            dark: dark, defaultMode: 0) ?? false)
        let bulbDecor = KeyStyle.decor("bulb")
        let bulbOn = themed && (bulbDecor?.showsIn(
            dark: dark, defaultMode: 1) ?? false)
        let density = snowDecor?.param(
            "density", 0.62) ?? 0.62
        let thickness = snowDecor?.param(
            "thickness", 6) ?? 6
        // Snow is near-pure white whatever
        // the pack tint says; a grey pack
        // colour must not grey the piles.
        let snowColor = SIMD4<Float>(1, 1, 1, 1)
        // Snow body/particles render unlit
        // pure white (user 2026-12-31: lit
        // top faces still shaded grey on
        // wide keys, grey lumps); the melt
        // material is only the translucent
        // drip, also unlit.
        // Wet specular (user 2026-12-31:
        // melting feel from the engine):
        // snow/melt run the wetSnow shade --
        // diffuse clamped white, strong
        // specular, fresnel translucent rim.
        // One material table; day/night is a
        // colour parameter (flakes warm at
        // night), not parallel builds.
        let materials: [(Mat, SIMD4<Float>,
                         Float, Float)] = [
            (.snow, snowColor, 1.4, 72),
            (.particle, snowColor, 0.9, 56),
            (.melt, SIMD4(0.94, 0.98, 1, 0.85),
             1.6, 96),
            // Snow side shade: very pale blue,
            // never grey (grey ring, user
            // 2026-12-31).
            (.snowShade, SIMD4(0.86, 0.92, 1, 1),
             0.9, 56),
            (.flake, dark
                ? SIMD4(1, 0.93, 0.84, 1)
                : SIMD4(1, 1, 1, 1), 0.2, 10),
            // Ice-glass shards: pale blue,
            // translucent, hard specular so
            // edges flash as they tumble.
            (.frost, SIMD4(0.78, 0.90, 1, 1),
             1.8, 120),
            (.flakeShade, dark
                ? SIMD4(0.82, 0.75, 0.66, 1)
                : SIMD4(0.70, 0.81, 0.95, 1),
             0.1, 8),
        ]
        for (mat, color, spec, exp) in materials {
            renderer.setMaterial(
                mat.rawValue, color: color,
                specular: spec, exponent: exp)
        }

        // Stable per-key order for material ids.
        let sorted = keyFrames.sorted {
            if abs($0.value.midY - $1.value.midY) > 10 {
                return $0.value.midY < $1.value.midY
            }
            return $0.value.midX < $1.value.midX
        }
        for (index, pair) in sorted.enumerated()
        where themed {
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
                for (mi, mound)
                    in mounds.enumerated() {
                    // Thick slumped pile sitting
                    // ON the cap face (user
                    // 2026-12-31: flat cloud
                    // sticker on the top edge):
                    // flat sheet 4-7pt thick -- pale
                    // blue side body offset
                    // down/right, pure-white
                    // crown up/left, very pale
                    // contact shadow fading out
                    // under the base. No grey:
                    // side is blue-white, top is
                    // unlit white.
                    let rx = Float(
                        mound.radiusFrac
                            * Double(spread))
                    let h = Float(mound.height)
                    let cx = wx(frame.midX + CGFloat(
                        mound.xFrac
                            * Double(spread)))
                    let baseY = frame.minY + 7
                    // Contact shadow: soft disc,
                    // steep falloff, no ring.
                    // Static (not in mounds) so
                    // press collapse leaves the
                    // contact patch behind.
                    if mi == 0 {
                    let shadow = renderer.root.add(
                        MetalNode(
                            geo: .disc,
                            mat: Mat.snowShade
                                .rawValue))
                    shadow.pos = SIMD3(
                        cx, wy(baseY + 0.5), 4)
                    shadow.scale = SIMD3(
                        rx * 1.08, 2.4, 1)
                    shadow.alpha = 0.16
                    shadow.shade = .pointGlow
                    shadow.scale.x = Float(spread) * 0.46
                    }
                    let layers: [(
                        mat: Int, wide: Float,
                        tall: Float, lift: Float,
                        dx: Float, z: Float,
                        alpha: Float
                    )] = [
                        // Side body: pale blue,
                        // slumped wide base.
                        (Mat.snowShade.rawValue,
                         1.0, 0.34, 0.32,
                         0.10, 5, 0.94),
                        // Main crown: pure white.
                        (Mat.snow.rawValue,
                         0.96, 0.38, 0.48,
                         -0.08, 7, 1),
                    ]
                    for layer in layers {
                        let node = renderer.root.add(
                            MetalNode(
                                geo: .sphere,
                                mat: layer.mat))
                        let pos = SIMD3<Float>(
                            cx + rx * layer.dx,
                            wy(baseY - CGFloat(
                                h * layer.lift)),
                            layer.z)
                        let scale = SIMD3<Float>(
                            rx * layer.wide,
                            h * layer.tall,
                            rx * layer.wide * 0.78)
                        node.pos = pos
                        node.scale = scale
                        node.alpha = layer.alpha
                        node.shade = .wetSnow
                        node.shadePhase = Float(mi)
                            * 1.7
                        entry.mounds.append(node)
                        entry.moundBase.append(
                            (pos, scale))
                    }
                    // Melt drip: one per snow
                    // key, tick-animated cycle
                    // (form/hang/detach/fall,
                    // user 2026-12-31 engine
                    // melt feel).
                    if mi == 0 {
                        let drip = ChristmasMath
                            .meltDrip(
                                seed: seed,
                                moundIndex: mi)
                            ?? ChristmasMath.MeltDrip(
                                dxFrac: 0.4,
                                length: 5,
                                width: 1.8)
                        let node = renderer.root.add(
                            MetalNode(
                                geo: .sphere,
                                mat: Mat.melt
                                    .rawValue))
                        let len = Float(drip.length)
                        let pos = SIMD3<Float>(
                            cx + Float(drip.dxFrac)
                                * rx,
                            wy(frame.minY + 12
                                + CGFloat(len * 0.35)),
                            6)
                        let scale = SIMD3<Float>(
                            Float(drip.width) / 2,
                            len / 2,
                            Float(drip.width) / 2)
                        node.pos = pos
                        node.scale = scale
                        node.alpha = 0.85
                        node.shade = .wetSnow
                        entry.drips.append(node)
                        entry.dripBase.append(
                            (pos, scale))
                    }
                }
            }

            // Frost shard layer: same seed
            // roll as 2D frost (seed ^
            // 0xF2057C4AC15EED, <0.15), same
            // corner origin, so exactly the
            // keys that had drawn cracks get
            // real fragments. Day only (snow
            // decor shows by day; night has
            // no frost). 12 shards per key,
            // ~5 keys => ~60 instances,
            // counted in the static budget.
            if snowOn && !dark {
                var frostRng = ChristmasMath.RNG(
                    state: seed ^ 0xF2057C4AC15EED)
                if frostRng.next() < 0.15 {
                    let corner = Int(
                        frostRng.next() * 4)
                    let ox = corner % 2 == 0
                        ? frame.minX + 3
                        : frame.maxX - 3
                    let oy = corner < 2
                        ? frame.minY + 3
                        : frame.maxY - 3
                    let inward = atan2(
                        Double(frame.midY - oy),
                        Double(frame.midX - ox))
                    let reach = Double(min(
                        frame.width,
                        frame.height))
                        * frostRng.range(0.75, 1.05)
                    for i in 0..<12 {
                        let branch = Double(i % 4)
                            / 3 - 0.5
                        let t = 0.18 + 0.82
                            * Double(i / 4) / 2
                            + frostRng.range(
                                -0.06, 0.06)
                        let angle = inward
                            + branch * 1.15
                            + frostRng.range(
                                -0.15, 0.15)
                        let px = ox + CGFloat(
                            cos(angle) * reach * t)
                        let py = oy + CGFloat(
                            sin(angle) * reach * t)
                        let node = renderer.root
                            .add(MetalNode(
                                geo: .box,
                                mat: Mat.frost
                                    .rawValue))
                        let pos = SIMD3<Float>(
                            wx(min(max(px,
                                frame.minX + 3),
                                frame.maxX - 3)),
                            wy(min(max(py,
                                frame.minY + 3),
                                frame.maxY - 3)),
                            9)
                        let scale = SIMD3<Float>(
                            Float(frostRng.range(
                                2.2, 4.2)),
                            Float(frostRng.range(
                                1.4, 2.8)),
                            0.45)
                        let rotZ = Float(angle)
                            + Float(frostRng.range(
                                -0.5, 0.5))
                        node.pos = pos
                        node.scale = scale
                        node.eulerZ = rotZ
                        node.alpha = 0.55
                        node.shade = .wetSnow
                        node.shadePhase =
                            Float(i) * 0.9
                        // Fly-out: away from the
                        // crack origin, up and
                        // toward viewer.
                        let speed = Float(
                            frostRng.range(26, 58))
                        let vel = SIMD3<Float>(
                            Float(cos(angle))
                                * speed,
                            Float(-sin(angle))
                                * speed * 0.7
                                + Float(frostRng
                                    .range(18, 42)),
                            Float(frostRng.range(
                                8, 26)))
                        entry.shards.append((
                            node, pos, scale, rotZ,
                            vel,
                            Float(frostRng.range(
                                -7, 7))))
                    }
                }
            }

            if bulbOn {
              let bulbCount = ChristmasMath
                .bulbCount(title: title)
              for slot in 0..<bulbCount {
                let hsb = ChristmasMath.bulbHSB(
                    seed: seed, slot: slot)
                let color = UIColor(
                    hue: CGFloat(hsb.hue),
                    saturation: CGFloat(
                        hsb.saturation),
                    brightness: CGFloat(
                        hsb.brightness),
                    alpha: 1)
                let rgba = color.simd4
                let matId = Mat.bulbBase.rawValue
                    + index * 3 + slot
                // Dark glass at rest (user
                // 2026-12-31: unpressed bulbs do
                // not light): tinted near-black
                // sphere, specular point keeps
                // the round glass shape readable;
                // tick lerps to the vivid colour
                // only while this key is pressed.
                let dg = ChristmasMath.darkGlass(
                    Double(rgba.x), Double(rgba.y),
                    Double(rgba.z))
                renderer.setMaterial(
                    matId,
                    color: SIMD4(
                        Float(dg.r), Float(dg.g),
                        Float(dg.b), 1),
                    specular: 1.2, exponent: 96)
                // Glass wash: the bulb colour
                // mixed toward white so it reads
                // as light through glass, not
                // saturated paint (user
                // 2026-12-31). The core inside
                // the bulb runs nearer white
                // still -- the hot filament.
                let wash = SIMD4<Float>(
                    rgba.x * 0.45 + 0.55,
                    rgba.y * 0.45 + 0.55,
                    rgba.z * 0.45 + 0.57, 1)
                let glowMatId = Mat.glowBase
                    .rawValue + index * 3 + slot
                renderer.setMaterial(
                    glowMatId, color: wash,
                    specular: 0.2, exponent: 8)
                // Multi-bulb keys divide the
                // width; single keys keep
                // the top-right corner.
                let cx = CGFloat(ChristmasMath
                    .bulbCenterX(
                        minX: Double(frame.minX),
                        width: Double(frame.width),
                        count: bulbCount,
                        slot: slot))
                // No bulb/socket/core nodes
                // here: those are 2D above the
                // glass (sharp). This scene
                // builds halo + glow only, under
                // the glass (two-part split).
                // Halo exists only while pressed:
                // no standing glow at rest.
                let halo = renderer.root.add(
                    MetalNode(geo: .disc, mat: matId))
                halo.pos = SIMD3(
                    wx(cx), wy(frame.minY + 12),
                    5 + Float(index) * 0.02)
                halo.scale = SIMD3(7, 7, 1)
                halo.alpha = 0
                halo.shade = .pointGlow
                entry.halos.append(halo)
                let glow = renderer.root.add(
                    MetalNode(
                        geo: .disc, mat: glowMatId))
                // Point source in glass: disc
                // centred on the bulb, radius
                // contained in the key, steep
                // power falloff (pointGlow
                // shader) -- bright at the
                // bulb, dead before the far
                // edge, nothing washed past
                // the cap (user 2026-12-31).
                let bulbPoint = CGPoint(
                    x: cx, y: frame.minY + 12)
                entry.bulbPoints.append(bulbPoint)
                let radius = Float(
                    ChristmasMath
                        .pointGlowRadius(
                            width: Double(
                                frame.width),
                            height: Double(
                                frame.height)))
                // Glow centre below the bulb
                // so the disc dies before the
                // top edge (first row cut
                // flat, user 2026-12-31).
                glow.pos = SIMD3(
                    wx(bulbPoint.x),
                    wy(bulbPoint.y + 6),
                    4 + Float(index) * 0.02)
                glow.scale = SIMD3(
                    radius, radius, 1)
                glow.alpha = 0
                glow.shade = .pointGlow
                entry.glows.append(glow)
                entry.glowMatIds.append(glowMatId)
                entry.bulbMatIds.append(matId)
                entry.bulbColors.append(rgba)
                entry.washes.append(wash)
              }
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
        // Christmas ceiling stays 768 even
        // though the renderer ceiling rose
        // for the typewriter scene.
        let budget = ChristmasMath.snowfallBudget(
            staticCount: staticCount,
            ceiling: min(768, MetalSceneRenderer
                .maxInstances))

        // Falling decor: three depth lanes
        // of soft discs flipping about their
        // horizontal axis (tick drives them;
        // positions are a pure function of
        // time, wrapping at the bounds).
        // Snow style keeps the Christmas
        // flake materials exactly; other
        // styles take their 2D palette and
        // their velocity/scale character
        // (leaves faster, bigger, sparser,
        // wider sway), mixed resolves per
        // flake. Disc + flip only, no new
        // shape geometry (user 2026-12-31).
        if fallingWanted, budget.flakes > 0 {
            let style = FallingLeavesStyle.saved
            let total = min(budget.flakes,
                            style.fallingCount)
            let concrete = FallingLeavesStyle
                .concreteStyles
            for (si, leafStyle)
                in concrete.enumerated()
            where leafStyle != .snow {
                for (ci, color)
                    in leafStyle.colors.enumerated() {
                    renderer.setMaterial(
                        Mat.fallingBase.rawValue
                            + si * 4 + ci,
                        color: color.simd4,
                        specular: 0.2, exponent: 10)
                }
            }
            let specs = ChristmasMath
                .snowfallFlakes(total: total)
            for (i, base) in specs.enumerated() {
                let leafStyle = style == .mixed
                    ? concrete[(i * 7) % concrete.count]
                    : style
                var spec = base
                if leafStyle != .snow {
                    spec.speed *= Double(
                        leafStyle.velocity) / 50
                    spec.diameter *= Double(
                        leafStyle.scale) / 0.24 * 1.35
                    spec.swayAmp *= 1.5
                }
                let matId: Int
                if leafStyle == .snow {
                    matId = spec.shaded
                        ? Mat.flakeShade.rawValue
                        : Mat.flake.rawValue
                } else {
                    let si = concrete.firstIndex(
                        of: leafStyle) ?? 0
                    matId = Mat.fallingBase.rawValue
                        + si * 4
                        + (i % leafStyle.colors.count)
                }
                let node = renderer.root.add(
                    MetalNode(geo: .disc, mat: matId))
                let radius = Float(spec.diameter) / 2
                node.scale = SIMD3(radius, radius, 1)
                node.shade = .glow
                // Leaves/petals cap below snow
                // alpha (2D: 0.85 vs snow to
                // 0.95).
                flakeNodes.append((
                    node, spec,
                    leafStyle == .snow ? 1 : 0.9))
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
        // Pool also serves the music-box
        // flurry (bare day keys, night
        // under glass), so it is built
        // even when snow decor is off.
        for _ in 0..<(themed
            ? budget.particlePool : 0) {
            let node = renderer.root.add(
                MetalNode())
            node.mat = Mat.particle.rawValue
            node.shade = .unlit
            node.alpha = 0
            particlePool.append(node)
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
        // Night flakes render behind the
        // glass caps with the bulbs; no
        // extra dim or they vanish.
        for (node, spec, alphaFactor)
            in flakeNodes {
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
                * state.brightness
                * Double(alphaFactor)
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
        if renderer != nil, entries[id] == nil {
            // Panel rebuilt under the scene:
            // entries keyed by dead view ids,
            // press would silently miss and
            // the bulb never lights. Force a
            // rebuild against live keys.
            collectFrames()
            host.invalidateSignature()
        }
        ensureEngine()
        guard renderer != nil,
              entries[id] != nil else { return }
        if pressed {
            guard pressedKeys.insert(id).inserted
            else { return }
            releaseTime[id] = nil
            pressTime[id] = CACurrentMediaTime()
            firePress(id: id, frame: frame)
        } else {
            guard pressedKeys.remove(id) != nil
            else { return }
            releaseTime[id] = CACurrentMediaTime()
        }
        // Snowfall idles the link at 30fps;
        // a press runs at full panel rate for
        // the glow's life so it tracks the
        // finger, then drops back.
        renderer?.boostFrameRate(seconds: 1.9)
        renderer?.requestFrame()
    }

    /// Free pool node, else recycle the
    /// oldest live particle (burst + flurry
    /// share the pool).
    private func acquireParticle() -> MetalNode? {
        if let free = particlePool.first(
            where: { $0.geo == nil }) {
            return free
        }
        guard let oldest = particles.first
        else { return nil }
        particles.removeFirst()
        return oldest.node
    }

    private func firePress(id: ObjectIdentifier,
                           frame: CGRect) {
        guard let entry = entries[id] else { return }
        let now = CACurrentMediaTime()
        // Night: this key lights its own bulb;
        // its light spills onto neighbours
        // (their bulbs stay at rest). Cap
        // concurrent sources so fast typing
        // cannot stack washes.
        for (point, wash) in zip(
            entry.bulbPoints, entry.washes) {
            waves.append((
                source: id, origin: point,
                wash: wash, start: now))
        }
        if waves.count > 9 {
            waves.removeFirst(waves.count - 9)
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
            for var spec in specs {
                // First row: cap upward speed by
                // headroom to the scene top so
                // the burst is not flat-cut;
                // other rows keep full speed.
                let launchY = Double(
                    frame.minY - 2)
                    + spec.dy
                spec.vy = ChristmasMath
                    .burstCappedVy(
                        spec.vy,
                        headroom: launchY,
                        radius: spec.radius)
                guard let node = acquireParticle()
                else { break }
                node.geo = .sphere
                node.shade = .unlit
                node.mat = Mat.particle.rawValue
                node.eulerX = 0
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
                    origin: origin,
                    originY: launchY,
                    start: now))
            }
        }
        // Music-box flurry (user
        // 2026-12-31): snow stirred up
        // inside the pressed key, drifting
        // down swaying, contained in the
        // key. Bare day keys get the full
        // flurry, snow keys a lighter one
        // after the shatter, night flakes
        // glow through the glass.
        let burst = (burstCount[id] ?? 0) + 1
        if entry.mounds.isEmpty {
            burstCount[id] = burst
        }
        // Night: no press flurry (user
        // 2026-12-31); night snow is the
        // ambient falling layer, not
        // per-key. Bulb light is the
        // press effect.
        let count = KeyStyle.darkMode
            ? 0 : (entry.mounds.isEmpty ? 22 : 14)
        let flakes = ChristmasMath.flurryFlakes(
            seed: entry.seed, burst: burst,
            count: count)
        for flake in flakes {
            guard let node = acquireParticle()
            else { break }
            node.geo = .disc
            node.shade = .glow
            node.mat = Mat.flake.rawValue
            let r = Float(flake.radius)
            node.scale = SIMD3(r, r, 1)
            node.alpha = 0
            particles.append(ParticleState(
                node: node,
                spec: ChristmasMath.Particle(
                    dx: 0, dy: 0, vx: 0, vy: 0,
                    vz: 0, radius: flake.radius,
                    life: flake.life + flake.delay),
                origin: SIMD3(
                    wx(frame.midX),
                    wy(frame.maxY - 3), 12),
                originY: 0, start: now,
                flurry: flake, frame: frame))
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
                if let flake = p.flurry,
                   let frame = p.frame {
                    let st = ChristmasMath
                        .flurryState(
                            flake, age: age,
                            width: Double(frame.width),
                            height: Double(
                                frame.height))
                    if age > flake.life
                        + flake.delay {
                        p.node.geo = nil
                        p.node.alpha = 0
                        p.node.shade = .unlit
                        p.node.mat = Mat.particle
                            .rawValue
                        return false
                    }
                    p.node.pos = SIMD3(
                        wx(frame.midX
                            + CGFloat(st.x)),
                        wy(frame.maxY - 3
                            - CGFloat(st.y)),
                        12)
                    p.node.eulerX = Float(st.flip)
                    p.node.alpha = Float(st.alpha)
                    return true
                }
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
                let fade = ChristmasMath
                    .burstTopFade(
                        y: p.originY + state.y,
                        radius: p.spec.radius)
                p.node.alpha = Float(
                    state.alpha * fade)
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
            // Own bulb vs spilled light: only
            // the pressed key's bulb/core/halo
            // light; neighbours keep dark
            // bulbs and only receive wash
            // spill in the source key's colour,
            // falling off with distance and
            // rising/falling with the source
            // envelope (user 2026-12-31).
            if !entry.glows.isEmpty {
                var own = 0.0
                var spill = 0.0
                var spillWash: SIMD4<Float>?
                var spillOrigin: CGPoint?
                var spillBest = 0.0
                for wave in waves {
                    let dx = Double(
                        entry.frame.midX - wave.origin.x)
                    let dy = Double(
                        entry.frame.midY - wave.origin.y)
                    let dist = (dx * dx + dy * dy)
                        .squareRoot()
                    if wave.source == id {
                        let u = (now - wave.start)
                            / 1.15
                        if u <= 1 {
                            own = max(
                                own,
                                ChristmasMath
                                    .glowEnvelope(u))
                        }
                    } else {
                        let age = now - wave.start
                            - ChristmasMath.spillDelay(
                                distance: dist)
                        if age < 0 { continue }
                        let u = age / 1.15
                        if u > 1 { continue }
                        let s = ChristmasMath
                            .spillStrength(
                                distance: dist)
                            * ChristmasMath
                                .glowEnvelope(u)
                        spill += s
                        if s > spillBest {
                            spillBest = s
                            spillWash = wave.wash
                            spillOrigin = wave.origin
                        }
                    }
                }
                // Multi-source spill stacks but
                // clamps below own-key level.
                spill = min(spill, 0.52)
                let level = min(1, own + spill)
                let f = Float(own)
                let norm = min(f, 1)
                // Halos: own press only, all
                // together on wide keys. Bulb
                // body/core flare is 2D above
                // glass (Keys.swift wave()).
                for (slot, halo) in
                    entry.halos.enumerated() {
                    let rgba = entry.bulbColors[slot]
                    let dg = ChristmasMath.darkGlass(
                        Double(rgba.x), Double(rgba.y),
                        Double(rgba.z))
                    let dark = SIMD4<Float>(
                        Float(dg.r), Float(dg.g),
                        Float(dg.b), 1)
                    renderer?.setMaterial(
                        entry.bulbMatIds[slot],
                        color: dark
                            + (rgba - dark) * norm,
                        specular: 1.2, exponent: 96)
                    halo.alpha = 0.48 * norm
                    let hr = 7.5 + 3.5 * norm
                    halo.scale = SIMD3(hr, hr, 1)
                }
                // Wash: own press = one point
                // source per bulb in its colour;
                // spill = first glow only, pulled
                // to the facing side, rest dark.
                let baseR = Float(
                    ChristmasMath.pointGlowRadius(
                        width: Double(entry.frame.width),
                        height: Double(
                            entry.frame.height)))
                for (slot, glow) in
                    entry.glows.enumerated() {
                    if own >= spill {
                        renderer?.setMaterial(
                            entry.glowMatIds[slot],
                            color: entry.washes[slot],
                            specular: 0.2, exponent: 8)
                        glow.alpha = Float(
                            ChristmasMath.glassGlowAlpha(
                                level: level))
                        glow.pos = SIMD3(
                            wx(entry.bulbPoints[slot].x),
                            wy(entry.bulbPoints[slot].y
                                + 6),
                            glow.pos.z)
                        let r = baseR
                            * (0.94 + 0.06 * norm)
                        glow.scale = SIMD3(r, r, 1)
                    } else if slot == 0,
                              let origin = spillOrigin {
                        renderer?.setMaterial(
                            entry.glowMatIds[slot],
                            color: spillWash
                                ?? entry.washes[slot],
                            specular: 0.2, exponent: 8)
                        glow.alpha = Float(
                            ChristmasMath.glassGlowAlpha(
                                level: level))
                        let dx = origin.x
                            - entry.frame.midX
                        let dy = origin.y
                            - entry.frame.midY
                        let len = max(hypot(dx, dy), 1)
                        let cxp = entry.frame.midX
                            + dx / len
                            * entry.frame.width * 0.30
                        let cyp = max(
                            entry.frame.midY
                                + dy / len
                                * entry.frame.height
                                * 0.30,
                            entry.frame.minY + 18)
                        glow.pos = SIMD3(
                            wx(cxp), wy(cyp), glow.pos.z)
                        let r = baseR * 0.72
                        glow.scale = SIMD3(r, r, 1)
                    } else {
                        glow.alpha = 0
                    }
                }
            }

            // Pile sink on press, smooth
            // re-accumulation after release,
            // plus continuous melt breathing
            // (user 2026-12-31: engine melt
            // feel): cap slowly slumps and
            // spreads, recovery settles wet
            // (height dips/spread widens
            // mid-recovery), press squashes
            // outward. Day scene runs 30fps
            // ambient for this + drips.
            if !entry.mounds.isEmpty {
                active = true
                let current = pileScale[id] ?? 1
                var next = current
                var settle = 0.0
                if pressedKeys.contains(id) {
                    next = max(0.28, current - 0.12)
                } else if let released =
                    releaseTime[id] {
                    let u = (now - released) / 1.4
                    next = ChristmasMath
                        .pileRecovery(u)
                    settle = sin(
                        min(max(u, 0), 1) * .pi)
                    if u >= 1 {
                        releaseTime[id] = nil
                        next = 1
                        settle = 0
                    }
                }
                pileScale[id] = next
                let breath = ChristmasMath
                    .meltBreath(
                        seed: entry.seed, time: now)
                let squash = pressedKeys
                    .contains(id) ? 1.08 : 1.0
                let height = next
                    * breath.height
                    * (1 - 0.08 * settle)
                let spread = breath.spread
                    * squash
                    * (1 + 0.06 * settle)
                for (i, mound)
                    in entry.mounds.enumerated() {
                    let base = entry.moundBase[i]
                    mound.scale = SIMD3(
                        base.scale.x * Float(spread),
                        base.scale.y
                            * Float(height),
                        base.scale.z)
                    mound.pos = SIMD3(
                        base.pos.x,
                        base.pos.y
                            - base.scale.y
                                * Float(1 - height),
                        base.pos.z)
                }
                // Melt drip cycle: form, hang
                // stretching, detach and fall
                // fading, rest. Press dims it
                // (pile shattered).
                let cycle = ChristmasMath
                    .meltDripCycle(
                        seed: entry.seed, time: now)
                for (i, drip)
                    in entry.drips.enumerated() {
                    let base = entry.dripBase[i]
                    drip.scale = SIMD3(
                        base.scale.x
                            * Float(cycle.width),
                        base.scale.y
                            * Float(cycle.length),
                        base.scale.z
                            * Float(cycle.width))
                    drip.pos = SIMD3(
                        base.pos.x,
                        base.pos.y
                            - base.scale.y
                                * Float(
                                    cycle.length - 1)
                            - Float(cycle.drop),
                        base.pos.z)
                    drip.alpha = Float(cycle.alpha)
                        * (pressedKeys.contains(id)
                            ? 0.3 : 1)
                }
            }

            // Frost shards: press shatters
            // (fly out, tumble, gravity,
            // fade over 0.55s, gone while
            // held); release regrows over
            // 0.8s (fragments settle back
            // and fade in, never snap).
            if !entry.shards.isEmpty {
                if pressedKeys.contains(id),
                   let start = pressTime[id] {
                    let age = Float(now - start)
                    if age < 0.55 { active = true }
                    let fade = max(
                        0, 1 - age / 0.55)
                    for shard in entry.shards {
                        shard.node.pos = SIMD3(
                            shard.pos.x
                                + shard.vel.x * age,
                            shard.pos.y
                                + shard.vel.y * age
                                - 130 * age * age,
                            shard.pos.z
                                + shard.vel.z * age)
                        shard.node.eulerX =
                            shard.spin * age
                        shard.node.eulerZ =
                            shard.rotZ
                            + shard.spin * 0.6 * age
                        shard.node.scale =
                            shard.scale
                        shard.node.alpha =
                            0.55 * fade
                    }
                } else if let released =
                    releaseTime[id] {
                    let u = min(max(
                        (now - released) / 0.8,
                        0), 1)
                    if u < 1 { active = true }
                    let ease = Float(
                        u * u * (3 - 2 * u))
                    for shard in entry.shards {
                        shard.node.pos = SIMD3(
                            shard.pos.x
                                + shard.vel.x
                                    * 0.05
                                    * (1 - ease),
                            shard.pos.y
                                + shard.vel.y
                                    * 0.05
                                    * (1 - ease),
                            shard.pos.z)
                        shard.node.eulerX =
                            shard.spin * 0.4
                                * (1 - ease)
                        shard.node.eulerZ =
                            shard.rotZ
                            + shard.spin * 0.25
                                * (1 - ease)
                        let grow = 0.55
                            + 0.45 * ease
                        shard.node.scale = SIMD3(
                            shard.scale.x * grow,
                            shard.scale.y * grow,
                            shard.scale.z)
                        shard.node.alpha =
                            0.55 * ease
                    }
                    if u >= 1,
                       entry.mounds.isEmpty {
                        releaseTime[id] = nil
                    }
                }
            }
        }
        return active
    }
}
