import AppKit
import CoreImage.CIFilterBuiltins
import PluckCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct PluckMacApp: App {
    @State private var model = Board()
    var body: some Scene {
        Window("Pluck", id: "main") {
            BoardView(model: model).frame(minWidth: 720, minHeight: 460)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 850)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Picture…") { model.choose() }.keyboardShortcut("o")
                Button("Show Pairing Code") { model.showCode = true }.keyboardShortcut("k")
                Divider()
                AnywhereSwitch(model: model)
            }
            CommandMenu("Shelves") {
                Button("Next") { model.flip(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                Button("Previous") { model.flip(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Divider()
                ForEach(Array(model.shelves.enumerated()), id: \.offset) { i, s in Button(s.name) { model.open(shelf: i) } }
            }
            CommandGroup(replacing: .pasteboard) { Button("Paste Picture") { model.paste() }.keyboardShortcut("v") }
        }
        // Stays reachable while you're in another app.
        MenuBarExtra("Pluck", systemImage: "hand.pinch") {
            AnywhereSwitch(model: model)
            Divider()
            OpenPage(model: model)
            Button("Quit Pluck") { NSApp.terminate(nil) }
        }
    }
}

struct AnywhereSwitch: View {
    let model: Board
    var body: some View {
        Toggle("Pull Things Out of Any App", isOn: .init(get: { model.anywhere }, set: { on in
            // The question needs the page in front of the user.
            if on { NSApp.activate() }
            model.setAnywhere(on)
        }))
    }
}

struct OpenPage: View {
    let model: Board
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Open the Furniture Page") { openWindow(id: "main"); NSApp.activate() }
        Button("Show Pairing Code") { openWindow(id: "main"); NSApp.activate(); model.showCode = true }
    }
}

struct BoardView: View {
    @Bindable var model: Board
    @State private var dropping = false

    var body: some View {
        ZStack {
            Color(red: 0.955, green: 0.93, blue: 0.885)
            PageSurface(model: model).onGeometryChange(for: CGSize.self) { $0.size } action: { model.shown = $0 }
            GeometryReader { g in
                // The names themselves are part of the page picture. These catch the clicks.
                ForEach(Array((model.page?.tabs ?? []).enumerated()), id: \.offset) { i, r in
                    if model.shelves.indices.contains(i) {
                        Button { model.open(shelf: i) } label: { Color.clear.contentShape(.rect) }
                            .buttonStyle(.plain).accessibilityLabel(model.shelves[i].name)
                            .frame(width: r.width * g.size.width, height: r.height * g.size.height)
                            .position(x: r.midX * g.size.width, y: r.midY * g.size.height)
                    }
                }
                ForEach(model.cards) { card in
                    if let r = model.page?.rects[card.id] {
                        CardOverlay(card: card, model: model)
                            .frame(width: r.width * g.size.width, height: r.height * g.size.height)
                            .position(x: r.midX * g.size.width, y: r.midY * g.size.height)
                    }
                }
            }
            if dropping { RoundedRectangle(cornerRadius: 14).strokeBorder(.orange, lineWidth: 5).padding(6) }
            if model.showCode { PairingCard(model: model) }
        }
        .ignoresSafeArea()
        .background(WindowFinder { window in
            model.window = window
            // A bigger page is easier for the phone to find.
            if let window, let screen = window.screen { window.setFrame(screen.visibleFrame, display: true) }
        })
        .onDrop(of: [.image, .fileURL, .url], isTargeted: $dropping) { model.drop($0) }
        .alert("Build this in 3D with Claude?", isPresented: .init(get: { model.asking != nil }, set: { if !$0 { model.asking = nil } }), presenting: model.asking) { card in
            Button("Build in 3D") { model.agree(to: card) }
            Button("Not now", role: .cancel) {}
        } message: { _ in
            Text("This sends the photo to Anthropic through Claude Code on this Mac, and uses your own plan. It takes a few minutes. Pluck only asks once.")
        }
        .alert("Pull things out of any app?", isPresented: $model.asksAnywhere) {
            Button("Turn On") { model.agreeAnywhere() }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("While another app is in front, your paired iPhone gets a live picture of this screen over your own Wi-Fi, encrypted. When you pull something out, only its picture and any size printed near it go to Anthropic, through Claude Code on this Mac and your own plan. macOS will ask you to allow screen recording. Turn it off any time in the menu bar.")
        }
        .alert("Pluck", isPresented: .init(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {} message: {
            Text(model.problem ?? "")
        }
    }
}

/// Progress and controls on top of a card. Kept small, because the phone is looking at this page.
struct CardOverlay: View {
    let card: Card
    let model: Board
    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear.contentShape(.rect)
            if let failure = card.failure {
                HStack {
                    Text(failure).lineLimit(2)
                    Button("Try again") { model.build(card) }
                }
                .modifier(Pill())
            } else if let began = card.startedBuilding {
                TimelineView(.periodic(from: began, by: 1)) { t in
                    let s = max(0, Int(t.date.timeIntervalSince(began)))
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(card.model == nil && card.craft == nil ? "Building in 3D" : "Ready, adding detail").lineLimit(1)
                        Text(String(format: "%d:%02d", s / 60, s % 60)).monospacedDigit().fixedSize().opacity(0.6)
                    }
                    .modifier(Pill())
                }
            } else if card.waiting {
                Text("Next in line").modifier(Pill())
            } else if card.model == nil && card.craft == nil {
                Button("Build in 3D") { model.build(card) }.modifier(Pill())
            }
        }
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button { model.remove(card) } label: { Image(systemName: "xmark").font(.body.bold()).frame(width: 30, height: 30).background(.black.opacity(0.55), in: .circle) }
                    .buttonStyle(.plain).foregroundStyle(.white).padding(10).accessibilityLabel("Remove \(card.name)")
            }
        }
        .onHover { hovering = $0 }
    }

    struct Pill: ViewModifier {
        func body(content: Content) -> some View {
            content.font(.callout.weight(.medium)).foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.72), in: .capsule).environment(\.colorScheme, .dark).padding(12)
        }
    }
}

struct PairingCard: View {
    let model: Board
    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: Self.qr(model.code.text)).interpolation(.none).resizable().frame(width: 260, height: 260)
                .padding(16).background(.white, in: .rect(cornerRadius: 18))
            Text("Open Pluck on your iPhone and point it here").font(.title2.weight(.semibold))
            Text("Drop or paste any picture on this page and Claude builds it in 3D").foregroundStyle(.secondary)
            Toggle("Also pull things out of any other app", isOn: .init(get: { model.anywhere }, set: { model.setAnywhere($0) })).toggleStyle(.switch)
            Button(model.connected ? "Done" : "Hide for now") { model.showCode = false }
        }
        .padding(34)
        .background(.ultraThickMaterial, in: .rect(cornerRadius: 28))
        .environment(\.colorScheme, .dark)
    }

    static func qr(_ text: String) -> NSImage {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let ci = f.outputImage else { return NSImage() }
        let rep = NSCIImageRep(ciImage: ci)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

struct WindowFinder: NSViewRepresentable {
    let found: (NSWindow?) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { found(v.window) }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}
