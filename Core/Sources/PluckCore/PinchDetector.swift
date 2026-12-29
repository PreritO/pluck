/// Turns noisy finger positions into clean "grabbed" and "let go" moments.
public struct PinchDetector: Sendable {
    public struct Config: Sendable {
        /// Fingers closer than this start a pinch. The end value is wider, so a pinch can't flicker.
        public var beginRatio: Float = 0.28
        public var endRatio: Float = 0.45
        /// Closed this tightly, trust a single frame. Otherwise wait for a second one.
        public var certainRatio: Float = 0.18
        /// Fingers must stay apart this long to count as letting go.
        public var releaseTime: Double = 0.07
        /// Fingers hide each other while pinching. Keep holding through gaps this long.
        public var lostGrace: Double = 0.3
        public init() {}
    }

    public enum Event: Equatable, Sendable { case began, released, lost }

    public private(set) var isPinching = false
    private let config: Config
    private var closedFrames = 0
    private var openSince: Double?
    private var lastSeen: Double?

    public init(config: Config = Config()) { self.config = config }

    /// Call for every camera frame looked at. Pass a nil ratio when the fingers weren't visible.
    public mutating func update(ratio: Float?, time: Double) -> Event? {
        guard let ratio else {
            closedFrames = 0
            if isPinching, time - (lastSeen ?? time) > config.lostGrace {
                isPinching = false
                openSince = nil
                return .lost
            }
            return nil
        }
        lastSeen = time

        if isPinching {
            guard ratio > config.endRatio else { openSince = nil; return nil }
            let since = openSince ?? time
            openSince = since
            guard time - since >= config.releaseTime else { return nil }
            isPinching = false
            openSince = nil
            closedFrames = 0
            return .released
        }

        closedFrames = ratio < config.beginRatio ? closedFrames + 1 : 0
        guard closedFrames >= 2 || ratio < config.certainRatio else { return nil }
        isPinching = true
        openSince = nil
        return .began
    }
}
