import Metal
import QuartzCore
import UIKit
import simd

/// Shared hand-written Metal renderer for the
/// 3D theme scenes (typewriter linkage,
/// Christmas snow/bulbs). Extracted from the
/// typewriter engine (2026-12-31) so both
/// themes share one pipeline instead of
/// parallel renderers: instanced unit geometry,
/// one Blinn pipeline, contentsScale 2, two
/// drawables, no depth texture (painter sort
/// by instance z), no MSAA, no shadow map.
/// Memory (device 2026-12-31: build->first
/// frame +22.8/+23.0MB at scale 2, teardown
/// returns it, no leak): host ~393x232pt,
/// so a scale-2 drawable is ~1.46MB; the
/// 2-drawable pool + CA compositing surface
/// price surfaces at ~4-5MB, instance +
/// geometry buffers under 0.1MB. The other
/// ~18MB is Metal fixed cost: device/queue/
/// pipeline/driver plus the runtime shader
/// compiler frontend that makeLibrary(source:)
/// loads. Shaders now ship precompiled
/// (ThemeShaders.metal -> default.metallib)
/// and the source path is fallback only;
/// command queue capped at 2 buffers.
/// Scale 1.5 was tried in 1.0.141 and the
/// user judged every theme element blurred,
/// so scale stays 2 (clarity over the
/// ~3MB surface saving); depth texture
/// gone, one instance buffer stay.
/// SceneKit priced +27-32MB on device and was
/// abandoned; this renderer's target increment
/// is <8MB and each scene's probes measure it.
///
/// The renderer owns the layer, device,
/// pipeline, geometry/instance buffers and the
/// display link. Owners keep their node tree
/// under `root`, register materials by integer
/// id, and drive animation from `onTick`
/// (return true while more frames are owed;
/// the link stops when it returns false, so a
/// static scene renders nothing). World units
/// are view points, z=0 at the owner's key
/// plane, camera solved so that plane maps
/// 1:1 onto the host bounds.
extension UIColor {
    /// RGBA as a shader colour (shared by
    /// both theme scenes).
    var simd4: SIMD4<Float> {
        var r: CGFloat = 0, g: CGFloat = 0
        var b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD4(Float(r), Float(g),
                     Float(b), Float(a))
    }
}

enum MetalGeo: CaseIterable {
    case cylinder, sphere, box, disc
}

/// How a node shades: lit (Blinn), unlit
/// (flat colour, e.g. shadow geometry), glow
/// (soft radial falloff on a disc, for bulb
/// halos -- alpha fades to the rim).
enum MetalShade: Float {
    case lit = 0
    case unlit = 1
    case glow = 2
    // Point-source glow: steep falloff
    // from the disc centre (bulb), light
    // contained, no washed disc.
    case pointGlow = 3
    // Flat disc with a smoothstep alpha
    // band at the rim: slot holes are
    // stretched 24-seg discs with no MSAA,
    // so the polygon edge stair-stepped
    // against the light day body (user
    // 2026-12-31). Band ~0.5pt hides it.
    case discAA = 4
    // Wet melting snow (user 2026-12-31:
    // use the engine for the melt feel):
    // diffuse clamped near white (never
    // grey), strong wet specular, fresnel
    // pale-blue translucent rim, sparse
    // time twinkle. params.w carries
    // frame time + node phase.
    case wetSnow = 5
    // Textured glyph disc: fragment samples
    // the glyph atlas (cell index rides
    // shadePhase) and tints by material
    // colour (typeball characters, user
    // 2027-01-02: discs were too abstract).
    case glyph = 6
}

/// Minimal scene node: transform + optional
/// unit geometry. World matrices compose per
/// frame; a few hundred nodes is nothing.
final class MetalNode {
    var pos = SIMD3<Float>(0, 0, 0)
    var eulerX: Float = 0
    var eulerY: Float = 0
    var eulerZ: Float = 0
    var scale = SIMD3<Float>(1, 1, 1)
    var geo: MetalGeo?
    var mat: Int = 0
    var alpha: Float = 1
    var shade: MetalShade = .lit
    /// Per-node phase for time-driven
    /// shading (wet-snow twinkle).
    var shadePhase: Float = 0
    var children: [MetalNode] = []
    init() {}
    init(geo: MetalGeo, mat: Int) {
        self.geo = geo
        self.mat = mat
    }
    @discardableResult
    func add(_ child: MetalNode) -> MetalNode {
        children.append(child)
        return child
    }
}

final class MetalSceneRenderer: NSObject {
    /// False when Metal/shader/pipeline setup
    /// failed; owners fall back to 2D drawing.
    private(set) var isViable = false
    let root = MetalNode()
    /// Host size in points; owners keep this in
    /// sync with their layout before rendering.
    var worldSize = CGSize(width: 390, height: 260)
    var ambient: Float = 0.38
    var keyIntensity: Float = 1.15
    /// Animation driver: called on the main
    /// thread per display-link tick with the
    /// current time; return true while more
    /// frames are owed.
    var onTick: ((CFTimeInterval) -> Bool)?
    /// Display-link rate while animating.
    /// Press-driven scenes ask 60, mapped to
    /// the panel's full rate (120 on ProMotion)
    /// so the mechanism tracks the cap/touch
    /// instead of trailing a 60Hz step behind
    /// (user 2026-12-31: not following the
    /// finger). A scene with a continuous
    /// ambient animation (Christmas snowfall)
    /// drops to 30 so the always-on link
    /// costs half; a press boosts it back to
    /// full rate for the glow's life.
    private(set) var preferredFPS = 60
    private var boostUntil: CFTimeInterval = 0
    private var linkFPS: Int {
        if CACurrentMediaTime() < boostUntil {
            return 120
        }
        return preferredFPS >= 60 ? 120 : preferredFPS
    }
    func setPreferredFPS(_ fps: Int) {
        preferredFPS = fps
        displayLink?.preferredFramesPerSecond =
            linkFPS
    }
    /// Press boost: full panel rate until the
    /// deadline, then back to the scene rate.
    func boostFrameRate(seconds: Double) {
        boostUntil = CACurrentMediaTime() + seconds
        displayLink?.preferredFramesPerSecond =
            linkFPS
    }
    /// Pause/resume the link (covered by an
    /// opaque overlay / off-panel): a paused
    /// link renders nothing.
    func setPaused(_ paused: Bool) {
        displayLink?.isPaused = paused
    }
    /// Fired once after the first presented
    /// frame (memory probe point).
    var onFirstFrame: (() -> Void)?

    private let metalLayer = CAMetalLayer()
    private var device: MTLDevice?
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var depthState: MTLDepthStencilState?
    private var depthTexture: MTLTexture?
    private var vertexBuffers: [MetalGeo: MTLBuffer] = [:]
    private var indexBuffers: [MetalGeo: MTLBuffer] = [:]
    private var indexCounts: [MetalGeo: Int] = [:]
    private var instanceBuffer: MTLBuffer?
    /// Per-frame instance scratch, reused
    /// across frames (capacity retained):
    /// collect fills these, render sorts
    /// only the lightweight index array and
    /// copies instances straight into the
    /// GPU buffer. No per-frame flat /
    /// ordered / slice arrays of 112B
    /// Instance values at 120Hz.
    private var flatGeos: [MetalGeo] = []
    private var flatInstances: [Instance] = []
    private var flatZ: [Float] = []
    private var orderIndices: [Int] = []
    private var drawRuns:
        [(MetalGeo, Int, Int)] = []
    /// Instance ceiling per frame. Raised
    /// 768->1280 (user 2027-01-01: linkage
    /// vanished): capsule slots added 68
    /// instances, the typewriter scene
    /// crossed 768 and render() blanked
    /// the whole scene. Buffer is 96B per
    /// instance, ~123KB at the ceiling.
    /// Christmas budget stays capped at
    /// its old 768 in ChristmasMetal.
    static let maxInstances = 1280
    /// Below this avail, theme scenes stay 2D.
    static let minAvailMB = 56.0
    private let frameSemaphore =
        DispatchSemaphore(value: 1)
    /// Committed frames not yet completed;
    /// gates the synchronous first frame so a
    /// press never blocks on a drawable.
    private var framesInFlight = 0
    private let inFlightLock = NSLock()
    private var displayLink: CADisplayLink?
    private var firstFrameLogged = false
    private var glyphTexture: MTLTexture?
    private var glyphCols = 1
    private var glyphRows = 1
    private var matColor: [Int: SIMD4<Float>] = [:]
    private var matParams: [Int: SIMD4<Float>] = [:]
    private var matExtra: [Int: SIMD4<Float>] = [:]
    private var frameTime: CFTimeInterval = 0

    /// `onTop` picks the layer slot in the host:
    /// typewriter rods sit behind the caps
    /// (bottom), Christmas snow/glow must sit
    /// above them (top). The layer never eats
    /// touches either way (CALayer hit testing
    /// is not in the UIKit touch path here --
    /// hosts are non-interactive overlays or
    /// underlays).
    init(host: UIView, onTop: Bool) {
        super.init()
        metalLayer.frame = host.bounds
        // Scale 2 (1.0.140 clarity). 1.5 saved
        // surfaces but blurred every element
        // on device (2026-12-31 user verdict).
        metalLayer.contentsScale = 2.0
        Self.sizeDrawable(metalLayer,
                          to: host.bounds)
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = false
        metalLayer.backgroundColor =
            UIColor.clear.cgColor
        if #available(iOS 17.0, *) {
            metalLayer.maximumDrawableCount = 2
        }
        // One frame in flight (semaphore), so a
        // 2-deep command queue is plenty; the
        // default pool is sized for games.
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(
                maxCommandBufferCount: 2)
        else { return }
        self.device = device
        self.queue = queue
        metalLayer.device = device
        do {
            // Precompiled default.metallib first
            // (ThemeShaders.metal, compiled into
            // the extension bundle): loading it
            // never pulls in the runtime shader
            // compiler frontend, the biggest
            // cuttable slice of the +23MB device
            // increment. Source compile stays as
            // fallback only.
            let library: MTLLibrary
            if let prebuilt = try? device
                .makeDefaultLibrary(
                    bundle: Bundle(
                        for: MetalSceneRenderer.self)),
               prebuilt.makeFunction(
                name: "twVertex") != nil,
               prebuilt.makeFunction(
                name: "twFragment") != nil {
                library = prebuilt
            } else {
                library = try device.makeLibrary(
                    source: Self.shaderSource,
                    options: nil)
            }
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
            // Depth attachment: painter sort by
            // instance z cannot resolve a closed
            // solid's own back faces (typeball
            // sphere mottled on device
            // 2027-01-02); lessEqual keeps the
            // sorted transparent layers intact.
            desc.depthAttachmentPixelFormat =
                .depth32Float
            let ddesc = MTLDepthStencilDescriptor()
            ddesc.depthCompareFunction = .lessEqual
            ddesc.isDepthWriteEnabled = true
            depthState = device
                .makeDepthStencilState(
                    descriptor: ddesc)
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
        // 1x1 dummy so fragment texture(0)
        // is bound even without glyphs.
        let dummyDesc = MTLTextureDescriptor
            .texture2DDescriptor(
                pixelFormat: .rgba8Unorm,
                width: 1, height: 1,
                mipmapped: false)
        dummyDesc.usage = .shaderRead
        glyphTexture = device.makeTexture(
            descriptor: dummyDesc)
        buildGeometryBuffers(device: device)
        instanceBuffer = device.makeBuffer(
            length: Self.maxInstances * 112,
            options: .storageModeShared)
        guard pipeline != nil,
              instanceBuffer != nil,
              vertexBuffers.count
                == MetalGeo.allCases.count
        else { return }
        isViable = true
        if onTop {
            host.layer.addSublayer(metalLayer)
        } else {
            host.layer.insertSublayer(metalLayer, at: 0)
        }
    }

    /// Full teardown: layer, device, pipeline,
    /// buffers and nodes all dropped so the GPU
    /// memory can actually return. Owners log
    /// their probe after this.
    func teardown() {
        displayLink?.invalidate()
        displayLink = nil
        onTick = nil
        onFirstFrame = nil
        metalLayer.removeFromSuperlayer()
        metalLayer.device = nil
        vertexBuffers = [:]
        indexBuffers = [:]
        instanceBuffer = nil
        flatGeos = []
        flatInstances = []
        flatZ = []
        orderIndices = []
        drawRuns = []
        pipeline = nil
        queue = nil
        device = nil
        root.children = []
        glyphTexture = nil
        depthTexture = nil
        depthState = nil
        matColor = [:]
        matParams = [:]
        matExtra = [:]
        isViable = false
    }

    func resize(to bounds: CGRect) {
        metalLayer.frame = bounds
        Self.sizeDrawable(metalLayer, to: bounds)
    }

    /// Pin drawable to bounds x 2 explicitly:
    /// implicit sizing can follow screen scale
    /// and quietly triple the surface stack.
    private static func sizeDrawable(
        _ layer: CAMetalLayer, to bounds: CGRect
    ) {
        layer.drawableSize = CGSize(
            width: max(bounds.width * 2.0, 1),
            height: max(bounds.height * 2.0, 1))
    }

    /// Register/replace a material. params:
    /// x specular strength, y Blinn exponent.
    func setMaterial(
        _ id: Int, color: SIMD4<Float>,
        specular: Float, exponent: Float,
        metal: Float = 0, grain: Float = 0,
        relief: Float = 0, grooves: Float = 0
    ) {
        matColor[id] = color
        // z carries metalness until collect
        // moves it to Instance.extra (params.z
        // is overwritten with the shade).
        matParams[id] = SIMD4(
            specular, exponent, metal, 0)
        matExtra[id] = SIMD4(
            metal, grain, relief, grooves)
    }

    /// Glyph atlas for shade .glyph nodes:
    /// characters rendered once (white on
    /// transparent, stroked for a raised
    /// look) into one small texture; packs
    /// declare `glyphs`, cell index is the
    /// node's shadePhase. 64px cells, at
    /// most 128 glyphs -> <=512x512 RGBA
    /// (~1MB worst case, ~0.25MB typical).
    func setGlyphAtlas(
        _ characters: [String],
        mirrored: Bool = false
    ) {
        guard let device, !characters.isEmpty
        else { return }
        let cell = 64
        glyphCols = max(Int(
            Double(characters.count)
                .squareRoot().rounded(.up)), 1)
        glyphRows = (characters.count
            + glyphCols - 1) / glyphCols
        let w = glyphCols * cell
        let h = glyphRows * cell
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = false
        let image = UIGraphicsImageRenderer(
            size: CGSize(width: w, height: h),
            format: fmt).image { _ in
            let ctx = UIGraphicsGetCurrentContext()
            let font = UIFont(
                name: "Georgia-Bold", size: 42)
                ?? UIFont.boldSystemFont(ofSize: 42)
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            for (i, ch) in characters.enumerated()
            where !ch.isEmpty {
                let rect = CGRect(
                    x: (i % glyphCols) * cell,
                    y: (i / glyphCols) * cell + 8,
                    width: cell, height: cell)
                let attrs: [NSAttributedString.Key:
                    Any] = [
                    .font: font,
                    .paragraphStyle: para,
                    .foregroundColor: UIColor.white,
                    .strokeColor: UIColor.white,
                    .strokeWidth: -6,
                ]
                if mirrored, let ctx {
                    // Raised type slugs are
                    // mirror-reversed (they
                    // print onto paper).
                    ctx.saveGState()
                    ctx.translateBy(
                        x: rect.midX, y: 0)
                    ctx.scaleBy(x: -1, y: 1)
                    ctx.translateBy(
                        x: -rect.midX, y: 0)
                    (ch as NSString).draw(
                        in: rect,
                        withAttributes: attrs)
                    ctx.restoreGState()
                } else {
                    (ch as NSString).draw(
                        in: rect,
                        withAttributes: attrs)
                }
            }
        }
        guard let cg = image.cgImage else { return }
        // Upload straight from the cgImage
        // when its layout is a plain 32bpp
        // premultiplied RGBA/BGRA buffer
        // (the usual renderer output): skips
        // the extra pixels array + redraw
        // copy. Any other layout falls back
        // to the CGContext conversion below.
        var directData: CFData?
        var directFormat: MTLPixelFormat?
        let order = cg.bitmapInfo
            .intersection(.byteOrderMask)
        if cg.width == w, cg.height == h,
           cg.bitsPerPixel == 32,
           cg.bitsPerComponent == 8,
           cg.bytesPerRow >= w * 4,
           cg.colorSpace?.model == .rgb,
           let data = cg.dataProvider?.data,
           CFDataGetLength(data)
               >= cg.bytesPerRow * h {
            if cg.alphaInfo == .premultipliedLast,
               order == .byteOrder32Big
                   || order == .byteOrderDefault {
                directFormat = .rgba8Unorm
            } else if cg.alphaInfo
                          == .premultipliedFirst,
                      order == .byteOrder32Little {
                directFormat = .bgra8Unorm
            }
            if directFormat != nil {
                directData = data
            }
        }
        let desc = MTLTextureDescriptor
            .texture2DDescriptor(
                pixelFormat: directFormat
                    ?? .rgba8Unorm,
                width: w, height: h,
                mipmapped: false)
        desc.usage = .shaderRead
        guard let tex = device.makeTexture(
            descriptor: desc) else { return }
        if let directData,
           let ptr = CFDataGetBytePtr(directData) {
            tex.replace(
                region: MTLRegionMake2D(0, 0, w, h),
                mipmapLevel: 0, withBytes: ptr,
                bytesPerRow: cg.bytesPerRow)
        } else {
            var pixels = [UInt8](
                repeating: 0, count: w * h * 4)
            guard let ctx = CGContext(
                data: &pixels, width: w, height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo
                    .premultipliedLast.rawValue)
            else { return }
            ctx.draw(cg, in: CGRect(
                x: 0, y: 0, width: w, height: h))
            tex.replace(
                region: MTLRegionMake2D(0, 0, w, h),
                mipmapLevel: 0, withBytes: pixels,
                bytesPerRow: w * 4)
        }
        glyphTexture = tex
    }

    func requestFrame() {
        guard isViable, displayLink == nil else {
            return
        }
        let link = CADisplayLink(
            target: self,
            selector: #selector(tickLink))
        link.preferredFramesPerSecond = linkFPS
        link.add(to: .main, forMode: .common)
        displayLink = link
        // First frame now, not at the next
        // vsync: a press from idle used to wait
        // a full frame for the link's first tick
        // plus another for present, so the
        // mechanism trailed the cap by 1-2
        // frames. Evaluate at the imminent
        // presentation time so the first visible
        // frame already carries displacement.
        // Skipped while a frame is in flight so
        // the touch path never blocks on a
        // drawable; the link tick covers it.
        inFlightLock.lock()
        let idle = framesInFlight == 0
        inFlightLock.unlock()
        if idle {
            let hz = max(
                UIScreen.main.maximumFramesPerSecond,
                60)
            tick(at: CACurrentMediaTime()
                + 1 / Double(hz))
        }
    }

    @objc private func tickLink() {
        // Evaluate for when this frame reaches
        // the glass (targetTimestamp), not for
        // now: present lands on that vsync, so
        // sampling at now showed every pose one
        // frame late.
        let target = displayLink?.targetTimestamp
            ?? 0
        tick(at: max(target, CACurrentMediaTime()))
    }

    private func tick(at now: CFTimeInterval) {
        frameTime = now
        if boostUntil > 0, now >= boostUntil {
            boostUntil = 0
            displayLink?.preferredFramesPerSecond =
                linkFPS
        }
        let more = onTick?(now) ?? false
        render()
        if !more {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    // MARK: - Rendering

    private struct Instance {
        var model: simd_float4x4
        var color: SIMD4<Float>
        var params: SIMD4<Float>
        var extra: SIMD4<Float>
    }
    private struct Uniforms {
        var viewProj: simd_float4x4
        var lightDir: SIMD4<Float>
        var fillDir: SIMD4<Float>
        var camPos: SIMD4<Float>
        var glyphAtlas: SIMD4<Float>
    }

    private func nodeMatrix(_ node: MetalNode)
        -> simd_float4x4 {
        let cx = cos(node.eulerX)
        let sx = sin(node.eulerX)
        let cy = cos(node.eulerY)
        let sy = sin(node.eulerY)
        let cz = cos(node.eulerZ)
        let sz = sin(node.eulerZ)
        // T * Ry * Rx * Rz * S, column-major.
        // eulerY=0 reduces to the old Rx*Rz, so
        // linkage/christmas nodes are unchanged;
        // Y spin is what a typeball rotates on
        // (user 2027-01-02: it must rotate, not
        // wobble).
        let s = node.scale
        return simd_float4x4(columns: (
            SIMD4((cy * cz + sy * sx * sz) * s.x,
                  cx * sz * s.x,
                  (-sy * cz + cy * sx * sz) * s.x,
                  0),
            SIMD4((-cy * sz + sy * sx * cz) * s.y,
                  cx * cz * s.y,
                  (sy * sz + cy * sx * cz) * s.y,
                  0),
            SIMD4(sy * cx * s.z, -sx * s.z,
                  cy * cx * s.z, 0),
            SIMD4(node.pos.x, node.pos.y,
                  node.pos.z, 1)))
    }

    private func collectInstances(
        _ node: MetalNode, parent: simd_float4x4
    ) {
        let world = simd_mul(parent, nodeMatrix(node))
        if let geo = node.geo {
            var color = matColor[node.mat]
                ?? SIMD4(1, 0, 1, 1)
            color.w *= node.alpha
            var params = matParams[node.mat]
                ?? SIMD4(0, 1, 0, 0)
            let metal = params.z
            params.z = node.shade.rawValue
            params.w = node.shade == .glyph
                ? node.shadePhase
                : Float(frameTime) + node.shadePhase
            flatGeos.append(geo)
            flatZ.append(world.columns.3.z)
            flatInstances.append(Instance(
                model: world, color: color,
                params: params,
                extra: matExtra[node.mat]
                    ?? SIMD4(metal, 0, 0, 0)))
        }
        for child in node.children {
            collectInstances(child, parent: world)
        }
    }

    private var worldW: Float {
        Float(max(worldSize.width, 1))
    }
    private var worldH: Float {
        Float(max(worldSize.height, 1))
    }

    private var camDist: Float {
        worldH / 2 / tan(Float(17) * Float.pi / 180)
    }
    private func viewProjMatrix() -> simd_float4x4 {
        let dist = camDist
        let eye = SIMD3<Float>(
            0, worldH * 0.045, dist)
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
        let aspect = worldW / worldH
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
        guard isViable, let queue,
              let pipeline, let instanceBuffer
        else { return }
        flatGeos.removeAll(keepingCapacity: true)
        flatInstances.removeAll(
            keepingCapacity: true)
        flatZ.removeAll(keepingCapacity: true)
        collectInstances(
            root,
            parent: matrix_identity_float4x4)
        guard flatInstances.count
                <= Self.maxInstances
        else { return }
        // Painter sort back-to-front by world z
        // (stable within a plane: build order is
        // layer order). Both scenes assign
        // explicit z layers -- slots/shadows
        // behind, strips mid, highlight bands
        // front; glow/halo behind bulbs -- so
        // this replaces the depth texture.
        // Only the index array moves; the
        // 112B instances stay put until the
        // single copy into the GPU buffer.
        orderIndices.removeAll(
            keepingCapacity: true)
        orderIndices.append(
            contentsOf: flatInstances.indices)
        let zs = flatZ
        orderIndices.sort {
            if zs[$0] != zs[$1] {
                return zs[$0] < zs[$1]
            }
            return $0 < $1
        }

        // Never block the touch/main path
        // waiting for the GPU: skip this
        // frame if the previous is still
        // in flight (display link retries).
        guard frameSemaphore.wait(
            timeout: .now()) == .success
        else { return }
        // Drawable only after the semaphore:
        // a skipped frame must not consume
        // one from the small drawable pool.
        // Every return past the wait signals
        // back, except the committed frame
        // whose completion handler signals.
        guard let drawable =
                metalLayer.nextDrawable()
        else {
            frameSemaphore.signal()
            return
        }
        var offset = 0
        drawRuns.removeAll(keepingCapacity: true)
        var runStart = 0
        let stride = MemoryLayout<Instance>.stride
        while runStart < orderIndices.count {
            let geo = flatGeos[orderIndices[runStart]]
            var runEnd = runStart + 1
            while runEnd < orderIndices.count,
                  flatGeos[orderIndices[runEnd]]
                      == geo {
                runEnd += 1
            }
            flatInstances.withUnsafeBufferPointer {
                buf in
                var dst = instanceBuffer.contents()
                    .advanced(by: offset)
                for pos in runStart..<runEnd {
                    dst.copyMemory(
                        from: buf.baseAddress!
                            .advanced(
                                by: orderIndices[pos]),
                        byteCount: stride)
                    dst = dst.advanced(by: stride)
                }
            }
            drawRuns.append(
                (geo, offset, runEnd - runStart))
            offset += (runEnd - runStart) * stride
            runStart = runEnd
        }

        if depthTexture == nil
            || depthTexture!.width
                != drawable.texture.width
            || depthTexture!.height
                != drawable.texture.height {
            let dtex = MTLTextureDescriptor
                .texture2DDescriptor(
                    pixelFormat: .depth32Float,
                    width: drawable.texture.width,
                    height: drawable.texture.height,
                    mipmapped: false)
            dtex.usage = .renderTarget
            dtex.storageMode = .private
            depthTexture = device?
                .makeTexture(descriptor: dtex)
        }
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = depthTexture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        pass.colorAttachments[0].texture =
            drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor =
            MTLClearColor(red: 0, green: 0,
                          blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store

        guard let cmd = queue.makeCommandBuffer(),
              let enc = cmd
                .makeRenderCommandEncoder(
                    descriptor: pass)
        else {
            frameSemaphore.signal()
            return
        }
        enc.setRenderPipelineState(pipeline)
        enc.setCullMode(.none)
        enc.setDepthStencilState(depthState)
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
                0, worldH * 0.045, camDist,
                ambient),
            glyphAtlas: SIMD4(
                Float(glyphCols), Float(glyphRows),
                0, 0))
        enc.setVertexBytes(
            &uniforms, length: MemoryLayout<Uniforms>
                .stride, index: 2)
        enc.setFragmentBytes(
            &uniforms, length: MemoryLayout<Uniforms>
                .stride, index: 2)
        enc.setFragmentTexture(
            glyphTexture, index: 0)
        for (geo, byteOffset, count) in drawRuns {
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
        let lock = inFlightLock
        inFlightLock.lock()
        framesInFlight += 1
        inFlightLock.unlock()
        cmd.addCompletedHandler { [weak self] _ in
            sem.signal()
            lock.lock()
            self?.framesInFlight -= 1
            lock.unlock()
        }
        cmd.present(drawable)
        cmd.commit()
        if !firstFrameLogged {
            firstFrameLogged = true
            onFirstFrame?()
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
        for geo in MetalGeo.allCases {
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
        _ geo: MetalGeo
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

    /// Fallback only (metallib load failure);
    /// keep in sync with ThemeShaders.metal.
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
        float4 extra;
    };
    struct Uniforms {
        float4x4 viewProj;
        float4 lightDir;
        float4 fillDir;
        float4 camPos;
        float4 glyphAtlas;
    };
    struct VertexOut {
        float4 clip [[position]];
        float3 worldPos;
        float3 normal;
        float3 localPos;
        float4 color;
        float4 params;
        float4 extra;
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
        out.localPos = in.pos;
        float3x3 nm = float3x3(
            inst.model[0].xyz, inst.model[1].xyz,
            inst.model[2].xyz);
        out.normal = normalize(nm * in.normal);
        out.color = inst.color;
        out.params = inst.params;
        out.extra = inst.extra;
        return out;
    }

    fragment float4 twFragment(
        VertexOut in [[stage_in]],
        constant Uniforms &u [[buffer(2)]],
        texture2d<float> glyphTex [[texture(0)]])
    {
        float alpha = in.color.a;
        if (in.params.z > 5.5) {
            // Glyph disc: sample the atlas cell
            // (index in params.w), tint by
            // material colour, shade lightly by
            // facing so characters wrap the
            // ball instead of floating flat.
            // Back/limb glyph discs face away:
            // discard instead of showing mirrored
            // fragments past the silhouette
            // (user 2027-01-02: one side floral).
            if (dot(normalize(in.normal),
                    normalize(u.camPos.xyz
                        - in.worldPos)) <= 0.02) {
                discard_fragment();
            }
            constexpr sampler s(
                filter::linear,
                address::clamp_to_edge);
            float cols = max(u.glyphAtlas.x, 1.0);
            float rows = max(u.glyphAtlas.y, 1.0);
            float idx = floor(in.params.w + 0.5);
            float2 cell = float2(
                fmod(idx, cols), floor(idx / cols));
            float2 uv = (cell + float2(
                in.localPos.x * 0.5 + 0.5,
                0.5 - in.localPos.y * 0.5))
                / float2(cols, rows);
            float a0 = glyphTex.sample(s, uv).a;
            float3 n = normalize(in.normal);
            float face = 0.62 + 0.38 * max(
                dot(n, normalize(u.lightDir.xyz)),
                0.0);
            // Raised slug relief: atlas-alpha
            // gradient bevel (bright upper-left
            // edge, shadow lower-right) so the
            // character reads as embossed metal,
            // not a dark printed letter.
            float2 duv = float2(
                0.045 / cols, 0.045 / rows);
            float bevel = (
                glyphTex.sample(
                    s, uv - duv).a
                - glyphTex.sample(
                    s, uv + duv).a)
                * in.extra.z;
            float shadowA = glyphTex.sample(
                s, uv - duv * 1.6).a
                * 0.38 * min(in.extra.z, 1.0);
            float a = alpha * max(a0, shadowA);
            float3 glyphRgb = in.color.rgb
                * clamp(face + bevel, 0.25, 1.35);
            float3 rgb = mix(
                in.color.rgb * 0.32, glyphRgb,
                a0 / max(a / max(alpha, 0.001),
                         0.001));
            return float4(rgb * a, a);
        }
        if (in.params.z > 4.5) {
            // Wet melting snow: diffuse clamped
            // near white (never grey), strong
            // wet specular, fresnel pale-blue
            // translucent rim, sparse twinkle
            // drifting with params.w (time+phase).
            float3 n = normalize(in.normal);
            float3 l = normalize(u.lightDir.xyz);
            float3 v = normalize(
                u.camPos.xyz - in.worldPos);
            float diffuse = 0.93 + 0.07
                * max(dot(n, l), 0.0);
            float3 h = normalize(l + v);
            float spec = in.params.x
                * pow(max(dot(n, h), 0.0),
                      in.params.y);
            float fres = pow(1.0 - abs(dot(n, v)),
                             2.0);
            float2 cell = floor(in.worldPos.xy
                * 1.7);
            float hash = fract(sin(dot(cell,
                float2(12.9898, 78.233)))
                * 43758.5453);
            float tw = smoothstep(0.92, 1.0,
                sin(in.params.w * 2.6
                    + hash * 39.0) * 0.5 + 0.5)
                * step(0.86, hash);
            float3 rgb = in.color.rgb * diffuse
                + spec + tw * 0.35
                + float3(0.62, 0.80, 1.0)
                    * fres * 0.30;
            float a = alpha * (1.0 - fres * 0.35);
            return float4(rgb * a, a);
        }
        if (in.params.z > 3.5) {
            float d = length(in.localPos.xy);
            float a = alpha
                * smoothstep(1.0, 0.92, d);
            return float4(in.color.rgb * a, a);
        }
        if (in.params.z > 2.5) {
            // Point source (bulb in glass):
            // steep power falloff, bright at
            // the source, dead well inside the
            // rim -- contained light, never a
            // washed-out disc (user
            // 2026-12-31). Dither as below.
            float d = length(in.localPos.xy);
            float t = clamp(1.0 - d, 0.0, 1.0);
            float fall = pow(t, 2.1);
            float hash = fract(sin(dot(
                in.clip.xy,
                float2(12.9898, 78.233)))
                * 43758.5453);
            float a = alpha * fall
                + (hash - 0.5) / 255.0;
            a = clamp(a, 0.0, 1.0);
            return float4(in.color.rgb * a, a);
        }
        if (in.params.z > 1.5) {
            // Soft glow disc: plateau centre
            // (uniform through-light, not a
            // ring), smoothstep to zero at the
            // rim. 1/255 dither breaks the
            // concentric 8-bit banding rings
            // seen on device (2026-12-31).
            float d = length(in.localPos.xy);
            float t = clamp(1.0 - d * d, 0.0, 1.0);
            float fall = t * t * (3.0 - 2.0 * t);
            float hash = fract(sin(dot(
                in.clip.xy,
                float2(12.9898, 78.233)))
                * 43758.5453);
            float a = alpha * fall
                + (hash - 0.5) / 255.0;
            a = clamp(a, 0.0, 1.0);
            return float4(in.color.rgb * a, a);
        }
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
        if (in.extra.x > 0.001) {
            // Generic metal: analytic environment
            // reflection (dark floor, bright sky,
            // horizon band) tinted by base colour,
            // pack-controlled via material metal
            // 0..1. Diffuse-only silver read as
            // plastic grey on device
            // (2027-01-02).
            // Satin chrome-plated plastic, not a
            // mirror: warm floor bounce (never
            // the black lower hemisphere the
            // device showed), soft sky, faint
            // horizon, fine grain + meridian
            // seams from pack material params.
            float3 r = reflect(-v, n);
            float band = smoothstep(
                -1.0, 1.0, r.y);
            float horizon = pow(
                1.0 - abs(r.y), 4.0) * 0.16;
            float3 env = mix(
                float3(0.46, 0.43, 0.38),
                float3(1.10, 1.07, 1.00), band)
                + horizon;
            float3 lp = in.localPos;
            float grainN = fract(sin(dot(
                floor(lp * 22.0),
                float3(12.9898, 78.233, 37.719)))
                * 43758.5453);
            float mottle = 0.5 + 0.5 * sin(
                lp.x * 9.0 + sin(lp.y * 7.0) * 2.0
                + sin(lp.z * 8.0) * 2.0);
            float tex = 1.0 + in.extra.y
                * ((grainN - 0.5) * 0.55
                   + (mottle - 0.5) * 0.45);
            float seam = 0.0;
            if (in.extra.w > 0.5
                    && length(lp) > 0.7) {
                float lon = atan2(lp.x, lp.z);
                seam = smoothstep(0.10, 0.0, abs(
                    sin(lon * in.extra.w * 0.5)))
                    * 0.13;
            }
            float3 metalRgb = in.color.rgb * env
                * tex * (1.0 - seam)
                + spec * 0.85;
            rgb = mix(rgb, metalRgb,
                      clamp(in.extra.x, 0.0, 1.0));
        }
        return float4(rgb * alpha, alpha);
    }
    """
}

/// Shared lifecycle host for the 3D theme
/// scenes: lazy build behind avail/cooldown
/// gates, signature rebuild, probe trio
/// (`probePrefix` + BuildStart/FirstFrame/
/// Teardown), teardown + 60s suppression,
/// ensure retry, pause.
/// Scenes keep geometry/tick/press only, so
/// a future theme inherits the memory rules.
final class ThemeSceneHost {
    private let probePrefix: String
    private let onTop: Bool
    private(set) var renderer: MetalSceneRenderer?
    private(set) var signature = 0
    private var building = false
    private var ensureScheduled = false
    /// Pressure/failed teardown suppresses
    /// rebuild; 2D decor carries meanwhile.
    private var suppressUntil = Date.distantPast

    init(probePrefix: String, onTop: Bool) {
        self.probePrefix = probePrefix
        self.onTop = onTop
    }

    /// Build lazily / rebuild on signature
    /// move (same sequence: size, `build`
    /// wires tick + geometry, fps, frame,
    /// `onChanged`). `onFailure`: non-viable
    /// Metal, 2D carries, retry after 60s.
    func ensure(
        host: UIView, signature sig: Int,
        fps: Int = 60,
        build: (MetalSceneRenderer) -> Void,
        onChanged: @escaping () -> Void = {},
        onFailure: (() -> Void)? = nil
    ) {
        guard !building else { return }
        if let renderer {
            guard sig != signature else { return }
            signature = sig
            finish(renderer, host: host, fps: fps,
                   build: build, onChanged: onChanged)
            return
        }
        guard Date() >= suppressUntil,
              PerfLog.availMB()
                  > MetalSceneRenderer.minAvailMB
        else { return }
        building = true
        PerfLog.recordLifecycle(
            probePrefix + "BuildStart")
        let built = MetalSceneRenderer(
            host: host, onTop: onTop)
        guard built.isViable else {
            built.teardown()
            suppressUntil =
                Date().addingTimeInterval(60)
            building = false
            (onFailure ?? onChanged)()
            return
        }
        renderer = built
        signature = sig
        built.onFirstFrame = { [probePrefix] in
            PerfLog.recordLifecycle(
                probePrefix + "FirstFrame")
        }
        finish(built, host: host, fps: fps,
               build: build, onChanged: onChanged)
        building = false
    }

    private func finish(
        _ renderer: MetalSceneRenderer,
        host: UIView, fps: Int,
        build: (MetalSceneRenderer) -> Void,
        onChanged: () -> Void
    ) {
        renderer.worldSize = host.bounds.size
        renderer.resize(to: host.bounds)
        build(renderer)
        renderer.setPreferredFPS(fps)
        renderer.requestFrame()
        onChanged()
    }

    /// Retry next runloop (frames may not
    /// be laid out on the first pass).
    /// Force next ensure() to rebuild even
    /// if the layout signature is unchanged
    /// (owner found its key map stale).
    func invalidateSignature() {
        signature = Int.min
    }

    func scheduleEnsure(
        _ work: @escaping () -> Void
    ) {
        guard !ensureScheduled else { return }
        ensureScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.ensureScheduled = false
            work()
        }
    }

    /// Shed scene + probe + restore 2D via
    /// `onChanged`. No scene up: only
    /// `onAbsent`, no probe (no ring flood).
    func teardown(
        probe: Bool, cooldown: TimeInterval,
        clear: () -> Void,
        onChanged: () -> Void = {},
        onAbsent: () -> Void = {}
    ) {
        guard let renderer else {
            onAbsent()
            return
        }
        renderer.teardown()
        self.renderer = nil
        signature = 0
        clear()
        if cooldown > 0 {
            suppressUntil =
                Date().addingTimeInterval(cooldown)
        }
        if probe {
            PerfLog.recordLifecycle(
                probePrefix + "Teardown")
        }
        onChanged()
    }

    /// Covered pause; resume re-arms only
    /// for continuous scenes.
    func setPaused(_ paused: Bool,
                   resumeFrame: Bool) {
        renderer?.setPaused(paused)
        if !paused, resumeFrame {
            renderer?.requestFrame()
        }
    }

    /// Layout fingerprint: scalar values plus
    /// key-frame centres/widths, order as given.
    static func signature(
        _ values: [Int], frames: [CGRect]
    ) -> Int {
        var hash = 0
        let all = values + frames.flatMap {
            [Int($0.midX.rounded()),
             Int($0.midY.rounded()),
             Int($0.width.rounded())]
        }
        for value in all {
            hash = hash &* 131 &+ value
        }
        return hash
    }

    /// Every key under `container`, frames in
    /// `target` coords, walk order preserved.
    static func keyFrames(
        in container: UIView, excluding: UIView,
        convertTo target: UIView
    ) -> [(view: UIView, frame: CGRect)] {
        var found: [(UIView, CGRect)] = []
        func walk(_ view: UIView) {
            if view === excluding { return }
            if view is KeyButton
                || view is DeleteKey {
                let f = view.convert(
                    view.bounds, to: target)
                if f.width > 0 {
                    found.append((view, f))
                }
            }
            view.subviews.forEach(walk)
        }
        walk(container)
        return found
    }
}
