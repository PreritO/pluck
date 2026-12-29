import Foundation

/// An object described as real-size parts. This is what Claude writes and what the phone builds.
/// Data only, never code, so a strange picture can't make either app run anything.
///
/// Metres. Origin on the floor under the object's middle, y up, front facing +z, x to the viewer's right.
public struct Model: Codable, Sendable, Equatable {
    public var name: String
    public var materials: [String: Material]
    public var parts: [Part]
    /// Roughly where the photo was taken from, in degrees. Used to compare our picture with it.
    public var camera: Camera?

    public struct Camera: Codable, Sendable, Equatable {
        public var yaw: Float
        public var pitch: Float
        public init(yaw: Float, pitch: Float) { self.yaw = yaw; self.pitch = pitch }
    }

    public struct Material: Codable, Sendable, Equatable {
        public enum Pattern: String, Codable, Sendable { case plain, wood, fabric, leather, marble, wicker }
        public var color: String
        public var roughness: Float?
        public var metallic: Float?
        public var pattern: Pattern?
        public init(color: String, roughness: Float? = nil, metallic: Float? = nil, pattern: Pattern? = nil) {
            self.color = color; self.roughness = roughness; self.metallic = metallic; self.pattern = pattern
        }
    }

    public struct Part: Codable, Sendable, Equatable {
        public enum Shape: String, Codable, Sendable { case box, cylinder, tube, lathe, extrude, ellipsoid, sheet }
        public var name: String
        public var shape: Shape
        public var material: String
        public var position: [Float]?
        /// Degrees about x, then y, then z.
        public var rotation: [Float]?
        /// "x", "z" or "xz": also add copies reflected across the object's middle.
        public var mirror: String?

        public var size: [Float]?       // box, ellipsoid: width, height, depth
        public var radius: Float?       // box: corner rounding. cylinder, tube: thickness
        public var topRadius: Float?    // cylinder
        public var height: Float?       // cylinder
        public var puff: Float?         // box: 0 flat to 1 overstuffed cushion
        public var points: [[Float]]?   // tube: path [x,y,z]. lathe: profile [r,y]. extrude: outline [x,y]
        public var depth: Float?        // extrude
        public var flat: Float?         // tube: width of a flat strip with `radius` as half its thickness
        public var closed: Bool?        // tube
        public var smooth: Bool?        // tube, lathe, extrude: curve through the points
        public var rows: [[[Float]]]?   // sheet: grid of [x,y,z] points a curved panel passes through
        public var thickness: Float?    // sheet
    }
}

extension Model {
    /// The same thing, bigger or smaller all over.
    public func scaled(by k: Float) -> Model {
        var m = self
        for i in m.parts.indices {
            m.parts[i].position = m.parts[i].position?.map { $0 * k }
            m.parts[i].size = m.parts[i].size?.map { $0 * k }
            m.parts[i].points = m.parts[i].points?.map { $0.map { $0 * k } }
            m.parts[i].rows = m.parts[i].rows?.map { $0.map { $0.map { $0 * k } } }
            m.parts[i].radius = m.parts[i].radius.map { $0 * k }
            m.parts[i].topRadius = m.parts[i].topRadius.map { $0 * k }
            m.parts[i].height = m.parts[i].height.map { $0 * k }
            m.parts[i].depth = m.parts[i].depth.map { $0 * k }
            m.parts[i].flat = m.parts[i].flat.map { $0 * k }
            m.parts[i].thickness = m.parts[i].thickness.map { $0 * k }
        }
        return m
    }

    /// Made the size its page gives. When the two are far apart, the page was talking about something else,
    /// unless it's `sure`: an earlier version of the same thing already matched.
    public func fitted(to s: Sizes, sure: Bool = false) -> Model? {
        guard let b = Mesher.bounds(Mesher.build(self)) else { return nil }
        let size = b.high - b.low, k = s.height.map { $0 / size.y } ?? s.longest / size.max()
        guard sure || (0.5...2).contains(k) else { return nil }
        return abs(k - 1) > 0.01 ? scaled(by: k) : self
    }
}
