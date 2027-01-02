import QuartzCore
import UIKit
import simd

/// Generic theme rendering layer (user
/// 2027-01-02: themes are a generic rendering
/// layer, every future theme ships by push).
/// One interpreter renders any pack's scene
/// description (ThemeSceneSpec: material
/// table + element generators + press
/// actions) on the shared Metal renderer.
/// The app knows element kinds -- band
/// strips, key links, space groups, snow
/// piles, frost shards, bulb glow, press
/// flurry, falling decor, primitives/groups
/// and a typeball -- never theme names: the
/// typewriter linkage and the Christmas
/// decor are two compositions of these
/// elements declared in their packs, and a
/// new theme is a new composition pushed as
/// JSON. Only a genuinely new element kind
/// needs an app build, once.
///
/// Behaviour parity: element builders carry
/// the exact geometry/motion the two
/// hard-coded scenes had (defaults equal the
/// built-in values, pack params override),
/// merged here so press/tick/particles exist
/// once. Instance ceiling, memory probes,
/// teardown/cooldown and the 2D fallback are
/// the shared host's, unchanged.

/// Geometry snapshot a host view hands the
/// engine: bounds + live key frames (view
/// coords, 1:1 with the scene world).
struct ThemeSceneLayout {
    var bounds: CGRect
    var keys: [(id: ObjectIdentifier,
                frame: CGRect, title: String)]
    var spaceFrame: CGRect?
}

final class ThemeSceneEngine {
    private let spec: ThemeSceneSpec
    private let layout: ThemeSceneLayout
    private let renderer: MetalSceneRenderer?
    private let fallbackRoot = MetalNode()
    private var root: MetalNode {
        renderer?.root ?? fallbackRoot
    }
    /// Material name -> renderer id + colour
    /// (colour kept for the 2D fallback draw).
    private var matIds: [String: Int] = [:]
    private var matColors: [Int: SIMD4<Float>] = [:]
    private var nextMatId = 1

    // Derived layout geometry (same anchors
    // the hard-coded scenes computed).
    private var bandStart: CGFloat = 0
    private var bandEnd: CGFloat = 0
    private var stripTopY: CGFloat = 30
    private var slotTopY: CGFloat = 14.7
    private var pivotY: CGFloat = 226
    private var hingeY: CGFloat = 121
    private var rowPitch: CGFloat = 45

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

    init(renderer: MetalSceneRenderer?,
         spec: ThemeSceneSpec,
         layout: ThemeSceneLayout) {
        self.renderer = renderer
        self.spec = spec
        self.layout = layout
        deriveGeometry()
        registerMaterials()
        renderer?.onTick = { [weak self] now in
            self?.tick(now) ?? false
        }
        buildNodes()
        renderer?.requestFrame()
    }

    func clearState() {
        // Detach the whole node subtree, not
        // just the side references below:
        // root outlives this engine (it is
        // the renderer's), so children left
        // attached would keep every node
        // alive and render on top of the
        // next scene. fallbackRoot is the
        // no-renderer twin; clear both.
        renderer?.root.children.removeAll()
        fallbackRoot.children.removeAll()
        anims = []
        strips = []
        stripShadows = []
        stripK = [:]
        stripCounter.reset()
        keyStrip = [:]
        keyLinks = [:]
        keyStripIndex = [:]
        keyK = [:]
        spaceGroups = []
        spaceHooks = []
        spaceLinks = []
        entries = [:]
        particles = []
        particlePool = []
        flakeNodes = []
        waves = []
        pressedKeys = []
        pileScale = [:]
        releaseTime = [:]
        pressTime = [:]
        primNodes = []
        ballNode = nil
        carriageNode = nil
        carriageCol = 0
        inkNodes = [:]
        inkHistory = []
    }

    func hasKey(_ id: ObjectIdentifier) -> Bool {
        layout.keys.contains { $0.id == id }
    }
    func hasEntry(_ id: ObjectIdentifier) -> Bool {
        entries[id] != nil
    }
    var hasEntries: Bool { !entries.isEmpty }
    var fallingActive: Bool { !flakeNodes.isEmpty }

    // MARK: - Params / materials

    /// Pack param (night variant aware).
    private func p(_ name: String,
                   _ fallback: CGFloat) -> CGFloat {
        KeyStyle.param(name, fallback)
    }
    /// Element param wins, then pack param,
    /// then the built-in default.
    private func ep(_ element: ThemeElement?,
                    _ name: String,
                    _ fallback: Double) -> Double {
        if let v = element?.params?[name],
           ThemePack.paramValid(v) {
            return v
        }
        return Double(KeyStyle.param(
            name, CGFloat(fallback)))
    }
    private func el(_ type: String) -> ThemeElement? {
        spec.element(type)
    }
    private func shows(_ element: ThemeElement,
                       defaultMode: Double) -> Bool {
        element.showsIn(dark: KeyStyle.darkMode,
                        defaultMode: defaultMode)
    }

    private func setMaterial(
        _ id: Int, color: SIMD4<Float>,
        specular: Float, exponent: Float,
        metal: Float = 0, grain: Float = 0,
        relief: Float = 0, grooves: Float = 0
    ) {
        matColors[id] = color
        renderer?.setMaterial(
            id, color: color, specular: specular,
            exponent: exponent, metal: metal,
            grain: grain, relief: relief,
            grooves: grooves)
    }

    /// Material id by name; unknown names get
    /// a neutral grey so a pack typo degrades
    /// instead of crashing.
    private func mat(_ name: String) -> Int {
        if let id = matIds[name] { return id }
        let id = nextMatId
        nextMatId += 1
        matIds[name] = id
        setMaterial(id, color: SIMD4(0.6, 0.6, 0.62, 1),
                    specular: 0.3, exponent: 24)
        return id
    }

    /// Register the pack's material table.
    /// Colour: palette key (night reads the
    /// Dark variant) else literal fallback.
    /// Spec/exponent: pack params
    /// "<name>Spec"/"<name>Exp" (night
    /// variants) override the table, keeping
    /// the pre-format-2 push knobs working.
    func registerMaterials() {
        let night = KeyStyle.darkMode
        for m in spec.materials ?? [] {
            let id = mat(m.name)
            var color: SIMD4<Float>?
            if let key = m.color {
                let name = night ? key + "Dark" : key
                if let hex = KeyStyle.palette?
                    .palette[name]
                    ?? KeyStyle.palette?
                        .palette[key],
                   let (r, g, b, a) =
                    ThemePack.rgb(hex) {
                    color = SIMD4(Float(r), Float(g),
                                  Float(b), Float(a))
                }
            }
            if color == nil {
                let hex = night
                    ? (m.fallbackDark ?? m.fallback)
                    : m.fallback
                if let hex,
                   let (r, g, b, a) =
                    ThemePack.rgb(hex) {
                    color = SIMD4(Float(r), Float(g),
                                  Float(b), Float(a))
                }
            }
            let specDay = m.spec ?? 0.3
            let expDay = m.exponent ?? 24
            setMaterial(
                id,
                color: color
                    ?? SIMD4(0.6, 0.6, 0.62, 1),
                specular: Float(p(
                    m.name + (night ? "SpecNight"
                                    : "Spec"),
                    CGFloat(night
                        ? (m.specNight ?? specDay)
                        : specDay))),
                exponent: Float(p(
                    m.name + (night ? "ExpNight"
                                    : "Exp"),
                    CGFloat(night
                        ? (m.exponentNight ?? expDay)
                        : expDay))),
                metal: Float(min(max(
                    night
                        ? (m.metalNight
                            ?? m.metal ?? 0)
                        : (m.metal ?? 0),
                    0), 1)),
                grain: Float(min(max(
                    night
                        ? (m.grainNight
                            ?? m.grain ?? 0)
                        : (m.grain ?? 0),
                    0), 1)),
                relief: Float(min(max(
                    night
                        ? (m.reliefNight
                            ?? m.relief ?? 0)
                        : (m.relief ?? 0),
                    0), 2)),
                grooves: Float(min(max(
                    m.grooves ?? 0, 0), 64)))
        }
        // Shadow alpha push knobs (legacy
        // names) ride the shadow material.
        if let id = matIds["shadow"],
           var c = matColors[id] {
            c.w = night
                ? Float(p("shadowAlphaNight", 0.22))
                : Float(p("shadowAlphaDay", 0.18))
            setMaterial(id, color: c, specular: 0,
                        exponent: 1)
        }
        renderer?.ambient = Float(p(
            night ? "ambientNight" : "ambientDay",
            CGFloat(spec.param(
                night ? "ambientNight"
                      : "ambientDay",
                night ? 0.34 : 0.5))))
        renderer?.keyIntensity = Float(p(
            night ? "keyNight" : "keyDay",
            CGFloat(spec.param(
                night ? "keyNight" : "keyDay",
                night ? 1.0 : 0.8))))
        renderer?.requestFrame()
    }

    // MARK: - Geometry derivation

    private var worldW: CGFloat { layout.bounds.width }
    private var worldH: CGFloat { layout.bounds.height }
    private func wx(_ x: CGFloat) -> Float {
        Float(x - worldW / 2)
    }
    private func wy(_ y: CGFloat) -> Float {
        Float(worldH / 2 - y)
    }
    /// Perspective compensation for back
    /// planes (camera half-fov 17 degrees):
    /// scale back-plane x/size by the inverse
    /// shrink so slots/shadows screen-centre
    /// on their strip.
    private func backFactor(z: Float) -> Float {
        let dist = Float(worldH / 2)
            / tan(Float(17) * Float.pi / 180)
        return (dist - z) / dist
    }
    private func backX(_ x: CGFloat,
                       z: Float) -> Float {
        wx(x) * backFactor(z: z)
    }

    private func deriveGeometry() {
        let frames = layout.keys.map(\.frame)
        guard !frames.isEmpty else { return }
        let topY = frames.map(\.midY).min() ?? 0
        let bottomY = frames.map(\.midY).max()
            ?? layout.bounds.height - 30
        pivotY = layout.spaceFrame?.midY ?? bottomY
        let topRow = frames
            .filter { abs($0.midY - topY) < 10 }
            .sorted { $0.midX < $1.midX }
        if topRow.count >= 9 {
            // Band = second to second-last
            // top-row key centres (W-O on a
            // full keyboard), shifted by the
            // pack's bandOffset.
            let bandOffset = p("bandOffset", 1.45)
            bandStart = topRow[1].midX + bandOffset
            bandEnd = topRow[topRow.count - 2].midX
                + bandOffset
            stripTopY = p("stripTopY", 30)
            slotTopY = p("slotTopY", 14.7)
        }
        var rowMids: [CGFloat] = []
        for y in frames.map(\.midY).sorted() {
            if rowMids.last.map({ abs($0 - y) > 10 })
                ?? true {
                rowMids.append(y)
            }
        }
        if rowMids.count > 1 {
            hingeY = rowMids[1] - p("hingeDrop", 12)
        }
        let pitches = zip(rowMids, rowMids.dropFirst())
            .map { $1 - $0 }.filter { $0 > 20 }
        if let first = pitches.first {
            rowPitch = first
        }
    }

    /// Layout fingerprint inputs for the host
    /// signature (rebuild on geometry move).
    var signatureValues: [Int] {
        [Int(layout.bounds.width),
         Int(layout.bounds.height),
         Int(bandStart.rounded()),
         Int(bandEnd.rounded()),
         Int(stripTopY.rounded()),
         Int(slotTopY.rounded()),
         Int(pivotY.rounded()),
         Int(hingeY.rounded()),
         Int(rowPitch.rounded())]
    }

    // MARK: - Band strips / key links / space
    // (compound generators; geometry and
    // press motion carried over from the
    // hard-coded linkage scene unchanged)

    private struct Strip {
        var node: MetalNode
        var base: SIMD3<Float>
        var upper: MetalNode
    }
    private var strips: [Strip] = []
    private var stripShadows:
        [(node: MetalNode, cx: CGFloat,
          factor: Float)] = []
    private var stripCenters: [CGFloat] = []
    private var stripK: [Int: Double] = [:]
    private var stripCounter =
        LeverRefCounter<Int>()
    private var keyStrip:
        [ObjectIdentifier: Int] = [:]

    private struct KeyLink {
        var stem: MetalNode
        var stemBase: SIMD3<Float>
        var link: MetalNode
        var stemEnd: CGPoint
        var attach: CGPoint
        var stripIndex: Int
        var link2: MetalNode
        var hinge: MetalNode
        var midHinge: MetalNode?
    }
    private var keyLinks:
        [ObjectIdentifier: KeyLink] = [:]
    private var keyStripIndex:
        [ObjectIdentifier: Int] = [:]
    private var keyK: [ObjectIdentifier: Double] = [:]
    private var spaceGroups:
        [(node: MetalNode, baseY: Float)] = []
    private var spaceHooks: [MetalNode] = []
    private var spaceLinks: [MetalNode] = []
    private var spaceK: Double = 0

    /// Brushed-metal bands on a flat bar:
    /// highlight strip + edge strip as
    /// children in the bar's scaled local
    /// space. Geometry, not shader, carries
    /// the metal read.
    private func addBands(to bar: MetalNode) {
        let bandH = Float(p("bandHeight", 0.98))
        let bandD = Float(p("bandDepth", 0.14))
        let hi = bar.add(MetalNode(
            geo: .box, mat: mat("highlight")))
        hi.pos = SIMD3(Float(p("bandHiX", -0.32)), 0,
                       Float(p("bandHiZ", 0.54)))
        hi.scale = SIMD3(Float(p("bandHiW", 0.18)),
                         bandH, bandD)
        hi.alpha = Float(p("bandHiAlpha", 0.50))
        let edge = bar.add(MetalNode(
            geo: .box, mat: mat("edge")))
        edge.pos = SIMD3(
            Float(p("bandEdgeX", 0.37)), 0,
            Float(p("bandEdgeZ", 0.54)))
        edge.scale = SIMD3(
            Float(p("bandEdgeW", 0.14)), bandH, bandD)
        edge.alpha = KeyStyle.darkMode
            ? Float(p("bandEdgeAlphaNight", 0.5))
            : Float(p("bandEdgeAlphaDay", 0.45))
    }

    /// Hinge hardware at height y: twin ears
    /// front/back, pin along z, rivet caps.
    private func addHinge(to parent: MetalNode,
                          y: Float) {
        let earSize = Float(p("earSize", 5.8))
        let earZ = Float(p("earZ", 1.8))
        let pinRadius = Float(p("pinRadius", 1.6))
        let capZ = Float(p("rivetCapZ", 2.6))
        let capScale = Float(p("rivetCapScale", 1.7))
        for ez: Float in [-earZ, earZ] {
            let ear = parent.add(MetalNode(
                geo: .box, mat: mat("plate")))
            ear.pos = SIMD3(0, y, ez)
            ear.scale = SIMD3(
                earSize, earSize,
                Float(p("earThickness", 1.4)))
        }
        let pin = parent.add(MetalNode(
            geo: .cylinder, mat: mat("rivet")))
        pin.pos = SIMD3(0, y, 0)
        pin.eulerX = Float.pi / 2
        pin.scale = SIMD3(
            pinRadius, Float(p("pinLength", 5)),
            pinRadius)
        for cz: Float in [-capZ, capZ] {
            let cap = parent.add(MetalNode(
                geo: .sphere, mat: mat("rivet")))
            cap.pos = SIMD3(0, y, cz)
            cap.scale = SIMD3(capScale, capScale,
                              capScale)
        }
    }

    private func buildBandStrips(
        _ element: ThemeElement
    ) {
        let count = Int(ep(element, "count",
                           Double(TypewriterLeverMath
                               .combCount)))
        stripCenters = TypewriterLeverMath
            .combCenters(
                count: count,
                bandStart: Double(bandStart),
                bandEnd: Double(bandEnd))
            .map { CGFloat($0) }
        let points = TypewriterLeverMath.stripPoints(
            topY: Double(stripTopY),
            pivotY: Double(pivotY),
            hingeY: Double(hingeY))
        // Capsule slot holes behind the heads
        // (box + two end discs, ends narrowed
        // to the middle's visible width).
        let slotH = stripTopY - slotTopY
            + p("slotExtraHeight", 8.7)
        let slotEndRatio = Float(p("slotEndRatio", 0.67))
        for cx in stripCenters {
            func capsule(matId: Int, halfW: Float,
                         halfH: Float, z: Float) {
                let f = backFactor(z: z)
                let cy = slotTopY + slotH / 2
                let straight = max(0, halfH - halfW)
                let body = root.add(MetalNode(
                    geo: .box, mat: matId))
                body.pos = SIMD3(backX(cx, z: z),
                                 wy(cy), z)
                body.scale = SIMD3(halfW, straight, 1) * f
                body.shade = .unlit
                for sgn: Float in [-1, 1] {
                    let cap = root.add(MetalNode(
                        geo: .disc, mat: matId))
                    cap.pos = SIMD3(
                        backX(cx, z: z),
                        wy(cy) + sgn * straight * f, z)
                    cap.scale = SIMD3(
                        halfW * slotEndRatio,
                        halfW, 1) * f
                    cap.shade = .discAA
                }
            }
            capsule(matId: mat("slotRim"),
                    halfW: Float(p("rimHalfWidth", 5.1)),
                    halfH: Float(slotH / 2)
                        + Float(p("rimExtra", 0.6)),
                    z: Float(p("slotRimZ", -12.5)))
            capsule(matId: mat("slot"),
                    halfW: Float(p("slotHalfWidth", 4.5)),
                    halfH: Float(slotH / 2),
                    z: Float(p("slotZ", -12)))
            let shadow = root.add(MetalNode(
                geo: .box, mat: mat("shadow")))
            shadow.shade = .unlit
            stripShadows.append(
                (node: shadow, cx: cx,
                 factor: backFactor(z: -18)))
        }
        // Common transverse shaft behind the
        // space row.
        if let first = stripCenters.first,
           let last = stripCenters.last {
            let shaft = root.add(MetalNode(
                geo: .cylinder, mat: mat("plate")))
            let shaftRadius = Float(
                p("shaftRadius", 2.2))
            shaft.pos = SIMD3(
                wx((first + last) / 2), wy(pivotY),
                Float(p("shaftZ", -3)))
            shaft.eulerZ = Float.pi / 2
            shaft.scale = SIMD3(
                shaftRadius,
                Float(last - first
                    + p("shaftExtra", 18)),
                shaftRadius)
        }
        // Flat strips: pivot on the shaft, two
        // rigid segments, hinge at the home
        // row, head sphere, foot collar.
        let hingeLocalY = Float(
            Double(pivotY) - points[1].y)
        for cx in stripCenters {
            let node = root.add(MetalNode())
            let base = SIMD3(wx(cx), wy(pivotY), 0)
            node.pos = base
            func segment(
                _ parent: MetalNode,
                _ a: (x: Double, y: Double),
                _ b: (x: Double, y: Double),
                yOffset: Float
            ) {
                let ay = Float(Double(pivotY) - a.y)
                    - yOffset
                let by = Float(Double(pivotY) - b.y)
                    - yOffset
                let seg = parent.add(MetalNode(
                    geo: .box, mat: mat("strip")))
                seg.pos = SIMD3(0, (ay + by) / 2, 0)
                seg.scale = SIMD3(
                    Float(p("stripWidth", 4)),
                    abs(by - ay)
                        + Float(p("stripExtraLength", 2)),
                    Float(p("stripThickness", 2)))
                addBands(to: seg)
            }
            segment(node, points[1], points[2],
                    yOffset: 0)
            let upper = node.add(MetalNode())
            upper.pos = SIMD3(0, hingeLocalY, 0)
            segment(upper, points[0], points[1],
                    yOffset: hingeLocalY)
            if let top = points.first {
                let head = upper.add(MetalNode(
                    geo: .sphere, mat: mat("strip")))
                head.pos = SIMD3(
                    0,
                    Float(Double(pivotY) - top.y)
                        - hingeLocalY
                        + Float(p("headDrop", -3.5)),
                    0)
                head.scale = SIMD3(
                    Float(p("headScaleX", 2.2)),
                    Float(p("headScaleY", 4.0)),
                    Float(p("headScaleZ", 1.1)))
            }
            addHinge(to: node, y: hingeLocalY)
            let collar = node.add(MetalNode(
                geo: .cylinder, mat: mat("plate")))
            collar.eulerZ = Float.pi / 2
            let collarW = Float(p("collarW", 3.4))
            collar.scale = SIMD3(
                collarW, Float(p("collarH", 4.6)),
                collarW)
            strips.append(Strip(node: node, base: base,
                                upper: upper))
        }
        for i in strips.indices {
            applyStrip(i, k: 0)
        }
    }

    private func buildKeyLinks(
        _ element: ThemeElement
    ) {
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
                - p("stemTopInset", 3)
            let isEdge = edgeIDs.contains(key.id)
            let stemLen = isEdge
                ? p("stemEdgeLength", 4)
                : min(
                    rowPitch * p("stemPitchRatio", 0.62),
                    max(pivotY - capBottom
                        - p("stemPivotInset", 4),
                        p("stemMinLength", 8)))
            let stemEndY = capBottom + stemLen
            let stem = root.add(MetalNode(
                geo: .box, mat: mat("strip")))
            let stemBase = SIMD3(
                wx(key.frame.midX),
                wy(capBottom + stemLen / 2),
                Float(p("stemZ", -2)))
            stem.pos = stemBase
            stem.scale = SIMD3(
                Float(p("stemWidth", 3.4)),
                Float(stemLen
                    + p("stemExtraLength", 2)),
                Float(p("stemThickness", 1.8)))
            addBands(to: stem)
            let attachY = isEdge
                ? min(CGFloat(TypewriterLeverMath
                    .edgeAttachY(
                        capBottom: Double(capBottom))),
                    pivotY
                        - p("edgeAttachPivotInset", 24))
                : CGFloat(TypewriterLeverMath
                    .attachY(
                        stemEndY: Double(stemEndY),
                        stripTopY: Double(stripTopY),
                        pivotY: Double(pivotY)))
            let attachX = stripCenters[index]
            let link = root.add(MetalNode(
                geo: .box, mat: mat("link")))
            addBands(to: link)
            let link2 = root.add(MetalNode(
                geo: .box, mat: mat("link")))
            addBands(to: link2)
            let hinge = root.add(MetalNode())
            addHinge(to: hinge, y: 0)
            var midHinge: MetalNode?
            if abs(key.frame.midY - topRowMidY) < 10,
               !isEdge {
                let group = root.add(MetalNode())
                addHinge(to: group, y: 0)
                midHinge = group
            }
            keyLinks[key.id] = KeyLink(
                stem: stem, stemBase: stemBase,
                link: link,
                stemEnd: CGPoint(
                    x: key.frame.midX, y: stemEndY),
                attach: CGPoint(
                    x: attachX, y: attachY),
                stripIndex: index, link2: link2,
                hinge: hinge, midHinge: midHinge)
            applyLink(key.id)
        }
    }

    private func buildSpaceGroups(
        _ element: ThemeElement
    ) {
        guard let space = layout.spaceFrame else {
            return
        }
        // Space-group params are group-local
        // units before spaceGroupScale (plate
        // W/H are effective pt, divided back).
        let top = space.maxY - p("spaceTopInset", 1)
        let spread = space.width
            * p("spaceGroupSpread", 0.196)
        let groupScale = Float(p("spaceGroupScale", 0.7))
        let rivetX = Float(p("spaceRivetX", 8.05))
        let rivetScale = Float(p("spaceRivetScale", 1.19))
        let hookX = Float(p("spaceHookX", 10.5))
        let hookThick = Float(
            p("spaceHookThickness", 1.26))
        let tipX = Float(p("spaceHookTipX", 1.75))
        for fx in [space.midX - spread,
                   space.midX + spread] {
            let group = root.add(MetalNode())
            group.pos = SIMD3(
                wx(fx), wy(top),
                Float(p("spaceGroupZ", -1)))
            group.scale = SIMD3(groupScale, groupScale,
                                groupScale)
            spaceGroups.append(
                (node: group, baseY: wy(top)))
            let plate = group.add(MetalNode(
                geo: .box, mat: mat("plate")))
            plate.pos = SIMD3(
                0, Float(p("spacePlateY", -3.85)), 0)
            plate.scale = SIMD3(
                Float(p("spacePlateW", 16.66)
                    / p("spaceGroupScale", 0.7)),
                Float(p("spacePlateH", 5.39)
                    / p("spaceGroupScale", 0.7)),
                Float(p("spacePlateThickness", 1.75)))
            addBands(to: plate)
            for rx: Float in [-rivetX, rivetX] {
                let rivet = group.add(MetalNode(
                    geo: .sphere, mat: mat("rivet")))
                rivet.pos = SIMD3(
                    rx, Float(p("spaceRivetY", -3.85)),
                    Float(p("spaceRivetZ", 1.12)))
                rivet.scale = SIMD3(rivetScale,
                                    rivetScale,
                                    rivetScale)
            }
            let link = group.add(MetalNode())
            link.pos = SIMD3(
                0, Float(p("spaceLinkY", -7.7)),
                Float(p("spaceLinkZ", 0.5)))
            let linkBar = link.add(MetalNode(
                geo: .box, mat: mat("link")))
            linkBar.pos = SIMD3(
                0, Float(p("spaceLinkBarY", -4.9)), 0)
            linkBar.scale = SIMD3(
                Float(p("spaceLinkW", 4.9)),
                Float(p("spaceLinkH", 10.5)),
                Float(p("spaceLinkThickness", 1.4)))
            addBands(to: linkBar)
            spaceLinks.append(link)
            for hx: Float in [-hookX, hookX] {
                let hook = group.add(MetalNode())
                hook.pos = SIMD3(
                    hx, 0, Float(p("spaceHookZ", -0.5)))
                let leg = hook.add(MetalNode(
                    geo: .box, mat: mat("strip")))
                leg.pos = SIMD3(
                    0, Float(p("spaceHookLegY", -8.4)), 0)
                leg.scale = SIMD3(
                    Float(p("spaceHookLegW", 3.15)),
                    Float(p("spaceHookLegH", 16.8)),
                    hookThick)
                addBands(to: leg)
                let tip = hook.add(MetalNode(
                    geo: .box, mat: mat("strip")))
                tip.pos = SIMD3(
                    hx < 0 ? tipX : -tipX,
                    Float(p("spaceHookTipY", -16.8)), 0)
                tip.scale = SIMD3(
                    Float(p("spaceHookTipW", 6.3)),
                    Float(p("spaceHookTipH", 2.8)),
                    hookThick)
                spaceHooks.append(hook)
            }
        }
    }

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
            TypewriterLeverMath.upperHingeAngle(k: k))
        // Cancel perspective shrink of the
        // pressing head: tilt about the foot so
        // the head sinks purely vertical.
        let height = Double(pivotY - stripTopY)
        let headZ = TypewriterLeverMath
            .headArc(height: height, k: k).z
            + Double(hingeY - stripTopY)
            * sin(TypewriterLeverMath
                .upperHingeAngle(k: k))
        let dist = Double(layout.bounds.height) / 2
            / tan(17 * Double.pi / 180)
        strip.node.eulerZ = Float(
            TypewriterLeverMath.stripTilt(
                baseX: Double(strip.base.x),
                headZ: headZ, dist: dist,
                height: height))
        // Shadow by physical projection.
        if index < stripShadows.count {
            let sh = stripShadows[index]
            let ends = TypewriterLeverMath
                .shadowEndpoints(
                    cx: Double(sh.cx),
                    topY: Double(stripTopY),
                    hingeY: Double(hingeY),
                    pivotY: Double(pivotY), k: k)
            let midX = CGFloat(
                (ends.top.x + ends.bottom.x) / 2)
            let midY = CGFloat(
                (ends.top.y + ends.bottom.y) / 2)
            let dx = Float(ends.top.x - ends.bottom.x)
            let dy = Float(ends.bottom.y - ends.top.y)
            let len = (dx * dx + dy * dy).squareRoot()
            sh.node.pos = SIMD3(
                wx(midX) * sh.factor,
                wy(midY) * sh.factor,
                Float(TypewriterLeverMath
                    .shadowPlaneZ))
            sh.node.scale = SIMD3(
                Float(p("shadowWidth", 3.2)) * sh.factor,
                len * sh.factor,
                Float(p("shadowDepth", 0.5)))
            sh.node.eulerZ = atan2(-dx, dy)
            sh.node.alpha = 1
        }
    }

    private func applyKey(_ id: ObjectIdentifier,
                          k: Double) {
        guard let entry = keyLinks[id] else { return }
        let z = entry.stemBase.z
            - Float(p("stemBack", 4) * CGFloat(k))
        entry.stem.pos = SIMD3(
            entry.stemBase.x * backFactor(z: z)
                / backFactor(z: entry.stemBase.z),
            entry.stemBase.y
                - Float(p("stemSink", 3) * CGFloat(k)),
            z)
    }

    private func applyLink(_ id: ObjectIdentifier) {
        guard let entry = keyLinks[id] else { return }
        let ends = TypewriterLeverMath.linkEndpoints(
            stemEnd: (x: Double(entry.stemEnd.x),
                      y: Double(entry.stemEnd.y)),
            attach: (x: Double(entry.attach.x),
                     y: Double(entry.attach.y)),
            pivotY: Double(pivotY),
            keyK: keyK[id] ?? 0,
            stripK: stripK[entry.stripIndex] ?? 0)
        func aim(_ node: MetalNode,
                 _ pt: (x: Double, y: Double),
                 _ qt: (x: Double, y: Double)) {
            let px = wx(CGFloat(pt.x))
            let py = wy(CGFloat(pt.y))
            let qx = wx(CGFloat(qt.x))
            let qy = wy(CGFloat(qt.y))
            let dx = qx - px
            let dy = qy - py
            let len = max((dx * dx + dy * dy)
                .squareRoot(), 1)
            let linkZ = Float(p("linkZ", -1))
            let z = linkZ + Float(ends.b.z) / 2
            node.pos = SIMD3(
                (px + qx) / 2 * backFactor(z: z)
                    / backFactor(z: linkZ),
                (py + qy) / 2, z)
            node.eulerZ = -atan2(dx, dy)
            node.scale = SIMD3(
                Float(p("linkWidth", 2.9)),
                len + Float(p("linkExtraLength", 3)),
                Float(p("linkThickness", 1.6)))
        }
        // Straight down, hinge, straight
        // across -- no diagonal at any travel.
        let k = keyK[id] ?? 0
        let elbow = TypewriterLeverMath
            .edgeHingeElbow(
                stemEnd: ends.a,
                attach: (x: ends.b.x, y: ends.b.y))
        aim(entry.link, ends.a, elbow)
        aim(entry.link2, elbow,
            (x: ends.b.x, y: ends.b.y))
        let linkZ = Float(p("linkZ", -1))
        let hingeZ = linkZ + Float(ends.b.z) / 2
            - Float(p("linkHingeBack", 3) * CGFloat(k))
        entry.hinge.pos = SIMD3(
            wx(CGFloat(elbow.x))
                * backFactor(z: hingeZ)
                / backFactor(z: linkZ),
            wy(CGFloat(elbow.y)), hingeZ)
        if let mid = entry.midHinge {
            let midZ = linkZ
                - Float(p("midHingeBack", 2)
                    * CGFloat(k))
            mid.pos = SIMD3(
                wx(CGFloat(ends.a.x))
                    * backFactor(z: midZ)
                    / backFactor(z: linkZ),
                wy(CGFloat((ends.a.y + elbow.y) / 2)),
                midZ)
        }
    }

    private func applySpace(k: Double) {
        let f = Float(k)
        for group in spaceGroups {
            group.node.pos.y = group.baseY
                - Float(p("spaceSink", 3)) * f
        }
        for hook in spaceHooks {
            hook.eulerX = Float(
                p("spaceHookAngle", 0.10)) * f
        }
        for link in spaceLinks {
            link.eulerX = Float(
                p("spaceLinkAngle", -0.07)) * f
        }
    }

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
            for (keyID, link) in self.keyLinks
            where link.stripIndex == index {
                self.applyLink(keyID)
            }
        }
    }

    // MARK: - Per-key piles / shards / glow
    // (compound generators; seeded layout and
    // press motion carried over from the
    // hard-coded Christmas scene unchanged)

    private struct Entry {
        var frame: CGRect
        var seed: UInt64
        var mounds: [MetalNode] = []
        var moundBase: [(pos: SIMD3<Float>,
                         scale: SIMD3<Float>)] = []
        var drips: [MetalNode] = []
        var dripBase: [(pos: SIMD3<Float>,
                        scale: SIMD3<Float>)] = []
        var halos: [MetalNode] = []
        var glows: [MetalNode] = []
        var bulbPoints: [CGPoint] = []
        var glowMatIds: [Int] = []
        var bulbMatIds: [Int] = []
        var bulbColors: [SIMD4<Float>] = []
        var washes: [SIMD4<Float>] = []
        var shards: [(node: MetalNode,
                      pos: SIMD3<Float>,
                      scale: SIMD3<Float>,
                      rotZ: Float,
                      vel: SIMD3<Float>,
                      spin: Float)] = []
    }
    private var entries: [ObjectIdentifier: Entry] = [:]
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
                              spec: ChristmasMath.Flake,
                              alpha: Float)] = []

    /// Falling decor wanted: the app switch,
    /// any style/theme/mode, unless the scene
    /// forbids it (typewriter pack: falling 0).
    var fallingWanted: Bool {
        Settings.fallingLeaves
            && spec.param("falling", 1) != 0
    }

    private var sortedKeys:
        [(id: ObjectIdentifier, frame: CGRect,
          title: String)] {
        layout.keys.sorted {
            if abs($0.frame.midY - $1.frame.midY) > 10 {
                return $0.frame.midY < $1.frame.midY
            }
            return $0.frame.midX < $1.frame.midX
        }
    }

    private func entryFor(
        _ key: (id: ObjectIdentifier,
                frame: CGRect, title: String)
    ) -> Entry {
        if let e = entries[key.id] { return e }
        let seed = ChristmasMath.seed(
            title: key.title,
            width: Double(key.frame.width))
        let e = Entry(frame: key.frame, seed: seed)
        entries[key.id] = e
        return e
    }

    private func buildSnowPiles(
        _ element: ThemeElement
    ) {
        let density = ep(element, "density", 0.62)
        let thickness = ep(element, "thickness", 6)
        for key in sortedKeys {
            var entry = entryFor(key)
            let frame = key.frame
            let seed = entry.seed
            let spread = min(
                frame.width,
                CGFloat(ep(element, "spreadCap", 110)))
            let mounds = ChristmasMath.snowMounds(
                seed: seed, density: density,
                thickness: thickness)
            for (mi, mound) in mounds.enumerated() {
                let rx = Float(mound.radiusFrac
                    * Double(spread))
                let h = Float(mound.height)
                let cx = wx(frame.midX + CGFloat(
                    mound.xFrac * Double(spread)))
                let baseY = frame.minY + CGFloat(
                    ep(element, "baseInset", 7))
                if mi == 0 {
                    let shadow = root.add(MetalNode(
                        geo: .disc,
                        mat: mat("snowShade")))
                    shadow.pos = SIMD3(
                        cx,
                        wy(baseY + CGFloat(ep(
                            element, "contactDrop", 0.5))),
                        4)
                    shadow.scale = SIMD3(
                        Float(spread) * Float(ep(
                            element, "contactSpread",
                            0.46)),
                        Float(ep(element,
                                 "contactHeight", 2.4)),
                        1)
                    shadow.alpha = Float(ep(
                        element, "contactAlpha", 0.16))
                    shadow.shade = .pointGlow
                }
                let layers: [(
                    mat: Int, wide: Float, tall: Float,
                    lift: Float, dx: Float, z: Float,
                    alpha: Float
                )] = [
                    (mat("snowShade"),
                     Float(ep(element, "sideWide", 1.0)),
                     Float(ep(element, "sideTall", 0.34)),
                     Float(ep(element, "sideLift", 0.32)),
                     Float(ep(element, "sideDx", 0.10)),
                     5,
                     Float(ep(element, "sideAlpha",
                              0.94))),
                    (mat("snow"),
                     Float(ep(element, "crownWide", 0.96)),
                     Float(ep(element, "crownTall", 0.38)),
                     Float(ep(element, "crownLift", 0.48)),
                     Float(ep(element, "crownDx", -0.08)),
                     7,
                     Float(ep(element, "crownAlpha", 1))),
                ]
                for layer in layers {
                    let node = root.add(MetalNode(
                        geo: .sphere, mat: layer.mat))
                    let pos = SIMD3<Float>(
                        cx + rx * layer.dx,
                        wy(baseY - CGFloat(
                            h * layer.lift)),
                        layer.z)
                    let scale = SIMD3<Float>(
                        rx * layer.wide,
                        h * layer.tall,
                        rx * layer.wide * Float(ep(
                            element, "moundDepth", 0.78)))
                    node.pos = pos
                    node.scale = scale
                    node.alpha = layer.alpha
                    node.shade = .wetSnow
                    node.shadePhase = Float(mi) * 1.7
                    entry.mounds.append(node)
                    entry.moundBase.append((pos, scale))
                }
                if mi == 0 {
                    let drip = ChristmasMath.meltDrip(
                        seed: seed, moundIndex: mi)
                        ?? ChristmasMath.MeltDrip(
                            dxFrac: ep(element,
                                       "dripDx", 0.4),
                            length: ep(element,
                                       "dripLength", 5),
                            width: ep(element,
                                      "dripWidth", 1.8))
                    let node = root.add(MetalNode(
                        geo: .sphere, mat: mat("melt")))
                    let len = Float(drip.length)
                    let pos = SIMD3<Float>(
                        cx + Float(drip.dxFrac) * rx,
                        wy(frame.minY
                            + CGFloat(ep(element,
                                         "dripInset", 12))
                            + CGFloat(len * Float(ep(
                                element, "dripHang",
                                0.35)))),
                        6)
                    let scale = SIMD3<Float>(
                        Float(drip.width) / 2, len / 2,
                        Float(drip.width) / 2)
                    node.pos = pos
                    node.scale = scale
                    node.alpha = Float(ep(
                        element, "dripAlpha", 0.85))
                    node.shade = .wetSnow
                    entry.drips.append(node)
                    entry.dripBase.append((pos, scale))
                }
            }
            entries[key.id] = entry
        }
    }

    private func buildFrostShards(
        _ element: ThemeElement
    ) {
        for key in sortedKeys {
            var entry = entryFor(key)
            let frame = key.frame
            var rng = ChristmasMath.RNG(
                state: entry.seed ^ 0xF2057C4AC15EED)
            // Density from the element only
            // (same roll as the 2D frost).
            let density = element.param(
                "density", 0.15)
            if rng.next() < density {
                let corner = Int(rng.next() * 4)
                let inset = CGFloat(ep(
                    element, "shardInset", 3))
                let ox = corner % 2 == 0
                    ? frame.minX + inset
                    : frame.maxX - inset
                let oy = corner < 2
                    ? frame.minY + inset
                    : frame.maxY - inset
                let inward = atan2(
                    Double(frame.midY - oy),
                    Double(frame.midX - ox))
                let reach = Double(min(frame.width,
                                       frame.height))
                    * rng.range(
                        ep(element, "reachMin", 0.75),
                        ep(element, "reachMax", 1.05))
                for i in 0..<Int(ep(
                    element, "shards", 12)) {
                    let branch = Double(i % 4) / 3 - 0.5
                    let t = 0.18 + 0.82
                        * Double(i / 4) / 2
                        + rng.range(-0.06, 0.06)
                    let angle = inward + branch * 1.15
                        + rng.range(-0.15, 0.15)
                    let px = ox + CGFloat(
                        cos(angle) * reach * t)
                    let py = oy + CGFloat(
                        sin(angle) * reach * t)
                    let node = root.add(MetalNode(
                        geo: .box, mat: mat("frost")))
                    let pos = SIMD3<Float>(
                        wx(min(max(px, frame.minX + inset),
                               frame.maxX - inset)),
                        wy(min(max(py, frame.minY + inset),
                               frame.maxY - inset)),
                        9)
                    let scale = SIMD3<Float>(
                        Float(rng.range(
                            ep(element, "shardWidthMin",
                               2.2),
                            ep(element, "shardWidthMax",
                               4.2))),
                        Float(rng.range(
                            ep(element, "shardHeightMin",
                               1.4),
                            ep(element, "shardHeightMax",
                               2.8))),
                        Float(ep(element,
                                 "shardThickness", 0.45)))
                    let rotZ = Float(angle)
                        + Float(rng.range(-0.5, 0.5))
                    node.pos = pos
                    node.scale = scale
                    node.eulerZ = rotZ
                    node.alpha = Float(ep(
                        element, "shardAlpha", 0.55))
                    node.shade = .wetSnow
                    node.shadePhase = Float(i) * 0.9
                    let speed = Float(rng.range(
                        ep(element, "speedMin", 26),
                        ep(element, "speedMax", 58)))
                    let vel = SIMD3<Float>(
                        Float(cos(angle)) * speed,
                        Float(-sin(angle)) * speed
                            * Float(ep(element,
                                       "vyDamp", 0.7))
                            + Float(rng.range(
                                ep(element, "vyMin", 18),
                                ep(element, "vyMax", 42))),
                        Float(rng.range(
                            ep(element, "vzMin", 8),
                            ep(element, "vzMax", 26))))
                    let spin = ep(element, "spin", 7)
                    entry.shards.append((
                        node, pos, scale, rotZ, vel,
                        Float(rng.range(-spin, spin))))
                }
            }
            entries[key.id] = entry
        }
    }

    private func buildBulbGlow(
        _ element: ThemeElement
    ) {
        for (index, key) in sortedKeys.enumerated() {
            var entry = entryFor(key)
            let frame = key.frame
            let bulbCount = ChristmasMath.bulbCount(
                title: key.title)
            for slot in 0..<bulbCount {
                let hsb = ChristmasMath.bulbHSB(
                    seed: entry.seed, slot: slot)
                let color = UIColor(
                    hue: CGFloat(hsb.hue),
                    saturation: CGFloat(hsb.saturation),
                    brightness: CGFloat(hsb.brightness),
                    alpha: 1)
                let rgba = color.simd4
                // Per-key material ids in fixed
                // ranges above the table ids.
                let matId = 100 + index * 3 + slot
                let dg = ChristmasMath.darkGlass(
                    Double(rgba.x), Double(rgba.y),
                    Double(rgba.z))
                setMaterial(
                    matId,
                    color: SIMD4(Float(dg.r),
                                 Float(dg.g),
                                 Float(dg.b), 1),
                    specular: Float(ep(
                        element, "bulbSpec", 1.2)),
                    exponent: Float(ep(
                        element, "bulbExponent", 96)))
                let washMix = Float(ep(
                    element, "washMix", 0.45))
                let wash = SIMD4<Float>(
                    rgba.x * washMix + (1 - washMix),
                    rgba.y * washMix + (1 - washMix),
                    rgba.z * washMix + (1 - washMix)
                        + Float(ep(element,
                                   "washBlueLift", 0.02)),
                    1)
                let glowMatId = 300 + index * 3 + slot
                setMaterial(
                    glowMatId, color: wash,
                    specular: Float(ep(
                        element, "glowSpec", 0.2)),
                    exponent: Float(ep(
                        element, "glowExponent", 8)))
                let cx = CGFloat(ChristmasMath
                    .bulbCenterX(
                        minX: Double(frame.minX),
                        width: Double(frame.width),
                        count: bulbCount, slot: slot))
                let bulbInset = CGFloat(ep(
                    element, "bulbInset", 12))
                let halo = root.add(MetalNode(
                    geo: .disc, mat: matId))
                halo.pos = SIMD3(
                    wx(cx), wy(frame.minY + bulbInset),
                    5 + Float(index) * 0.02)
                let haloSize = Float(ep(
                    element, "haloSize", 7))
                halo.scale = SIMD3(haloSize, haloSize, 1)
                halo.alpha = 0
                halo.shade = .pointGlow
                entry.halos.append(halo)
                let glow = root.add(MetalNode(
                    geo: .disc, mat: glowMatId))
                let bulbPoint = CGPoint(
                    x: cx, y: frame.minY + bulbInset)
                entry.bulbPoints.append(bulbPoint)
                let radius = Float(ChristmasMath
                    .pointGlowRadius(
                        width: Double(frame.width),
                        height: Double(frame.height)))
                glow.pos = SIMD3(
                    wx(bulbPoint.x),
                    wy(bulbPoint.y + CGFloat(ep(
                        element, "glowDrop", 6))),
                    4 + Float(index) * 0.02)
                glow.scale = SIMD3(radius, radius, 1)
                glow.alpha = 0
                glow.shade = .pointGlow
                entry.glows.append(glow)
                entry.glowMatIds.append(glowMatId)
                entry.bulbMatIds.append(matId)
                entry.bulbColors.append(rgba)
                entry.washes.append(wash)
            }
            entries[key.id] = entry
        }
    }

    /// Falling decor + particle pool, split
    /// under the scene instance ceiling
    /// (over it the renderer drops the whole
    /// frame, so this is a hard budget).
    private func buildAmbient() {
        let staticCount = countInstances(root)
        let ceiling = Int(spec.param(
            "ceiling",
            Double(MetalSceneRenderer.maxInstances)))
        let budget = ChristmasMath.snowfallBudget(
            staticCount: staticCount,
            ceiling: min(ceiling,
                         MetalSceneRenderer
                             .maxInstances))
        if fallingWanted, budget.flakes > 0 {
            let style = FallingLeavesStyle.saved
            let total = min(budget.flakes,
                            style.fallingCount)
            let concrete =
                FallingLeavesStyle.concreteStyles
            for (si, leafStyle)
                in concrete.enumerated()
            where leafStyle != .snow {
                for (ci, color)
                    in leafStyle.colors.enumerated() {
                    setMaterial(
                        500 + si * 4 + ci,
                        color: color.simd4,
                        specular: Float(
                            p("leafSpec", 0.2)),
                        exponent: Float(
                            p("leafExponent", 10)))
                }
            }
            // Falling materials when the pack
            // table lacks them (falling-only
            // scenes on plain themes).
            if matIds["flake"] == nil {
                let dark = KeyStyle.darkMode
                setMaterial(
                    mat("flake"),
                    color: dark
                        ? SIMD4(1, 0.93, 0.84, 1)
                        : SIMD4(1, 1, 1, 1),
                    specular: Float(p("flakeSpec", 0.2)),
                    exponent: Float(
                        p("flakeExponent", 10)))
                setMaterial(
                    mat("flakeShade"),
                    color: dark
                        ? SIMD4(0.82, 0.75, 0.66, 1)
                        : SIMD4(0.70, 0.81, 0.95, 1),
                    specular: Float(
                        p("flakeShadeSpec", 0.1)),
                    exponent: Float(
                        p("flakeShadeExponent", 8)))
            }
            let specs = ChristmasMath
                .snowfallFlakes(total: total)
            for (i, base) in specs.enumerated() {
                let leafStyle = style == .mixed
                    ? concrete[(i * 7) % concrete.count]
                    : style
                var specF = base
                if leafStyle != .snow {
                    specF.speed *= Double(
                        leafStyle.velocity) / 50
                    specF.diameter *= Double(
                        leafStyle.scale) / 0.24 * 1.35
                    specF.swayAmp *= 1.5
                }
                let matId: Int
                if leafStyle == .snow {
                    matId = specF.shaded
                        ? mat("flakeShade")
                        : mat("flake")
                } else {
                    let si = concrete.firstIndex(
                        of: leafStyle) ?? 0
                    matId = 500 + si * 4
                        + (i % leafStyle.colors.count)
                }
                let node = root.add(MetalNode(
                    geo: .disc, mat: matId))
                let radius = Float(specF.diameter) / 2
                node.scale = SIMD3(radius, radius, 1)
                node.shade = .glow
                flakeNodes.append((
                    node, specF,
                    leafStyle == .snow
                        ? Float(p("flakeAlpha", 1))
                        : Float(p("leafAlpha", 0.9))))
            }
            updateFlakes(CACurrentMediaTime())
        }
        // Particle pool for press bursts /
        // flurry (themed scenes only).
        if hasEntries {
            for _ in 0..<budget.particlePool {
                let node = root.add(MetalNode())
                node.mat = mat("particle")
                node.shade = .unlit
                node.alpha = 0
                particlePool.append(node)
            }
        }
    }

    private func countInstances(
        _ node: MetalNode
    ) -> Int {
        (node.geo != nil ? 1 : 0)
            + node.children.reduce(0) {
                $0 + countInstances($1)
            }
    }

    private func updateFlakes(
        _ now: CFTimeInterval
    ) {
        let width = Double(layout.bounds.width)
        let height = Double(layout.bounds.height)
        for (node, specF, alphaFactor)
            in flakeNodes {
            let state = ChristmasMath.flakeState(
                specF, time: now,
                width: width, height: height)
            let lane = ChristmasMath
                .flakeLanes[specF.lane]
            node.pos = SIMD3(
                wx(CGFloat(state.x)),
                wy(CGFloat(state.y)),
                Float(lane.z))
            node.eulerX = Float(state.flip)
            node.eulerZ = Float(state.spinAngle)
            node.alpha = Float(
                lane.alpha * state.brightness
                    * Double(alphaFactor))
        }
    }

    // MARK: - Primitives / groups / typeball
    // (raw composition: a new theme places
    // geometry by anchor + repeat + seeded
    // randomness and binds press motion by
    // amounts, all from the pack)

    private struct PrimNode {
        var node: MetalNode
        var base: SIMD3<Float>
        var baseScale: SIMD3<Float>
        var baseAlpha: Float
        var element: ThemeElement
        var keyId: ObjectIdentifier?
    }
    private var primNodes: [PrimNode] = []
    private var ballNode: MetalNode?
    private var ballBase = SIMD3<Float>(0, 0, 0)
    private var ballElement: ThemeElement?
    private var ballK: Double = 0
    private var ballFrom = (x: 0.0, y: 0.0, z: 0.0)
    private var ballTarget = (x: 0.0, y: 0.0, z: 0.0)
    // Carriage/paper (user 2027-01-02: ball
    // travels left->right printing onto the
    // white strip; at the right end the strip
    // is pulled up and the ball returns left).
    private var carriageNode: MetalNode?
    private var carriageCol = 0
    private var carriageX: Float = 0
    private var inkNodes: [Int: MetalNode] = [:]
    private var inkHistory:
        [(node: MetalNode, age: Int)] = []

    private func geoNamed(_ name: String?) -> MetalGeo {
        switch name {
        case "disc": return .disc
        case "sphere": return .sphere
        case "cylinder": return .cylinder
        default: return .box
        }
    }
    private func shadeNamed(
        _ name: String?
    ) -> MetalShade {
        switch name {
        case "unlit": return .unlit
        case "glow": return .glow
        case "pointGlow": return .pointGlow
        case "discAA": return .discAA
        case "wetSnow": return .wetSnow
        default: return .lit
        }
    }

    /// Anchors for primitive placement:
    /// repeat 0 = once (x/y fractions of the
    /// scene), 1 = per key (x/y fractions of
    /// the key frame), 2 = band (count points
    /// across the top-row band at y pt).
    /// probability/jitter are seeded per key
    /// title so layout is stable.
    private func buildPrimitive(
        _ element: ThemeElement,
        parent: MetalNode? = nil,
        origin: SIMD3<Float>? = nil,
        keyId: ObjectIdentifier? = nil
    ) {
        let repeatMode = Int(ep(element, "repeat", 0))
        let probability = ep(element, "probability", 1)
        func place(
            cx: CGFloat, cy: CGFloat,
            keyW: CGFloat, keyH: CGFloat,
            seedTitle: String,
            key: ObjectIdentifier?
        ) {
            var rng = ChristmasMath.RNG(
                state: ChristmasMath.seed(
                    title: seedTitle + element.type
                        + (element.style ?? ""),
                    width: Double(keyW))
                    ^ UInt64(bitPattern: Int64(
                        ep(element, "seedSalt", 0))))
            if rng.next() >= probability { return }
            let jx = CGFloat(rng.range(
                -ep(element, "jitterX", 0),
                ep(element, "jitterX", 0)))
            let jy = CGFloat(rng.range(
                -ep(element, "jitterY", 0),
                ep(element, "jitterY", 0)))
            let sj = Float(1 + rng.range(
                -ep(element, "scaleJitter", 0),
                ep(element, "scaleJitter", 0)))
            let node = (parent ?? root).add(MetalNode(
                geo: geoNamed(element.style),
                mat: mat(element.material ?? "strip")))
            let w = Float(ep(element, "w", 4)
                + ep(element, "wFrac", 0)
                    * Double(keyW)) * sj
            let h = Float(ep(element, "h", 4)
                + ep(element, "hFrac", 0)
                    * Double(keyH)) * sj
            let d = Float(ep(element, "d", 1))
            if let origin {
                node.pos = origin + SIMD3(
                    Float(ep(element, "dx", 0)) + Float(jx),
                    -Float(ep(element, "dy", 0))
                        - Float(jy),
                    Float(ep(element, "dz", 0)))
            } else {
                node.pos = SIMD3(
                    wx(cx + CGFloat(ep(element, "dx", 0))
                        + jx),
                    wy(cy + CGFloat(ep(element, "dy", 0))
                        + jy),
                    Float(ep(element, "dz", 0)))
            }
            node.scale = SIMD3(w, h, d)
            node.eulerX = Float(ep(element, "rotX", 0))
            node.eulerZ = Float(ep(element, "rotZ", 0))
            node.alpha = Float(ep(element, "alpha", 1))
            if let shade = element.params?["shade"] {
                node.shade = MetalShade(
                    rawValue: Float(shade)) ?? .lit
            }
            primNodes.append(PrimNode(
                node: node, base: node.pos,
                baseScale: node.scale,
                baseAlpha: node.alpha,
                element: element, keyId: key))
        }
        switch repeatMode {
        case 1:
            for key in sortedKeys
            where key.frame.width > 20
                && key.frame.height > 20 {
                place(
                    cx: key.frame.minX
                        + key.frame.width
                            * CGFloat(ep(element, "x", 0.5)),
                    cy: key.frame.minY
                        + key.frame.height
                            * CGFloat(ep(element, "y", 0.5)),
                    keyW: key.frame.width,
                    keyH: key.frame.height,
                    seedTitle: key.title,
                    key: key.id)
            }
        case 2:
            let count = max(Int(ep(element, "count", 17)), 1)
            for i in 0..<count {
                let fx = count == 1 ? 0.5
                    : Double(i) / Double(count - 1)
                place(
                    cx: bandStart
                        + (bandEnd - bandStart)
                            * CGFloat(fx),
                    cy: CGFloat(ep(element, "y", 20)),
                    keyW: 40, keyH: 40,
                    seedTitle: "band\(i)", key: nil)
            }
        default:
            place(
                cx: layout.bounds.width
                    * CGFloat(ep(element, "x", 0.5)),
                cy: layout.bounds.height
                    * CGFloat(ep(element, "y", 0.5)),
                keyW: layout.bounds.width,
                keyH: layout.bounds.height,
                seedTitle: "scene", key: keyId)
        }
    }

    private func buildGroup(_ element: ThemeElement) {
        // A group is a primitive anchor whose
        // children are primitives offset from
        // it; repeat/probability/press amounts
        // ride the group element, children
        // inherit the anchor key.
        let before = primNodes.count
        var anchor = element
        anchor.style = "box"
        buildPrimitive(anchor)
        let anchors = Array(primNodes[before...])
        for (offset, prim) in anchors.enumerated() {
            prim.node.geo = nil
            prim.node.alpha = 0
            // Anchor carries position only;
            // its primitive scale must not
            // multiply the children.
            prim.node.scale = SIMD3(1, 1, 1)
            primNodes[before + offset].baseScale =
                SIMD3(1, 1, 1)
            for child in element.children ?? [] {
                buildPrimitive(
                    child, parent: prim.node,
                    origin: SIMD3(0, 0, 0),
                    keyId: prim.keyId)
            }
        }
    }

    /// Typeball (IBM Selectric): a sphere in
    /// the top band carrying real characters
    /// (glyph atlas texture, one disc per
    /// pack `glyphs` entry); pressing a key
    /// rotates/tilts the ball so that key's
    /// character faces front, then it
    /// strikes back and returns.
    private func buildTypeball(
        _ element: ThemeElement
    ) {
        let radius = Float(ep(element, "radius", 26))
        let travel = ep(element, "travel", 0) > 0
        let cx = layout.bounds.width * CGFloat(
            travel
                ? ep(element, "travelLeft", 0.14)
                : ep(element, "x", 0.5))
        let cy = CGFloat(ep(element, "y", 34))
        // Carriage carries the ball (and its
        // stem) along the rail; the ball node
        // itself only rotates/strikes.
        let carriage = root.add(MetalNode())
        carriage.pos = SIMD3(
            wx(cx), wy(cy),
            Float(ep(element, "dz", 0)))
        carriageNode = carriage
        carriageCol = 0
        carriageX = carriage.pos.x
        ballBase = carriage.pos
        let ball = carriage.add(MetalNode())
        if travel {
            buildPaper(element, cy: cy)
            let stem = carriage.add(MetalNode(
                geo: .cylinder, mat: mat("mount")))
            stem.pos = SIMD3(
                0, -Float(ep(
                    element, "stemDrop", 25)),
                Float(ep(element, "stemZ", -4)))
            stem.scale = SIMD3(
                Float(ep(element, "stemRadius", 3.2)),
                Float(ep(element, "stemH", 15)),
                Float(ep(element, "stemRadius", 3.2)))
            let base = carriage.add(MetalNode(
                geo: .box, mat: mat("mount")))
            base.pos = SIMD3(
                0, -Float(ep(
                    element, "baseDrop", 33)),
                Float(ep(element, "stemZ", -4)))
            base.scale = SIMD3(
                Float(ep(element, "baseW", 72)),
                Float(ep(element, "baseH", 7)),
                Float(ep(element, "baseD", 9)))
        }
        let sphere = ball.add(MetalNode(
            geo: .sphere,
            mat: mat(element.material ?? "ball")))
        // Real element is a truncated sphere:
        // flattened top under a black cap,
        // scalloped tooth rim at the bottom,
        // not a billiard ball.
        let squash = Float(ep(
            element, "squash", 1))
        sphere.scale = SIMD3(
            radius, radius * squash, radius)
        if ep(element, "cap", 0) > 0 {
            let cap = ball.add(MetalNode(
                geo: .sphere, mat: mat("ballCap")))
            cap.pos = SIMD3(
                0, radius * squash
                    * Float(ep(
                        element, "capYFrac", 0.8)),
                0)
            cap.scale = SIMD3(
                radius * Float(ep(
                    element, "capRadiusFrac", 0.72)),
                radius * Float(ep(
                    element, "capHeightFrac", 0.3)),
                radius * Float(ep(
                    element, "capRadiusFrac", 0.72)))
            let lever = ball.add(MetalNode(
                geo: .box, mat: mat("ballCap")))
            lever.pos = SIMD3(
                radius * 0.34,
                radius * squash * 0.98, 0)
            lever.scale = SIMD3(
                radius * 0.16, radius * 0.14,
                radius * 0.62)
        }
        let teeth = Int(ep(element, "teeth", 0))
        if teeth > 0 {
            for i in 0..<teeth {
                let lon = Double(i)
                    / Double(teeth) * 2 * Double.pi
                let tooth = ball.add(MetalNode(
                    geo: .box,
                    mat: mat(element.material
                        ?? "ball")))
                tooth.pos = SIMD3(
                    Float(sin(lon)) * radius * 0.6,
                    -radius * squash * 0.9,
                    Float(cos(lon)) * radius * 0.6)
                tooth.eulerY = Float(lon)
                tooth.eulerX = 0.45
                tooth.scale = SIMD3(
                    radius * 0.09, radius * 0.16,
                    radius * 0.09)
            }
        }
        // Carriage rail + stem under the ball.
        let rail = root.add(MetalNode(
            geo: .cylinder, mat: mat("rail")))
        rail.pos = SIMD3(
            0, wy(cy), Float(ep(element, "railZ", -6)))
        rail.eulerZ = Float.pi / 2
        rail.scale = SIMD3(
            Float(ep(element, "railRadius", 2)),
            Float(layout.bounds.width
                * CGFloat(ep(element, "railWFrac", 0.8))),
            Float(ep(element, "railRadius", 2)))
        let glyphs = element.glyphs ?? []
        // inkLowercase: ball slugs stay as
        // declared (uppercase), printed ink
        // uses lowercase variants appended
        // after the ball glyphs in the atlas
        // (user 2027-01-02).
        let atlasGlyphs = ep(
            element, "inkLowercase", 0) > 0
            ? glyphs + glyphs.map {
                $0.lowercased() }
            : glyphs
        renderer?.setGlyphAtlas(
            atlasGlyphs,
            mirrored: ep(
                element, "glyphMirror", 0) > 0)
        let cols = max(Int(ep(element, "cols", 11)), 1)
        let glyphR = Float(ep(element, "glyphRadius", 2.6))
        // Glyphs evenly over the whole sphere:
        // cols longitudes around the full circle,
        // rows latitudes across tiltRange. Back
        // glyphs rotate to the front on press
        // (user 2027-01-02: letters evenly on
        // the ball, ball rotates to the letter;
        // the old front-hemisphere grid + X/Z
        // wobble read as jitter).
        for (i, ch) in glyphs.enumerated()
        where !ch.isEmpty {
            let (lon, lat) = ballLonLat(
                index: i, element: element)
            let disc = ball.add(MetalNode(
                geo: .disc, mat: mat("glyph")))
            let r = Double(radius) + ep(
                element, "glyphLift", 0.7)
            disc.pos = SIMD3(
                Float(sin(lon) * cos(lat) * r),
                Float(sin(lat) * r) * squash,
                Float(cos(lon) * cos(lat) * r))
            // Tangent, facing outward along the
            // meridian. nodeMatrix composes
            // Ry*Rx(-x)*Rz, so eulerX=+lat is
            // Rx(-lat): normal along the radius.
            // -lat faced inward (floral side,
            // user 2027-01-02).
            disc.eulerY = Float(lon)
            disc.eulerX = Float(lat)
            disc.scale = SIMD3(
                glyphR, glyphR * 1.18, 1)
            disc.shade = .glyph
            disc.shadePhase = Float(i)
        }
        ballNode = ball
        ballElement = element
    }

    /// Longitude/latitude of glyph `index`:
    /// columns evenly around the full circle
    /// (front centred between middle columns),
    /// rows evenly across tiltRange.
    private func ballLonLat(
        index: Int, element: ThemeElement
    ) -> (lon: Double, lat: Double) {
        let cols = max(Int(ep(element, "cols", 11)), 1)
        let count = element.glyphs?.count ?? 0
        let rows = max((count + cols - 1) / cols, 1)
        let lon = (Double(index % cols)
            - Double(cols - 1) / 2)
            / Double(cols) * 2 * Double.pi
        let lat = (0.5 - (Double(index / cols) + 0.5)
            / Double(rows))
            * ep(element, "tiltRange", 0.9)
        return (lon, lat)
    }

    /// White paper strip under the ball
    /// (material "paper"); printed glyphs
    /// (material "ink") land on it per column.
    private func buildPaper(
        _ element: ThemeElement, cy: CGFloat
    ) {
        let paper = root.add(MetalNode(
            geo: .box, mat: mat("paper")))
        // Scroll paper: sheet extends upward
        // from the print line so fed lines
        // stay visible rolled up behind the
        // ball (user 2027-01-02).
        let lineY = ep(
            element, "paperY", Double(cy) + 30)
        let scrollH = max(
            ep(element, "paperScrollH",
               ep(element, "paperH", 11)),
            ep(element, "paperH", 11))
        paper.pos = SIMD3(
            0,
            wy(CGFloat(lineY
                - (scrollH
                   - ep(element, "paperH", 11))
                  / 2)),
            Float(ep(element, "paperZ", -14)))
        paper.scale = SIMD3(
            Float(layout.bounds.width * CGFloat(ep(
                element, "paperWFrac", 0.97))),
            Float(scrollH),
            Float(ep(element, "paperD", 2)))
    }

    private func carriageCols(
        _ element: ThemeElement
    ) -> Int {
        let step = max(ep(element, "travelStep", 13), 1)
        let span = Double(layout.bounds.width)
            * (ep(element, "travelRight", 0.86)
               - ep(element, "travelLeft", 0.14))
        return max(Int(span / step) + 1, 1)
    }

    private func carriageTargetX(
        _ element: ThemeElement, col: Int
    ) -> Float {
        wx(layout.bounds.width * CGFloat(
            ep(element, "travelLeft", 0.14)))
            + Float(Double(col)
                    * ep(element, "travelStep", 13))
    }

    private func moveCarriage(
        _ element: ThemeElement, col: Int,
        duration: Double, delay: Double = 0
    ) {
        carriageCol = col
        let from = carriageX
        let to = carriageTargetX(element, col: col)
        animate(tag: "carriage", from: 0,
                pressed: true,
                duration: duration,
                delay: delay) { [weak self] k in
            guard let self else { return }
            self.carriageX = from
                + (to - from) * Float(k)
            self.applyBallStrike(element)
        }
    }

    /// Print one glyph in ink at `col` on the
    /// paper strip. The atlas is mirror-
    /// reversed for the ball slugs, so the
    /// ink disc flips x to read correctly.
    private func printInk(
        _ element: ThemeElement, col: Int,
        glyphIndex: Int
    ) {
        if let old = inkNodes[col] {
            root.children.removeAll { $0 === old }
        }
        let ink = root.add(MetalNode(
            geo: .disc, mat: mat("ink")))
        // Ink sits on the back paper plane:
        // compensate perspective shrink so it
        // lands screen-aligned directly under
        // the ball centre (user 2027-01-02:
        // print was offset toward centre).
        let z = Float(ep(element, "paperZ", -14))
            + 1.5
        let f = backFactor(z: z)
        let r = Float(ep(element, "inkRadius", 5))
            * f
        ink.pos = SIMD3(
            carriageTargetX(element, col: col) * f,
            wy(CGFloat(ep(element, "paperY", 63))),
            z)
        ink.scale = SIMD3(-r, r * 1.18, 1)
        ink.shade = .glyph
        let glyphs = element.glyphs ?? []
        let lower = ep(
            element, "inkLowercase", 0) > 0
            && glyphIndex < glyphs.count
            && glyphs[glyphIndex].lowercased()
                != glyphs[glyphIndex]
        ink.shadePhase = Float(
            glyphIndex
                + (lower ? glyphs.count : 0))
        inkNodes[col] = ink
    }

    /// End of line: scroll the paper up like
    /// a roll -- printed lines stay visible
    /// above the print line, older lines
    /// fainter and curled (squashed), only
    /// lines past `paperLines` drop off
    /// (user 2027-01-02). Carriage returns.
    private func feedPaper(
        _ element: ThemeElement
    ) {
        let keep = max(
            Int(ep(element, "paperLines", 3)), 1)
        inkHistory = inkHistory.map {
            (node: $0.node, age: $0.age + 1)
        } + inkNodes.values.map {
            (node: $0, age: 1)
        }
        inkNodes = [:]
        let lineY = wy(CGFloat(
            ep(element, "paperY", 63)))
        let rise = Float(ep(
            element, "paperFeedRise", 13))
        let rows = inkHistory.map {
            (node: $0.node, age: $0.age,
             fromY: $0.node.pos.y,
             fromA: $0.node.alpha,
             fromS: $0.node.scale.y)
        }
        // k >= 0.999 can fire on several
        // frames (tick also re-applies the
        // target on the finishing frame);
        // prune dead rows only once.
        var pruned = false
        animate(tag: "paperFeed", from: 0,
                pressed: true,
                duration: ep(
                    element, "paperFeedDuration",
                    0.45)) { [weak self] k in
            guard let self else { return }
            for row in rows {
                let targetY = lineY
                    + rise * Float(row.age)
                row.node.pos.y = row.fromY
                    + (targetY - row.fromY)
                    * Float(k)
                // Older = fainter; past the
                // kept lines it fades out.
                let targetA: Float =
                    row.age > keep ? 0
                    : max(0.35,
                          1 - 0.22
                              * Float(row.age))
                row.node.alpha = row.fromA
                    + (targetA - row.fromA)
                    * Float(k)
                // Curl: oldest kept line
                // squashes as it rolls over.
                if row.age >= keep {
                    let curl = Float(ep(
                        element, "paperCurl",
                        0.55))
                    row.node.scale.y = row.fromS
                        * (1 - (1 - curl)
                           * Float(k))
                }
            }
            if k >= 0.999, !pruned {
                pruned = true
                let dead = Set(rows.filter {
                    $0.age > keep
                }.map { ObjectIdentifier($0.node) })
                if !dead.isEmpty {
                    self.root.children.removeAll {
                        dead.contains(
                            ObjectIdentifier($0))
                    }
                    self.inkHistory.removeAll {
                        dead.contains(
                            ObjectIdentifier($0.node))
                    }
                }
            }
        }
        moveCarriage(
            element, col: 0,
            duration: ep(
                element, "carriageReturnDuration",
                0.45))
    }

    /// Glyph index for a key title, via the
    /// pack-level title normalization so
    /// Chinese punctuation finds its glyph.
    private func glyphIndex(
        _ element: ThemeElement, title: String
    ) -> Int? {
        let key = ThemePack.glyphKey(title)
        return (element.glyphs ?? []).firstIndex {
            !$0.isEmpty
                && ThemePack.glyphKey($0) == key
        }
    }

    private func pressBall(title: String,
                           frame: CGRect,
                           pressed: Bool,
                           replace: Bool = false) {
        guard let ball = ballNode,
              let element = ballElement else { return }
        if pressed {
            ballFrom = (x: Double(ball.eulerX),
                        y: Double(ball.eulerY),
                        z: Double(ball.eulerZ))
            if let idx = glyphIndex(
                element, title: title) {
                // Pressed letter goes to the BACK
                // of the ball, facing the paper
                // like a real Selectric strike
                // (user 2027-01-02); the viewer
                // sees the ball's reverse side.
                // Target B = Ry(pi) * P^-1 with
                // placement P = Ry(lon)*Rx(-lat),
                // decomposed for nodeMatrix's
                // Ry(y)*Rx(-x)*Rz(z) convention
                // (verified numerically: glyph
                // normal -Z, up +Y).
                let (lon, lat) = ballLonLat(
                    index: idx, element: element)
                var target = (
                    x: asin(-sin(lat) * cos(lon)),
                    y: atan2(sin(lon),
                             -cos(lat) * cos(lon)),
                    z: atan2(-sin(lat) * sin(lon),
                             cos(lat)))
                // Shortest arc from wherever the
                // ball currently sits: fast typing
                // never spins the long way or jumps.
                func wrap(_ t: Double,
                          _ cur: Double) -> Double {
                    t + 2 * Double.pi
                        * ((cur - t)
                            / (2 * Double.pi)).rounded()
                }
                target = (x: wrap(target.x, ballFrom.x),
                          y: wrap(target.y, ballFrom.y),
                          z: wrap(target.z, ballFrom.z))
                ballTarget = target
            } else {
                // No glyph for this key (space,
                // delete...): strike only, the
                // ball stays on its last letter,
                // like the real machine.
                ballTarget = ballFrom
            }
            if ep(element, "travel", 0) > 0 {
                if replace {
                    // Reprint over the glyph the
                    // initial press laid down; the
                    // carriage already advanced.
                    // (Just-fed paper has col 0 and
                    // the old glyph rolled up --
                    // rotation only then.)
                    if carriageCol > 0,
                       let idx = glyphIndex(
                           element, title: title) {
                        printInk(
                            element,
                            col: carriageCol - 1,
                            glyphIndex: idx)
                    }
                } else {
                    carriagePress(
                        element, title: title,
                        frame: frame)
                }
            }
            let from = ballFrom
            let target = ballTarget
            // Rotation and strike are separate
            // anims: a fast tap releases before
            // the ball finishes turning, and the
            // release must not cancel the turn
            // mid-flight (shared tag froze the
            // ball behind the letters).
            animate(tag: "ball", from: 0,
                    pressed: true,
                    duration: ep(
                        element, "pressDuration",
                        0.12)) { [weak self] k in
                guard let ball = self?.ballNode
                else { return }
                ball.eulerX = Float(
                    from.x + (target.x - from.x) * k)
                ball.eulerY = Float(
                    from.y + (target.y - from.y) * k)
                ball.eulerZ = Float(
                    from.z + (target.z - from.z) * k)
            }
            animate(tag: "ballStrike", from: ballK,
                    pressed: true,
                    duration: ep(
                        element, "pressDuration",
                        0.12)) { [weak self] k in
                guard let self,
                      self.ballNode != nil
                else { return }
                self.ballK = k
                self.applyBallStrike(element)
            }
        } else {
            // Release: strike springs back, ball
            // stays rotated to the last letter
            // (Selectric behaviour; returning to
            // centre every key is the jitter).
            animate(tag: "ballStrike", from: ballK,
                    pressed: false,
                    duration: ep(
                        element, "releaseDuration",
                        0.3)) { [weak self] k in
                guard let self, self.ballNode != nil
                else { return }
                self.ballK = k
                self.applyBallStrike(element)
            }
        }
    }

    /// One keystroke of carriage travel:
    /// glyph keys print + advance, space
    /// advances blank, delete steps back and
    /// erases, enter feeds the paper. Other
    /// chrome keys (123/shift) stay put.
    private func carriagePress(
        _ element: ThemeElement, title: String,
        frame: CGRect
    ) {
        let cols = carriageCols(element)
        if title == "delete" {
            guard carriageCol > 0 else { return }
            carriageCol -= 1
            if let ink = inkNodes.removeValue(
                forKey: carriageCol) {
                root.children.removeAll {
                    $0 === ink
                }
            }
            moveCarriage(
                element, col: carriageCol,
                duration: ep(
                    element, "travelDuration", 0.16))
            return
        }
        if title == "换行" || title == "↵" {
            feedPaper(element)
            return
        }
        let idx = glyphIndex(element, title: title)
        guard idx != nil || frame.width > 110
        else { return }
        if let idx {
            printInk(element, col: carriageCol,
                     glyphIndex: idx)
        }
        if carriageCol >= cols - 1 {
            feedPaper(element)
        } else {
            // Advance after the strike so the
            // glyph prints directly under the
            // ball before it moves on. When the
            // carriage is already behind (fast
            // typing re-armed the delay every
            // key and it never moved), skip the
            // delay and catch up now; the fixed
            // duration over a longer distance
            // is the speed-up.
            let caughtUp = abs(
                carriageX - carriageTargetX(
                    element, col: carriageCol)) < 1
            moveCarriage(
                element, col: carriageCol + 1,
                duration: ep(
                    element, "travelDuration", 0.16),
                delay: caughtUp
                    ? ep(element, "pressDuration",
                         0.12)
                    : 0)
        }
    }

    private func applyBallStrike(
        _ element: ThemeElement
    ) {
        guard let carriage = carriageNode
        else { return }
        carriage.pos = SIMD3(
            carriageX,
            ballBase.y - Float(
                ep(element, "strikeDrop", 2) * ballK),
            ballBase.z - Float(
                ep(element, "strikeBack", 5) * ballK))
    }

    /// Primitive press binding: amounts from
    /// the element (pressSink/pressBack/
    /// pressTiltX/pressTiltZ/pressScale/
    /// pressFade), applied per anchor key
    /// (scene/band primitives answer any key
    /// when pressAny is set).
    private func pressPrimitives(
        id: ObjectIdentifier, pressed: Bool
    ) {
        for prim in primNodes {
            let e = prim.element
            let bound = prim.keyId == id
                || (prim.keyId == nil
                    && ep(e, "pressAny", 0) != 0)
            guard bound else { continue }
            let node = prim.node
            let base = prim.base
            let baseScale = prim.baseScale
            let baseAlpha = prim.baseAlpha
            let sink = Float(ep(e, "pressSink", 0))
            let back = Float(ep(e, "pressBack", 0))
            let tiltX = Float(ep(e, "pressTiltX", 0))
            let tiltZ = Float(ep(e, "pressTiltZ", 0))
            let scaleAmt = Float(ep(
                e, "pressScale", 0))
            let fadeAmt = Float(ep(e, "pressFade", 0))
            let rotX = Float(ep(e, "rotX", 0))
            let rotZ = Float(ep(e, "rotZ", 0))
            animate(
                tag: "prim\(ObjectIdentifier(node))",
                from: pressed ? 0 : 1,
                pressed: pressed,
                duration: ep(e, pressed
                    ? "pressDuration"
                    : "releaseDuration",
                    pressed ? 0.1 : 0.28)
            ) { k in
                let f = Float(k)
                node.pos = SIMD3(
                    base.x, base.y - sink * f,
                    base.z - back * f)
                node.eulerX = rotX + tiltX * f
                node.eulerZ = rotZ + tiltZ * f
                node.scale = baseScale
                    * (1 + scaleAmt * f)
                node.alpha = baseAlpha + fadeAmt * f
            }
        }
    }

    // MARK: - Build dispatch

    private func buildNodes() {
        root.children = []
        for element in spec.elements {
            switch element.type {
            case "bandStrips":
                if shows(element, defaultMode: 2) {
                    buildBandStrips(element)
                }
            case "keyLinks":
                if shows(element, defaultMode: 2),
                   !stripCenters.isEmpty {
                    buildKeyLinks(element)
                }
            case "spaceGroups":
                if shows(element, defaultMode: 2) {
                    buildSpaceGroups(element)
                }
            case "snowPiles":
                if shows(element, defaultMode: 0) {
                    buildSnowPiles(element)
                }
            case "frostShards":
                if shows(element, defaultMode: 0) {
                    buildFrostShards(element)
                }
            case "bulbGlow":
                if shows(element, defaultMode: 1) {
                    buildBulbGlow(element)
                }
            case "primitive":
                if shows(element, defaultMode: 2) {
                    buildPrimitive(element)
                }
            case "group":
                if shows(element, defaultMode: 2) {
                    buildGroup(element)
                }
            case "typeball":
                if shows(element, defaultMode: 2) {
                    buildTypeball(element)
                }
            default:
                // flurry/falling are press/
                // ambient behaviours, built
                // below; unknown kinds were
                // rejected at install.
                break
            }
        }
        // Entries exist for press behaviours
        // even when every per-key element is
        // mode-gated off (flurry on bare keys).
        if el("flurry") != nil, entries.isEmpty {
            for key in sortedKeys {
                _ = entryFor(key)
            }
        }
        if hasEntries || fallingWanted {
            buildAmbient()
        }
    }

    // MARK: - Press

    private func animate(
        tag: String, from: Double, pressed: Bool,
        duration: Double? = nil,
        delay: Double = 0,
        apply: @escaping (Double) -> Void
    ) {
        anims.removeAll { $0.tag == tag }
        anims.append(Anim(
            tag: tag, from: from,
            target: pressed ? 1 : 0,
            pressed: pressed,
            start: CACurrentMediaTime() + delay,
            duration: duration ?? (pressed
                ? TypewriterLeverMath.pressDuration
                : TypewriterLeverMath
                    .releaseDuration),
            apply: apply))
        renderer?.requestFrame()
    }

    func setPressed(id: ObjectIdentifier,
                    frame: CGRect, title: String,
                    pressed: Bool,
                    restrike: Bool = false) {
        // Alternate/pick restrike: the initial
        // press already drove strips/ball with
        // the key face; only the ball re-strikes
        // the inserted character, replacing the
        // last printed glyph. Pressed-key state
        // is untouched (the finger may still be
        // down, or already lifted for a pick).
        if restrike {
            pressBall(title: title, frame: frame,
                      pressed: true, replace: true)
            renderer?.requestFrame()
            return
        }
        // Self-heal a lost release so a
        // swallowed release can never wedge a
        // strip/bulb (panel switch/hide).
        if pressed, pressedKeys.contains(id) {
            PerfLog.recordCounter("twRepressHeal")
            setPressed(id: id, frame: frame,
                       title: title, pressed: false)
        }
        if pressed {
            guard pressedKeys.insert(id).inserted
            else { return }
        } else {
            guard pressedKeys.remove(id) != nil
            else { return }
        }
        // Band linkage path.
        if !strips.isEmpty {
            if frame.width > 110 {
                if el("spaceGroups") != nil {
                    animate(tag: "space", from: spaceK,
                            pressed: pressed) {
                        [weak self] k in
                        self?.spaceK = k
                        self?.applySpace(k: k)
                    }
                }
                if let index = stripCenters.indices
                    .min(by: {
                        abs(stripCenters[$0]
                            - frame.midX)
                            < abs(stripCenters[$1]
                                  - frame.midX)
                    }) {
                    driveStrip(index, pressed: pressed)
                }
            } else {
                if keyLinks[id] != nil {
                    animate(tag: "key\(id)",
                            from: keyK[id] ?? 0,
                            pressed: pressed) {
                        [weak self] k in
                        guard let self else { return }
                        self.keyK[id] = k
                        self.applyKey(id, k: k)
                        self.applyLink(id)
                    }
                }
                let index: Int?
                if pressed {
                    // Press-time geometry always
                    // wins (build-time binding
                    // pointed elsewhere once).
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
                if let index {
                    driveStrip(index, pressed: pressed)
                }
            }
        }
        // Per-key pile/glow path.
        if entries[id] != nil {
            if pressed {
                releaseTime[id] = nil
                pressTime[id] = CACurrentMediaTime()
                firePress(id: id, frame: frame)
            } else {
                releaseTime[id] = CACurrentMediaTime()
            }
            renderer?.boostFrameRate(seconds: 1.9)
        }
        pressPrimitives(id: id, pressed: pressed)
        pressBall(title: title, frame: frame,
                  pressed: pressed)
        renderer?.requestFrame()
    }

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
        let snowEl = el("snowPiles")
        let flurryEl = el("flurry") ?? snowEl
        let now = CACurrentMediaTime()
        for (point, wash) in zip(
            entry.bulbPoints, entry.washes) {
            waves.append((source: id, origin: point,
                          wash: wash, start: now))
        }
        if waves.count > 9 {
            waves.removeFirst(waves.count - 9)
        }
        if !entry.mounds.isEmpty {
            let burst = (burstCount[id] ?? 0) + 1
            burstCount[id] = burst
            let specs = ChristmasMath.burstParticles(
                seed: entry.seed, burst: burst,
                count: Int(ep(snowEl,
                              "burstParticles", 30)))
            let spread = Double(min(
                frame.width,
                CGFloat(ep(snowEl, "spreadCap", 110))))
            for var specP in specs {
                let launchY = Double(frame.minY - 2)
                    + specP.dy
                specP.vy = ChristmasMath
                    .burstCappedVy(
                        specP.vy, headroom: launchY,
                        radius: specP.radius)
                guard let node = acquireParticle()
                else { break }
                node.geo = .sphere
                node.shade = .unlit
                node.mat = mat("particle")
                node.eulerX = 0
                let origin = SIMD3<Float>(
                    wx(frame.midX + CGFloat(
                        specP.dx * spread)),
                    wy(frame.minY - 2
                        + CGFloat(specP.dy)),
                    10)
                node.pos = origin
                let r = Float(specP.radius)
                node.scale = SIMD3(r, r, r)
                node.alpha = Float(ep(
                    snowEl, "burstAlpha", 1))
                particles.append(ParticleState(
                    node: node, spec: specP,
                    origin: origin, originY: launchY,
                    start: now))
            }
        }
        // Press flurry inside the key (day
        // only; night press effect is light).
        let burst = (burstCount[id] ?? 0) + 1
        if entry.mounds.isEmpty {
            burstCount[id] = burst
        }
        let count = KeyStyle.darkMode
            ? 0 : (entry.mounds.isEmpty
                ? Int(ep(flurryEl,
                         "flurryBareCount", 22))
                : Int(ep(flurryEl,
                         "flurrySnowCount", 14)))
        let flakes = ChristmasMath.flurryFlakes(
            seed: entry.seed, burst: burst,
            count: count)
        for flake in flakes {
            guard let node = acquireParticle()
            else { break }
            node.geo = .disc
            node.shade = .glow
            node.mat = mat("flake")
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

    // MARK: - Tick

    private func tick(_ now: CFTimeInterval) -> Bool {
        var active = false
        let snowEl = el("snowPiles")
        let bulbEl = el("bulbGlow")
        let frostEl = el("frostShards")

        if !anims.isEmpty {
            active = true
            var remaining: [Anim] = []
            for anim in anims {
                let u = min(max(
                    (now - anim.start) / anim.duration,
                    0), 1)
                let pr = anim.pressed
                    ? TypewriterLeverMath.pressK(u)
                    : 1 - TypewriterLeverMath
                        .releaseK(u)
                anim.apply(anim.from
                    + (anim.target - anim.from) * pr)
                if u < 1 {
                    remaining.append(anim)
                } else {
                    anim.apply(anim.target)
                }
            }
            anims = remaining
        }
        if !flakeNodes.isEmpty {
            active = true
            updateFlakes(now)
        }
        if !particles.isEmpty {
            active = true
            particles = particles.filter { pt in
                let age = now - pt.start
                if let flake = pt.flurry,
                   let frame = pt.frame {
                    let st = ChristmasMath.flurryState(
                        flake, age: age,
                        width: Double(frame.width),
                        height: Double(frame.height))
                    if age > flake.life + flake.delay {
                        pt.node.geo = nil
                        pt.node.alpha = 0
                        pt.node.shade = .unlit
                        pt.node.mat = mat("particle")
                        return false
                    }
                    pt.node.pos = SIMD3(
                        wx(frame.midX + CGFloat(st.x)),
                        wy(frame.maxY - 3
                            - CGFloat(st.y)),
                        12)
                    pt.node.eulerX = Float(st.flip)
                    pt.node.alpha = Float(st.alpha)
                    return true
                }
                let state = ChristmasMath
                    .particleState(pt.spec, age: age)
                if state.alpha <= 0 {
                    pt.node.geo = nil
                    pt.node.alpha = 0
                    return false
                }
                pt.node.pos = SIMD3(
                    pt.origin.x + Float(state.x),
                    pt.origin.y - Float(state.y),
                    pt.origin.z + Float(state.z))
                let fade = ChristmasMath.burstTopFade(
                    y: pt.originY + state.y,
                    radius: pt.spec.radius)
                pt.node.alpha = Float(state.alpha * fade)
                return true
            }
        }
        waves = waves.filter { now - $0.start < 2.2 }
        if !waves.isEmpty { active = true }

        // Per-frame element params, read once.
        let haloAlpha = Float(ep(bulbEl, "haloAlpha", 0.48))
        let haloBase = Float(ep(bulbEl, "haloBase", 7.5))
        let haloGrow = Float(ep(bulbEl, "haloGrow", 3.5))
        let bulbSpec = Float(ep(bulbEl, "bulbSpec", 1.2))
        let bulbExponent = Float(ep(
            bulbEl, "bulbExponent", 96))
        let glowSpec = Float(ep(bulbEl, "glowSpec", 0.2))
        let glowExponent = Float(ep(
            bulbEl, "glowExponent", 8))
        let glowDrop = CGFloat(ep(bulbEl, "glowDrop", 6))
        let spillCap = ep(bulbEl, "spillCap", 0.52)
        let spillRatio = CGFloat(ep(
            bulbEl, "spillRatio", 0.30))
        let spillScale = Float(ep(
            bulbEl, "spillScale", 0.72))
        let spillMinInset = CGFloat(ep(
            bulbEl, "spillMinInset", 18))
        let glowDuration = max(ep(
            bulbEl, "glowDuration", 1.15), 0.01)
        let glowBaseScale = Float(ep(
            bulbEl, "glowBaseScale", 0.94))
        let glowGrowScale = Float(ep(
            bulbEl, "glowGrowScale", 0.06))
        let settleFloor = ep(snowEl, "settleFloor", 0.28)
        let settleStep = ep(snowEl, "settleStep", 0.12)
        let recoveryTime = max(ep(
            snowEl, "recoveryTime", 1.4), 0.01)
        let squashFactor = ep(snowEl, "squash", 1.08)
        let settleDip = ep(snowEl, "settleDip", 0.08)
        let settleSpread = ep(snowEl, "settleSpread", 0.06)
        let dripAlpha = Float(ep(snowEl, "dripAlpha", 0.85))
        let dripPressDim = Float(ep(
            snowEl, "dripPressDim", 0.3))
        let shardAlpha = Float(ep(
            frostEl, "shardAlpha", 0.55))
        let shardGravity = Float(ep(
            frostEl, "gravity", 130))
        let shardFadeTime = Float(max(ep(
            frostEl, "fadeTime", 0.55), 0.01))
        let shardRegrowTime = max(ep(
            frostEl, "regrowTime", 0.8), 0.01)
        let regrowBase = Float(ep(
            frostEl, "regrowBase", 0.55))

        for (id, entry) in entries {
            if !entry.glows.isEmpty {
                var own = 0.0
                var spill = 0.0
                var spillWash: SIMD4<Float>?
                var spillOrigin: CGPoint?
                var spillBest = 0.0
                for wave in waves {
                    if wave.source == id {
                        // Own key: distance never
                        // enters the math.
                        let u = (now - wave.start)
                            / glowDuration
                        if u <= 1 {
                            own = max(own, ChristmasMath
                                .glowEnvelope(u))
                        }
                        continue
                    }
                    // Squared-distance pre-screen,
                    // exact equivalent of the two
                    // time gates below (spillDelay
                    // is distance/4000): a key the
                    // wave has not reached yet
                    // (age < 0) or has already
                    // passed (u > 1) skips the
                    // square root entirely.
                    let dx = Double(
                        entry.frame.midX - wave.origin.x)
                    let dy = Double(
                        entry.frame.midY - wave.origin.y)
                    let distSq = dx * dx + dy * dy
                    let elapsed = now - wave.start
                    let reach = 4000 * elapsed
                    if distSq > reach * reach {
                        continue
                    }
                    let passed = 4000
                        * (elapsed - glowDuration)
                    if passed > 0,
                       distSq < passed * passed {
                        continue
                    }
                    let dist = distSq.squareRoot()
                    let age = elapsed
                        - ChristmasMath.spillDelay(
                            distance: dist)
                    let u = age / glowDuration
                    let s = ChristmasMath
                        .spillStrength(distance: dist)
                        * ChristmasMath
                            .glowEnvelope(u)
                    spill += s
                    if s > spillBest {
                        spillBest = s
                        spillWash = wave.wash
                        spillOrigin = wave.origin
                    }
                }
                spill = min(spill, spillCap)
                let level = min(1, own + spill)
                let norm = min(Float(own), 1)
                for (slot, halo)
                    in entry.halos.enumerated() {
                    let rgba = entry.bulbColors[slot]
                    let dg = ChristmasMath.darkGlass(
                        Double(rgba.x), Double(rgba.y),
                        Double(rgba.z))
                    let dark = SIMD4<Float>(
                        Float(dg.r), Float(dg.g),
                        Float(dg.b), 1)
                    setMaterial(
                        entry.bulbMatIds[slot],
                        color: dark + (rgba - dark) * norm,
                        specular: bulbSpec,
                        exponent: bulbExponent)
                    halo.alpha = haloAlpha * norm
                    let hr = haloBase + haloGrow * norm
                    halo.scale = SIMD3(hr, hr, 1)
                }
                let baseR = Float(ChristmasMath
                    .pointGlowRadius(
                        width: Double(entry.frame.width),
                        height: Double(entry.frame.height)))
                for (slot, glow)
                    in entry.glows.enumerated() {
                    if own >= spill {
                        setMaterial(
                            entry.glowMatIds[slot],
                            color: entry.washes[slot],
                            specular: glowSpec,
                            exponent: glowExponent)
                        glow.alpha = Float(ChristmasMath
                            .glassGlowAlpha(level: level))
                        glow.pos = SIMD3(
                            wx(entry.bulbPoints[slot].x),
                            wy(entry.bulbPoints[slot].y
                                + glowDrop),
                            glow.pos.z)
                        let r = baseR * (glowBaseScale
                            + glowGrowScale * norm)
                        glow.scale = SIMD3(r, r, 1)
                    } else if slot == 0,
                              let origin = spillOrigin {
                        setMaterial(
                            entry.glowMatIds[slot],
                            color: spillWash
                                ?? entry.washes[slot],
                            specular: glowSpec,
                            exponent: glowExponent)
                        glow.alpha = Float(ChristmasMath
                            .glassGlowAlpha(level: level))
                        let dx = origin.x - entry.frame.midX
                        let dy = origin.y - entry.frame.midY
                        let len = max(hypot(dx, dy), 1)
                        let cxp = entry.frame.midX
                            + dx / len * entry.frame.width
                                * spillRatio
                        let cyp = max(
                            entry.frame.midY
                                + dy / len
                                    * entry.frame.height
                                    * spillRatio,
                            entry.frame.minY + spillMinInset)
                        glow.pos = SIMD3(
                            wx(cxp), wy(cyp), glow.pos.z)
                        let r = baseR * spillScale
                        glow.scale = SIMD3(r, r, 1)
                    } else {
                        glow.alpha = 0
                    }
                }
            }

            if !entry.mounds.isEmpty {
                active = true
                let current = pileScale[id] ?? 1
                var next = current
                var settle = 0.0
                if pressedKeys.contains(id) {
                    next = max(settleFloor,
                               current - settleStep)
                } else if let released = releaseTime[id] {
                    let u = (now - released) / recoveryTime
                    next = ChristmasMath.pileRecovery(u)
                    settle = sin(min(max(u, 0), 1) * .pi)
                    if u >= 1 {
                        releaseTime[id] = nil
                        next = 1
                        settle = 0
                    }
                }
                pileScale[id] = next
                let breath = ChristmasMath.meltBreath(
                    seed: entry.seed, time: now)
                let squash = pressedKeys.contains(id)
                    ? squashFactor : 1.0
                let height = next * breath.height
                    * (1 - settleDip * settle)
                let spread = breath.spread * squash
                    * (1 + settleSpread * settle)
                for (i, mound)
                    in entry.mounds.enumerated() {
                    let base = entry.moundBase[i]
                    mound.scale = SIMD3(
                        base.scale.x * Float(spread),
                        base.scale.y * Float(height),
                        base.scale.z)
                    mound.pos = SIMD3(
                        base.pos.x,
                        base.pos.y - base.scale.y
                            * Float(1 - height),
                        base.pos.z)
                }
                let cycle = ChristmasMath.meltDripCycle(
                    seed: entry.seed, time: now)
                for (i, drip) in entry.drips.enumerated() {
                    let base = entry.dripBase[i]
                    drip.scale = SIMD3(
                        base.scale.x * Float(cycle.width),
                        base.scale.y * Float(cycle.length),
                        base.scale.z * Float(cycle.width))
                    drip.pos = SIMD3(
                        base.pos.x,
                        base.pos.y - base.scale.y
                            * Float(cycle.length - 1)
                            - Float(cycle.drop),
                        base.pos.z)
                    drip.alpha = Float(cycle.alpha)
                        * (dripAlpha / 0.85)
                        * (pressedKeys.contains(id)
                            ? dripPressDim : 1)
                }
            }

            if !entry.shards.isEmpty {
                if pressedKeys.contains(id),
                   let start = pressTime[id] {
                    let age = Float(now - start)
                    if age < shardFadeTime {
                        active = true
                    }
                    let fade = max(
                        0, 1 - age / shardFadeTime)
                    for shard in entry.shards {
                        shard.node.pos = SIMD3(
                            shard.pos.x + shard.vel.x * age,
                            shard.pos.y + shard.vel.y * age
                                - shardGravity * age * age,
                            shard.pos.z + shard.vel.z * age)
                        shard.node.eulerX = shard.spin * age
                        shard.node.eulerZ = shard.rotZ
                            + shard.spin * 0.6 * age
                        shard.node.scale = shard.scale
                        shard.node.alpha = shardAlpha * fade
                    }
                } else if let released = releaseTime[id] {
                    let u = min(max(
                        (now - released) / shardRegrowTime,
                        0), 1)
                    if u < 1 { active = true }
                    let ease = Float(u * u * (3 - 2 * u))
                    for shard in entry.shards {
                        shard.node.pos = SIMD3(
                            shard.pos.x + shard.vel.x
                                * 0.05 * (1 - ease),
                            shard.pos.y + shard.vel.y
                                * 0.05 * (1 - ease),
                            shard.pos.z)
                        shard.node.eulerX = shard.spin * 0.4
                            * (1 - ease)
                        shard.node.eulerZ = shard.rotZ
                            + shard.spin * 0.25 * (1 - ease)
                        let grow = regrowBase
                            + (1 - regrowBase) * ease
                        shard.node.scale = SIMD3(
                            shard.scale.x * grow,
                            shard.scale.y * grow,
                            shard.scale.z)
                        shard.node.alpha = shardAlpha * ease
                    }
                    if u >= 1, entry.mounds.isEmpty {
                        releaseTime[id] = nil
                    }
                }
            }
        }
        return active
    }

    // MARK: - 2D fallback

    /// Static 2D projection of the scene
    /// node tree (low headroom / pressure
    /// cooldown): every geometry node drawn
    /// as a filled rect/oval in z order with
    /// its material colour. Generic -- any
    /// pushed scene falls back the same way.
    func draw2D(in bounds: CGRect) {
        var flat: [(node: MetalNode,
                    pos: SIMD3<Float>,
                    scale: SIMD3<Float>,
                    rotZ: Float)] = []
        func walk(_ node: MetalNode,
                  _ pos: SIMD3<Float>,
                  _ scale: SIMD3<Float>,
                  _ rotZ: Float) {
            let p = pos + node.pos * scale
            let s = scale * node.scale
            let r = rotZ + node.eulerZ
            if node.geo != nil, node.alpha > 0 {
                flat.append((node, p, s, r))
            }
            for child in node.children {
                walk(child, p, s, r)
            }
        }
        walk(root, SIMD3(0, 0, 0), SIMD3(1, 1, 1), 0)
        for item in flat.sorted(
            by: { $0.pos.z < $1.pos.z }) {
            let node = item.node
            guard let c = matColors[node.mat]
            else { continue }
            let cx = bounds.width / 2
                + CGFloat(item.pos.x)
            let cy = bounds.height / 2
                - CGFloat(item.pos.y)
            // Box unit is +-0.5 (scale = full
            // size); disc/sphere/cylinder unit
            // radius 1 (scale = radius).
            let full: CGFloat = node.geo == .box
                ? 1 : 2
            let w = CGFloat(abs(item.scale.x)) * full
            let h = CGFloat(abs(item.scale.y))
                * (node.geo == .cylinder ? 1 : full)
            guard w > 0.2, h > 0.2 else { continue }
            UIColor(red: CGFloat(c.x),
                    green: CGFloat(c.y),
                    blue: CGFloat(c.z),
                    alpha: CGFloat(c.w * node.alpha))
                .setFill()
            let rect = CGRect(x: cx - w / 2,
                              y: cy - h / 2,
                              width: w, height: h)
            let path: UIBezierPath
            switch node.geo {
            case .disc, .sphere:
                path = UIBezierPath(ovalIn: rect)
            default:
                path = UIBezierPath(rect: rect)
            }
            if item.rotZ != 0 {
                path.apply(CGAffineTransform(
                    translationX: cx, y: cy)
                    .rotated(by: CGFloat(-item.rotZ))
                    .translatedBy(x: -cx, y: -cy))
            }
            path.fill()
        }
    }
}

/// Overlay host for scenes declared above
/// the caps (or above by day / behind the
/// glass at night), plus the falling-decor
/// effect on plain themes. Mounted in the
/// letters and nine-grid panels; numbers/
/// symbols keep 2D. Which scene renders is
/// the pack's declaration, never a theme
/// name check.
final class ThemeOverlayView: UIView {
    private var host: ThemeSceneHost?
    private var hostProbe = ""
    private var engine: ThemeSceneEngine?
    private var keyFrames:
        [ObjectIdentifier: CGRect] = [:]
    private var keyTitles:
        [ObjectIdentifier: String] = [:]
    private var coveredKeys: [UIView] = []

    var onFallingStateChanged: (() -> Void)?

    private var scene: ThemeSceneSpec? {
        KeyStyle.palette?.effectiveScene
    }
    /// Scene renders in the overlay when it
    /// declares an over-cap layer.
    private var themed: Bool {
        guard let scene else { return false }
        return scene.layer != "under"
    }
    private var fallingWanted: Bool {
        Settings.fallingLeaves
            && (scene?.param("falling", 1) != 0)
            && !KeyStyle.themedCap
    }
    private var active: Bool {
        themed || fallingWanted
    }
    var falling3DActive: Bool {
        engine?.fallingActive == true
            && fallingWanted
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        KeyStyle.addPressObserver(
            owner: ObjectIdentifier(self)
        ) { [weak self] key, pressed, title in
            self?.setPressed(key: key,
                             pressed: pressed,
                             title: title)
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

    private func applyLayerSlot() {
        guard let superview else { return }
        if themed, scene?.layer
            == "overDayUnderNight",
           KeyStyle.darkMode {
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
        if host?.renderer == nil {
            scheduleEnsureEngine()
        }
    }

    private func sceneSpec() -> ThemeSceneSpec {
        if themed, let scene { return scene }
        // Falling-only scene on a plain theme.
        return ThemeSceneSpec(
            layer: "over", probe: "christmas3d",
            params: ["ambientDay": 0.72,
                     "keyDay": 0.55,
                     "ambientNight": 0.34,
                     "keyNight": 0.85,
                     "fpsDay": 30, "fpsNight": 30],
            materials: nil, elements: [])
    }

    private func ensureEngine() {
        guard active,
              bounds.width > 100, bounds.height > 100,
              !themed || keyFrames.count > 8
        else { return }
        let spec = sceneSpec()
        if host == nil
            || hostProbe != (spec.probe ?? "theme3d") {
            teardownEngine(probe: false, cooldown: 0)
            hostProbe = spec.probe ?? "theme3d"
            host = ThemeSceneHost(
                probePrefix: hostProbe, onTop: true)
        }
        guard let host else { return }
        let fps = Int(spec.param(
            KeyStyle.darkMode ? "fpsNight" : "fpsDay",
            themed && KeyStyle.darkMode ? 60 : 30))
        host.ensure(
            host: self, signature: layoutSignature(),
            fps: fps,
            build: { [weak self] renderer in
                guard let self else { return }
                engine = ThemeSceneEngine(
                    renderer: renderer, spec: spec,
                    layout: ThemeSceneLayout(
                        bounds: bounds,
                        keys: keyList(),
                        spaceFrame: spaceFrame()))
                setSuppression(
                    themed && spec.param(
                        "suppress2D", 0) != 0)
            },
            onChanged: { [weak self] in
                self?.onFallingStateChanged?()
            },
            onFailure: { [weak self] in
                self?.setSuppression(false)
                self?.onFallingStateChanged?()
            })
    }

    private func keyList()
        -> [(id: ObjectIdentifier, frame: CGRect,
             title: String)] {
        keyFrames.map {
            (id: $0.key, frame: $0.value,
             title: keyTitles[$0.key] ?? "delete")
        }
    }

    private func spaceFrame() -> CGRect? {
        keyFrames.values
            .filter { $0.width > 100 }
            .max { $0.width < $1.width }
    }

    private func scheduleEnsureEngine() {
        host?.scheduleEnsure { [weak self] in
            guard let self else { return }
            if themed { collectFrames() }
            ensureEngine()
        }
    }

    private func teardownEngine(
        probe: Bool, cooldown: TimeInterval
    ) {
        host?.teardown(
            probe: probe, cooldown: cooldown,
            clear: { [weak self] in
                self?.engine?.clearState()
                self?.engine = nil
                self?.setSuppression(false)
            },
            onChanged: { [weak self] in
                self?.onFallingStateChanged?()
            },
            onAbsent: { [weak self] in
                self?.setSuppression(false)
            })
        if host?.renderer == nil {
            engine = nil
        }
    }

    func teardownForMemoryPressure() {
        teardownEngine(probe: true, cooldown: 60)
    }

    func setPaused(_ paused: Bool) {
        host?.setPaused(
            paused,
            resumeFrame: falling3DActive
                || (themed && !KeyStyle.darkMode))
    }

    private func setSuppression(_ on: Bool) {
        for key in coveredKeys {
            if let button = key as? KeyButton {
                button.suppressSnowGlowDecor = on
            } else if let delete = key as? DeleteKey {
                delete.suppressSnowGlowDecor = on
            }
        }
    }

    private func collectFrames() {
        guard let container = superview else { return }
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
        keyTitles = Dictionary(
            uniqueKeysWithValues: found.map {
                (ObjectIdentifier($0.view),
                 ($0.view as? KeyButton)?.titleText
                    ?? "delete")
            })
        coveredKeys = found.map { $0.view }
    }

    private func layoutSignature() -> Int {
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
        values += (KeyStyle.theme).utf8
            .map { Int($0) }
        values += FallingLeavesStyle.saved
            .rawValue.utf8.map { Int($0) }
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

    private func setPressed(key: UIView,
                            pressed: Bool,
                            title: String? = nil) {
        guard themed else { return }
        let id = ObjectIdentifier(key)
        if keyFrames[id] == nil {
            collectFrames()
        }
        guard let frame = keyFrames[id] else {
            return
        }
        if engine != nil, engine?.hasEntry(id) == false,
           engine?.hasEntries == true {
            collectFrames()
            host?.invalidateSignature()
        }
        ensureEngine()
        engine?.setPressed(
            id: id, frame: frame,
            title: title ?? keyTitles[id] ?? "delete",
            pressed: pressed,
            restrike: title != nil)
    }
}
