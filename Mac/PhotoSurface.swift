import MetalKit
import SwiftUI

/// Draws the photo with the pull and splash effects. The shader is compiled at launch, so building
/// the app doesn't need Xcode's separate Metal download.
struct PhotoSurface: NSViewRepresentable {
    let model: Board

    func makeCoordinator() -> Painter { Painter(model: model) }
    func makeNSView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: context.coordinator.device)
        v.colorPixelFormat = .bgra8Unorm
        v.preferredFramesPerSecond = 120
        v.delegate = context.coordinator
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--frames"), args.count > i + 1 {
            context.coordinator.saveFrames(to: URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        #endif
        return v
    }
    func updateNSView(_ v: MTKView, context: Context) { context.coordinator.photo = model.photo }

    @MainActor final class Painter: NSObject, MTKViewDelegate {
        let device = MTLCreateSystemDefaultDevice()
        private let model: Board
        private var queue: MTLCommandQueue?
        private var pipeline: MTLRenderPipelineState?
        private var texture: MTLTexture?
        private var loaded: NSImage?
        var photo: NSImage?

        struct Values { var point: SIMD2<Float>; var aspect: Float; var out: Float; var ring: Float; var time: Float }

        init(model: Board) {
            self.model = model
            super.init()
            guard let device else { model.problem = "This Mac has no usable graphics device."; return }
            queue = device.makeCommandQueue()
            do {
                let library = try device.makeLibrary(source: Self.shader, options: nil)
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: "corner")
                d.fragmentFunction = library.makeFunction(name: "pluck")
                d.colorAttachments[0].pixelFormat = .bgra8Unorm
                pipeline = try device.makeRenderPipelineState(descriptor: d)
            } catch { model.problem = "The photo effect failed to load: \(error.localizedDescription)" }
        }

        #if DEBUG
        /// Saves the pull and splash as pictures, so the effects can be checked without a phone.
        func saveFrames(to folder: URL) {
            guard let device, let pipeline, let queue,
                  let cg = SamplePhoto.make().cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let photo = try? MTKTextureLoader(device: device).newTexture(cgImage: cg, options: [.SRGB: false]) else { return }
            let looks: [(String, Float, Float)] = [("0", 0, -1), ("1", 0.25, -1), ("2", 0.5, -1), ("3", 0.75, -1), ("4", 1, -1),
                                                  ("5", 0.5, 0.08), ("6", 0, 0.2), ("7", 0, 0.4), ("8", 0, 0.7), ("9", 0, 1.2)]
            for (name, out, ring) in looks {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 640, height: 400, mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]
                let pass = MTLRenderPassDescriptor()
                guard let target = device.makeTexture(descriptor: d), let buffer = queue.makeCommandBuffer() else { return }
                pass.colorAttachments[0].texture = target
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                guard let e = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
                var values = Values(point: SIMD2(0.35, 0.4), aspect: 1.6, out: out, ring: ring, time: 1)
                e.setRenderPipelineState(pipeline)
                e.setFragmentTexture(photo, index: 0)
                e.setFragmentBytes(&values, length: MemoryLayout<Values>.stride, index: 0)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                e.endEncoding()
                buffer.commit()
                buffer.waitUntilCompleted()
                guard let ci = CIImage(mtlTexture: target, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!]) else { return }
                let upright = ci.transformed(by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -400))
                try? CIContext().writePNGRepresentation(of: upright, to: folder.appending(path: "fx\(name).png"),
                                                        format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            }
        }
        #endif

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            if photo !== loaded, let device, let cg = photo?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                loaded = photo
                texture = try? MTKTextureLoader(device: device).newTexture(cgImage: cg, options: [.SRGB: false, .generateMipmaps: true])
                if texture == nil { model.problem = "Couldn't show that photo." }
            }
            guard let pipeline, let texture, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let buffer = queue?.makeCommandBuffer(), let e = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            let now = Date.now
            let ring = model.splashAt.map { Float(now.timeIntervalSince($0)) } ?? -1
            var values = Values(point: model.point, aspect: Float(view.drawableSize.width / max(view.drawableSize.height, 1)),
                                out: model.out(at: now), ring: ring > 2.5 ? -1 : ring,
                                time: Float(now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000)))
            e.setRenderPipelineState(pipeline)
            e.setFragmentTexture(texture, index: 0)
            e.setFragmentBytes(&values, length: MemoryLayout<Values>.stride, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            e.endEncoding()
            buffer.present(drawable)
            buffer.commit()
        }

        /// `out` 0: photo on screen, 1: gone, leaving a glowing hole. `point` is where it was pinched
        /// or hit. `ring` is seconds since a hit, negative for none.
        private static let shader = """
        #include <metal_stdlib>
        using namespace metal;
        struct Values { float2 point; float aspect; float out; float ring; float time; };
        struct V { float4 position [[position]]; float2 uv; };
        vertex V corner(uint i [[vertex_id]]) {
            float2 p = float2(i & 1, i >> 1);
            return { float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1), p };
        }
        fragment float4 pluck(V in [[stage_in]], texture2d<float> image [[texture(0)]], constant Values& a [[buffer(0)]]) {
            constexpr sampler s(filter::linear, mip_filter::linear);
            float2 uv = in.uv, k = float2(a.aspect, 1);
            float2 away = (uv - a.point) * k;
            float d = length(away);

            // Splash: a fading ring runs outward and bends the picture.
            float2 bend = 0;
            float shine = 0;
            if (a.ring >= 0) {
                float front = a.ring * 1.15, gap = (d - front) * 6;
                float wave = sin((d - front) * 38) * exp(-gap * gap) * exp(-a.ring * 2.6);
                bend = (d > 1e-4 ? away / d : float2(0)) * wave * 0.035 / k;
                shine = max(wave, 0.0) * 0.55 + exp(-d * 9) * exp(-a.ring * 7);
            }

            // Pull: everything is dragged into the pinched spot. The far edges go first, like cloth
            // through a ring.
            float shrink = smoothstep(0.0, 1.0, a.out);
            float2 from = a.point + (uv + bend - a.point) / max(pow(1 - shrink, 1 + d * 1.4), 0.0005);
            bool inside = all(from >= 0) && all(from <= 1) && shrink < 0.995;
            float3 photo = image.sample(s, from).rgb * (1 + a.out * 0.6);

            // The hole left behind: dark, with a breathing edge.
            float2 edge = min(uv, 1 - uv) * k;
            float rim = min(edge.x, edge.y);
            float breathe = 0.75 + 0.25 * sin(a.time * 2.2 + (uv.x + uv.y) * 5);
            float3 cyan = float3(0.25, 0.85, 1.0);
            float3 hole = cyan * (exp(-rim * 75) + 0.22 * exp(-rim * 13) + 0.10 * exp(-d * 7)) * breathe;
            float3 color = inside ? photo : hole * smoothstep(0.0, 0.6, a.out);
            return float4(color + float3(0.7, 0.95, 1.0) * shine, 1);
        }
        """
    }
}
