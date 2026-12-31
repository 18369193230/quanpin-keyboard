import SceneKit
import UIKit

/// Layout snapshot the mechanism view hands the
/// 3D engine: view-point geometry, 1:1 with the
/// scene world (z=0 is the rod plane, behind the
/// UIKit caps, so a rod can never paint over a
/// key face -- the caps are sibling views above
/// the whole SCNView).
struct TypewriterSceneLayout {
    var bounds: CGRect
    var holeX: [CGFloat]
    var holeY: CGFloat
    var bottomRowY: CGFloat
    var keys: [(id: ObjectIdentifier, frame: CGRect)]
    var spaceFrame: CGRect?
    var rodWidth: CGFloat
}

/// Real 3D typewriter linkage (user 2026-12-31:
/// the CALayer sticker rods were dead and could
/// not be patched; add an engine). SceneKit
/// prototype first to price the memory on device
/// (probes in the mechanism view); the motion is
/// true rotation/translation, never thickening,
/// recolouring or sideways bending:
/// - 17 main rods in the W-O band, each pivoting
///   about a horizontal axis at its foot. Press:
///   the head rotates toward the viewer (+Z, out
///   of its hole, perspective-grown, shadow
///   deepening on the plane behind) and lifts.
/// - Every key owns a stem segment behind its
///   cap (edge keys included); press drives that
///   segment down and back (-Z) in sync with the
///   nearest main rod's head rising.
/// No physics, no textures, shared geometry and
/// materials, renders only while animating.
final class TypewriterSceneEngine: NSObject,
    SCNSceneRendererDelegate {
    private let scnView: SCNView
    private var layout: TypewriterSceneLayout
    private let dynamicRoot = SCNNode()
    private var rodPivots: [SCNNode] = []
    private var rodBaseY: Float = 0
    private var keyNodes:
        [ObjectIdentifier: (node: SCNNode,
                            base: SCNVector3)] = [:]
    private var rodCounter = LeverRefCounter<Int>()
    private var keyCounter =
        LeverRefCounter<ObjectIdentifier>()
    private var rodK: [Int: Double] = [:]
    private var keyK: [ObjectIdentifier: Double] = [:]
    private var animating: Set<String> = []
    /// Keys currently down, deduped: a second
    /// finger on an already-down key re-fires the
    /// press hook but must not inflate the rod
    /// reference count (one release follows).
    private var pressedKeys: Set<ObjectIdentifier> = []
    /// Guards k/animating state shared between the
    /// main thread (presses) and SceneKit's action
    /// ticks.
    private let stateLock = NSLock()
    private var firstFrameLogged = false

    // Shared materials; colours re-read from
    // KeyStyle on day/night or palette change.
    private let rodMat = SCNMaterial()
    private let headMat = SCNMaterial()
    private let rimMat = SCNMaterial()
    private let boreMat = SCNMaterial()
    private let plateMat = SCNMaterial()
    private let coilMat = SCNMaterial()
    private var ambientLight: SCNLight?
    private var keyLight: SCNLight?
    private var cylinderCache: [String: SCNCylinder] = [:]

    init(layout: TypewriterSceneLayout, host: UIView) {
        self.layout = layout
        scnView = SCNView(frame: host.bounds)
        super.init()
        scnView.autoresizingMask =
            [.flexibleWidth, .flexibleHeight]
        scnView.backgroundColor = .clear
        // Transparent over the body gradient:
        // without this the view can composite as
        // an opaque (black) rectangle behind caps.
        scnView.isOpaque = false
        scnView.layer.isOpaque = false
        scnView.isUserInteractionEnabled = false
        scnView.antialiasingMode = .multisampling2X
        scnView.rendersContinuously = false
        scnView.preferredFramesPerSecond = 60
        let scene = SCNScene()
        scene.background.contents = UIColor.clear
        scnView.scene = scene
        scnView.delegate = self
        for mat in [rodMat, headMat, rimMat, boreMat,
                    plateMat, coilMat] {
            // Blinn, not PBR: without an environment
            // map PBR metal renders near-black. Blinn
            // specular gives the bright line down the
            // rod that reads as steel.
            mat.lightingModel = .blinn
        }
        updateColors()
        scene.rootNode.addChildNode(dynamicRoot)
        buildCameraAndLights(into: scene.rootNode)
        buildNodes()
        host.addSubview(scnView)
    }

    /// Full teardown: scene, view and every node /
    /// material reference dropped so the GPU and
    /// geometry memory can actually return. The
    /// mechanism view logs the probe after this.
    func teardown() {
        scnView.delegate = nil
        scnView.scene = nil
        scnView.removeFromSuperview()
        dynamicRoot.childNodes.forEach {
            $0.removeFromParentNode()
        }
        rodPivots = []
        keyNodes = [:]
        cylinderCache = [:]
        animating = []
        pressedKeys = []
        rodCounter.reset()
        keyCounter.reset()
    }

    /// Layout signature changed (rotation, panel
    /// rebuild): rebuild node positions inside the
    /// same scene/view/materials. Press state
    /// resets; a mid-press rotation is not worth
    /// carrying counts across geometries.
    func update(layout: TypewriterSceneLayout) {
        self.layout = layout
        rodCounter.reset()
        keyCounter.reset()
        rodK = [:]
        keyK = [:]
        animating = []
        pressedKeys = []
        scnView.rendersContinuously = false
        positionCamera()
        buildNodes()
        scnView.setNeedsDisplay()
    }

    func updateColors() {
        func set(_ mat: SCNMaterial, _ diffuse: UIColor,
                 _ specular: UIColor, _ shininess: CGFloat) {
            mat.diffuse.contents = diffuse
            mat.specular.contents = specular
            mat.shininess = shininess
        }
        set(rodMat, KeyStyle.metalDarkColor,
            KeyStyle.rodHighlightColor, 0.55)
        set(headMat, KeyStyle.metalLightColor,
            UIColor.white, 0.85)
        set(rimMat, KeyStyle.metalColor,
            KeyStyle.metalLightColor, 0.7)
        set(boreMat,
            UIColor(white: KeyStyle.darkMode
                        ? 0.02 : 0.10, alpha: 1),
            UIColor.black, 0.05)
        set(plateMat, KeyStyle.metalDarkColor,
            KeyStyle.metalColor, 0.4)
        set(coilMat, KeyStyle.holeRodColor,
            KeyStyle.metalLightColor, 0.65)
        ambientLight?.intensity =
            KeyStyle.darkMode ? 300 : 380
        keyLight?.intensity =
            KeyStyle.darkMode ? 950 : 1150
        scnView.setNeedsDisplay()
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
        let holeX = layout.holeX.map { Double($0) }
        guard let rod = TypewriterLeverMath
            .nearestRodIndex(holeX: holeX,
                             x: Double(frame.midX))
        else { return }
        // Reference counts: two keys on one rod
        // release only when
        // the last finger lifts.
        let rodCrossed = pressed
            ? rodCounter.press(rod)
            : rodCounter.release(rod)
        if rodCrossed, rod < rodPivots.count {
            stateLock.lock()
            let from = rodK[rod] ?? 0
            stateLock.unlock()
            animate(tag: "rod\(rod)",
                    node: rodPivots[rod],
                    from: from,
                    pressed: pressed) { [weak self] k in
                self?.rodK[rod] = k
                self?.applyRod(rod, k: k)
            }
        }
        let keyCrossed = pressed
            ? keyCounter.press(id)
            : keyCounter.release(id)
        if keyCrossed, let entry = keyNodes[id] {
            stateLock.lock()
            let from = keyK[id] ?? 0
            stateLock.unlock()
            animate(tag: "key\(id)",
                    node: entry.node,
                    from: from,
                    pressed: pressed) { [weak self] k in
                self?.keyK[id] = k
                self?.applyKey(id, k: k)
            }
        }
    }

    /// k: 0 rest, 1 pressed. Press 0.12s ease-out,
    /// release 0.42s spring with a small overshoot
    /// past rest. Rendering runs only while an
    /// animation is in flight.
    private func animate(
        tag: String, node: SCNNode, from: Double,
        pressed: Bool,
        apply: @escaping (Double) -> Void
    ) {
        let duration = pressed ? 0.12 : 0.42
        let target = pressed ? 1.0 : 0.0
        stateLock.lock()
        animating.insert(tag)
        stateLock.unlock()
        scnView.rendersContinuously = true
        let action = SCNAction.customAction(
            duration: duration
        ) { [weak self] _, elapsed in
            guard let self else { return }
            let u = min(Double(elapsed) / duration, 1)
            let p = pressed
                ? TypewriterLeverMath.pressK(u)
                : 1 - TypewriterLeverMath.releaseK(u)
            self.stateLock.lock()
            apply(from + (target - from) * p)
            var settled = false
            if u >= 1 {
                apply(target)
                self.animating.remove(tag)
                settled = self.animating.isEmpty
            }
            self.stateLock.unlock()
            if settled {
                // Back to static: stop the render
                // loop, on the main thread, and only
                // if nothing new started meanwhile.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.stateLock.lock()
                    let idle = self.animating.isEmpty
                    self.stateLock.unlock()
                    if idle {
                        self.scnView
                            .rendersContinuously = false
                    }
                }
            }
        }
        node.runAction(action, forKey: "lever")
    }

    /// Main rod: rotate about the horizontal axis
    /// at its foot so the head swings toward the
    /// viewer out of the hole, plus a lift so it
    /// visibly rises from the bore. X never moves;
    /// no diagonal ever crosses a key face (the
    /// caps are UIKit views above this scene).
    private func applyRod(_ rod: Int, k: Double) {
        guard rod < rodPivots.count else { return }
        let pivot = rodPivots[rod]
        pivot.eulerAngles.x = Float(0.20 * k)
        pivot.position.y = rodBaseY + Float(9 * k)
    }

    /// Key stem: down and back, tilting about its
    /// top so the foot retreats furthest. Smaller
    /// and dimmer by perspective and light, not by
    /// recolouring.
    private func applyKey(_ id: ObjectIdentifier,
                          k: Double) {
        guard let entry = keyNodes[id] else { return }
        entry.node.position = SCNVector3(
            entry.base.x,
            entry.base.y - Float(3.5 * k),
            entry.base.z - Float(4 * k))
        entry.node.eulerAngles.x = Float(0.14 * k)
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

    private var cameraNode: SCNNode?
    private func buildCameraAndLights(into root: SCNNode) {
        let camera = SCNCamera()
        // Long-lens feel; distance solved so the
        // z=0 plane maps 1:1 onto view points.
        camera.fieldOfView = 34
        camera.projectionDirection = .vertical
        camera.zNear = 20
        camera.zFar = 1600
        let camNode = SCNNode()
        camNode.camera = camera
        cameraNode = camNode
        root.addChildNode(camNode)
        scnView.pointOfView = camNode
        positionCamera()

        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.color = UIColor.white
        ambientLight = ambient
        let ambientNode = SCNNode()
        ambientNode.light = ambient
        root.addChildNode(ambientNode)

        // Key light upper-left-front, the only
        // shadow caster; 1024 map is plenty for
        // rod/head shadows on the plane behind.
        let key = SCNLight()
        key.type = .directional
        key.color = UIColor.white
        key.castsShadow = true
        key.shadowMapSize = CGSize(width: 1024,
                                   height: 1024)
        key.shadowRadius = 4
        key.shadowColor =
            UIColor(white: 0, alpha: 0.55)
        key.automaticallyAdjustsShadowProjection = true
        keyLight = key
        let keyNode = SCNNode()
        keyNode.light = key
        keyNode.position = SCNVector3(-70, 110, 460)
        keyNode.look(at: SCNVector3(0, 0, 0))
        root.addChildNode(keyNode)

        let fill = SCNLight()
        fill.type = .directional
        fill.color = UIColor.white
        fill.intensity = 260
        let fillNode = SCNNode()
        fillNode.light = fill
        fillNode.position = SCNVector3(180, -40, 380)
        fillNode.look(at: SCNVector3(0, 0, 0))
        root.addChildNode(fillNode)
        updateColors()
    }

    private func positionCamera() {
        guard let cameraNode else { return }
        let dist = Float(worldH / 2)
            / tan(Float(17) * Float.pi / 180)
        // Slight high angle; x stays centred so rod
        // and stem x positions align with the caps.
        cameraNode.position = SCNVector3(
            0, Float(worldH * 0.045), dist)
        cameraNode.look(at: SCNVector3(0, 0, 0))
    }

    private func cylinder(radius: CGFloat,
                          length: CGFloat) -> SCNCylinder {
        let key = "\(Int(radius * 10))x\(Int(length))"
        if let cached = cylinderCache[key] {
            return cached
        }
        let geo = SCNCylinder(radius: radius,
                              height: length)
        geo.radialSegmentCount = 12
        geo.heightSegmentCount = 1
        geo.materials = [rodMat]
        cylinderCache[key] = geo
        return geo
    }

    private func buildNodes() {
        dynamicRoot.childNodes.forEach {
            $0.removeFromParentNode()
        }
        rodPivots = []
        keyNodes = [:]
        let rodR = layout.rodWidth / 2

        // Shadow catcher behind the rods; the head
        // lifting toward the viewer throws a bigger,
        // deeper shadow here. Transparent otherwise,
        // so the body gradient shows through.
        let plane = SCNPlane(width: worldW,
                             height: worldH)
        let shadowMat = SCNMaterial()
        shadowMat.lightingModel = .shadowOnly
        plane.materials = [shadowMat]
        let planeNode = SCNNode(geometry: plane)
        planeNode.position = SCNVector3(0, 0, -18)
        planeNode.castsShadow = false
        dynamicRoot.addChildNode(planeNode)

        // Holes + 17 main rods + heads.
        let boreGeo = SCNCylinder(radius: 5.6,
                                  height: 1.2)
        boreGeo.radialSegmentCount = 24
        boreGeo.materials = [boreMat]
        let rimGeo = SCNTorus(ringRadius: 5.4,
                              pipeRadius: 1.0)
        rimGeo.ringSegmentCount = 28
        rimGeo.pipeSegmentCount = 10
        rimGeo.materials = [rimMat]
        let headGeo = SCNSphere(radius: 3.4)
        headGeo.segmentCount = 24
        headGeo.materials = [headMat]
        let rodLength = layout.bottomRowY
            - layout.holeY + 4
        let rodGeo = cylinder(radius: rodR,
                              length: rodLength)
        rodBaseY = wy(layout.bottomRowY)
        for x in layout.holeX {
            let bore = SCNNode(geometry: boreGeo)
            bore.position = SCNVector3(
                wx(x), wy(layout.holeY), -1.6)
            bore.eulerAngles.x = Float.pi / 2
            bore.castsShadow = false
            dynamicRoot.addChildNode(bore)
            let rim = SCNNode(geometry: rimGeo)
            rim.position = SCNVector3(
                wx(x), wy(layout.holeY), -0.6)
            rim.eulerAngles.x = Float.pi / 2
            dynamicRoot.addChildNode(rim)

            let pivot = SCNNode()
            pivot.position = SCNVector3(
                wx(x), rodBaseY, 0)
            let rod = SCNNode(geometry: rodGeo)
            // Rod centre above the foot pivot; top
            // reaches into the head, foot a touch
            // below the bottom row centre.
            rod.position = SCNVector3(
                0, Float(rodLength / 2 - 4), 0)
            pivot.addChildNode(rod)
            let head = SCNNode(geometry: headGeo)
            head.position = SCNVector3(
                0,
                Float(layout.bottomRowY
                      - layout.holeY), 0)
            pivot.addChildNode(head)
            dynamicRoot.addChildNode(pivot)
            rodPivots.append(pivot)
        }

        // Per-key stems: every key is connected,
        // including shift/delete and the edge
        // letters outside the W-O rod band. The
        // wide space bar is served by its springs.
        let jointGeo = SCNSphere(radius: 2.0)
        jointGeo.segmentCount = 16
        jointGeo.materials = [rimMat]
        for key in layout.keys
        where key.frame.width <= 100 {
            let length = key.frame.height + 12
            let pivot = SCNNode()
            let base = SCNVector3(
                wx(key.frame.midX),
                wy(key.frame.minY - 7), -3)
            pivot.position = base
            let stem = SCNNode(geometry: cylinder(
                radius: max(rodR * 0.92, 0.7),
                length: length))
            stem.position = SCNVector3(
                0, -Float(length / 2), 0)
            pivot.addChildNode(stem)
            let joint = SCNNode(geometry: jointGeo)
            joint.position = SCNVector3(
                0, -Float(length), 0)
            pivot.addChildNode(joint)
            dynamicRoot.addChildNode(pivot)
            keyNodes[key.id] = (pivot, base)
        }

        buildSprings(rodR: rodR)
    }

    /// Two spring hinges under the space bar, same
    /// positions as the 2D fallback: bracket plate,
    /// coil barrel, end rivets, hanging rods.
    private func buildSprings(rodR: CGFloat) {
        guard let space = layout.spaceFrame else {
            return
        }
        let plateGeo = SCNBox(width: 28, height: 13,
                              length: 2.5,
                              chamferRadius: 1.5)
        plateGeo.materials = [plateMat]
        let coilGeo = SCNTorus(ringRadius: 4.2,
                               pipeRadius: 0.85)
        coilGeo.ringSegmentCount = 20
        coilGeo.pipeSegmentCount = 8
        coilGeo.materials = [coilMat]
        let rivetGeo = SCNSphere(radius: 1.6)
        rivetGeo.segmentCount = 12
        rivetGeo.materials = [coilMat]
        let hangerGeo = cylinder(radius: rodR,
                                 length: 22)
        let top = space.maxY - 2
        for fx in [space.midX - space.width * 0.28,
                   space.midX + space.width * 0.28] {
            let plate = SCNNode(geometry: plateGeo)
            plate.position = SCNVector3(
                wx(fx), wy(top + 6.5), -2)
            dynamicRoot.addChildNode(plate)
            for i in 0..<5 {
                let coil = SCNNode(geometry: coilGeo)
                coil.position = SCNVector3(
                    wx(fx - 8 + CGFloat(i) * 4),
                    wy(top + 6.5), 0.5)
                coil.eulerAngles.z = Float.pi / 2
                dynamicRoot.addChildNode(coil)
            }
            for rx in [fx - 11.5, fx + 11.5] {
                let rivet = SCNNode(geometry: rivetGeo)
                rivet.position = SCNVector3(
                    wx(rx), wy(top + 6.5), 0.5)
                dynamicRoot.addChildNode(rivet)
            }
            for hx in [fx - 17, fx + 17] {
                let hanger = SCNNode(
                    geometry: hangerGeo)
                hanger.position = SCNVector3(
                    wx(hx), wy(top + 11), -2)
                dynamicRoot.addChildNode(hanger)
            }
        }
    }

    // MARK: - First-frame memory probe

    func renderer(_ renderer: SCNSceneRenderer,
                  didRenderScene scene: SCNScene,
                  atTime time: TimeInterval) {
        guard !firstFrameLogged else { return }
        firstFrameLogged = true
        PerfLog.recordLifecycle("typewriter3dFirstFrame")
    }
}
