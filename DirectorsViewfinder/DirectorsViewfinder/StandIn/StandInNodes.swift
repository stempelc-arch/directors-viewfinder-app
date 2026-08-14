//
//  StandInNodes.swift
//  DirectorsViewfinder
//
//  Shared SceneKit node construction + model→node reconciliation used by
//  both Stand In renderers (ARKit mode and capture-overlay mode), so figures
//  look and behave identically regardless of which renderer is active.
//

import SceneKit
import UIKit
import simd

/// A figure's live SceneKit representation, keyed to its model id.
struct RenderedStandIn {
    let id: UUID
    let rootNode: SCNNode
    let bodyNode: SCNNode
    let ringNode: SCNNode
}

enum StandInNodes {

    struct FigureSize {
        let planeHeightM: Float
        let planeWidthM: Float
        let visibleWidthM: Float
        let bottomPaddingM: Float
    }

    private static let alphaBoundsCache = NSCache<NSString, NSValue>()

    // MARK: - Construction

    static func makeFigure(_ model: PlacedStandIn,
                           image: UIImage) -> RenderedStandIn {
        let root = SCNNode()
        root.position = SCNVector3(model.position.x, model.position.y, model.position.z)
        root.eulerAngles.y = model.yaw

        let size = figureSize(for: model, image: image)
        let geo = SCNPlane(width: CGFloat(size.planeWidthM), height: CGFloat(size.planeHeightM))
        applyBodyMaterial(to: geo, image: image)
        let body = SCNNode(geometry: geo)
        body.position = SCNVector3(0, size.planeHeightM / 2 - size.bottomPaddingM, 0)
        body.name = "standin_body"
        root.addChildNode(body)

        let ring = makeRing(radius: size.visibleWidthM * 0.50)
        ring.isHidden = true
        root.addChildNode(ring)

        return RenderedStandIn(id: model.id, rootNode: root, bodyNode: body, ringNode: ring)
    }

    static func figureSize(for model: PlacedStandIn, image: UIImage) -> FigureSize {
        let visibleHeightM = Float(model.heightCM / 100)
        guard image.size.height > 0 else {
            return FigureSize(planeHeightM: visibleHeightM,
                              planeWidthM: visibleHeightM * 0.5,
                              visibleWidthM: visibleHeightM * 0.5,
                              bottomPaddingM: 0)
        }

        let bounds = alphaBoundsRatio(for: image)
        let visibleHeightRatio = max(Float(bounds.height), 0.001)
        let planeHeightM = visibleHeightM / visibleHeightRatio
        let planeWidthM = planeHeightM * Float(image.size.width / image.size.height)
        return FigureSize(planeHeightM: planeHeightM,
                          planeWidthM: planeWidthM,
                          visibleWidthM: planeWidthM * Float(bounds.width),
                          bottomPaddingM: planeHeightM * Float(1 - bounds.maxY))
    }

    /// Returns the non-transparent content bounds normalized to image size. This
    /// makes the physical stand-in height refer to the visible person, not any
    /// transparent padding in the PNG canvas.
    static func alphaBoundsRatio(for image: UIImage) -> CGRect {
        guard let cg = image.cgImage else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let key = "\(Unmanaged.passUnretained(cg).toOpaque())|\(cg.width)x\(cg.height)" as NSString
        if let cached = alphaBoundsCache.object(forKey: key)?.cgRectValue { return cached }

        let width = cg.width
        let height = cg.height
        guard width > 0, height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &pixels,
                                  width: width,
                                  height: height,
                                  bitsPerComponent: 8,
                                  bytesPerRow: width * 4,
                                  space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for y in 0..<height {
            for x in 0..<width {
                let alpha = pixels[(y * width + x) * 4 + 3]
                guard alpha > 8 else { continue }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }

        let rect: CGRect
        if maxX >= minX, maxY >= minY {
            rect = CGRect(x: CGFloat(minX) / CGFloat(width),
                          y: CGFloat(minY) / CGFloat(height),
                          width: CGFloat(maxX - minX + 1) / CGFloat(width),
                          height: CGFloat(maxY - minY + 1) / CGFloat(height))
        } else {
            rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        alphaBoundsCache.setObject(NSValue(cgRect: rect), forKey: key)
        return rect
    }

    static func applyBodyMaterial(to geo: SCNPlane, image: UIImage) {
        let mat = geo.firstMaterial!
        mat.diffuse.contents = image
        // The 4096px silhouette textures need trilinear minification — the
        // default .nearest mipFilter shimmers when a distant figure shrinks
        // the texture by several octaves.
        mat.diffuse.mipFilter = .linear
        mat.diffuse.magnificationFilter = .linear
        mat.isDoubleSided = true
        mat.lightingModel = .constant
        mat.blendMode = .alpha
        mat.readsFromDepthBuffer = true
        mat.writesToDepthBuffer = false
    }

    static func makeRing(radius: Float) -> SCNNode {
        let tube = SCNTube(innerRadius: CGFloat(radius * 0.85),
                           outerRadius: CGFloat(radius), height: 0.005)
        tube.firstMaterial?.diffuse.contents = UIColor(red: 1, green: 0.62, blue: 0.1, alpha: 0.9)
        tube.firstMaterial?.lightingModel = .constant
        let n = SCNNode(geometry: tube)
        n.position = SCNVector3(0, 0.003, 0)
        return n
    }

    // MARK: - Reconciliation

    /// Sync rendered nodes to the shared model: add missing, remove stale,
    /// move existing. Does NOT touch nodes currently being dragged (skipID).
    static func sync(model: [PlacedStandIn],
                     rendered: inout [RenderedStandIn],
                     parent: SCNNode,
                     image: UIImage,
                     skipID: UUID? = nil) {
        // Remove nodes whose model entry is gone
        let modelIDs = Set(model.map(\.id))
        for r in rendered where !modelIDs.contains(r.id) {
            r.rootNode.removeFromParentNode()
        }
        rendered.removeAll { !modelIDs.contains($0.id) }

        // Add or update
        for m in model {
            if let r = rendered.first(where: { $0.id == m.id }) {
                refreshAppearance(rendered: r, model: m, image: image)
                if m.id != skipID {
                    r.rootNode.position = SCNVector3(m.position.x, m.position.y, m.position.z)
                    r.rootNode.eulerAngles.y = m.yaw
                }
            } else {
                let r = makeFigure(m, image: image)
                parent.addChildNode(r.rootNode)
                rendered.append(r)
            }
        }

        // Keep rendered array in model order so index-based selection matches
        rendered.sort { a, b in
            (model.firstIndex { $0.id == a.id } ?? 0) < (model.firstIndex { $0.id == b.id } ?? 0)
        }
    }

    /// Apply height/width/image changes to a rendered figure.
    static func refreshAppearance(rendered r: RenderedStandIn,
                                  model: PlacedStandIn,
                                  image: UIImage) {
        let size = figureSize(for: model, image: image)
        guard let geo = r.bodyNode.geometry as? SCNPlane else { return }
        geo.width = CGFloat(size.planeWidthM); geo.height = CGFloat(size.planeHeightM)
        applyBodyMaterial(to: geo, image: image)
        r.bodyNode.position = SCNVector3(0, size.planeHeightM / 2 - size.bottomPaddingM, 0)
        if let tube = r.ringNode.geometry as? SCNTube {
            tube.innerRadius = CGFloat(size.visibleWidthM * 0.425)
            tube.outerRadius = CGFloat(size.visibleWidthM * 0.50)
        }
    }

    static func showSelectionRing(rendered: [RenderedStandIn], selectedIndex: Int?) {
        for (i, r) in rendered.enumerated() { r.ringNode.isHidden = (i != selectedIndex) }
    }
}
