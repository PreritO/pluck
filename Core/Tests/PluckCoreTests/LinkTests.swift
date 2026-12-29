import Foundation
import Testing
@testable import PluckCore

@Test func messagesSurviveTheTrip() throws {
    let model = Model(name: "Chair", materials: ["wood": .init(color: "#aa7744", roughness: 0.5, metallic: nil, pattern: .wood)],
                      parts: [.init(name: "seat", shape: .box, material: "wood", size: [1, 1, 1])], camera: .init(yaw: 30, pitch: 10))
    let id = UUID()
    for m: LinkMessage in [.shape(item: id, Data([3])), .craft(item: id, Data([4])), .board(id: id, jpeg: Data([1, 2]), width: 0.3, height: 0.2, items: [.init(id: id, name: "Chair", rect: [0, 0, 1, 1])], place: [0.1, 0.1, 1], live: true),
                           .reach(item: id, at: [0.5, 0.5]), .found(item: id, .init(id: id, name: "", rect: [0, 0, 1, 1], feet: 0.1)), .found(item: id, nil), .sized(item: id, side: 1.2, sure: true),
                           .model(item: id, model: model), .grip(item: id, pull: 0.5), .plucked(item: id), .incoming(item: id, after: 0.3), .flip(by: -1), .replaced] {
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
        mac.host(); phone.join()
    }
    #expect(got == .plucked(item: item))
    // The stranger knows the name but not the key. Wait until it has really been turned away.
    await withCheckedContinuation { done in
        nonisolated(unsafe) var finished = false
        mac.onRefused = { if !finished { finished = true; done.resume() } }
        stranger.join()
    }
    try await Task.sleep(for: .milliseconds(200))
    #expect(!strangerIn)
}

@Test(.timeLimit(.minutes(1))) func aSecondPhoneTakesOverAndTheFirstIsTold() async throws {
    let code = PairingCode()
    let mac = PeerLink(code: code), first = PeerLink(code: code), second = PeerLink(code: code)
    defer { mac.stop(); first.stop(); second.stop() }
    let told: LinkMessage = await withCheckedContinuation { done in
        nonisolated(unsafe) var finished = false
        first.onMessage = { m in first.stop(); if !finished { finished = true; done.resume(returning: m) } }
        first.onConnected = { if $0 { second.join() } }
        mac.host(); first.join()
    }
    #expect(told == .replaced)
}
