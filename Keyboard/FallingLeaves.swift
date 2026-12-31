import UIKit

/// Falling-particle styles for the keyboard backdrop, so the Liquid
/// Glass keycaps have something colorful to refract. All shapes are
/// drawn in code; no emoji, no image assets.
enum FallingLeavesStyle: String, CaseIterable {
    case maple
    case ginkgo
    case sakura
    case snow
    case willow
    /// All five concrete styles mixed together; each particle picks a
    /// random one when it (re)spawns.
    case mixed

    /// The drawable styles; `.mixed` resolves to one of these per leaf.
    static let concreteStyles: [FallingLeavesStyle] =
        [.maple, .ginkgo, .sakura, .snow, .willow]

    var title: String {
        switch self {
        case .maple: return "枫叶"
        case .ginkgo: return "银杏"
        case .sakura: return "樱花"
        case .snow: return "雪花"
        case .willow: return "柳叶"
        case .mixed: return "混合"
        }
    }

    /// Style persisted by the settings panel; maple is the default.
    static var saved: FallingLeavesStyle {
        let raw: String? = Settings.fallingLeavesStyle
        return raw.flatMap(FallingLeavesStyle.init(rawValue:)) ?? .maple
    }

    var colors: [UIColor] {
        switch self {
        case .maple:
            return [
                UIColor(red: 0.85, green: 0.25, blue: 0.12, alpha: 1),
                UIColor(red: 0.95, green: 0.48, blue: 0.10, alpha: 1),
                UIColor(red: 0.98, green: 0.72, blue: 0.16, alpha: 1),
                UIColor(red: 0.72, green: 0.16, blue: 0.10, alpha: 1),
            ]
        case .ginkgo:
            return [
                UIColor(red: 0.98, green: 0.78, blue: 0.16, alpha: 1),
                UIColor(red: 0.96, green: 0.68, blue: 0.10, alpha: 1),
                UIColor(red: 1.00, green: 0.85, blue: 0.30, alpha: 1),
                UIColor(red: 0.92, green: 0.60, blue: 0.12, alpha: 1),
            ]
        case .sakura:
            return [
                UIColor(red: 1.00, green: 0.72, blue: 0.82, alpha: 1),
                UIColor(red: 1.00, green: 0.62, blue: 0.76, alpha: 1),
                UIColor(red: 1.00, green: 0.82, blue: 0.88, alpha: 1),
                UIColor(red: 0.98, green: 0.55, blue: 0.70, alpha: 1),
            ]
        case .snow:
            // Near-white with an icy tint so flakes stay visible on the
            // light keyboard backdrop too.
            return [
                UIColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 1),
                UIColor(red: 0.88, green: 0.94, blue: 1.00, alpha: 1),
                UIColor(red: 0.78, green: 0.88, blue: 1.00, alpha: 1),
                UIColor(red: 0.94, green: 0.97, blue: 1.00, alpha: 1),
            ]
        case .mixed:
            // Never used directly: mixed particles resolve to a
            // concrete style first. Maple palette as a safe fallback.
            return FallingLeavesStyle.maple.colors
        case .willow:
            return [
                UIColor(red: 0.30, green: 0.68, blue: 0.28, alpha: 1),
                UIColor(red: 0.42, green: 0.78, blue: 0.30, alpha: 1),
                UIColor(red: 0.20, green: 0.58, blue: 0.26, alpha: 1),
                UIColor(red: 0.55, green: 0.82, blue: 0.34, alpha: 1),
            ]
        }
    }

    /// Snow and petals drift slower than leaves.
    var velocity: CGFloat {
        switch self {
        case .snow: return 50
        case .sakura: return 60
        case .maple, .ginkgo: return 75
        case .willow: return 85
        case .mixed: return 70
        }
    }

    var scale: CGFloat {
        switch self {
        case .snow: return 0.24
        case .sakura: return 0.27
        case .maple, .ginkgo, .willow, .mixed: return 0.3
        }
    }

    /// 3D falling population per style (user
    /// 2026-12-31: every style runs the
    /// Christmas three-lane 3D fall): snow
    /// keeps its blizzard count, leaves and
    /// petals are bigger and sparser so the
    /// keyboard does not fill with confetti.
    var fallingCount: Int {
        switch self {
        case .snow: return 118
        case .sakura: return 64
        case .mixed: return 72
        case .maple, .ginkgo, .willow: return 48
        }
    }
}

/// Decorative particles drifting down behind the keys. Pure
/// decoration: never intercepts touches.
///
/// Hand-rolled instead of CAEmitterLayer: the emitter version only
/// produced a couple of leaves in one corner and then stopped
/// (beginTime pre-roll + low birthRate interaction). Ten image views
/// driven by a display link are deterministic and cheap.
final class FallingLeavesView: UIView {
    private struct Particle {
        let view: UIImageView
        var x: CGFloat
        var y: CGFloat
        var speed: CGFloat
        var swayPhase: CGFloat
        var swayAmplitude: CGFloat
        var rotation: CGFloat
        var spin: CGFloat
    }

    private(set) var style: FallingLeavesStyle
    private var particles: [Particle] = []
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var isRunning = false
    private var isPaused = false
    private let particleCount = 8

    override init(frame: CGRect) {
        style = .saved
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
        // Particles build lazily on start(): building in
        // init kept 8 image views resident per controller
        // even with leaves off / keyboard never shown.
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Particles seeded before bounds were known get redistributed
        // across the real keyboard size once it is laid out.
        if isRunning, bounds.width > 0,
           particles.contains(where: { $0.x > bounds.width }) {
            seedPositions(distributed: true)
        }
    }

    func setStyle(_ newStyle: FallingLeavesStyle) {
        guard newStyle != style else { return }
        style = newStyle
        if isRunning {
            rebuildParticles()
            seedPositions(distributed: true)
        }
    }

    deinit {
        displayLink?.invalidate()
    }

    func start() {
        isRunning = true
        isHidden = false
        if particles.isEmpty { rebuildParticles() }
        seedPositions(distributed: true)
        guard displayLink == nil else { return }
        lastTimestamp = 0
        let link = CADisplayLink(target: DisplayLinkProxy(self),
                                 selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFramesPerSecond = 12
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        isRunning = false
        displayLink?.invalidate()
        displayLink = nil
        isHidden = true
        // Drop particle views on stop (hide/teardown):
        // they used to stay in the array -- and, after
        // teardown removed them from the tree, start()
        // never re-added them, so leaves silently never
        // came back. Rebuilt on next start.
        particles.forEach { $0.view.removeFromSuperview() }
        particles = []
    }

    /// Pause while the opaque expanded-candidate overlay covers the
    /// keyboard, so nothing animates (or recomposites glass) unseen.
    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        displayLink?.isPaused = isPaused
        lastTimestamp = 0
    }

    private func rebuildParticles() {
        particles.forEach { $0.view.removeFromSuperview() }
        particles = (0..<particleCount).map { index in
            let leafStyle = resolvedStyle()
            let color = leafStyle.colors[index % leafStyle.colors.count]
            let imageView = UIImageView(
                image: Self.image(style: leafStyle, color: color,
                                  variant: Self.randomVariant(leafStyle)))
            Self.configure(imageView, style: leafStyle)
            addSubview(imageView)
            return Particle(
                view: imageView, x: 0, y: 0,
                speed: leafStyle.velocity * CGFloat.random(in: 0.8...1.2),
                swayPhase: CGFloat.random(in: 0...(2 * .pi)),
                swayAmplitude: CGFloat.random(in: 10...22),
                rotation: CGFloat.random(in: 0...(2 * .pi)),
                spin: leafStyle == .snow
                    ? CGFloat.random(in: -0.45...0.45)
                    : CGFloat.random(in: -0.8...0.8))
        }
    }

    /// In mixed mode each leaf independently picks one of the five
    /// concrete styles; otherwise every leaf uses the chosen style.
    private func resolvedStyle() -> FallingLeavesStyle {
        guard style == .mixed else { return style }
        return FallingLeavesStyle.concreteStyles.randomElement() ?? .maple
    }

    /// Re-roll a respawning leaf's look (mixed mode: new random style,
    /// color and fall speed; single style: fresh color/speed variety).
    private func restyle(_ particle: inout Particle) {
        let leafStyle = resolvedStyle()
        let color = leafStyle.colors.randomElement() ?? .systemOrange
        particle.view.image = Self.image(
            style: leafStyle, color: color,
            variant: Self.randomVariant(leafStyle))
        Self.configure(particle.view, style: leafStyle)
        particle.spin = leafStyle == .snow
            ? CGFloat.random(in: -0.45...0.45)
            : CGFloat.random(in: -0.8...0.8)
        particle.speed = leafStyle.velocity * CGFloat.random(in: 0.8...1.2)
    }

    private func seedPositions(distributed: Bool) {
        let width = max(bounds.width, 320)
        let height = max(bounds.height, 300)
        for index in particles.indices {
            particles[index].x = CGFloat.random(in: 0...width)
            particles[index].y = distributed
                ? CGFloat(index) / CGFloat(particleCount) * height
                    + CGFloat.random(in: -20...20)
                : -30
        }
        applyTransforms(time: 0)
    }

    @objc fileprivate func tick(_ link: CADisplayLink) {
        guard isRunning, !isPaused, bounds.width > 0 else { return }
        if lastTimestamp == 0 { lastTimestamp = link.timestamp; return }
        let dt = CGFloat(min(link.timestamp - lastTimestamp, 0.05))
        lastTimestamp = link.timestamp
        for index in particles.indices {
            particles[index].y += particles[index].speed * dt
            // Gentle wind: steady drift to the right.
            particles[index].x += 9 * dt
            particles[index].rotation += particles[index].spin * dt
            if particles[index].y > bounds.height + 30 {
                particles[index].y = -30
                particles[index].x = CGFloat.random(in: -20...(bounds.width - 40))
                // Respawn: in mixed mode the leaf comes back as a
                // newly randomized style.
                restyle(&particles[index])
            }
            if particles[index].x > bounds.width + 30 {
                particles[index].x = -30
            }
        }
        applyTransforms(time: CGFloat(link.timestamp))
    }

    private func applyTransforms(time: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for particle in particles {
            let sway = sin(time * 1.4 + particle.swayPhase)
                * particle.swayAmplitude
            let layer = particle.view.layer
            layer.position = CGPoint(x: particle.x + sway, y: particle.y)
            layer.transform = CATransform3DMakeRotation(
                particle.rotation, 0, 0, 1)
        }
        CATransaction.commit()
    }

    /// Rendered leaf images, cached by style+color (20 combos):
    /// respawning leaves used to re-render a fresh UIImage through
    /// UIGraphicsImageRenderer every few seconds, forever.
    private static var imageCache =
        HalfEvictingCache<String, UIImage>(
            limit: 40, byteLimit: 2_000_000,
            costOf: { Int($0.size.width * $0.size.height
                * $0.scale * $0.scale * 4) })

    /// Reclaim for the rendered-image cache, registered
    /// in the controller's CacheRegistry trim group (the
    /// one reclaim list): closing leaves / hiding the
    /// keyboard releases it like every other cache,
    /// instead of only full pressure reaching it.
    static func clearImageCache() { imageCache.removeAll() }
    static var imageCacheStats: (Int, Int) {
        (imageCache.count, imageCache.totalCost)
    }

    /// Snowflakes come in several shapes (see SnowShape); other
    /// styles have a single silhouette, variant 0.
    private static func randomVariant(
        _ style: FallingLeavesStyle) -> Int {
        style == .snow
            ? Int.random(in: 0..<SnowShape.allCases.count) : 0
    }

    /// Per-particle size/opacity: snow varies widest (small faint
    /// flakes mixed with big soft ones), leaves keep the old range.
    private static func configure(_ view: UIImageView,
                                  style: FallingLeavesStyle) {
        let size = style == .snow
            ? CGFloat.random(in: 12...30)
            : CGFloat.random(in: 18...26)
        view.frame = CGRect(x: 0, y: 0, width: size, height: size)
        view.alpha = style == .snow
            ? CGFloat.random(in: 0.45...0.95) : 0.85
    }

    private static func image(style: FallingLeavesStyle,
                              color: UIColor,
                              variant: Int = 0) -> UIImage? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let key = "\(style.rawValue)|\(variant)|\(r)|\(g)|\(b)"
        if let cached = imageCache[key] { return cached }
        let rendered: UIImage?
        switch style {
        case .maple: rendered = mapleLeafImage(color: color)
        case .ginkgo: rendered = ginkgoLeafImage(color: color)
        case .sakura: rendered = sakuraImage(color: color)
        case .snow: rendered = snowflakeImage(color: color, variant: variant)
        case .willow: rendered = willowLeafImage(color: color)
        case .mixed: rendered = mapleLeafImage(color: color)
        }
        if let rendered {
            // Capped by the cache: colors are continuous
            // floats, keys could mint unboundedly.
            imageCache[key] = rendered
        }
        return rendered
    }

    /// Maple leaf silhouette drawn from a symmetric lobed outline.
    private static func mapleLeafImage(color: UIColor) -> UIImage? {
        let size = CGSize(width: 36, height: 36)
        // Half-outline points (x, y) in unit space, mirrored for the
        // other side; stem at the bottom.
        let half: [(CGFloat, CGFloat)] = [
            (0.50, 0.02), (0.56, 0.20), (0.68, 0.10), (0.66, 0.28),
            (0.84, 0.24), (0.76, 0.40), (0.92, 0.44), (0.74, 0.56),
            (0.80, 0.72), (0.62, 0.64), (0.58, 0.82), (0.53, 0.74),
            (0.52, 0.98), (0.48, 0.98), (0.47, 0.74),
        ]
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            let path = UIBezierPath()
            for (index, point) in half.enumerated() {
                let p = CGPoint(x: point.0 * size.width,
                                y: point.1 * size.height)
                if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            for point in half.dropLast().reversed() {
                path.addLine(to: CGPoint(x: (1 - point.0) * size.width,
                                         y: point.1 * size.height))
            }
            path.close()
            color.withAlphaComponent(0.85).setFill()
            path.fill()
        }
    }

    /// Ginkgo leaf: golden fan with a center notch and a thin stem.
    private static func ginkgoLeafImage(color: UIColor) -> UIImage? {
        let size = CGSize(width: 36, height: 36)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            let center = CGPoint(x: 18, y: 27)
            let radius: CGFloat = 16
            let path = UIBezierPath()
            // Fan outline sampled along the upper semicircle, dipping
            // in at the top center for the ginkgo notch.
            let steps = 24
            for step in 0...steps {
                let angle = CGFloat.pi
                    + CGFloat(step) / CGFloat(steps) * CGFloat.pi
                let notch = 1 - 0.22 * exp(-pow((angle - 1.5 * .pi) / 0.18, 2))
                let point = CGPoint(
                    x: center.x + radius * notch * cos(angle),
                    y: center.y + radius * notch * sin(angle))
                if step == 0 { path.move(to: point) }
                else { path.addLine(to: point) }
            }
            path.addLine(to: CGPoint(x: 19, y: 35))
            path.addLine(to: CGPoint(x: 17, y: 35))
            path.close()
            color.withAlphaComponent(0.88).setFill()
            path.fill()
        }
    }

    /// Sakura blossom: five rounded petals around a darker center.
    private static func sakuraImage(color: UIColor) -> UIImage? {
        let size = CGSize(width: 36, height: 36)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            let cg = context.cgContext
            cg.translateBy(x: 18, y: 18)
            color.withAlphaComponent(0.9).setFill()
            for petal in 0..<5 {
                cg.saveGState()
                cg.rotate(by: CGFloat(petal) * 2 * .pi / 5)
                let path = UIBezierPath()
                path.move(to: .zero)
                path.addQuadCurve(to: CGPoint(x: 0, y: -16),
                                  controlPoint: CGPoint(x: 7, y: -7))
                path.addQuadCurve(to: .zero,
                                  controlPoint: CGPoint(x: -7, y: -7))
                path.fill()
                cg.restoreGState()
            }
            UIColor(red: 0.92, green: 0.45, blue: 0.55, alpha: 0.9).setFill()
            UIBezierPath(ovalIn: CGRect(x: -2.5, y: -2.5,
                                        width: 5, height: 5)).fill()
        }
    }

    /// Snowflake silhouettes, mixed randomly per flake so the
    /// snowfall does not look stamped from one die.
    private enum SnowShape: CaseIterable {
        case dendrite  // six branched arms (classic flake)
        case star      // filled six-point star
        case puff      // soft cluster of snowballs
        case diamond   // faceted ice-crystal rhombus
        case plate     // hexagonal ice plate with spokes
    }

    private static func snowflakeImage(color: UIColor,
                                       variant: Int) -> UIImage? {
        let shape = SnowShape.allCases[
            abs(variant) % SnowShape.allCases.count]
        let size = CGSize(width: 36, height: 36)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            let cg = context.cgContext
            cg.translateBy(x: 18, y: 18)
            switch shape {
            case .dendrite: drawDendrite(color: color)
            case .star: drawSnowStar(color: color)
            case .puff: drawSnowPuff(color: color)
            case .diamond: drawIceDiamond(color: color)
            case .plate: drawIcePlate(color: color)
            }
        }
    }

    /// Six arms with three pairs of angled branches and a
    /// hexagonal hub, stroked with round caps.
    private static func drawDendrite(color: UIColor) {
        color.withAlphaComponent(0.95).setStroke()
        for arm in 0..<6 {
            let path = UIBezierPath()
            let angle = CGFloat(arm) * .pi / 3
            let dir = CGPoint(x: sin(angle), y: -cos(angle))
            let side = CGPoint(x: cos(angle), y: sin(angle))
            func pt(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
                CGPoint(x: dir.x * along + side.x * across,
                        y: dir.y * along + side.y * across)
            }
            path.move(to: .zero)
            path.addLine(to: pt(16, 0))
            for (along, length) in [(6, 4.5), (10, 5.5), (13.5, 3.5)]
                as [(CGFloat, CGFloat)] {
                path.move(to: pt(along, 0))
                path.addLine(to: pt(along + length * 0.8, length))
                path.move(to: pt(along, 0))
                path.addLine(to: pt(along + length * 0.8, -length))
            }
            path.lineWidth = 1.8
            path.lineCapStyle = .round
            path.stroke()
        }
        color.withAlphaComponent(0.95).setFill()
        polygon(radius: 3, sides: 6, rotation: .pi / 6).fill()
    }

    /// Filled six-point star with a brighter core.
    private static func drawSnowStar(color: UIColor) {
        let path = UIBezierPath()
        for i in 0..<12 {
            let radius: CGFloat = i % 2 == 0 ? 16 : 6.5
            let angle = CGFloat(i) * .pi / 6 - .pi / 2
            let point = CGPoint(x: radius * cos(angle),
                                y: radius * sin(angle))
            if i == 0 { path.move(to: point) }
            else { path.addLine(to: point) }
        }
        path.close()
        color.withAlphaComponent(0.9).setFill()
        path.fill()
        UIColor.white.withAlphaComponent(0.85).setFill()
        UIBezierPath(ovalIn: CGRect(x: -2.5, y: -2.5,
                                    width: 5, height: 5)).fill()
    }

    /// Overlapping soft circles: a clump of snow, no hard edges.
    private static func drawSnowPuff(color: UIColor) {
        let blobs: [(CGFloat, CGFloat, CGFloat)] = [
            (0, 0, 8), (-7, 3, 5.5), (7, 3, 5.5),
            (-4, -6, 5), (5, -5, 4.5), (0, 7, 5),
        ]
        color.withAlphaComponent(0.8).setFill()
        for (x, y, radius) in blobs {
            UIBezierPath(ovalIn: CGRect(
                x: x - radius, y: y - radius,
                width: radius * 2, height: radius * 2)).fill()
        }
        UIColor.white.withAlphaComponent(0.7).setFill()
        UIBezierPath(ovalIn: CGRect(x: -3, y: -6,
                                    width: 5, height: 5)).fill()
    }

    /// Vertical rhombus with facet lines to the center and a
    /// smaller inner rhombus, like a cut ice crystal.
    private static func drawIceDiamond(color: UIColor) {
        let outer = UIBezierPath()
        outer.move(to: CGPoint(x: 0, y: -16))
        outer.addLine(to: CGPoint(x: 9, y: 0))
        outer.addLine(to: CGPoint(x: 0, y: 16))
        outer.addLine(to: CGPoint(x: -9, y: 0))
        outer.close()
        color.withAlphaComponent(0.35).setFill()
        outer.fill()
        color.withAlphaComponent(0.95).setStroke()
        outer.lineWidth = 1.8
        outer.lineJoinStyle = .round
        outer.stroke()
        let facets = UIBezierPath()
        for vertex in [CGPoint(x: 0, y: -16), CGPoint(x: 9, y: 0),
                       CGPoint(x: 0, y: 16), CGPoint(x: -9, y: 0)] {
            facets.move(to: .zero)
            facets.addLine(to: vertex)
        }
        facets.move(to: CGPoint(x: 0, y: -8))
        facets.addLine(to: CGPoint(x: 4.5, y: 0))
        facets.addLine(to: CGPoint(x: 0, y: 8))
        facets.addLine(to: CGPoint(x: -4.5, y: 0))
        facets.close()
        facets.lineWidth = 1.2
        facets.stroke()
    }

    /// Hexagonal plate: outer and inner hexagons joined by spokes.
    private static func drawIcePlate(color: UIColor) {
        color.withAlphaComponent(0.9).setStroke()
        let outer = polygon(radius: 14, sides: 6, rotation: 0)
        outer.lineWidth = 2.2
        outer.lineJoinStyle = .round
        outer.stroke()
        let inner = polygon(radius: 7, sides: 6, rotation: 0)
        inner.lineWidth = 1.4
        inner.stroke()
        let spokes = UIBezierPath()
        for i in 0..<6 {
            let angle = CGFloat(i) * .pi / 3
            spokes.move(to: CGPoint(x: 7 * cos(angle),
                                    y: 7 * sin(angle)))
            spokes.addLine(to: CGPoint(x: 14 * cos(angle),
                                       y: 14 * sin(angle)))
        }
        spokes.lineWidth = 1.4
        spokes.stroke()
        color.withAlphaComponent(0.9).setFill()
        UIBezierPath(ovalIn: CGRect(x: -2, y: -2,
                                    width: 4, height: 4)).fill()
    }

    private static func polygon(radius: CGFloat, sides: Int,
                                rotation: CGFloat) -> UIBezierPath {
        let path = UIBezierPath()
        for i in 0..<sides {
            let angle = rotation + CGFloat(i) * 2 * .pi / CGFloat(sides)
            let point = CGPoint(x: radius * cos(angle),
                                y: radius * sin(angle))
            if i == 0 { path.move(to: point) }
            else { path.addLine(to: point) }
        }
        path.close()
        return path
    }

    /// Willow leaf: one long slender blade with a center vein.
    private static func willowLeafImage(color: UIColor) -> UIImage? {
        let size = CGSize(width: 36, height: 36)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 15, y: 1))
            path.addQuadCurve(to: CGPoint(x: 21, y: 35),
                              controlPoint: CGPoint(x: 27, y: 16))
            path.addQuadCurve(to: CGPoint(x: 15, y: 1),
                              controlPoint: CGPoint(x: 11, y: 18))
            color.withAlphaComponent(0.88).setFill()
            path.fill()
            let vein = UIBezierPath()
            vein.move(to: CGPoint(x: 15.5, y: 3))
            vein.addQuadCurve(to: CGPoint(x: 20.5, y: 33),
                              controlPoint: CGPoint(x: 19, y: 17))
            color.withAlphaComponent(0.55).setStroke()
            vein.lineWidth = 1.2
            vein.stroke()
        }
    }
}

/// CADisplayLink retains its target; this weak proxy keeps the link from
/// holding the leaves view alive.
private final class DisplayLinkProxy: NSObject {
    private weak var target: FallingLeavesView?

    init(_ target: FallingLeavesView) {
        self.target = target
    }

    @objc func tick(_ link: CADisplayLink) {
        if let target {
            target.tick(link)
        } else {
            link.invalidate()
        }
    }
}
