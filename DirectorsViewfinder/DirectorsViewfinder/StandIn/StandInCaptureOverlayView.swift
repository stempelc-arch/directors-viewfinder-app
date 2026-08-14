//
//  StandInCaptureOverlayView.swift
//  DirectorsViewfinder
//
//  Capture-mode renderer for Stand In (hybrid architecture, .capture mode).
//  Used when the virtual lens is WIDER than the AR camera: the normal
//  AVCaptureSession provides the feed (identical to Stand In off — ultra-wide
//  and all), and this transparent SCNView draws the figures on top.
//
//  Tracking: camera position is frozen at the last known ARKit pose;
//  rotation comes from CoreMotion, yaw-aligned to the ARKit world frame at
//  startup. Figures hold position while panning/tilting; walking introduces
//  drift (no positional tracking without ARKit — platform limit, the
//  ultra-wide camera cannot run world tracking).
//
//  The SCNCamera's horizontal FOV mirrors the DISPLAYED feed FOV
//  (manager.captureOverlayHFOVDeg, set by applyZoom), so figures project at
//  the correct size for every lens, automatically tracking zoom changes.
//

import SwiftUI
import SceneKit
import CoreMotion
import simd

struct StandInCaptureOverlayView: UIViewRepresentable {
    @ObservedObject var manager: StandInManager

    func makeCoordinator() -> StandInCaptureCoordinator { StandInCaptureCoordinator(manager: manager) }

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.isOpaque = false
        v.backgroundColor = .clear
        v.layer.isOpaque = false
        v.allowsCameraControl = false
        v.antialiasingMode = .multisampling2X
        v.rendersContinuously = true

        let scene = SCNScene()
        scene.background.contents = UIColor.clear
        v.scene = scene

        let cameraNode = SCNNode()
        let cam = SCNCamera()
        cam.projectionDirection = .horizontal
        cam.fieldOfView = CGFloat(manager.captureOverlayHFOVDeg)
        cam.zNear = 0.01
        cam.zFar = 200
        cameraNode.camera = cam
        scene.rootNode.addChildNode(cameraNode)
        v.pointOfView = cameraNode

        context.coordinator.setup(view: v, cameraNode: cameraNode)
        context.coordinator.startMotion()

        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(StandInCaptureCoordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        v.addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: context.coordinator,
                                         action: #selector(StandInCaptureCoordinator.handlePan(_:)))
        pan.cancelsTouchesInView = false
        v.addGestureRecognizer(pan)

        // Still compositing: render the transparent overlay at the photo's
        // size with matching FOV so it can be drawn straight onto the still.
        manager.overlayRenderProvider = { [weak coordinator = context.coordinator] size in
            coordinator?.renderOverlay(size: size)
        }
        manager.overlayFigureLayersProvider = { [weak coordinator = context.coordinator] size in
            coordinator?.renderFigureLayers(size: size)
        }
        return v
    }

    func updateUIView(_ v: SCNView, context: Context) {
        v.pointOfView?.camera?.fieldOfView = CGFloat(manager.captureOverlayHFOVDeg)
        context.coordinator.syncFromModel()
    }

    static func dismantleUIView(_ v: SCNView, coordinator: StandInCaptureCoordinator) {
        coordinator.tearDown()
    }
}

// MARK: - Coordinator

final class StandInCaptureCoordinator: NSObject {

    let manager: StandInManager
    weak var scnView: SCNView?
    weak var cameraNode: SCNNode?

    private var rendered: [RenderedStandIn] = []
    private var observers: [Any] = []
    private var dragIndex: Int?

    private let motionManager = CMMotionManager()
    private let motionQueue = OperationQueue()

    /// Yaw-only rotation mapping the CoreMotion-derived camera frame into the
    /// ARKit world frame. Computed from the frozen ARKit pose + first motion
    /// sample, so figures placed in ARKit mode stay where they belong.
    private var qAlign: simd_quatf? = nil
    /// Frozen camera position (ARKit world). Origin if ARKit never ran.
    private var frozenPosition = SIMD3<Float>(0, 0, 0)
    private var frozenRotation = simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0))

    // Offscreen renderer for still compositing (lazy — Metal device).
    private lazy var offscreenRenderer: SCNRenderer = {
        let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        return r
    }()

    init(manager: StandInManager) {
        self.manager = manager
        super.init()
        if let t = manager.frozenCameraTransform {
            frozenPosition = SIMD3(t.columns.3.x, t.columns.3.y, t.columns.3.z)
            frozenRotation = simd_quatf(simd_float3x3(
                SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z),
                SIMD3(t.columns.1.x, t.columns.1.y, t.columns.1.z),
                SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z)))
        }
        startObserving()
    }

    deinit {
        motionManager.stopDeviceMotionUpdates()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func setup(view: SCNView, cameraNode: SCNNode) {
        self.scnView = view
        self.cameraNode = cameraNode
        cameraNode.simdPosition = frozenPosition
        cameraNode.simdOrientation = frozenRotation
        syncFromModel()
    }

    func tearDown() {
        motionManager.stopDeviceMotionUpdates()
        if manager.overlayRenderProvider != nil { manager.overlayRenderProvider = nil }
        if manager.overlayFigureLayersProvider != nil { manager.overlayFigureLayersProvider = nil }
    }

    // MARK: - CoreMotion → camera orientation

    /// Device-frame → camera-view-frame correction for the locked landscape
    /// interface. If the horizon appears rolled 180° on device, flip the sign.
    private var interfaceRoll: Float {
        let o = scnView?.window?.windowScene?.interfaceOrientation ?? .landscapeRight
        switch o {
        case .landscapeRight: return -.pi / 2
        case .landscapeLeft:  return  .pi / 2
        case .portraitUpsideDown: return .pi
        default: return 0
        }
    }

    /// CoreMotion attitude (z-up reference) → camera orientation in a y-up,
    /// gravity-aligned world, before yaw alignment.
    private func cameraQuat(from motion: CMDeviceMotion, roll: Float) -> simd_quatf {
        let a = motion.attitude.quaternion
        let qCM = simd_quatf(ix: Float(a.x), iy: Float(a.y), iz: Float(a.z), r: Float(a.w))
        // z-up reference → y-up world
        let zUpToYUp = simd_quatf(angle: -.pi / 2, axis: SIMD3<Float>(1, 0, 0))
        // portrait device frame → landscape camera view frame
        let qRoll = simd_quatf(angle: roll, axis: SIMD3<Float>(0, 0, 1))
        return zUpToYUp * qCM * qRoll
    }

    /// Yaw-only component of a rotation (about world +Y) — used for frame
    /// alignment so any small pitch/roll mismatch never tilts the horizon.
    private func yawOnly(_ q: simd_quatf) -> simd_quatf {
        let v = q.act(SIMD3<Float>(0, 0, -1))
        let yaw = atan2(-v.x, -v.z)
        return simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
    }

    func startMotion() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
        motionQueue.maxConcurrentOperationCount = 1
        let roll = interfaceRoll   // startMotion is called from makeUIView (main thread)

        motionManager.startDeviceMotionUpdates(
            using: .xArbitraryZVertical,
            to: motionQueue
        ) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let qCam = self.cameraQuat(from: motion, roll: roll)

            if self.qAlign == nil {
                // Align the CoreMotion frame's yaw to the ARKit world frame
                // using the frozen ARKit rotation (identity if ARKit never ran).
                let residual = self.frozenRotation * qCam.inverse
                self.qAlign = self.yawOnly(residual)
            }
            guard let qAlign = self.qAlign else { return }
            let qFinal = qAlign * qCam

            DispatchQueue.main.async {
                self.cameraNode?.simdOrientation = qFinal
            }
        }
    }

    // MARK: - Model sync

    func syncFromModel() {
        guard let scene = scnView?.scene else { return }
        let img = manager.effectiveImage
        StandInNodes.sync(model: manager.placedFigures,
                          rendered: &rendered,
                          parent: scene.rootNode,
                          image: img,
                          skipID: dragIndex.flatMap { $0 < rendered.count ? rendered[$0].id : nil })
        StandInNodes.showSelectionRing(rendered: rendered, selectedIndex: manager.selectedIndex)
    }

    // MARK: - Observers

    private func startObserving() {
        observers.append(NotificationCenter.default.addObserver(
            forName: .standInNudge, object: nil, queue: .main) { [weak self] note in
                if let d = note.object as? SIMD3<Float> { self?.nudgeSelected(by: d) }
        })
    }

    // MARK: - Floor placement (ray → known floor plane)

    private var effectiveFloorY: Float {
        manager.floorY ?? (frozenPosition.y - 1.45)
    }

    static func positionOnFloor(rayOrigin orig: SIMD3<Float>,
                                rayDirection dir: SIMD3<Float>,
                                floorY: Float,
                                defaultDistance: Float = 3.0) -> SIMD3<Float> {
        let t: Float
        if dir.y < -0.0001 {
            t = (floorY - orig.y) / dir.y
        } else {
            t = defaultDistance / max(simd_length(dir), 0.0001)
        }
        return SIMD3(orig.x + t * dir.x, floorY, orig.z + t * dir.z)
    }

    static func measuredFloorPoint(rayOrigin orig: SIMD3<Float>,
                                   rayDirection dir: SIMD3<Float>,
                                   distance: Float?,
                                   existingFloorY: Float?) -> SIMD3<Float>? {
        guard let distance, distance > 0.2, distance < 20 else { return nil }
        let length = simd_length(dir)
        guard length > 0.0001 else { return nil }

        let point = orig + simd_normalize(dir) * distance
        let dropFromCamera = orig.y - point.y
        guard dropFromCamera >= 0.45, dropFromCamera <= 2.4 else { return nil }

        if let existingFloorY, abs(point.y - existingFloorY) > 0.35 {
            return nil
        }
        return point
    }

    private func unprojectToFloor(_ screenPt: CGPoint, in view: SCNView) -> SIMD3<Float> {
        let near = view.unprojectPoint(SCNVector3(Float(screenPt.x), Float(screenPt.y), 0))
        let far  = view.unprojectPoint(SCNVector3(Float(screenPt.x), Float(screenPt.y), 1))
        let dir  = SIMD3<Float>(far.x - near.x, far.y - near.y, far.z - near.z)
        let orig = SIMD3<Float>(near.x, near.y, near.z)
        return Self.positionOnFloor(rayOrigin: orig, rayDirection: dir, floorY: effectiveFloorY)
    }

    private func facingYaw(at pos: SIMD3<Float>) -> Float {
        let cp = cameraNode?.simdPosition ?? frozenPosition
        return atan2(cp.x - pos.x, cp.z - pos.z)
    }

    private var isMeasuringDepth = false

    /// Place a figure with its feet on the floor plane. LiDAR is used when the
    /// tap resolves to a plausible floor point; otherwise the current floor
    /// estimate wins so a wall/table depth sample cannot shrink a 72" stand-in.
    private func place(at pt: CGPoint, lidarDistance dist: Float?) {
        guard let scnView else { return }
        let near = scnView.unprojectPoint(SCNVector3(Float(pt.x), Float(pt.y), 0))
        let far  = scnView.unprojectPoint(SCNVector3(Float(pt.x), Float(pt.y), 1))
        let dir  = SIMD3<Float>(far.x - near.x, far.y - near.y, far.z - near.z)
        let orig = SIMD3<Float>(near.x, near.y, near.z)

        let pos: SIMD3<Float>
        if let measured = Self.measuredFloorPoint(rayOrigin: orig,
                                                  rayDirection: dir,
                                                  distance: dist,
                                                  existingFloorY: manager.floorY) {
            manager.floorY = measured.y
            pos = measured
        } else {
            pos = Self.positionOnFloor(rayOrigin: orig, rayDirection: dir, floorY: effectiveFloorY)
        }
        manager.addFigure(at: pos, yaw: facingYaw(at: pos))
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    // MARK: - Tap

    @objc func handleTap(_ g: UITapGestureRecognizer) {
        guard let scnView else { return }
        let pt = g.location(in: scnView)
        let hits = scnView.hitTest(pt, options: [.boundingBoxOnly: true])
        for hit in hits {
            if let idx = rendered.firstIndex(where: { $0.bodyNode === hit.node }) {
                manager.selectedIndex = idx
                StandInNodes.showSelectionRing(rendered: rendered, selectedIndex: idx)
                return
            }
        }
        if manager.isPlacing {
            guard !isMeasuringDepth else { return }
            // Use depth only when it looks like a floor hit; otherwise keep the
            // current floor estimate so non-floor surfaces do not change scale.
            if let depthRequest = manager.depthRequest {
                isMeasuringDepth = true
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                let viewSize = scnView.bounds.size
                depthRequest(pt, viewSize) { [weak self] dist in
                    DispatchQueue.main.async {
                        self?.isMeasuringDepth = false
                        self?.place(at: pt, lidarDistance: dist)
                    }
                }
            } else {
                place(at: pt, lidarDistance: nil)
            }
            return
        }
        manager.selectedIndex = nil
        StandInNodes.showSelectionRing(rendered: rendered, selectedIndex: nil)
    }

    // MARK: - Pan

    @objc func handlePan(_ g: UIPanGestureRecognizer) {
        guard let scnView else { return }
        let pt = g.location(in: scnView)
        switch g.state {
        case .began:
            let hits = scnView.hitTest(pt, options: [.boundingBoxOnly: true])
            if let hit = hits.first,
               let idx = rendered.firstIndex(where: { $0.bodyNode === hit.node }) {
                dragIndex = idx
                manager.selectedIndex = idx
                StandInNodes.showSelectionRing(rendered: rendered, selectedIndex: idx)
            }
        case .changed:
            guard let idx = dragIndex, idx < rendered.count else { return }
            let pos = unprojectToFloor(pt, in: scnView)
            SCNTransaction.begin(); SCNTransaction.animationDuration = 0.04
            rendered[idx].rootNode.position = SCNVector3(pos.x, pos.y, pos.z)
            rendered[idx].rootNode.eulerAngles.y = facingYaw(at: pos)
            SCNTransaction.commit()
        case .ended, .cancelled:
            if let idx = dragIndex, idx < rendered.count {
                let n = rendered[idx].rootNode
                manager.updateFigure(id: rendered[idx].id,
                                     position: SIMD3(n.position.x, n.position.y, n.position.z),
                                     yaw: n.eulerAngles.y)
            }
            dragIndex = nil
        default: break
        }
    }

    // MARK: - Nudge (delta.x = camera-right, delta.z = toward camera)

    func nudgeSelected(by delta: SIMD3<Float>) {
        guard manager.isActive, manager.feedMode == .capture else { return }
        guard let idx = manager.selectedIndex, idx < rendered.count else { return }
        let node = rendered[idx].rootNode

        var right  = SIMD3<Float>(1, 0, 0)
        var toward = SIMD3<Float>(0, 0, 1)
        if let cam = cameraNode {
            let t = cam.simdTransform
            let r = SIMD3<Float>(t.columns.0.x, 0, t.columns.0.z)
            if simd_length(r) > 0.001 { right = simd_normalize(r) }
            let camPos = SIMD3<Float>(t.columns.3.x, 0, t.columns.3.z)
            let figPos = SIMD3<Float>(node.position.x, 0, node.position.z)
            let d = camPos - figPos
            if simd_length(d) > 0.001 { toward = simd_normalize(d) }
        }
        let move   = right * delta.x + toward * delta.z
        let newPos = SIMD3<Float>(node.position.x + move.x,
                                  node.position.y,
                                  node.position.z + move.z)
        let newYaw = facingYaw(at: newPos)

        SCNTransaction.begin(); SCNTransaction.animationDuration = 0.12
        node.position = SCNVector3(newPos.x, newPos.y, newPos.z)
        node.eulerAngles.y = newYaw
        SCNTransaction.commit()
        manager.updateFigure(id: rendered[idx].id, position: newPos, yaw: newYaw)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - Still compositing

    /// Render the transparent figure overlay at an arbitrary pixel size with
    /// the same camera. Horizontal FOV is fixed; vertical FOV adapts to the
    /// target aspect automatically (projectionDirection == .horizontal), so
    /// the photo (taller than the screen) gets the full figure, no clipping.
    /// Selection rings are UI, not content — hidden for the still.
    func renderOverlay(size: CGSize) -> UIImage? {
        guard let scene = scnView?.scene, size.width > 1, size.height > 1 else { return nil }
        offscreenRenderer.scene = scene
        offscreenRenderer.pointOfView = cameraNode
        let ringStates = rendered.map(\.ringNode.isHidden)
        rendered.forEach { $0.ringNode.isHidden = true }
        defer {
            for (i, r) in rendered.enumerated() { r.ringNode.isHidden = ringStates[i] }
        }
        return offscreenRenderer.snapshot(atTime: CACurrentMediaTime(),
                                          with: size,
                                          antialiasingMode: .multisampling2X)
    }

    /// Renders each figure ALONE on a transparent canvas plus its camera-space
    /// z-depth, so still occlusion can mask every figure at its own distance
    /// (a single shared depth mis-masks any multi-figure scene). The figure
    /// plane billboards the camera, so one z-depth represents it well.
    func renderFigureLayers(size: CGSize) -> [StandInOverlayLayer]? {
        guard let scene = scnView?.scene, let cameraNode,
              size.width > 1, size.height > 1, !rendered.isEmpty else { return nil }
        offscreenRenderer.scene = scene
        offscreenRenderer.pointOfView = cameraNode
        let camTransform = cameraNode.simdWorldTransform

        let ringStates = rendered.map(\.ringNode.isHidden)
        let bodyStates = rendered.map(\.rootNode.isHidden)
        rendered.forEach { $0.ringNode.isHidden = true }
        defer {
            for (i, r) in rendered.enumerated() {
                r.rootNode.isHidden = bodyStates[i]
                r.ringNode.isHidden = ringStates[i]
            }
        }

        var layers: [StandInOverlayLayer] = []
        for target in rendered {
            for r in rendered { r.rootNode.isHidden = (r.id != target.id) }
            let img = offscreenRenderer.snapshot(atTime: CACurrentMediaTime(),
                                                 with: size,
                                                 antialiasingMode: .multisampling2X)
            let depthM = StandInDepthOcclusion.cameraSpaceDepth(
                cameraTransform: camTransform,
                worldPoint: target.bodyNode.simdWorldPosition)
            layers.append(StandInOverlayLayer(image: img, virtualDepthM: depthM))
        }
        return layers
    }
}
