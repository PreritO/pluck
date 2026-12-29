import Foundation
import Testing
@testable import PluckCore

@Test func messagesSurviveTheTrip() throws {
    let model = Model(name: "Chair", materials: ["wood": .init(color: "#aa7744", roughness: 0.5, metallic: nil, pattern: .wood)],
                      parts: [.init(name: "seat", shape: .box, material: "wood", size: [1, 1, 1])], camera: .init(yaw: 30, pitch: 10))
    let id = UUID()
    for m: LinkMessage in [.board(id: id, jpeg: Data([1, 2]), width: 0.3, height: 0.2, items: [.init(id: id, name: "Chair", rect: [0, 0, 1, 1])]),
                           .model(item: id, model: model), .grip(item: id, pull: 0.5), .plucked(item: id), .incoming(item: id, after: 0.3)] {
        let sent = try PeerLink.encode(m)
        #expect(try PropertyListDecoder().decode(LinkMessage.self, from: sent.dropFirst(4)) == m)
    }
}

@Test func onlyRealCodesPair() {
    let code = PairingCode()
    #expect(PairingCode(text: code.text) == code)
    for bad in ["", "https://example.com", "PLUCK1|x|short", "PLUCK2" + code.text.dropFirst(6)] { #expect(PairingCode(text: bad) == nil) }
}

@Test(.timeLimit(.minutes(1))) func phoneAndMacTalkAndStrangersCannot() async throws {
    let code = PairingCode()
    let mac = PeerLink(code: code), phone = PeerLink(code: code)
    let stranger = PeerLink(code: PairingCode(text: "PLUCK1|\(code.name)|\(PairingCode().key.base64EncodedString())")!)
    defer { mac.stop(); phone.stop(); stranger.stop() }
    nonisolated(unsafe) var strangerIn = false
    stranger.onConnected = { if $0 { strangerIn = true } }
    let item = UUID()
    let got: LinkMessage = await withCheckedContinuation { done in
        nonisolated(unsafe) var finished = false
        mac.onMessage = { if !finished { finished = true; done.resume(returning: $0) } }
        phone.onConnected = { if $0 { phone.send(.plucked(item: item)) } }
        mac.host(); stranger.join(); phone.join()
    }
    #expect(got == .plucked(item: item))
    #expect(!strangerIn)
}
