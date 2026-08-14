//
//  StandInARView.swift
//  DirectorsViewfinder
//
//  ARKit renderer for Stand In (hybrid architecture, .arkit feed mode).
//  Used when the virtual lens fits inside the AR camera's FOV: ARKit owns
//  the camera, the ARSCNView is the viewfinder feed, and figures are fully
//  world-anchored. For wider lenses QuickViewfinderView switches to
//  .capture mode (StandInCaptureOverlayView) — same figure model, so
//  stand-ins persist across the switch.
//
//  Uses manager.arSession (persistent): re-running the same session without
//  reset preserves the world frame across capture-mode round-trips.
//

import SwiftUI
import SceneKit
import ARKit
import Metal
import simd

struct StandInARView: UIViewRepresentable {
    @ObservedObject var manager: StandInManager

    func makeCoordinator() -> StandInCoordinator { StandInCoordinator(manager: manager) }

    func makeUIView(context: Context) -> ARSCNView {
        let v = ARSCNView()
        v.automaticallyUpdatesLighting = true
        v.antialiasingMode = .multisampling2X
        v.scene = SCNScene()
        v.session = manager.arSession

        context.coordinator.setup(view: v)
        context.coordinator.runSession()

        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(StandInCoordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        v.addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: context.coordinator,
                                         action: #selector(StandInCoordinator.handlePan(_:)))
        pan.cancelsTouchesInView = false
        v.addGestureRecognizer(pan)

        // Snapshot for stills: crop to the digitally-zoomed region so the
        // capture matches what the user framed.
        manager.snapshotProvider = { [weak v, weak manager] in
            guard let v else { return nil }
            let snap = v.snapshot()
            let scale = manager?.arDisplayScale ?? 1.0
            guard scale > 1.01, let cg = snap.cgImage else { return snap }
            let w = CGFloat(cg.width) / scale
            let h = CGFloat(cg.height) / scale
            let rect = CGRect(x: (CGFloat(cg.width) - w) / 2,
                              y: (CGFloat(cg.height) - h) / 2,
                              width: w, height: h).integral
            guard let cropped = cg.cropping(to: rect) else { return snap }
            return UIImage(cgImage: cropped, scale: snap.scale, orientation: snap.imageOrientation)
        }
        return v
    }

    func updateUIView(_ v: ARSCNView, context: Context) {
        context.coordinator.syncFromModel()
    }

    static func dismantleUIView(_ v: ARSCNView, coordinator: StandInCoordinator) {
        coordinator.tearDown()
    }
}

// MARK: - Coordinator

final class StandInCoordinator: NSObject, ARSessionDelegate, ARSCNViewDelegate {

    let manager: StandInManager
    weak var arView: ARSCNView?

    private var rendered: [RenderedStandIn] = []
    private var observers: [Any] = []
    private var dragIndex: Int?
    private var publishedFOV = false
    /// How far the AR configuration has been degraded after session failures
    /// (0 = full). See `ARConfigPlan` — occlusion features outrank 4K video.
    private var configReductionLevel = 0

    // Scope feed
    private let scopeQueue = DispatchQueue(label: "standin.scope.queue", qos: .utility)
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var scopeBuffer: CVPixelBuffer?
    private var lastScopeTime: TimeInterval = 0
    /// True while the scope queue is mid-computation. Used to DROP frames rather
    /// than queue them — otherwise heavy scope math falls behind and ARFrames
    /// pile up, which makes ARKit stall the camera ("retaining N ARFrames").
    private let scopeBusyLock = NSLock()
    private var scopeBusy = false

    init(manager: StandInManager) { self.manager = manager }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    func setup(view: ARSCNView) {
        self.arView = view
        view.session.delegate = self
        view.delegate = self

        // Coaching overlay guides the user to scan the floor.
        let coach = ARCoachingOverlayView()
        coach.session = view.session
        coach.goal = .horizontalPlane
        coach.activatesAutomatically = true
        coach.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(coach)
        NSLayoutConstraint.activate([
            coach.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            coach.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            coach.widthAnchor.constraint(equalTo: view.widthAnchor),
            coach.heightAnchor.constraint(equalTo: view.heightAnchor),
        ])

        startObserving()
        syncFromModel()
    }

    func runSession() {
        let config = Self.makeConfiguration(level: configReductionLevel)
        // Fresh activation: reset. Mode switch within an activation: resume
        // the existing world frame (relocalize) so figure positions stay valid.
        let options: ARSession.RunOptions = manager.needsTrackingReset
            ? [.resetTracking, .removeExistingAnchors] : []
        manager.needsTrackingReset = false
        manager.arSession.run(config, options: options)
    }

    /// Feature set for a degradation level. Apple doesn't publish the full
    /// compatibility matrix between the 4K video format and person
    /// segmentation / scene reconstruction, so an invalid combination is only
    /// discoverable as a session failure at run time. Occlusion is the point
    /// of these features — 4K is dropped FIRST, occlusion last.
    struct ARConfigPlan: Equatable {
        let use4K: Bool
        let personOcclusion: Bool
        let sceneMesh: Bool

        static func plan(level: Int,
                         supports4K: Bool,
                         supportsPersonOcclusion: Bool,
                         supportsMesh: Bool) -> ARConfigPlan {
            ARConfigPlan(use4K: level < 1 && supports4K,
                         personOcclusion: level < 2 && supportsPersonOcclusion,
                         sceneMesh: level < 3 && supportsMesh)
        }
    }

    static func makeConfiguration(level: Int) -> ARWorldTrackingConfiguration {
        let plan = ARConfigPlan.plan(
            level: level,
            supports4K: ARWorldTrackingConfiguration.recommendedVideoFormatFor4KResolution != nil,
            supportsPersonOcclusion: ARWorldTrackingConfiguration
                .supportsFrameSemantics(.personSegmentationWithDepth),
            supportsMesh: ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh))

        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal]
        config.environmentTexturing = .none
        config.isLightEstimationEnabled = true
        // Scene mesh: LiDAR geometry rendered as invisible depth-writers so
        // walls/furniture hide figures behind them.
        if plan.sceneMesh { config.sceneReconstruction = .mesh }
        // Person occlusion: ARSCNView composites people OVER virtual content
        // using the segmentation depth automatically. Works without LiDAR.
        if plan.personOcclusion { config.frameSemantics.insert(.personSegmentationWithDepth) }
        // Highest-quality feed available — digital zoom crops into this.
        if plan.use4K, let fmt = ARWorldTrackingConfiguration.recommendedVideoFormatFor4KResolution {
            config.videoFormat = fmt
        }
        return config
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        // A rejected feature combination fails the WHOLE session (frozen feed),
        // it doesn't degrade gracefully. Retry with a reduced configuration.
        AppLog.standIn.error("[StandIn] AR session failed at config level \(self.configReductionLevel): \(error.localizedDescription)")
        guard configReductionLevel < 3 else { return }
        configReductionLevel += 1
        manager.needsTrackingReset = true
        DispatchQueue.main.async { [weak self] in self?.runSession() }
    }

    func tearDown() {
        arView?.delegate = nil
        arView?.session.pause()
        if manager.snapshotProvider != nil { manager.snapshotProvider = nil }
    }

    // MARK: - Scene mesh occlusion

    func renderer(_ renderer: SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
        guard let meshAnchor = anchor as? ARMeshAnchor else { return nil }
        let node = SCNNode(geometry: Self.occlusionGeometry(from: meshAnchor.geometry))
        node.name = "standin_lidar_occluder"
        node.renderingOrder = -10
        return node
    }

    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        guard let meshAnchor = anchor as? ARMeshAnchor,
              node.name == "standin_lidar_occluder" else { return }
        node.geometry = Self.occlusionGeometry(from: meshAnchor.geometry)
    }

    private static func occlusionGeometry(from mesh: ARMeshGeometry) -> SCNGeometry {
        let vertices = mesh.vertices
        let source = SCNGeometrySource(buffer: vertices.buffer,
                                       vertexFormat: vertices.format,
                                       semantic: .vertex,
                                       vertexCount: vertices.count,
                                       dataOffset: vertices.offset,
                                       dataStride: vertices.stride)

        let faces = mesh.faces
        let bytesPerTriangle = faces.bytesPerIndex * 3
        let indexData = Data(bytes: faces.buffer.contents(),
                             count: faces.count * bytesPerTriangle)
        let element = SCNGeometryElement(data: indexData,
                                         primitiveType: .triangles,
                                         primitiveCount: faces.count,
                                         bytesPerIndex: faces.bytesPerIndex)

        let geometry = SCNGeometry(sources: [source], elements: [element])
        let material = SCNMaterial()
        material.colorBufferWriteMask = []
        material.writesToDepthBuffer = true
        material.readsFromDepthBuffer = false
        material.isDoubleSided = true
        material.lightingModel = .constant
        geometry.materials = [material]
        return geometry
    }

    // MARK: - ARSessionDelegate

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // Keep the cross-renderer camera state fresh: capture mode freezes
        // its camera at the last known ARKit pose.
        manager.frozenCameraTransform = frame.camera.transform

        // Publish the AR camera's true horizontal FOV once (from intrinsics).
        if !publishedFOV {
            publishedFOV = true
            let fx = frame.camera.intrinsics[0][0]
            let w  = Float(frame.camera.imageResolution.width)
            let hfov = Double(2 * atan(w / (2 * fx))) * 180 / .pi
            DispatchQueue.main.async { self.manager.arCameraHFOVDeg = hfov }
        }

        // Throttled scope feed (histogram / waveform / vectorscope stay live).
        guard manager.scopesWanted, manager.scopeSink != nil else { return }
        let mode = manager.activeScope
        guard mode != .off else { return }
        let now = frame.timestamp
        guard now - lastScopeTime > 0.25 else { return }

        // Drop this frame if the previous scope computation is still running.
        // Queuing would let the heavy math fall behind and pile up ARFrames,
        // which makes ARKit stall the camera (the "retaining N ARFrames" freeze).
        scopeBusyLock.lock()
        if scopeBusy { scopeBusyLock.unlock(); return }
        scopeBusy = true
        scopeBusyLock.unlock()
        lastScopeTime = now

        // CRITICAL: copy ARKit's pixel buffer into OUR OWN buffer synchronously,
        // here on the delegate thread, so the ARFrame is released the instant
        // didUpdate returns. Never carry frame.capturedImage onto another queue.
        let didCopy = renderIntoScopeBuffer(from: frame.capturedImage)
        guard didCopy, let dst = scopeBuffer else {
            scopeBusyLock.lock(); scopeBusy = false; scopeBusyLock.unlock()
            return
        }

        // Heavy scope math runs off-thread on our owned buffer (no ARFrame held).
        scopeQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.scopeBusyLock.lock(); self.scopeBusy = false; self.scopeBusyLock.unlock()
            }
            var h = HistogramData.empty
            var w = WaveformData.empty
            var v = VectorscopeData.empty
            switch mode {
            case .off:         return
            case .histogram:   h = HistogramCalculator.compute(fromBGRA: dst)
            case .waveform:    w = WaveformCalculator.compute(fromBGRA: dst)
            case .vectorscope: v = VectorscopeCalculator.compute(fromBGRA: dst)
            }
            DispatchQueue.main.async { [weak self] in
                self?.manager.scopeSink?(h, w, v)
            }
        }
    }

    /// Renders the (ARKit-owned) YCbCr capture into our own small BGRA
    /// `scopeBuffer`. Runs synchronously on the delegate thread so the source
    /// ARFrame can be released immediately. Returns false if it couldn't render.
    private func renderIntoScopeBuffer(from captured: CVPixelBuffer) -> Bool {
        let outW = 480
        let srcW = CVPixelBufferGetWidth(captured)
        let srcH = CVPixelBufferGetHeight(captured)
        guard srcW > 0, srcH > 0 else { return false }
        let outH = max(2, outW * srcH / srcW)

        if scopeBuffer == nil
            || CVPixelBufferGetWidth(scopeBuffer!) != outW
            || CVPixelBufferGetHeight(scopeBuffer!) != outH {
            var buf: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, outW, outH,
                                kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
                                &buf)
            scopeBuffer = buf
        }
        guard let dst = scopeBuffer else { return false }

        let ci = CIImage(cvPixelBuffer: captured)
            .transformed(by: CGAffineTransform(scaleX: CGFloat(outW) / CGFloat(srcW),
                                               y: CGFloat(outH) / CGFloat(srcH)))
        ciContext.render(ci, to: dst)
        return true
    }

    // MARK: - Model sync

    func syncFromModel() {
        guard let scene = arView?.scene else { return }
        let img = manager.effectiveImage
        StandInNodes.sync(model: manager.placedFigures,
                          rendered: &rendered,
                          parent: scene.rootNode,
                          image: img,
                          skipID: dragIndex.flatMap { $0 < rendered.count ? rendered[$0].id : nil })
        StandInNodes.showSelectionRing(rendered: rendered, selectedIndex: manager.selectedIndex)
    }

    // MARK: - Observers

    func startObserving() {
        observers.append(NotificationCenter.default.addObserver(
            forName: .standInNudge, object: nil, queue: .main) { [weak self] note in
                if let d = note.object as? SIMD3<Float> { self?.nudgeSelected(by: d) }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .standInPauseSession, object: nil, queue: .main) { [weak self] _ in
                self?.arView?.session.pause()
        })
    }

    // MARK: - Raycast helpers

    static func isPlausibleFloorY(_ hitY: Float,
                                  cameraY: Float?,
                                  existingFloorY: Float?) -> Bool {
        if let existingFloorY {
            return abs(hitY - existingFloorY) <= 0.35
        }
        guard let cameraY else { return true }
        let dropFromCamera = cameraY - hitY
        return dropFromCamera >= 0.45 && dropFromCamera <= 2.4
    }

    static func choosePlausibleFloorHit(_ hits: [simd_float4x4],
                                        cameraY: Float?,
                                        existingFloorY: Float?) -> simd_float4x4? {
        let plausible = hits.filter {
            isPlausibleFloorY($0.columns.3.y,
                              cameraY: cameraY,
                              existingFloorY: existingFloorY)
        }
        guard !plausible.isEmpty else { return nil }
        if let existingFloorY {
            return plausible.min { a, b in
                abs(a.columns.3.y - existingFloorY) < abs(b.columns.3.y - existingFloorY)
            }
        }
        return plausible.min { a, b in a.columns.3.y < b.columns.3.y }
    }

    /// Raycast a screen point to the floor. Prefers real detected planes,
    /// falls back to ARKit's estimated plane. Raised horizontal planes like
    /// tables are ignored so a 72" stand-in is not scaled from the wrong base.
    private func raycastFloor(_ pt: CGPoint) -> simd_float4x4? {
        guard let arView else { return nil }
        let cameraY = arView.session.currentFrame?.camera.transform.columns.3.y
        if let q = arView.raycastQuery(from: pt, allowing: .existingPlaneGeometry, alignment: .horizontal),
           let hit = Self.choosePlausibleFloorHit(arView.session.raycast(q).map(\.worldTransform),
                                                  cameraY: cameraY,
                                                  existingFloorY: manager.floorY) {
            return hit
        }
        if let q = arView.raycastQuery(from: pt, allowing: .estimatedPlane, alignment: .horizontal),
           let hit = Self.choosePlausibleFloorHit(arView.session.raycast(q).map(\.worldTransform),
                                                  cameraY: cameraY,
                                                  existingFloorY: manager.floorY) {
            return hit
        }
        return nil
    }

    /// Yaw that makes a figure at `pos` face the current camera.
    private func facingYaw(at pos: SIMD3<Float>) -> Float {
        guard let cam = arView?.session.currentFrame?.camera else { return 0 }
        let cp = cam.transform.columns.3
        return atan2(cp.x - pos.x, cp.z - pos.z)
    }

    // MARK: - Tap

    @objc func handleTap(_ g: UITapGestureRecognizer) {
        guard let arView else { return }
        let pt = g.location(in: arView)
        let hits = arView.hitTest(pt, options: [.boundingBoxOnly: true])
        for hit in hits {
            if let idx = rendered.firstIndex(where: { $0.bodyNode === hit.node }) {
                manager.selectedIndex = idx
                StandInNodes.showSelectionRing(rendered: rendered, selectedIndex: idx)
                return
            }
        }
        if manager.isPlacing {
            if let transform = raycastFloor(pt) {
                let pos = SIMD3<Float>(transform.columns.3.x,
                                       transform.columns.3.y,
                                       transform.columns.3.z)
                manager.floorY = pos.y
                manager.addFigure(at: pos, yaw: facingYaw(at: pos))
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            } else {
                // No floor found yet — tell the user to keep scanning.
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
            return
        }
        manager.selectedIndex = nil
        StandInNodes.showSelectionRing(rendered: rendered, selectedIndex: nil)
    }

    // MARK: - Pan

    @objc func handlePan(_ g: UIPanGestureRecognizer) {
        guard let arView else { return }
        let pt = g.location(in: arView)
        switch g.state {
        case .began:
            let hits = arView.hitTest(pt, options: [.boundingBoxOnly: true])
            if let hit = hits.first,
               let idx = rendered.firstIndex(where: { $0.bodyNode === hit.node }) {
                dragIndex = idx
                manager.selectedIndex = idx
                StandInNodes.showSelectionRing(rendered: rendered, selectedIndex: idx)
            }
        case .changed:
            guard let idx = dragIndex, idx < rendered.count,
                  let transform = raycastFloor(pt) else { return }
            let pos = SIMD3<Float>(transform.columns.3.x,
                                   transform.columns.3.y,
                                   transform.columns.3.z)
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
        guard manager.isActive, manager.feedMode == .arkit else { return }
        guard let idx = manager.selectedIndex, idx < rendered.count else { return }
        let node = rendered[idx].rootNode

        var right  = SIMD3<Float>(1, 0, 0)
        var toward = SIMD3<Float>(0, 0, 1)
        if let cam = arView?.session.currentFrame?.camera {
            let t = cam.transform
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
}
