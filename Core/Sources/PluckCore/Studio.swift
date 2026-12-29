#if os(macOS)
import AppKit
import SceneKit

/// Takes pictures of a model on the Mac, so Claude can compare its work with the photo.
public enum Studio {
    public static func scene(_ model: Model) -> SCNScene {
        let scene = SCNScene(), root = SCNNode()
        for piece in Mesher.build(model) {
            let m = piece.mesh
            let g = SCNGeometry(
                sources: [SCNGeometrySource(vertices: m.positions.map { SCNVector3($0) }), SCNGeometrySource(normals: m.normals.map { SCNVector3($0) }),
                          SCNGeometrySource(textureCoordinates: m.uvs.map { CGPoint(x: CGFloat($0.x / Patterns.metres), y: CGFloat($0.y / Patterns.metres)) })],
                elements: [SCNGeometryElement(indices: m.indices, primitiveType: .triangles)])
            let spec = model.materials[piece.material] ?? .init(color: "#999999")
            let mat = SCNMaterial()
            mat.lightingModel = .physicallyBased
            let (r, gr, b) = Patterns.rgb(spec.color)
            mat.diffuse.contents = Patterns.image(spec) ?? NSColor(srgbRed: r, green: gr, blue: b, alpha: 1)
            mat.diffuse.wrapS = .repeat; mat.diffuse.wrapT = .repeat
            mat.roughness.contents = NSNumber(value: spec.roughness ?? 0.6)
            mat.metalness.contents = NSNumber(value: spec.metallic ?? 0)
            g.materials = [mat]
            let n = SCNNode(geometry: g)
            n.name = piece.name
            root.addChildNode(n)
        }
        scene.rootNode.addChildNode(root)
        return scene
    }

    /// `yaw` 0 looks at the front, positive moves the camera to the viewer's right. Degrees.
    public static func picture(_ model: Model, yaw: Float, pitch: Float, side: Int = 768, clear: Bool = false) -> CGImage? {
        guard let box = Mesher.bounds(Mesher.build(model)) else { return nil }
        let scene = scene(model), middle = (box.low + box.high) / 2, reach = simd_length(box.high - box.low) / 2
        scene.background.contents = clear ? NSColor.clear : NSColor(white: 0.93, alpha: 1)
        scene.lightingEnvironment.contents = sky()
        scene.lightingEnvironment.intensity = 1.1
        let y = yaw * .pi / 180, p = pitch * .pi / 180
        let eye = SCNNode()
        eye.camera = SCNCamera()
        eye.camera!.fieldOfView = 28
        eye.camera!.zNear = 0.01
        eye.simdPosition = middle + SIMD3(sin(y) * cos(p), sin(p), cos(y) * cos(p)) * reach / sin(14 * .pi / 180) * 1.02
        eye.simdLook(at: middle)
        scene.rootNode.addChildNode(eye)
        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light!.type = .directional
        sun.light!.intensity = 550
        sun.light!.castsShadow = true
        sun.light!.shadowRadius = 8
        sun.light!.shadowColor = NSColor(white: 0, alpha: 0.35)
        sun.simdPosition = middle + SIMD3(-1, 2, 1.4) * reach
        sun.simdLook(at: middle)
        scene.rootNode.addChildNode(sun)
        let r = SCNRenderer(device: MTLCreateSystemDefaultDevice())
        r.scene = scene
        r.pointOfView = eye
        return r.snapshot(atTime: 0, with: CGSize(width: side, height: side), antialiasingMode: .multisampling4X)
            .cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// A soft studio: bright overhead, darker floor.
    private static func sky() -> CGImage {
        let c = CGContext(data: nil, width: 256, height: 128, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let g = CGGradient(colorsSpace: c.colorSpace, colors: [CGColor(gray: 0.35, alpha: 1), CGColor(gray: 0.62, alpha: 1), CGColor(gray: 1, alpha: 1)] as CFArray, locations: [0, 0.5, 1])!
        c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: 128), options: [])
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.fill(CGRect(x: 40, y: 66, width: 50, height: 34)); c.fill(CGRect(x: 160, y: 66, width: 34, height: 40))
        return c.makeImage()!
    }

    /// The photo beside our matching view, with two more angles underneath.
    public static func sheet(photo: CGImage, model: Model, side: Int = 640) -> CGImage? {
        let cam = model.camera ?? .init(yaw: 30, pitch: 15)
        let views = [picture(model, yaw: cam.yaw, pitch: cam.pitch, side: side), picture(model, yaw: cam.yaw + 90, pitch: 10, side: side),
                     picture(model, yaw: cam.yaw + 200, pitch: 35, side: side)]
        guard let c = CGContext(data: nil, width: side * 2, height: side * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: side * 2, height: side * 2))
        let k = CGFloat(side) / CGFloat(max(photo.width, photo.height)), w = CGFloat(photo.width) * k, h = CGFloat(photo.height) * k, s = CGFloat(side)
        c.draw(photo, in: CGRect(x: (s - w) / 2, y: s + (s - h) / 2, width: w, height: h))
        for (v, at) in zip(views, [CGPoint(x: s, y: s), CGPoint(x: 0, y: 0), CGPoint(x: s, y: 0)]) {
            if let v { c.draw(v, in: CGRect(origin: at, size: CGSize(width: s, height: s))) }
        }
        return c.makeImage()
    }

    public static func save(_ image: CGImage, to url: URL) throws {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }
}
#endif
