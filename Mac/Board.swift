import AppKit
import CryptoKit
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
    /// What the page it came from says about it. Goes to Claude with the picture.
    @ObservationIgnored var hint: String?
    @ObservationIgnored var printed: Sizes?
    /// How big things with its name usually are, for when the page doesn't say.
    @ObservationIgnored var usual: Float?
    /// Still reading that page.
    @ObservationIgnored var reading: Task<Void, Never>?
    /// The picture to keep and to build from, once it's pulled out of the screen.
    @ObservationIgnored var photo: CGImage?
    @ObservationIgnored var lifted: Finder.Lifted?
    /// A rough solid to show until Claude's is ready.
    @ObservationIgnored var shape: Data? { didSet { tall = shape.flatMap(Shape.init)?.high.y } }
    @ObservationIgnored private var tall: Float?
    /// The best version, as the workshop packed it.
    @ObservationIgnored var craft: Data?
    /// The phone has that already.
    @ObservationIgnored var sent = false
    /// How big its picture really is, side to side, when the page says how big the thing is.
    var side: Float? {
        guard let printed, let lifted else { return nil }
        // A picture taken from above makes things look taller than they are. The solid knows better.
        if let h = printed.height, let tall { return h / tall }
        return lifted.side(printed)
    }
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
    func set(_ made: Data, name: String, size: SIMD3<Float>) {
        craft = made
        sent = false
        self.size = size
        if !name.isEmpty { self.name = name }
    }

    /// 0 when it's on the page, 1 when it's gone.
    func out(at now: Date) -> Float {
        let t = Float(min(max(now.timeIntervalSince(movedAt) / 0.18, 0), 1))
        return isOut ? t : 1 - t
    }
}

/// The page of things to pull out, and the link to the phone.
@MainActor @Observable
final class Board {
    /// Things shown at once. More than this and they're too small to grab.
    static let most = 6
    static let yours = "Yours"

    /// Everything of one kind. Shown one page at a time.
    struct Shelf { var name: String; var cards: [Card] }
    private(set) var shelves: [Shelf] = []
    /// Which page is showing. Long shelves take several.
    private(set) var turn = 0
    private var pages: [(shelf: Int, cards: [Card])] {
        shelves.enumerated().flatMap { i, s in stride(from: 0, to: s.cards.count, by: Self.most).map { (i, Array(s.cards[$0..<min($0 + Self.most, s.cards.count)])) } }
    }
    /// What's on the page now.
    var cards: [Card] { pages.indices.contains(turn) ? pages[turn].cards : [] }
    private var all: [Card] { shelves.flatMap(\.cards) + loose }
    /// Found on the screen, not pulled out of it yet.
    @ObservationIgnored private var loose: [Card] = []

    /// Whether things can be pulled out of any app, not only this page.
    private(set) var anywhere = UserDefaults.standard.bool(forKey: "anywhere")
    /// Asking the user before their phone can see the whole screen.
    var asksAnywhere = false
    @ObservationIgnored let screen = Screen()
    @ObservationIgnored private let shaper = Shaper()
    @ObservationIgnored private lazy var patch = Patch(model: self)
    /// The phone is looking at the whole display right now, because another app is in front.
    @ObservationIgnored private var live = false

    func open(shelf: Int) { if let i = pages.firstIndex(where: { $0.shelf == shelf }) { show(i) } }
    func flip(_ by: Int) { if !pages.isEmpty { show((turn + by + pages.count) % pages.count) } }
    private func show(_ i: Int) {
        guard i != turn, pages.indices.contains(i) else { return }
        for c in cards where !c.isOut { c.pull = 0 }
        turn = i
        layOut()
    }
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
    /// The same, for the workshop.
    @ObservationIgnored private var bench: [Card] = []
    @ObservationIgnored private var crafting: Card?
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
                for c in all { putBack(c); c.sent = false }
                live ? sendScreen() : schedule()
                look()
            } else {
                // Phones drop off for a second or two all the time. Wait before covering the page.
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                    guard let self, !connected else { return }
                    showCode = true
                    shaper.rest()
                    for c in all { putBack(c) }
                    look()
                }
            }
        }
        link.onMessage = { [weak self] in self?.heard($0) }
        link.host()
        Task { await load() }
        screen.onChange = { [weak self] in self?.sendScreen() }
        screen.onFailure = { [weak self] why in
            guard let self else { return }
            live = false
            problem = Screen.allowed ? "Couldn't watch the screen: \(why)" : "Pluck needs your OK to see the screen. Turn it on in System Settings > Privacy & Security > Screen & System Audio Recording, then open Pluck again."
        }
        for n in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in Maker.stopAll() }
        // Another display has another real size.
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule() }
        }
    }

    // MARK: Phone

    private func heard(_ message: LinkMessage) {
        func card(_ id: UUID) -> Card? { all.first { $0.id == id } }
        switch message {
        case .grip(let id, let pull):
            guard let c = card(id) else { return }
            c.pull = pull.isFinite ? max(0, min(pull, 1)) : 0
            sendBest(c)
            if patch.card === c { c.pull > 0 ? patch.show() : unpatch(c, after: 0.1) }
        case .reach(let id, let at): if at.count == 2 { find(id, at: SIMD2(Double(at[0]), Double(at[1]))) }
        case .plucked(let id):
            guard let c = card(id) else { return }
            if patch.card === c { patch.show() }
            if loose.contains(where: { $0 === c }) { keep(c) }
            c.isOut = true
            sendBest(c)
            c.pull = 0
            c.movedAt = .now
            c.splashAt = .now
        case .incoming(let id, let after):
            DispatchQueue.main.asyncAfter(deadline: .now() + min(max(after.isFinite ? after : 0, 0), 1)) { [weak self] in
                guard let c = card(id) else { return }
                self?.putBack(c)
                c.splashAt = .now
            }
        case .flip(let by): flip(by.signum())
        case .board, .shape, .model, .craft, .found, .sized, .replaced: break
        }
    }

    private func putBack(_ c: Card) {
        c.pull = 0
        guard c.isOut else { return }
        c.isOut = false
        c.movedAt = .now
        if patch.card === c { unpatch(c, after: 1.6) }
        if stale { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.redrawLabels() } }
    }

    // MARK: Any window

    func setAnywhere(_ on: Bool) {
        if on, !anywhere, !UserDefaults.standard.bool(forKey: "agreedAnywhere") { asksAnywhere = true; return }
        anywhere = on
        UserDefaults.standard.set(on, forKey: "anywhere")
        if on, !Screen.allowed { Screen.ask() }
        look()
    }

    func agreeAnywhere() {
        UserDefaults.standard.set(true, forKey: "agreedAnywhere")
        agreed = true
        UserDefaults.standard.set(true, forKey: "agreed")
        setAnywhere(true)
    }

    /// Decides what the phone sees: this page when it's in front, otherwise whatever is.
    private func look() {
        let was = live
        live = anywhere && Self.tryout == nil && connected && !NSApp.isActive || pretend != nil && connected
        guard live != was else { return }
        unpatch()
        loose = []
        guard live else { sizes = [:]; screen.stop(); schedule(); return }
        shaper.warmUp()
        if let pretend { return screen.see(pretend) }
        guard let id = NSScreen.screens.first?.id else { return }
        screen.start(id, hiding: patch.window)
    }

    private func sendScreen() {
        guard live, let picture = screen.picture, let id = NSScreen.screens.first?.id else { return }
        // Never swap the page under a thumb. It's sent again as soon as they let go.
        guard !loose.contains(where: { $0.pull > 0 }) else { return DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.sendScreen() } }
        unpatch()
        loose = []
        skim(picture)
        let mm = CGDisplayScreenSize(id), w = Float(mm.width / 1000), h = Float(mm.height / 1000)
        guard w > 0 else { problem = "This display won't say how big it is, so the phone can't find it."; return }
        Task {
            guard let jpeg = await Task.detached(operation: { NSBitmapImageRep(cgImage: Maker.shrink(picture, to: 1800)).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) }).value, live else { return }
            link.send(.board(id: UUID(), jpeg: jpeg, width: w, height: h, items: [], place: [w / 2, h / 2, Float(id)], live: true))
            forgotten(but: [])
            // A phone that dropped off and came back needs its things again.
            for c in all where c.isOut {
                if c.craft != nil { sendBest(c) } else if let m = c.model { link.send(.model(item: c.id, model: m)) } else if let s = c.shape { link.send(.shape(item: c.id, s)) }
            }
        }
    }

    private func find(_ id: UUID, at p: SIMD2<Double>) {
        guard live, let picture = screen.picture, (0...1).contains(p.x), (0...1).contains(p.y), let display = NSScreen.screens.first else { return link.send(.found(item: id, nil)) }
        Task {
            typealias Seen = (found: Finder.Found, cutout: Cutout, lifted: Finder.Lifted, png: Data?, photo: CGImage?, area: CGRect, patch: (empty: CGImage, object: CGImage)?)
            let seen: Seen? = await Task.detached {
                guard let f = await Finder.find(at: p, in: picture), let (cutout, lifted) = Cutout.from(f) else { return nil }
                let bounds = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
                // Claude gets the object with a little of what's around it, not the screen.
                let near = f.rect.insetBy(dx: -f.rect.width * 0.12 - 8, dy: -f.rect.height * 0.12 - 8).integral.intersection(bounds)
                let area = f.rect.insetBy(dx: -f.rect.width * 0.25, dy: -f.rect.height * 0.25).integral.intersection(bounds)
                return (f, cutout, lifted, cutout.png, picture.cropping(to: near), area, Cutout.patch(picture, f, area: area))
            }.value
            guard live, let seen else { return link.send(.found(item: id, nil)) }
            let w = CGFloat(picture.width), h = CGFloat(picture.height), c = Card(id: id, name: "From your screen", cutout: seen.cutout)
            c.photo = seen.photo
            c.lifted = seen.lifted
            loose = [c]
            if let p = seen.patch {
                let a = seen.area, o = seen.found.rect, k = display.frame.width / w
                let inner = CGRect(x: (o.minX - a.minX) / a.width, y: (o.minY - a.minY) / a.height, width: o.width / a.width, height: o.height / a.height)
                patch.cover(c, Page(empty: p.empty, objects: p.object, rects: [id: inner]),
                            at: CGRect(x: display.frame.minX + a.minX * k, y: display.frame.maxY - a.maxY * k, width: a.width * k, height: a.height * k))
            }
            let square = seen.lifted.region, r = [square.minX / w, square.minY / h, square.width / w, square.height / h].map(Float.init)
            link.send(.found(item: id, .init(id: id, name: c.name, rect: r, cutout: seen.png, feet: seen.lifted.feet)))
            // A second later it gets a proper shape, usually before it's all the way out.
            Task {
                guard let png = seen.png, let shape = await shaper.shape(png), c.model == nil, all.contains(where: { $0 === c }) else { return }
                c.shape = shape
                link.send(.shape(item: id, shape))
                size(c)
            }
            // Reading the page takes a moment longer than finding the thing, so its real size follows.
            let window = Self.window(at: CGPoint(x: seen.found.rect.midX / w * display.frame.width, y: seen.found.rect.midY / h * display.frame.height))
            let earlier = window.flatMap { sizes[$0.title] } ?? [], k = w / display.frame.width
            c.reading = Task {
                let read = await Task.detached { () -> Finder.Reading in
                    guard let (part, at) = Self.crop(picture, window?.frame, k) else { return .init() }
                    return Finder.reading(Finder.words(part), around: seen.found.rect.offsetBy(dx: -at.x, dy: -at.y), title: window?.title, earlier: earlier)
                }.value
                // Only the lines about size are passed on, never the rest of the page.
                c.printed = read.size
                c.usual = read.usual
                c.hint = read.lines.joined(separator: ". ")
                size(c)
            }
        }
    }

    /// Tells the phone how big its picture of this is, as far as anyone knows.
    private func size(_ c: Card) {
        guard c.model == nil else { return }
        if let side = c.side { link.send(.sized(item: c.id, side: side, sure: true)) } else if let u = c.usual { link.send(.sized(item: c.id, side: u / 0.76, sure: false)) }
    }

    /// Sizes are often further down a page than the picture. So while a phone is looking, each part of a page that scrolls by is
    /// read for them, and they're kept until it stops looking, by the window's title. They never leave this Mac unless their thing is pulled out.
    @ObservationIgnored private var sizes: [String: [String]] = [:]
    @ObservationIgnored private var skimming = false
    private func skim(_ picture: CGImage) {
        guard !skimming, let display = NSScreen.screens.first, let window = Self.window(at: CGPoint(x: display.frame.width / 2, y: display.frame.height / 2)), !window.title.isEmpty else { return }
        skimming = true
        let k = CGFloat(picture.width) / display.frame.width
        Task {
            let lines = await Task.detached(priority: .utility) { Self.crop(picture, window.frame, k).map { Finder.read($0.0).filter { Sizes($0) != nil } } ?? [] }.value
            skimming = false
            guard live, !lines.isEmpty else { return }
            if sizes.count > 30 { sizes = [:] }
            sizes[window.title] = Array((lines + (sizes[window.title] ?? []).filter { !lines.contains($0) }).prefix(24))
        }
    }

    /// The part of the screen in a window, and where that starts, in pixels.
    nonisolated private static func crop(_ picture: CGImage, _ frame: CGRect?, _ k: CGFloat) -> (CGImage, CGPoint)? {
        let all = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
        let r = (frame.map { CGRect(x: $0.minX * k, y: $0.minY * k, width: $0.width * k, height: $0.height * k) } ?? all).integral.intersection(all)
        return picture.cropping(to: r).map { ($0, r.origin) }
    }

    /// The front window here, in points from the top left of the main display.
    private static func window(at p: CGPoint) -> (frame: CGRect, title: String)? {
        let mine = ProcessInfo.processInfo.processIdentifier
        for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? [] {
            guard (w[kCGWindowLayer] as? Int) == 0, (w[kCGWindowOwnerPID] as? Int32) != mine, let d = w[kCGWindowBounds] as? [String: CGFloat],
                  let r = CGRect(dictionaryRepresentation: d as CFDictionary), r.contains(p) else { continue }
            return (r, w[kCGWindowName] as? String ?? "")
        }
        return nil
    }

    /// Pulled right out: it joins the user's shelf and Claude starts on it.
    private func keep(_ c: Card) {
        loose.removeAll { $0 === c }
        stock(c)
        guard let photo = c.photo else { return }
        let folder = Self.library.appending(path: c.id.uuidString, directoryHint: .isDirectory)
        Task {
            do {
                try await Task.detached {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try Studio.save(photo, to: folder.appending(path: "photo.png"))
                }.value
                c.folder = folder
                c.photo = nil
                build(c)
            } catch { problem = "Couldn't save that picture: \(error.localizedDescription)" }
        }
    }

    private func unpatch() { if patch.card != nil { patch.hide() } }
    private func unpatch(_ c: Card, after s: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
            guard let self, patch.card === c, !c.isOut, c.pull == 0 else { return }
            patch.view(hidden: true)
        }
    }

    /// A picture to use as the screen, for checks.
    @ObservationIgnored private lazy var pretend: CGImage? = {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--screen"), args.count > i + 1 { return Self.whole(URL(fileURLWithPath: args[i + 1])) }
        #endif
        return nil
    }()
    nonisolated private static func whole(_ url: URL) -> CGImage? { CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } }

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
        guard connected, !live, let page, shown.width > 10, window != nil || Self.tryout != nil, let screen = window?.screen ?? .main, let id = screen.id else { return }
        // The phone needs the page's real size to judge distance, so ask the display how big it is.
        let mm = CGDisplayScreenSize(id)
        guard mm.width > 0 else { problem = "This display won't say how big it is, so the phone can't find it."; return }
        let metres = Float(mm.width / screen.frame.width / 1000)
        guard let jpeg = page.jpeg() else { problem = "Couldn't prepare the page for your phone."; return }
        let items = cards.compactMap { c in page.rects[c.id].map { r in
            LinkMessage.Item(id: c.id, name: c.name, rect: [r.minX, r.minY, r.width, r.height].map(Float.init), cutout: c.cutout.png)
        } }
        let f = window?.frame ?? screen.frame, place = [f.midX - screen.frame.minX, screen.frame.maxY - f.midY].map { Float($0) * metres } + [Float(id)]
        link.send(.board(id: UUID(), jpeg: jpeg, width: Float(shown.width) * metres, height: Float(shown.height) * metres, items: items, place: place, live: false))
        forgotten(but: items.map(\.id))
        for c in cards { if let m = c.model { link.send(.model(item: c.id, model: m)) } }
    }

    private func layOut() {
        guard shown.width > 10, shown.height > 10 else { return }
        page = Page.draw(cards, shelves: shelves.map(\.name), active: pages.indices.contains(turn) ? pages[turn].shelf : 0, size: shown)
        schedule()
    }

    // MARK: Cards

    private static let library = tryout ?? URL.applicationSupportDirectory.appending(path: "Pluck/things", directoryHint: .isDirectory)
    /// `--things <folder>` keeps things there instead and shows only those, so checks never touch the real ones, or watch the real screen.
    private static let tryout: URL? = {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--things"), args.count > i + 1 { return URL(fileURLWithPath: args[i + 1], isDirectory: true) }
        #endif
        return nil
    }()

    /// Slow work happens off the main thread, so the window and the pairing code appear at once.
    private func load() async {
        let files = FileManager.default
        func made(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
        let saved = ((try? files.contentsOfDirectory(at: Self.library, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)) ?? []).sorted { made($0) > made($1) }
        struct Listing: Decodable { struct Thing: Decodable { var file, name, color: String }; var name: String; var things: [Thing] }
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json"), let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode([Listing].self, from: data) else { problem = "The furniture list is missing. Try reinstalling Pluck."; return }
        for listing in Self.tryout == nil || saved.isEmpty ? catalog : [] {
            // The first shelf appears right away. The rest fill in behind it.
            let found = await withTaskGroup(of: (Int, Cutout, Model, SIMD3<Float>)?.self) { group in
                for (i, t) in listing.things.enumerated() {
                    group.addTask {
                        guard let url = Bundle.main.url(forResource: t.file, withExtension: "json"), let data = try? Data(contentsOf: url),
                              var m = try? JSONDecoder().decode(Model.self, from: data) else { return nil }
                        m.camera = .init(yaw: 32, pitch: 12)
                        guard let cutout = Cutout.from(m, backdrop: Self.color(t.color)), let b = Mesher.bounds(Mesher.build(m)) else { return nil }
                        return (i, cutout, m, b.high - b.low)
                    }
                }
                var found: [(Int, Cutout, Model, SIMD3<Float>)] = []
                for await one in group { if let one { found.append(one) } }
                return found.sorted { $0.0 < $1.0 }
            }
            let cards = found.map { i, cutout, m, size in
                let c = Card(id: Self.id(for: listing.things[i].file), name: listing.things[i].name, cutout: cutout)
                c.set(m, size: size)
                return c
            }
            guard !cards.isEmpty else { continue }
            shelves.append(Shelf(name: listing.name, cards: cards))
            if shelves.count == 1 { layOut() }
        }
        var mine: [Card] = []
        for folder in saved {
            let photo = folder.appending(path: "photo.png")
            guard let cutout = await Task.detached(operation: { Self.image(CGImageSourceCreateWithURL(photo as CFURL, nil)).flatMap { Cutout.from($0) } }).value else { continue }
            let c = Card(id: UUID(uuidString: folder.lastPathComponent) ?? UUID(), name: "Your photo", cutout: cutout)
            c.folder = folder
            if let m = try? JSONDecoder().decode(Model.self, from: Data(contentsOf: folder.appending(path: "model.json"))) {
                c.name = m.name
                c.set(m, size: await Card.measure(m))
            }
            if let (made, name, size) = await Task.detached(operation: { (try? Data(contentsOf: folder.appending(path: "craft.bin"))).flatMap { d in Craft(d).map { (d, $0.name, $0.size) } } }).value {
                c.set(made, name: name, size: size)
            }
            mine.append(c)
        }
        for c in mine.reversed() { stock(c) }
        // Checks can run while the Mac is locked, when windows never get a size.
        if Self.tryout != nil, shown == .zero { shown = CGSize(width: 1100, height: 714) }
        if shelves.count == 1 { layOut() }
        redrawLabels()
        loaded = true
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--build") { agreed = true }
        if let i = args.firstIndex(of: "--add"), args.count > i + 1 { agreed = true; open(URL(fileURLWithPath: args[i + 1])) }
        #endif
    }

    /// Puts one of the user's own things at the front of their shelf, which exists only once there's something on it.
    private func stock(_ c: Card) {
        if shelves.last?.name != Self.yours { shelves.append(Shelf(name: Self.yours, cards: [])) }
        shelves[shelves.count - 1].cards.insert(c, at: 0)
    }

    nonisolated private static func color(_ hex: String) -> SIMD3<Double> {
        let v = Int(hex.dropFirst(), radix: 16) ?? 0x808080
        return SIMD3(Double(v >> 16 & 255), Double(v >> 8 & 255), Double(v & 255)) / 255
    }

    /// Always the same id for the same thing, so a phone still knows its chair after this app restarts.
    nonisolated private static func id(for file: String) -> UUID {
        var b = Array(SHA256.hash(data: Data(file.utf8)).prefix(16))
        b[6] = b[6] & 0x0f | 0x80; b[8] = b[8] & 0x3f | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    /// Reads a picture at a sensible size, however big the file is.
    nonisolated static func image(_ source: CGImageSource?) -> CGImage? {
        guard let source else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                               kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary)
    }

    private func add(_ read: @escaping @Sendable () -> CGImage?) {
        guard loaded else { problem = "Still opening. Try again in a moment."; return }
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
                stock(c)
                turn = pages.firstIndex { $0.shelf == shelves.count - 1 } ?? turn
                layOut()
                build(c)
            }
        }
    }

    // MARK: Building with Claude

    /// The user has said yes, once, to sending photos to Claude.
    @ObservationIgnored private var agreed = UserDefaults.standard.bool(forKey: "agreed")

    /// Joins the line for a quick version, then the one for the workshop. One of each runs at a time, so a pile of photos can't burn
    /// through someone's plan at once, and a new thing never waits for another's best version.
    func build(_ c: Card) {
        guard c.folder != nil, building !== c, crafting !== c, !(line + bench).contains(where: { $0 === c }) else { return }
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
                await c.reading?.value
                try await self?.sketch(c, photo, only: Maker.hasWorkshop)
            } catch { if !Task.isCancelled, c.model == nil, !Maker.hasWorkshop { c.failure = error.localizedDescription } }
            if Maker.hasWorkshop, !Task.isCancelled { self?.bench.append(c) } else { c.startedBuilding = nil }
            self?.building = nil
            self?.next()
            self?.nextCraft()
        }
    }

    /// `only` the rough one, when the workshop will do better than a careful one.
    private func sketch(_ c: Card, _ photo: URL, only: Bool) async throws {
        let printed = c.printed, page = PageMatch()
        var maker = Maker()
        maker.onlySketch = only
        _ = try await maker.make(photo: photo, hint: c.hint) { [weak self] m, _ in
            let m = printed.flatMap { page.fit(m, to: $0) } ?? m
            Task { let size = await Card.measure(m); await self?.arrived(m, size: size, for: c) }
        }
    }

    private func nextCraft() {
        guard crafting == nil, !bench.isEmpty else { return }
        let c = bench.removeFirst()
        guard let photo = c.folder?.appending(path: "photo.png"), let tools = Bundle.main.resourceURL?.appending(path: "workshop") else { return nextCraft() }
        crafting = c
        c.work = Task { [weak self] in
            do {
                let picture = await Task.detached { () -> (CGImage, CGImage?)? in
                    guard let i = Self.image(CGImageSourceCreateWithURL(photo as CFURL, nil)) else { return nil }
                    return (i, await Finder.outline(i))
                }.value
                guard let picture else { throw Maker.Failure.badPhoto }
                try await Maker().craft(photo: picture.0, cutout: picture.1, hint: c.hint, size: c.printed, tools: tools) { m, data in await self?.arrived(m, data, for: c) }
            } catch {
                // No luck in the workshop: the careful one without it is the next best thing.
                if !Task.isCancelled, c.craft == nil {
                    do { try await self?.sketch(c, photo, only: false) } catch { if !Task.isCancelled, c.model == nil { c.failure = error.localizedDescription } }
                }
            }
            c.startedBuilding = nil
            self?.crafting = nil
            self?.nextCraft()
        }
    }

    private func arrived(_ m: Model, size: SIMD3<Float>?, for c: Card) {
        guard all.contains(where: { $0 === c }) else { return }
        c.set(m, size: size)
        c.name = m.name
        if let folder = c.folder { try? JSONEncoder().encode(m).write(to: folder.appending(path: "model.json")) }
        link.send(.model(item: c.id, model: m))
        redrawLabels()
    }

    /// The best version is a few megabytes, so it only goes to the phone once something is being pulled.
    private func sendBest(_ c: Card) {
        guard let craft = c.craft, !c.sent, connected else { return }
        c.sent = true
        link.send(.craft(item: c.id, craft))
    }

    /// The phone lets go of whatever isn't on the page or out in the room, so it will need the best version of those again.
    private func forgotten(but page: [UUID]) { for c in all where !c.isOut && !page.contains(c.id) { c.sent = false } }

    private func arrived(_ m: Craft, _ data: Data, for c: Card) {
        guard all.contains(where: { $0 === c }) else { return }
        c.set(data, name: m.name, size: m.size)
        if let folder = c.folder { try? data.write(to: folder.appending(path: "craft.bin"), options: .atomic) }
        if c.isOut || c.pull > 0 { sendBest(c) }
        redrawLabels()
    }

    func remove(_ c: Card) {
        c.work?.cancel()
        line.removeAll { $0 === c }
        bench.removeAll { $0 === c }
        for i in shelves.indices { shelves[i].cards.removeAll { $0 === c } }
        shelves.removeAll { $0.cards.isEmpty }
        turn = min(turn, max(pages.count - 1, 0))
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

extension NSScreen {
    var id: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}

/// Remembers that one version of a thing matched its page's size, so the others are made to as well.
private final class PageMatch: @unchecked Sendable {
    private let lock = NSLock()
    private var sure = false
    func fit(_ m: Model, to s: Sizes) -> Model? {
        lock.withLock {
            guard let fitted = m.fitted(to: s, sure: sure) else { return nil }
            sure = true
            return fitted
        }
    }
}
