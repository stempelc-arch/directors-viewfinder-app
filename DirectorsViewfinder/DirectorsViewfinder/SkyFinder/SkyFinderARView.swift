//
//  SkyFinderARView.swift
//  DirectorsViewfinder
//
//  ARKit + SceneKit overlay showing the sun or moon at its correct position
//  in the sky for a given date/time and location.
//
//  Uses .gravityAndHeading world alignment so SceneKit's +Z axis points north,
//  +Y is up. Azimuth/altitude convert directly to a unit sphere position.
//
//  • Body above horizon → glowing sphere at correct sky position + arc path
//  • Body below horizon → direction arrow on the horizon plane
//

import SwiftUI
import ARKit
import SceneKit
import Combine

// MARK: - SwiftUI wrapper

struct SkyFinderARView: UIViewRepresentable {
    @ObservedObject var manager: SkyFinderManager
    /// If false the camera feed is suppressed (pure SceneKit sky). Always true for this feature.
    var showCamera: Bool = true

    func makeCoordinator() -> SkyARCoordinator { SkyARCoordinator(manager: manager) }

    func makeUIView(context: Context) -> ARSCNView {
        let v = ARSCNView()
        v.delegate = context.coordinator
        v.autoenablesDefaultLighting = false
        v.automaticallyUpdatesLighting = false
        v.scene = SCNScene()
        v.scene.background.contents = UIColor.clear

        let cfg = ARWorldTrackingConfiguration()
        cfg.worldAlignment = .gravityAndHeading  // +Z = north, +Y = up
        cfg.environmentTexturing = .none
        v.session.run(cfg, options: [.resetTracking])

        context.coordinator.arView = v
        context.coordinator.buildScene()
        return v
    }

    func updateUIView(_ v: ARSCNView, context: Context) {
        context.coordinator.updatePositions()
    }
}

// MARK: - Coordinator

final class SkyARCoordinator: NSObject, ARSCNViewDelegate {

    let manager: SkyFinderManager
    weak var arView: ARSCNView?

    // Scene nodes
    private var bodyNode:   SCNNode?   // the orb
    private var glowNode:   SCNNode?   // larger soft glow behind orb
    private var arcNodes:   [SCNNode] = []
    private var arrowNode:  SCNNode?   // horizon arrow for below-horizon
    private var labelNode:  SCNNode?   // floating text label

    private var cancellable: AnyCancellable?

    init(manager: SkyFinderManager) {
        self.manager = manager
        super.init()
        // Observe data changes
        cancellable = manager.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.updatePositions() }
        }
    }

    // MARK: - Build initial scene

    func buildScene() {
        guard let arView else { return }

        // ── Body orb ──────────────────────────────────────────────────
        let orbR: CGFloat = 0.12
        let orb = SCNSphere(radius: orbR)
        orb.firstMaterial?.lightingModel = .constant
        orb.firstMaterial?.diffuse.contents = UIColor(manager.body.color)
        orb.firstMaterial?.emission.contents = UIColor(manager.body.color)

        let body = SCNNode(geometry: orb)
        body.name = "body"
        arView.scene.rootNode.addChildNode(body)
        bodyNode = body

        // ── Glow halo ─────────────────────────────────────────────────
        let glow = SCNSphere(radius: orbR * 1.8)
        glow.firstMaterial?.lightingModel = .constant
        glow.firstMaterial?.diffuse.contents = UIColor(manager.body.color).withAlphaComponent(0.25)
        glow.firstMaterial?.isDoubleSided = true
        glow.firstMaterial?.writesToDepthBuffer = false
        let glowN = SCNNode(geometry: glow)
        glowN.name = "glow"
        body.addChildNode(glowN)
        glowNode = glowN

        // ── Horizon direction arrow (below-horizon mode) ───────────────
        arrowNode = makeArrowNode()
        arView.scene.rootNode.addChildNode(arrowNode!)

        // ── Arc path (24 hourly positions) ────────────────────────────
        buildArc()

        // Initial position
        updatePositions()
    }

    // MARK: - Update positions

    func updatePositions() {
        let az  = manager.currentAzimuth
        let alt = manager.currentAltitude
        let above = manager.isAboveHorizon
        let bodyColor = UIColor(manager.body.color)

        // Convert azimuth/altitude to SceneKit world position on a unit sphere of radius 8m
        let pos = skyPosition(azimuth: az, altitude: alt, radius: 8)

        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.4

        if above {
            bodyNode?.position  = pos
            bodyNode?.isHidden  = false
            arrowNode?.isHidden = true

            // Update orb colour in case body switched
            (bodyNode?.geometry as? SCNSphere)?.firstMaterial?.diffuse.contents  = bodyColor
            (bodyNode?.geometry as? SCNSphere)?.firstMaterial?.emission.contents = bodyColor
            (glowNode?.geometry as? SCNSphere)?.firstMaterial?.diffuse.contents  = bodyColor.withAlphaComponent(0.25)

        } else {
            bodyNode?.isHidden  = true
            // Arrow points toward body on the horizon ring
            arrowNode?.isHidden = false
            _ = Float(az - 90) * .pi / 180   // az_r: reserved for future SceneKit Y rotation use
            arrowNode?.eulerAngles.y = -Float(az) * .pi / 180

            // Update arrow colour
            arrowNode?.childNodes.forEach { n in
                n.geometry?.firstMaterial?.diffuse.contents = bodyColor
            }
        }

        SCNTransaction.commit()

        // Rebuild arc for the new body/date
        buildArc()
    }

    // MARK: - Sky arc

    private func buildArc() {
        guard let arView else { return }
        arcNodes.forEach { $0.removeFromParentNode() }
        arcNodes.removeAll()

        let calendar = Calendar.current
        let baseDate = manager.targetDate
        let color = UIColor(manager.body.color).withAlphaComponent(0.35)

        // Plot 48 points across the day (every 30 min)
        var positions: [SCNVector3] = []
        for step in 0..<48 {
            let t = calendar.date(byAdding: .minute, value: step * 30 - 12*60, to: baseDate) ?? baseDate
            let pos: (azimuth: Double, altitude: Double)
            switch manager.body {
            case .sun:  pos = SolarCalculator.sunPosition(latitude: manager.latitude, longitude: manager.longitude, date: t)
            case .moon: pos = MoonCalculator.moonPosition(lat: manager.latitude, lon: manager.longitude, date: t)
            }
            // Only include above-horizon points for the arc
            if pos.altitude > 0 {
                positions.append(skyPosition(azimuth: pos.azimuth, altitude: pos.altitude, radius: 8))
            }
        }

        guard positions.count > 1 else { return }

        // Draw line segments
        for i in 0..<(positions.count - 1) {
            let seg = cylinderBetween(positions[i], positions[i+1], color: color, radius: 0.005)
            arView.scene.rootNode.addChildNode(seg)
            arcNodes.append(seg)
        }
    }

    // MARK: - Arrow node (below-horizon indicator)

    private func makeArrowNode() -> SCNNode {
        let root = SCNNode()
        root.isHidden = true

        // Shaft
        let shaft = SCNBox(width: 0.04, height: 0.008, length: 0.25, chamferRadius: 0)
        shaft.firstMaterial?.diffuse.contents = UIColor.yellow
        shaft.firstMaterial?.lightingModel = .constant
        let shaftN = SCNNode(geometry: shaft)
        shaftN.position = SCNVector3(0, 0, -1.5)

        // Arrowhead (pyramid)
        let head = SCNPyramid(width: 0.06, height: 0.10, length: 0.06)
        head.firstMaterial?.diffuse.contents = UIColor.yellow
        head.firstMaterial?.lightingModel = .constant
        let headN = SCNNode(geometry: head)
        headN.position = SCNVector3(0, 0, -1.63)
        headN.eulerAngles.x = .pi / 2

        // Text label below arrow
        let text = SCNText(string: "↑ \(manager.body.rawValue)", extrusionDepth: 0.005)
        text.font = UIFont.systemFont(ofSize: 0.08, weight: .bold)
        text.firstMaterial?.diffuse.contents = UIColor.white
        text.firstMaterial?.lightingModel = .constant
        let textN = SCNNode(geometry: text)
        textN.scale = SCNVector3(1, 1, 1)
        textN.position = SCNVector3(-0.12, -0.06, -1.4)

        let bb = SCNBillboardConstraint(); bb.freeAxes = [.Y]
        textN.constraints = [bb]

        root.addChildNode(shaftN)
        root.addChildNode(headN)
        root.addChildNode(textN)
        return root
    }

    // MARK: - Helpers

    /// Convert azimuth (°, 0=N) + altitude (°) to SceneKit position on a sphere of given radius.
    /// SceneKit with gravityAndHeading: +X=East, -Z=North, +Y=Up.
    private func skyPosition(azimuth: Double, altitude: Double, radius: Float) -> SCNVector3 {
        let az_r  = Float(azimuth)  * .pi / 180
        let alt_r = Float(altitude) * .pi / 180

        let cosAlt = cos(alt_r)
        let x =  radius * cosAlt * sin(az_r)   // East component
        let y =  radius * sin(alt_r)            // Up component
        let z = -radius * cosAlt * cos(az_r)   // North component (-Z = N)
        return SCNVector3(x, y, z)
    }

    private func cylinderBetween(_ a: SCNVector3, _ b: SCNVector3, color: UIColor, radius: CGFloat) -> SCNNode {
        let dx = b.x - a.x, dy = b.y - a.y, dz = b.z - a.z
        let dist = sqrt(dx*dx + dy*dy + dz*dz)
        let cyl = SCNCylinder(radius: radius, height: CGFloat(dist))
        cyl.firstMaterial?.diffuse.contents = color
        cyl.firstMaterial?.lightingModel = .constant
        let node = SCNNode(geometry: cyl)
        node.position = SCNVector3((a.x+b.x)/2, (a.y+b.y)/2, (a.z+b.z)/2)
        let dir = SCNVector3(dx/dist, dy/dist, dz/dist)
        node.orientation = SCNQuaternion(lookingAlong: dir)
        return node
    }
}

// MARK: - SCNQuaternion helper

extension SCNQuaternion {
    /// Returns quaternion rotating +Y axis to align with `dir`.
    init(lookingAlong dir: SCNVector3) {
        let up = SCNVector3(0, 1, 0)
        let dot = up.x*dir.x + up.y*dir.y + up.z*dir.z
        if abs(dot - 1) < 1e-6 { self = SCNQuaternion(0,0,0,1); return }
        if abs(dot + 1) < 1e-6 { self = SCNQuaternion(1,0,0,0); return }
        let cross = SCNVector3(up.y*dir.z - up.z*dir.y,
                               up.z*dir.x - up.x*dir.z,
                               up.x*dir.y - up.y*dir.x)
        let len = sqrt(cross.x*cross.x + cross.y*cross.y + cross.z*cross.z)
        let angle = acos(max(-1, min(1, dot)))
        self = SCNQuaternion(cross.x/len * sin(angle/2),
                             cross.y/len * sin(angle/2),
                             cross.z/len * sin(angle/2),
                             cos(angle/2))
    }
}
