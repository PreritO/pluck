import CoreImage
import Vision

/// Finds the one object at a spot in a picture of the screen.
public struct Finder: Sendable {
    /// The object, cut out. `rect` is where it sits in the picture, in pixels from the top left.
    public struct Found: @unchecked Sendable {
        public var object: CGImage, rect: CGRect
        public init(object: CGImage, rect: CGRect) { self.object = object; self.rect = rect }
    }

    /// `at` is 0 to 1 across and down. Looks close first, then steps back until the whole object fits.
    public static func find(at p: SIMD2<Double>, in screen: CGImage, closest: Double = 0.14) async -> Found? {
        let w = CGFloat(screen.width), h = CGFloat(screen.height), spot = CGPoint(x: p.x * w, y: p.y * h)
        let looks = await withTaskGroup(of: (Int, Look?).self) { group in
            for (i, part) in [closest, 0.3, 0.55, 1.0].enumerated() {
                group.addTask {
                    let side = h * part, crop = CGRect(x: min(max(spot.x - side / 2, 0), max(w - side, 0)), y: min(max(spot.y - side / 2, 0), h - side), width: min(side, w), height: side).integral
                    return (i, look(at: spot, in: screen, crop))
                }
            }
            var all: [(Int, Look?)] = []
            for await one in group { all.append(one) }
            return all.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
        guard let best = looks.first(where: \.whole) ?? looks.last else { return nil }
        return best.found()
    }

    private struct Look: @unchecked Sendable {
        var crop: CGRect, box: CGRect, label: Int, whole: Bool
        var seen: VNInstanceMaskObservation, handler: VNImageRequestHandler
        func found() -> Found? {
            guard let cut = try? seen.generateMaskedImage(ofInstances: IndexSet(integer: label), from: handler, croppedToInstancesExtent: false) else { return nil }
            let ci = CIImage(cvPixelBuffer: cut), b = box.integral.intersection(CGRect(origin: .zero, size: crop.size))
            guard let image = CIContext().createCGImage(ci, from: CGRect(x: b.minX, y: ci.extent.height - b.maxY, width: b.width, height: b.height)) else { return nil }
            return Found(object: image, rect: b.offsetBy(dx: crop.minX, dy: crop.minY))
        }
    }

    private static func look(at spot: CGPoint, in screen: CGImage, _ crop: CGRect) -> Look? {
        guard let part = screen.cropping(to: crop) else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest(), handler = VNImageRequestHandler(cgImage: part)
        try? handler.perform([request])
        guard let seen = request.results?.first else { return nil }
        let labels = seen.instanceMask
        CVPixelBufferLockBaseAddress(labels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(labels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(labels) else { return nil }
        let w = CVPixelBufferGetWidth(labels), h = CVPixelBufferGetHeight(labels), row = CVPixelBufferGetBytesPerRow(labels)
        func label(_ x: Int, _ y: Int) -> Int { Int((base + y * row).load(fromByteOffset: x, as: UInt8.self)) }
        // A thumb is fat and lamps are thin: take the nearest object within about a thumb's width.
        let x = Int((spot.x - crop.minX) / crop.width * CGFloat(w)), y = Int((spot.y - crop.minY) / crop.height * CGFloat(h))
        let reach = Int(CGFloat(w) * min(0.05 * CGFloat(screen.height) / crop.width, 0.2))
        var near = Int.max, hit = 0
        for v in max(0, y - reach)...min(h - 1, max(y + reach, 0)) {
            for u in max(0, x - reach)...min(w - 1, max(x + reach, 0)) where label(u, v) > 0 {
                let d = (u - x) * (u - x) + (v - y) * (v - y)
                if d < near { near = d; hit = label(u, v) }
            }
        }
        guard hit > 0 else { return nil }
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for v in 0..<h { for u in 0..<w where label(u, v) == hit { x0 = min(x0, u); x1 = max(x1, u); y0 = min(y0, v); y1 = max(y1, v) } }
        let kx = crop.width / CGFloat(w), ky = crop.height / CGFloat(h)
        let box = CGRect(x: CGFloat(x0 - 1) * kx, y: CGFloat(y0 - 1) * ky, width: CGFloat(x1 - x0 + 3) * kx, height: CGFloat(y1 - y0 + 3) * ky)
        // Running into the edge of what we looked at means there's more of it.
        let edge = 2, more = (x0 < edge && crop.minX > 0) || (y0 < edge && crop.minY > 0)
            || (x1 > w - 1 - edge && crop.maxX < CGFloat(screen.width)) || (y1 > h - 1 - edge && crop.maxY < CGFloat(screen.height))
        return Look(crop: crop, box: box, label: hit, whole: !more, seen: seen, handler: handler)
    }

    /// Found, and ready to pull out.
    public struct Lifted: @unchecked Sendable {
        /// The object on a clear square, with some air around it.
        public var picture: CGImage
        /// The square it fills on the screen, in pixels from the top left.
        public var region: CGRect
        /// How far up the square its feet are, 0 to 1.
        public var feet: Float
        /// How much of the square's height it fills, 0 to 1.
        public var tall: Float

        /// The side of the square in metres, when the page gives a size.
        public func side(_ s: Sizes) -> Float {
            // The object's longer side always fills 0.76 of the square.
            s.height.map { $0 / tall } ?? s.longest / 0.76
        }
    }

    public static func lift(_ f: Found, side: Int) -> Lifted? {
        let big = max(f.rect.width, f.rect.height) / 0.76, s = CGFloat(side), k = s / big, w = f.rect.width * k, h = f.rect.height * k
        guard let picture = Canvas.draw(side, side, { $0.draw(f.object, in: CGRect(x: (s - w) / 2, y: (s - h) / 2, width: w, height: h)) }) else { return nil }
        return Lifted(picture: picture, region: CGRect(x: f.rect.midX - big / 2, y: f.rect.midY - big / 2, width: big, height: big),
                      feet: Float((s - h) / 2 / s), tall: Float(h / s))
    }

    /// The square with the object gone and the page's colours spread over the gap, fading out at the edges.
    public static func gap(_ f: Found, _ region: CGRect, in screen: CGImage, side n: Int = 384) -> CGImage? {
        let k = CGFloat(n) / region.width, all = CGRect(x: 0, y: 0, width: n, height: n)
        func at(_ r: CGRect) -> CGRect { CGRect(x: (r.minX - region.minX) * k, y: (region.maxY - r.maxY) * k, width: r.width * k, height: r.height * k) }
        guard let holed = Canvas.draw(n, n, { c in
            c.draw(screen, in: at(CGRect(x: 0, y: 0, width: screen.width, height: screen.height)))
            c.setBlendMode(.destinationOut)
            for dx in [-4, 0, 4] { for dy in [-4, 0, 4] { c.draw(f.object, in: at(f.rect).offsetBy(dx: CGFloat(dx), dy: CGFloat(dy))) } }
        }), let empty = Canvas.filled(holed) else { return nil }
        return Canvas.draw(n, n) { c in
            c.draw(empty, in: all)
            c.setBlendMode(.destinationIn)
            c.setShadow(offset: .zero, blur: 18, color: CGColor(gray: 0, alpha: 1))
            c.fill(all.insetBy(dx: 20, dy: 20))
        }
    }

    /// Longest side, in metres, by the names Apple's Vision gives things.
    private static let usual: [String: Float] = [
        "lamp": 0.6, "chandelier": 0.8, "lantern": 0.35, "candlestick": 0.25, "candle": 0.15, "light_bulb": 0.12, "chair": 0.9, "chair_other": 0.9, "armchair": 0.95,
        "folding_chair": 0.85, "swivel_chair": 1.1, "high_chair": 1.0, "stool": 0.6, "bench": 1.3, "sofa": 2.1, "chaise": 1.7, "table": 1.3, "desk": 1.3, "bed": 2.1, "crib": 1.4,
        "cabinet": 1.4, "bookshelf": 1.8, "vase": 0.3, "plant": 0.6, "decorative_plant": 0.6, "cactus": 0.3, "bonsai": 0.35, "clock": 0.3, "pillow": 0.45, "painting": 0.8, "frame": 0.5,
        "basket_container": 0.35, "trash_can": 0.6, "umbrella": 0.9, "easel": 1.6, "refrigerator": 1.8, "microwave": 0.5, "toaster": 0.3, "toaster_oven": 0.45, "blender": 0.4,
        "kettle": 0.25, "teapot": 0.22, "mug": 0.12, "cup": 0.1, "drinking_glass": 0.14, "bowl": 0.2, "plate": 0.27, "jug": 0.25, "jar": 0.18, "bottle": 0.26, "wine_bottle": 0.3, "pan": 0.45,
        "pot_cooking": 0.3, "electric_fan": 0.5, "vacuum": 1.1, "stereo": 0.4, "speakers_music": 0.35, "turntable": 0.45, "television": 1.2, "computer_monitor": 0.6, "laptop": 0.33,
        "computer_keyboard": 0.42, "computer_mouse": 0.11, "phone": 0.16, "camera": 0.13, "headphones": 0.2, "typewriter": 0.4, "microphone": 0.2, "telescope": 1.3, "globe": 0.4,
        "guitar": 1.0, "violin": 0.6, "cello": 1.2, "ukulele": 0.55, "piano": 1.5, "drum": 0.45, "saxophone": 0.7, "trumpet": 0.5, "bicycle": 1.75, "tricycle": 0.8, "scooter": 1.1,
        "skateboard": 0.8, "surfboard": 2.0, "snowboard": 1.55, "motorcycle": 2.1, "automobile": 4.5, "sportscar": 4.5, "suv": 4.8, "stroller": 1.0, "wheelchair": 1.0, "backpack": 0.48, "purse": 0.32,
        "bag": 0.4, "suitcase": 0.65, "luggage": 0.65, "briefcase": 0.42, "shoes": 0.3, "sneaker": 0.3, "high_heel": 0.24, "boot": 0.35, "sandal": 0.28, "hat": 0.3, "helmet": 0.3,
        "watch": 0.1, "eyeglasses": 0.14, "sunglasses": 0.14, "basketball": 0.24, "football": 0.28, "baseball_bat": 0.84, "stuffed_animals": 0.35, "doll": 0.35, "figurine": 0.15, "toy": 0.25,
        "statue": 0.5, "trophy": 0.35, "tent": 2.4, "grill": 1.2, "tire": 0.65, "book": 0.24, "toolbox": 0.45, "watering_can": 0.35]

    /// How big things like this usually are, in metres on the longest side, when nothing says.
    public static func usualSize(of object: CGImage) -> Float? {
        let r = VNClassifyImageRequest()
        // On white, the way product pictures are.
        guard let plain = Canvas.draw(object.width, object.height, { c in
            let all = CGRect(x: 0, y: 0, width: object.width, height: object.height)
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(all); c.draw(object, in: all)
        }) else { return nil }
        try? VNImageRequestHandler(cgImage: plain).perform([r])
        return (r.results ?? []).filter { $0.confidence > 0.15 && usual[$0.identifier] != nil }.max { $0.confidence < $1.confidence }.flatMap { usual[$0.identifier] }
    }

    /// The same, from what the page calls it. In "Mushroom Table Lamp" the last word is the thing itself.
    public static func usualSize(saying lines: [String]) -> Float? {
        for line in lines {
            let words = line.lowercased().split { !$0.isLetter }.map(String.init)
            let sizes = words.compactMap { w in usual[w] ?? also[w] ?? (w.hasSuffix("s") ? usual[String(w.dropLast())] ?? also[String(w.dropLast())] : nil) }
            if let size = sizes.last { return size }
        }
        return nil
    }
    private static let also: [String: Float] = ["couch": 2.1, "loveseat": 1.5, "sectional": 2.8, "ottoman": 0.6, "dresser": 1.4, "nightstand": 0.6, "bookcase": 1.8, "mirror": 0.9,
        "monitor": 0.6, "tv": 1.2, "speaker": 0.3, "bike": 1.75, "tumbler": 0.2, "planter": 0.35, "recliner": 1.0, "wardrobe": 1.9, "fan": 0.5, "rug": 2.0]

    /// The words on part of the screen, top to bottom.
    public static func read(_ image: CGImage) -> [String] {
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([r])
        return (r.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }.compactMap { $0.topCandidates(1).first?.string }
    }
}
