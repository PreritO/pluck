import Foundation

/// Saved beside each recorded clip: when the app told you to pinch.
public struct ClipScript: Codable, Sendable {
    public struct Window: Codable, Sendable {
        public var start: Double
        public var end: Double
        public init(start: Double, end: Double) { self.start = start; self.end = end }
    }
    public var name: String
    public var length: Double
    public var pinches: [Window]

    public init(name: String, length: Double, pinches: [Window]) {
        self.name = name
        self.length = length
        self.pinches = pinches
    }

    /// The three clips the app records.
    public static let guided: [ClipScript] = [
        ClipScript(name: "pinches", length: 17,
                   pinches: (0..<5).map { Window(start: 2 + Double($0) * 3, end: 3.5 + Double($0) * 3) }),
        ClipScript(name: "carry", length: 12, pinches: [Window(start: 2, end: 10)]),
        ClipScript(name: "no-pinch", length: 12, pinches: []),
    ]
}

public struct ClipScore: Sendable {
    public var expected = 0
    public var missed = 0
    /// Grabbed when you weren't asked to pinch.
    public var falseGrabs = 0
    /// Let go while you were still pinching.
    public var drops = 0
    /// From the first frame the fingers looked closed to the grab. Excludes your reaction time.
    public var delays: [Double] = []
    public var passed: Bool { missed == 0 && falseGrabs == 0 && drops == 0 }

    /// People react late to a prompt, so each window is allowed to slide this much.
    static let early = 0.3, late = 1.0

    public static func score(_ readings: [(time: Double, ratio: Float?)], script: ClipScript,
                             config: PinchDetector.Config = .init()) -> ClipScore {
        var detector = PinchDetector(config: config)
        var score = ClipScore(expected: script.pinches.count)
        var grabs = [Int](repeating: 0, count: script.pinches.count)
        var closedAt: Double?
        for reading in readings {
            if let ratio = reading.ratio {
                closedAt = ratio < config.beginRatio ? (closedAt ?? reading.time) : nil
            }
            guard detector.update(ratio: reading.ratio, time: reading.time) == .began else { continue }
            if let i = script.pinches.firstIndex(where: {
                reading.time >= $0.start - early && reading.time <= $0.end + late
            }) {
                grabs[i] += 1
                if grabs[i] == 1, let closedAt { score.delays.append(reading.time - closedAt) }
            } else {
                score.falseGrabs += 1
            }
        }
        score.missed = grabs.filter { $0 == 0 }.count
        score.drops = grabs.reduce(0) { $0 + max(0, $1 - 1) }
        return score
    }
}
