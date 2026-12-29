import CryptoKit
import Foundation
import Network

/// What the phone and the Mac say to each other.
public enum LinkMessage: Codable, Sendable, Equatable {
    /// One picture on the board. `rect` is left, top, width, height, each 0 to 1.
    public struct Item: Codable, Sendable, Equatable {
        public var id: UUID
        public var name: String
        public var rect: [Float]
        /// Just the object on a clear background, as PNG. Same shape as `rect`.
        public var cutout: Data?
        /// How far up its cutout the object's feet are, 0 to 1.
        public var feet: Float?
        public init(id: UUID, name: String, rect: [Float], cutout: Data? = nil, feet: Float? = nil) { self.id = id; self.name = name; self.rect = rect; self.cutout = cutout; self.feet = feet }
    }
    /// Mac to phone: everything now on screen as one picture, with its real size in metres.
    /// `place` is where the picture's middle is on the display, in metres from its top left, then which display.
    /// When `live`, it's whatever the Mac is showing, and anything in it can be asked for.
    case board(id: UUID, jpeg: Data, width: Float, height: Float, items: [Item], place: [Float], live: Bool)
    /// Phone to Mac: what's under a thumb here? `at` is 0 to 1 across and down.
    case reach(item: UUID, at: [Float])
    /// Mac to phone: this is. Or, with no item, nothing that stands out.
    case found(item: UUID, Item?)
    /// Mac to phone: how big an item's cutout really is, side to side in metres. `sure` when the page says so.
    case sized(item: UUID, side: Float, sure: Bool)
    /// Mac to phone: a rough solid made in a second, to look at until Claude's is ready. See `Shape`.
    case shape(item: UUID, Data)
    /// Mac to phone: the solid version of an item. Sent again if Claude improves it.
    case model(item: UUID, model: Model)
    /// Mac to phone: the best version, made in the workshop. Sent again as it gets better. See `Craft`.
    case craft(item: UUID, Data)
    /// Phone to Mac. `pull` is 0 to 1 while a thumb holds the item, negative once let go.
    case grip(item: UUID, pull: Float)
    case plucked(item: UUID)
    case incoming(item: UUID, after: Double)
    /// Phone to Mac: show the next (1) or previous (-1) page of things.
    case flip(by: Int)
    /// Mac to phone: another phone has connected instead.
    case replaced
}

/// Shown as a QR code on the Mac. Whoever can see the screen can connect, nobody else on the Wi-Fi can.
public struct PairingCode: Sendable, Equatable {
    public static let service = "_pluck._tcp"
    public let name: String
    public let key: Data

    public init() {
        name = "pluck-" + UUID().uuidString.prefix(8).lowercased()
        key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    public init?(text: String) {
        let parts = text.split(separator: "|").map(String.init)
        guard parts.count == 3, parts[0] == "PLUCK1", parts[1].count < 40,
              let key = Data(base64Encoded: parts[2]), key.count == 32 else { return nil }
        name = parts[1]
        self.key = key
    }

    public var text: String { "PLUCK1|\(name)|\(key.base64EncodedString())" }

    var parameters: NWParameters {
        let tls = NWProtocolTLS.Options()
        let secret = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("pluck".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(
            tls.securityProtocolOptions, secret as __DispatchData, identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(
            tls.securityProtocolOptions, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        let p = NWParameters(tls: tls, tcp: tcp)
        // Lets the two talk directly, so hotel and airport Wi-Fi can't get in the way.
        p.includePeerToPeer = true
        return p
    }
}

/// One phone and one Mac. Callbacks arrive on the main queue.
public final class PeerLink: @unchecked Sendable {
    public var onMessage: ((LinkMessage) -> Void)?
    public var onConnected: ((Bool) -> Void)?

    /// Called on the link's own queue when someone with the wrong key is turned away. The Mac sees this.
    var onRefused: (() -> Void)?

    private let code: PairingCode
    private let queue = DispatchQueue(label: "pluck.link", qos: .userInteractive)
    private var listener: NWListener?
    private var connection: NWConnection?
    private var hosting = false
    private var stopped = false
    static let maxMessage = 24_000_000

    public init(code: PairingCode) { self.code = code }

    /// The Mac waits for a phone.
    public func host() {
        queue.async { [self] in
            hosting = true
            guard !stopped, let l = try? NWListener(using: code.parameters) else { return }
            l.service = .init(name: code.name, type: PairingCode.service)
            l.newConnectionHandler = { [weak self] in self?.adopt($0) }
            l.stateUpdateHandler = { [weak self] state in
                guard case .failed = state else { return }
                l.cancel()
                self?.queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.host() }
            }
            l.start(queue: queue)
            listener = l
        }
    }

    /// The phone looks for that Mac, and keeps looking if the link drops.
    public func join() {
        queue.async { [self] in
            guard !stopped else { return }
            let endpoint = NWEndpoint.service(name: code.name, type: PairingCode.service, domain: "local.", interface: nil)
            adopt(NWConnection(to: endpoint, using: code.parameters))
        }
    }

    public func stop() {
        queue.async { [self] in
            stopped = true
            listener?.cancel()
            connection?.cancel()
        }
    }

    public func send(_ message: LinkMessage) {
        queue.async { [self] in
            guard let connection, let body = try? Self.encode(message) else { return }
            connection.send(content: body, completion: .contentProcessed { _ in })
        }
    }

    static func encode(_ message: LinkMessage) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let body = try encoder.encode(message)
        return withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + body
    }

    private func adopt(_ new: NWConnection) {
        // Only touched on `queue`.
        nonisolated(unsafe) var wasReady = false
        new.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .failed(.tls) = state { onRefused?() }
            switch state {
            case .ready:
                // Only a phone with the right key gets this far, so it may replace the old one.
                if let old = connection, old !== new {
                    old.stateUpdateHandler = nil
                    old.send(content: try? Self.encode(.replaced), completion: .contentProcessed { _ in old.cancel() })
                }
                connection = new
                wasReady = true
                tell(true)
                receive(on: new)
            case .failed, .cancelled:
                new.stateUpdateHandler = nil
                if connection === new { connection = nil; if wasReady { tell(false) } }
                if !hosting { queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.join() } }
            case .waiting where !hosting:
                // Not found yet. Give up on this try, which lands in .cancelled and retries.
                queue.asyncAfter(deadline: .now() + 3) { if !wasReady { new.cancel() } }
            default: break
            }
        }
        new.start(queue: queue)
    }

    private func tell(_ connected: Bool) { DispatchQueue.main.async { self.onConnected?(connected) } }

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] head, _, _, _ in
            guard let head, head.count == 4 else { return c.cancel() }
            let length = head.reduce(0) { $0 << 8 | Int($1) }
            guard length > 0, length <= Self.maxMessage else { return c.cancel() }
            c.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] body, _, _, _ in
                guard let self, let body, body.count == length,
                      let message = try? PropertyListDecoder().decode(LinkMessage.self, from: body) else { return c.cancel() }
                DispatchQueue.main.async { self.onMessage?(message) }
                self.receive(on: c)
            }
        }
    }
}
