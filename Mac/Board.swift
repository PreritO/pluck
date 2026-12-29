import AppKit
import Observation
import PluckCore
import UniformTypeIdentifiers

/// One picture on the page.
@MainActor @Observable
final class Card: Identifiable {
    let id: UUID
    var name: String
    var cutout: Cutout
    private(set) var model: Model?
    /// Its real width, height and depth in metres.
    private(set) var size: SIMD3<Float>?
    var startedBuilding: Date?
    var failure: String?
    /// In line behind another build.
    var waiting = false
    /// Set for photos the user added; our own pieces have none.
    @ObservationIgnored var folder: URL?
    @ObservationIgnored var work: Task<Void, Never>?

    // What the pull effect needs.
    @ObservationIgnored var pull: Float = 0
    @ObservationIgnored var isOut = false
    @ObservationIgnored var movedAt = Date.distantPast
    @ObservationIgnored var splashAt: Date?

    init(id: UUID = UUID(), name: String, cutout: Cutout) { self.id = id; self.name = name; self.cutout = cutout }

    static func measure(_ m: Model) async -> SIMD3<Float>? {
        await Task.detached { Mesher.bounds(Mesher.build(m)).map { $0.high - $0.low } }.value
    }
    func set(_ m: Model, size: SIMD3<Float>?) { model = m; self.size = size }

    /// 0 when it's on the page, 1 when it's gone.
    func out(at now: Date) -> Float {
        let t = Float(min(max(now.timeIntervalSince(movedAt) / 0.18, 0), 1))
        return isOut ? t : 1 - t
    }
}

/// The page of things to pull out, and the link to the phone.
@MainActor @Observable
final class Board {
    static let most = 6
    private(set) var cards: [Card] = []
    private(set) var page: Page?
    /// True once the saved and built-in cards are on the page.
    private(set) var loaded = false
    var connected = false
    var showCode = true
    var problem: String?
    let code: PairingCode
    @ObservationIgnored var shown = CGSize.zero { didSet { if shown != oldValue { layOut() } } }
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private let link: PeerLink
    @ObservationIgnored private var pending: DispatchWorkItem?
    /// The card we're asking permission to send to Claude.
    var asking: Card?
    @ObservationIgnored private var line: [Card] = []
    @ObservationIgnored private var building: Card?
    /// The labels changed while something was out, so the page needs drawing again.
    @ObservationIgnored private var stale = false

    init() {
        var code = PairingCode()
        #if DEBUG
        // Lets the end-to-end test know the code up front. Otherwise the app always makes a new one.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--code"), args.count > i + 1, let given = PairingCode(text: args[i + 1]) { code = given }
        #endif
        self.code = code
        link = PeerLink(code: code)
        link.onConnected = { [weak self] on in
            guard let self else { return }
            connected = on
            if on {
                // Maybe a different phone. One that's only reconnecting says what it still has out.
                showCode = false
                for c in cards { putBack(c) }
                schedule()
            } else {
                // Phones drop off for a second or two all the time. Wait before covering the page.
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                    guard let self, !connected else { return }
                    showCode = true
                    for c in cards { putBack(c) }
                }
            }
        }
        link.onMessage = { [weak self] in self?.heard($0) }
        link.host()
        Task { await load() }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in Maker.stopAll() }
        // Another display has another real size.
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule() }
        }
    }

    // MARK: Phone

    private func heard(_ message: LinkMessage) {
        func card(_ id: UUID) -> Card? { cards.first { $0.id == id } }
        switch message {
        case .grip(let id, let pull): card(id)?.pull = pull.isFinite ? max(0, min(pull, 1)) : 0
        case .plucked(let id):
            guard let c = card(id) else { return }
            c.isOut = true
            c.pull = 0
            c.movedAt = .now
            c.splashAt = .now
        case .incoming(let id, let after):
            DispatchQueue.main.asyncAfter(deadline: .now() + min(max(after.isFinite ? after : 0, 0), 1)) { [weak self] in
                guard let c = card(id) else { return }
                self?.putBack(c)
                c.splashAt = .now
            }
        case .board, .model, .replaced: break
        }
    }

    private func putBack(_ c: Card) {
        c.pull = 0
        guard c.isOut else { return }
        c.isOut = false
        c.movedAt = .now
        if stale { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.redrawLabels() } }
    }

    /// Labels are part of the page, so they only change when nothing is in the air.
    private func redrawLabels() {
        stale = cards.contains { $0.isOut || $0.pull > 0 }
        if !stale { layOut() }
    }

    /// Resizing fires constantly, so wait for it to settle before telling the phone.
    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.sendBoard() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func sendBoard() {
        guard connected, let page, shown.width > 10, let screen = window?.screen ?? .main,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return }
        // The phone needs the page's real size to judge distance, so ask the display how big it is.
        let mm = CGDisplayScreenSize(id)
        guard mm.width > 0 else { problem = "This display won't say how big it is, so the phone can't find it."; return }
        let metres = Float(mm.width / screen.frame.width / 1000)
        guard let jpeg = page.jpeg() else { problem = "Couldn't prepare the page for your phone."; return }
        let items = cards.compactMap { c in page.rects[c.id].map { r in
            LinkMessage.Item(id: c.id, name: c.name, rect: [r.minX, r.minY, r.width, r.height].map(Float.init), cutout: c.cutout.png)
        } }
        link.send(.board(id: UUID(), jpeg: jpeg, width: Float(shown.width) * metres, height: Float(shown.height) * metres, items: items))
        for c in cards { if let m = c.model { link.send(.model(item: c.id, model: m)) } }
    }

    private func layOut() {
        guard shown.width > 10, shown.height > 10 else { return }
        page = Page.draw(cards, size: shown)
        schedule()
    }

    // MARK: Cards

    private static var library: URL { URL.applicationSupportDirectory.appending(path: "Pluck/things", directoryHint: .isDirectory) }

    /// Slow work happens off the main thread, so the window and the pairing code appear at once.
    private func load() async {
        let files = FileManager.default
        func made(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
        let saved = ((try? files.contentsOfDirectory(at: Self.library, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)) ?? []).sorted { made($0) > made($1) }
        for folder in saved.prefix(Self.most) {
            let photo = folder.appending(path: "photo.png")
            guard let cutout = await Task.detached(operation: { Self.image(CGImageSourceCreateWithURL(photo as CFURL, nil)).flatMap { Cutout.from($0) } }).value else { continue }
            let c = Card(id: UUID(uuidString: folder.lastPathComponent) ?? UUID(), name: "Your photo", cutout: cutout)
            c.folder = folder
            if let m = try? JSONDecoder().decode(Model.self, from: Data(contentsOf: folder.appending(path: "model.json"))) {
                c.name = m.name
                c.set(m, size: await Card.measure(m))
            }
            cards.append(c)
        }
        let ours: [(String, String, SIMD3<Double>)] = [
            ("chair", "Lounge chair", SIMD3(0.49, 0.60, 0.53)), ("tv", "Television", SIMD3(0.20, 0.42, 0.47)),
            ("lamp", "Arc lamp", SIMD3(0.72, 0.33, 0.22)), ("scooter", "Scooter", SIMD3(0.88, 0.66, 0.27)),
        ]
        for (i, (file, name, color)) in ours.enumerated() where cards.count < 4 {
            guard let url = Bundle.main.url(forResource: file, withExtension: "json"), let data = try? Data(contentsOf: url),
                  var m = try? JSONDecoder().decode(Model.self, from: data) else { continue }
            m.camera = .init(yaw: 32, pitch: 12)
            let model = m
            guard let cutout = await Task.detached(operation: { Cutout.from(model, backdrop: color) }).value else { continue }
            // Always the same id, so a phone still knows its chair after this app restarts.
            let c = Card(id: UUID(uuidString: "504C5543-4B00-4000-8000-00000000000\(i)")!, name: name, cutout: cutout)
            c.set(m, size: await Card.measure(m))
            cards.append(c)
        }
        layOut()
        loaded = true
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--add"), args.count > i + 1 { agreed = true; open(URL(fileURLWithPath: args[i + 1])) }
        #endif
    }

    /// Reads a picture at a sensible size, however big the file is.
    nonisolated static func image(_ source: CGImageSource?) -> CGImage? {
        guard let source else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                               kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary)
    }

    private func add(_ read: @escaping @Sendable () -> CGImage?) {
        // Our own pieces make room. Yours, and anything out in the room, stay.
        if cards.count >= Self.most, !cards.contains(where: { $0.folder == nil && !$0.isOut }) {
            problem = "The page holds \(Self.most) things. Hover over one and click ✕ to make room."
            return
        }
        let id = UUID(), folder = Self.library.appending(path: id.uuidString, directoryHint: .isDirectory), photo = folder.appending(path: "photo.png")
        Task {
            let made: Result<Cutout, Error>? = await Task.detached {
                guard let image = read(), let cutout = Cutout.from(image) else { return nil }
                return Result {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try Studio.save(Maker.shrink(image, to: 1600), to: photo)
                    return cutout
                }
            }.value
            switch made {
            case nil: problem = "Couldn't read that as a picture."
            case .failure(let e): problem = "Couldn't save that picture: \(e.localizedDescription)"
            case .success(let cutout):
                let c = Card(id: id, name: "Your photo", cutout: cutout)
                c.folder = folder
                cards.insert(c, at: 0)
                while cards.count > Self.most, let i = cards.lastIndex(where: { $0.folder == nil && !$0.isOut }) { cards.remove(at: i) }
                layOut()
                build(c)
            }
        }
    }

    // MARK: Building with Claude

    /// The user has said yes, once, to sending photos to Claude.
    @ObservationIgnored private var agreed = UserDefaults.standard.bool(forKey: "agreed")

    /// Joins the line. One runs at a time, so a pile of photos can't burn through someone's plan at once.
    func build(_ c: Card) {
        guard c.folder != nil, building !== c, !line.contains(where: { $0 === c }) else { return }
        guard agreed else { asking = c; return }
        c.failure = nil
        c.waiting = true
        line.append(c)
        next()
    }

    func agree(to c: Card) {
        agreed = true
        UserDefaults.standard.set(true, forKey: "agreed")
        build(c)
    }

    private func next() {
        guard building == nil, !line.isEmpty else { return }
        let c = line.removeFirst()
        guard let photo = c.folder?.appending(path: "photo.png") else { return next() }
        building = c
        c.waiting = false
        c.startedBuilding = .now
        c.work = Task { [weak self] in
            do {
                _ = try await Maker().make(photo: photo) { m, _ in
                    Task { let size = await Card.measure(m); await self?.arrived(m, size: size, for: c) }
                }
            } catch { if !Task.isCancelled, c.model == nil { c.failure = error.localizedDescription } }
            c.startedBuilding = nil
            self?.building = nil
            self?.next()
        }
    }

    private func arrived(_ m: Model, size: SIMD3<Float>?, for c: Card) {
        guard cards.contains(where: { $0 === c }) else { return }
        c.set(m, size: size)
        c.name = m.name
        if let folder = c.folder { try? JSONEncoder().encode(m).write(to: folder.appending(path: "model.json")) }
        link.send(.model(item: c.id, model: m))
        redrawLabels()
    }

    func remove(_ c: Card) {
        c.work?.cancel()
        line.removeAll { $0 === c }
        cards.removeAll { $0 === c }
        if let folder = c.folder { try? FileManager.default.trashItem(at: folder, resultingItemURL: nil) }
        layOut()
    }

    // MARK: Adding pictures

    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL) {
        add { Self.image(CGImageSourceCreateWithURL(url as CFURL, nil)) }
    }

    func paste() {
        let board = NSPasteboard.general
        if let url = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first { return open(url) }
        guard let data = board.data(forType: .png) ?? board.data(forType: .tiff) else {
            problem = "There's no picture on the clipboard. Right-click one and choose Copy Image."
            return
        }
        add { Self.image(CGImageSourceCreateWithData(data as CFData, nil)) }
    }

    func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let p = providers.first else { return false }
        if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            p.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                DispatchQueue.main.async {
                    if let data { self.add { Self.image(CGImageSourceCreateWithData(data as CFData, nil)) } }
                    else { self.problem = "Couldn't read that picture." }
                }
            }
            return true
        }
        guard p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else {
            problem = "That was a link, not a picture. Right-click the picture, choose Copy Image, then press ⌘V here."
            return false
        }
        _ = p.loadObject(ofClass: URL.self) { url, _ in DispatchQueue.main.async { if let url { self.open(url) } } }
        return true
    }
}
