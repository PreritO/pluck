import MetalKit
import PluckCore
import SwiftUI

/// Draws the page, and each object being stretched, leaving and coming back. The shader is compiled at
/// launch, so building the app doesn't need Xcode's separate Metal download.
struct PageSurface: NSViewRepresentable {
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
            let painter = context.coordinator
            Task { while !model.loaded { try? await Task.sleep(for: .milliseconds(100)) }; painter.saveFrames(to: URL(fileURLWithPath: args[i + 1])); exit(0) }
        }
        if let i = args.firstIndex(of: "--film"), args.count > i + 3, let from = Double(args[i + 2]), let to = Double(args[i + 3]) {
            let painter = context.coordinator
            Task { while !model.loaded { try? await Task.sleep(for: .milliseconds(100)) }; Film(model.cards, shelves: model.shelves.map(\.name), painter)?.shoot(into: URL(fileURLWithPath: args[i + 1]), from: from, to: to); exit(0) }
        }
        #endif
        return v
    }
    func updateNSView(_ v: MTKView, context: Context) {}

    @MainActor final class Painter: NSObject, MTKViewDelegate {
        let device = MTLCreateSystemDefaultDevice()
        private let model: Board
        /// What to draw: the page and what's on it.
        var source: @MainActor () -> (Page?, [Card])
        private var queue: MTLCommandQueue?
        private var pipeline: MTLRenderPipelineState?
        private var empty: MTLTexture?
        private var objects: MTLTexture?
        private var loaded: CGImage?

        struct Spot { var rect = SIMD4<Float>.zero; var out: Float = 0; var pull: Float = 0; var ring: Float = -1; var used: Float = 0 }

        init(model: Board) {
            self.model = model
            source = { (model.page, model.cards) }
            super.init()
            guard let device else { model.problem = "This Mac has no usable graphics device."; return }
            queue = device.makeCommandQueue()
            do {
                let library = try device.makeLibrary(source: Self.shader, options: nil)
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: "corner")
                d.fragmentFunction = library.makeFunction(name: "page")
                d.colorAttachments[0].pixelFormat = .bgra8Unorm
                pipeline = try device.makeRenderPipelineState(descriptor: d)
            } catch { model.problem = "The page failed to load: \(error.localizedDescription)" }
        }

        private func load(_ p: Page) {
            guard p.empty !== loaded, let device else { return }
            loaded = p.empty
            let loader = MTKTextureLoader(device: device), options: [MTKTextureLoader.Option: Any] = [.SRGB: false, .generateMipmaps: true]
            empty = try? loader.newTexture(cgImage: p.empty, options: options)
            objects = try? loader.newTexture(cgImage: p.objects, options: options)
            if empty == nil || objects == nil { model.problem = "Couldn't show the page." }
        }

        private func paint(_ e: MTLRenderCommandEncoder, _ spots: [Spot], aspect: Float) {
            guard let pipeline, let empty, let objects else { return }
            var spots = Array((spots + Array(repeating: Spot(), count: Board.most)).prefix(Board.most)), aspect = aspect
            e.setRenderPipelineState(pipeline)
            e.setFragmentTexture(empty, index: 0)
            e.setFragmentTexture(objects, index: 1)
            e.setFragmentBytes(&spots, length: MemoryLayout<Spot>.stride * spots.count, index: 0)
            e.setFragmentBytes(&aspect, length: 4, index: 1)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        static func vector(_ r: CGRect) -> SIMD4<Float> { SIMD4(Float(r.minX), Float(r.minY), Float(r.width), Float(r.height)) }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            let (page, cards) = source()
            guard let page else { return }
            load(page)
            guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let buffer = queue?.makeCommandBuffer(), let e = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            let now = Date.now
            let spots = cards.compactMap { c in page.rects[c.id].map { r in
                Spot(rect: Self.vector(r), out: c.out(at: now), pull: c.pull, ring: c.splashAt.map { Float(now.timeIntervalSince($0)) }.flatMap { $0 < 2 ? $0 : nil } ?? -1, used: 1)
            } }
            paint(e, spots, aspect: Float(view.drawableSize.width / max(view.drawableSize.height, 1)))
            e.endEncoding()
            buffer.present(drawable)
            buffer.commit()
        }

        #if DEBUG
        /// The page with its effects, as a picture. For checks and the demo film.
        func picture(_ p: Page, _ spots: [Spot], width: Int = 1360, height: Int = 850) -> CGImage? {
            guard let device, let queue else { return nil }
            load(p)
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            let pass = MTLRenderPassDescriptor()
            guard let target = device.makeTexture(descriptor: d), let buffer = queue.makeCommandBuffer() else { return nil }
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            guard let e = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
            paint(e, spots, aspect: Float(width) / Float(height))
            e.endEncoding()
            buffer.commit()
            buffer.waitUntilCompleted()
            guard let ci = CIImage(mtlTexture: target, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!]) else { return nil }
            let upright = ci.transformed(by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -CGFloat(height)))
            return Self.context.createCGImage(upright, from: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        private static let context = CIContext()

        /// Saves the page and the effects as pictures, so they can be checked without a phone.
        func saveFrames(to folder: URL) {
            for i in 0..<20 {
                guard let p = model.page else { return }
                let looks: [(String, Float, Float, Float)] = i > 0 ? [("rest", 0, 0, -1)] : [("rest", 0, 0, -1), ("pull", 0, 0.9, -1), ("leaving", 0.5, 0, 0.08), ("gone", 1, 0, 0.5), ("back", 0, 0, 0.12)]
                for (name, out, pull, ring) in looks {
                    let spots = model.cards.enumerated().map { i, c in
                        i == 0 ? Spot(rect: Self.vector(p.rects[c.id]!), out: out, pull: pull, ring: ring, used: 1) : Spot(rect: Self.vector(p.rects[c.id]!), used: 1)
                    }
                    if let picture = picture(p, spots) { try? Studio.save(picture, to: folder.appending(path: "page\(i)-\(name).png")) }
                }
                model.flip(1)
                if model.turn == 0 { return }
            }
        }
        #endif

        /// `out` 0: object on the page, 1: gone, leaving a faint shape. `pull` is how hard the phone is
        /// pulling. `ring` is seconds since it left or came back, negative for never.
        private static let shader = """
        #include <metal_stdlib>
        using namespace metal;
        struct Spot { float4 rect; float out; float pull; float ring; float used; };
        struct V { float4 position [[position]]; float2 uv; };
        vertex V corner(uint i [[vertex_id]]) {
            float2 p = float2(i & 1, i >> 1);
            return { float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1), p };
        }
        fragment float4 page(V in [[stage_in]], texture2d<float> empty [[texture(0)]], texture2d<float> objects [[texture(1)]],
                             constant Spot* spots [[buffer(0)]], constant float& aspect [[buffer(1)]]) {
            constexpr sampler s(filter::linear, mip_filter::linear);
            float2 uv = in.uv, k = float2(aspect, 1), bend = 0;
            float shine = 0;
            for (int i = 0; i < \(Board.most); i++) {
                Spot a = spots[i];
                if (a.used < 0.5 || a.ring < 0) continue;
                float2 away = (uv - a.rect.xy - a.rect.zw / 2) * k;
                float d = length(away), front = a.ring * 1.1, gap = (d - front) * 7;
                float wave = sin((d - front) * 40) * exp(-gap * gap) * exp(-a.ring * 3.2);
                bend += (d > 1e-4 ? away / d : float2(0)) * wave * 0.03 / k;
                shine += max(wave, 0.0) * 0.35;
            }
            float3 color = empty.sample(s, uv + bend).rgb;
            for (int i = 0; i < \(Board.most); i++) {
                Spot a = spots[i];
                if (a.used < 0.5) continue;
                float2 local = (uv - a.rect.xy) / a.rect.zw;
                if (any(local < -0.1) || any(local > 1.1)) continue;
                // Swells toward you while pulled, then collapses to a point of light as it leaves.
                float2 mid = a.rect.xy + a.rect.zw / 2;
                float size = (1 + 0.12 * a.pull) * max(1 - a.out * a.out, 0.001);
                float2 from = mid + (uv + bend - mid) / size, in2 = (from - a.rect.xy) / a.rect.zw;
                float4 object = all(in2 >= 0) && all(in2 <= 1) ? objects.sample(s, from) : float4(0);
                float ghost = all(local >= 0) && all(local <= 1) ? objects.sample(s, uv).a : 0;
                color *= 1 - ghost * 0.22 * smoothstep(0.3, 1.0, a.out);
                float there = 1 - smoothstep(0.6, 1.0, a.out);
                color = color * (1 - object.a * there) + object.rgb * there * (1 + a.out * 1.2);
                float d = length((uv - mid) * k / (a.rect.w));
                shine += exp(-d * 7) * (1 - abs(a.out * 2 - 1)) * 0.9;
            }
            return float4(color + float3(1.0, 0.86, 0.66) * shine, 1);
        }
        """
    }
}
