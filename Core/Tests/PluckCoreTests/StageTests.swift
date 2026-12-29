import Foundation
import Testing
import simd
@testable import PluckCore

/// Phone at the origin looking down -z, laptop 60 cm ahead facing it.
private let view = CameraView(transform: matrix_identity_float4x4, focal: SIMD2(1450, 1450), center: SIMD2(960, 720))
private let screen = ScreenPose(
    transform: simd_float4x4(SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, -1, 0, 0), SIMD4(0, 0, -0.6, 1)),
    size: SIMD2(0.30, 0.20))

private func hand(_ p: SIMD3<Float>) -> HandPoint {
    HandPoint(pixel: view.center + SIMD2(p.x, -p.y) / -p.z * view.focal, world: p)
}

@Suite struct StageTests {
    private func plucked() -> Stage {
        var s = Stage()
        s.screen = screen
        _ = s.pinch(.began, hand: hand(SIMD3(0, 0, -0.35)), view: view, time: 0)
        return s
    }
    private func carry(_ s: inout Stage, to end: SIMD3<Float>, from: SIMD3<Float> = SIMD3(0, 0, -0.35), start: Double, seconds: Double) {
        for i in 1...Int(seconds * 60) {
            let t = Double(i) / 60
            if i % 2 == 0 { s.moveHand(to: hand(simd_mix(from, end, SIMD3(repeating: Float(t / seconds)))), time: start + t) }
            _ = s.step(now: start + t, dt: 1 / 60)
        }
    }

    @Test func screenCoordinates() {
        #expect(simd_distance(screen.world(SIMD2(0, 0)), SIMD3(-0.15, 0.10, -0.6)) < 1e-5)
        let uv = screen.hit(from: .zero, toward: SIMD3(0.15, -0.10, -0.6))!
        #expect(simd_distance(uv, SIMD2(1, 1)) < 1e-4)
        #expect(screen.hit(from: .zero, toward: SIMD3(0, 0, 1)) == nil)
    }
    @Test func pinchOverPhotoPlucksItWherePinched() {
        var s = Stage()
        s.screen = screen
        let e = s.pinch(.began, hand: hand(SIMD3(0.04, 0.02, -0.35)), view: view, time: 0)
        guard case .plucked(let uv) = e else { Issue.record("not plucked"); return }
        #expect(uv.x > 0.6 && uv.y < 0.45 && s.place == .held)
    }
    @Test func pinchBesidePhotoDoesNothing() {
        var s = Stage()
        s.screen = screen
        #expect(s.pinch(.began, hand: hand(SIMD3(0.2, 0, -0.35)), view: view, time: 0) == nil)
        #expect(s.place == .onScreen)
    }
    @Test func pinchBeforeScreenIsFoundDoesNothing() {
        var s = Stage()
        #expect(s.pinch(.began, hand: hand(SIMD3(0, 0, -0.35)), view: view, time: 0) == nil)
    }
    @Test func pluckedPhotoReachesTheHand() {
        var s = plucked()
        carry(&s, to: SIMD3(0, 0, -0.35), start: 0, seconds: 0.4)
        #expect(simd_distance(s.position, SIMD3(0, 0, -0.35)) < 0.01)
        #expect(s.lifted > 0.95)
    }
    @Test func flickTowardLaptopLandsWhenPromised() {
        var s = plucked()
        carry(&s, to: SIMD3(0, 0, -0.30), start: 0, seconds: 0.5)
        carry(&s, to: SIMD3(0, 0, -0.45), from: SIMD3(0, 0, -0.30), start: 0.5, seconds: 0.15)
        guard case .threw(let uv, let after) = s.pinch(.released, hand: hand(SIMD3(0, 0, -0.45)), view: view, time: 0.65) else {
            Issue.record("not thrown"); return
        }
        #expect(simd_distance(uv, SIMD2(0.5, 0.5)) < 0.2)
        var landed: Double?
        for i in 1...60 where landed == nil {
            let t = Double(i) / 60
            if s.step(now: 0.65 + t, dt: 1 / 60) == .landed { landed = t }
        }
        #expect(abs((landed ?? 9) - after) < 0.03 && s.place == .onScreen)
    }
    @Test func lettingGoGentlyLeavesItFloatingAndGrabbable() {
        var s = plucked()
        carry(&s, to: SIMD3(0.1, 0, -0.30), start: 0, seconds: 1)
        carry(&s, to: SIMD3(0.1, 0, -0.30), from: SIMD3(0.1, 0, -0.30), start: 1, seconds: 0.5)
        #expect(s.pinch(.released, hand: hand(SIMD3(0.1, 0, -0.30)), view: view, time: 1.5) == .dropped)
        #expect(s.pinch(.began, hand: hand(s.position), view: view, time: 2) == .pickedUp)
    }
    @Test func throwingAwayFromLaptopDoesNotReturnIt() {
        var s = plucked()
        carry(&s, to: SIMD3(0, 0, -0.45), start: 0, seconds: 0.5)
        carry(&s, to: SIMD3(0.2, 0, -0.35), from: SIMD3(0, 0, -0.45), start: 0.5, seconds: 0.15)
        #expect(s.pinch(.released, hand: hand(SIMD3(0.2, 0, -0.35)), view: view, time: 0.65) == .dropped)
    }
    @Test func losingTheHandNeverThrows() {
        var s = plucked()
        carry(&s, to: SIMD3(0, 0, -0.30), start: 0, seconds: 0.5)
        carry(&s, to: SIMD3(0, 0, -0.45), from: SIMD3(0, 0, -0.30), start: 0.5, seconds: 0.15)
        #expect(s.pinch(.lost, hand: nil, view: view, time: 0.65) == .dropped)
    }
}

@Suite(.serialized) struct LinkTests {
    @Test func pairingCodeRoundTrip() {
        let code = PairingCode()
        #expect(PairingCode(text: code.text) == code)
        #expect(PairingCode(text: "https://example.com") == nil)
        #expect(PairingCode(text: "PLUCK1|x|c2hvcnQ=") == nil)
    }

    @Test func photoGoesOneWayPluckGoesTheOther() async throws {
        let code = PairingCode()
        let mac = PeerLink(code: code), phone = PeerLink(code: code)
        defer { mac.stop(); phone.stop() }
        let photo = LinkMessage.photo(id: UUID(), jpeg: Data((0..<2_000_000).map { UInt8(truncatingIfNeeded: $0) }), width: 0.3, height: 0.2)
        let (atPhone, p) = AsyncStream<LinkMessage>.makeStream()
        let (atMac, m) = AsyncStream<LinkMessage>.makeStream()
        phone.onMessage = { p.yield($0) }
        mac.onMessage = { m.yield($0) }
        mac.onConnected = { if $0 { mac.send(photo) } }
        mac.host(); phone.join()
        let timeout = Task { try await Task.sleep(for: .seconds(15)); p.finish(); m.finish() }
        var a = atPhone.makeAsyncIterator(), b = atMac.makeAsyncIterator()
        #expect(await a.next() == photo)
        phone.send(.plucked(u: 0.2, v: 0.8))
        #expect(await b.next() == .plucked(u: 0.2, v: 0.8))
        timeout.cancel()
    }

    @Test func wrongKeyCannotConnect() async throws {
        let code = PairingCode()
        let stranger = PairingCode(text: "PLUCK1|\(code.name)|\(PairingCode().key.base64EncodedString())")!
        let mac = PeerLink(code: code), phone = PeerLink(code: stranger)
        defer { mac.stop(); phone.stop() }
        nonisolated(unsafe) var connected = false
        mac.onConnected = { if $0 { connected = true } }
        phone.onConnected = { if $0 { connected = true } }
        mac.host(); phone.join()
        try await Task.sleep(for: .seconds(4))
        #expect(!connected)
    }
}
