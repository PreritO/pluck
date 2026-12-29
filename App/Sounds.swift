import AVFoundation

/// The short sounds that go with a pull, a landing and a return. Follows the phone's silent switch.
@MainActor
final class Sounds {
    enum Name: String, CaseIterable { case grip, pluck, snap, land, home }
    private var players: [Name: [AVAudioPlayer]] = [:]

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        for n in Name.allCases {
            guard let url = Bundle.main.url(forResource: n.rawValue, withExtension: "wav") else { continue }
            // Parts snap together faster than one click takes to play.
            players[n] = (0..<(n == .snap ? 4 : 1)).compactMap { _ in try? AVAudioPlayer(contentsOf: url) }
            players[n]?.forEach { $0.enableRate = true; $0.prepareToPlay() }
        }
    }

    func play(_ n: Name, rate: Float = 1) {
        guard let p = players[n]?.first(where: { !$0.isPlaying }) ?? players[n]?.first else { return }
        p.currentTime = 0
        p.rate = rate
        p.play()
    }
}
