import SwiftUI

@main
struct PluckApp: App {
    @State private var model = Session()
    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
                .preferredColorScheme(.dark)
        }
    }
}

struct ContentView: View {
    @Bindable var model: Session

    var body: some View {
        ZStack {
            StageView(model: model).ignoresSafeArea()
            if model.pairing, !model.welcoming { CodeFrame().allowsHitTesting(false) }
            if let p = model.pullCue, !model.filming {
                PullCue().position(x: p.x, y: max(p.y - 150, 130)).ignoresSafeArea().allowsHitTesting(false)
            }
            VStack {
                if model.showStats {
                    Text(model.stats).font(.caption.monospaced()).padding(8)
                        .background(.black.opacity(0.6), in: .rect(cornerRadius: 8))
                }
                if let hint = model.trouble ?? model.hint, !model.filming {
                    Text(hint).font(.headline).multilineTextAlignment(.center)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .background(.ultraThinMaterial, in: .capsule)
                        .transition(.opacity)
                }
                Spacer()
                HStack {
                    if model.anyOut, !model.filming {
                        Button { model.bringBack() } label: { RoundIcon(name: "laptopcomputer.and.arrow.down") }
                            .accessibilityLabel("Send everything back to the Mac")
                    }
                    Spacer()
                    Menu {
                        Button("How it works", systemImage: "questionmark.circle") { model.welcoming = true }
                        Toggle("Hide hints for filming", isOn: $model.filming)
                        Toggle("Show stats", isOn: $model.showStats)
                    } label: { RoundIcon(name: "ellipsis").opacity(model.filming ? 0.02 : 1) }
                        .accessibilityLabel("Options")
                }
                .padding(20)
            }
            .animation(.easeInOut(duration: 0.25), value: model.trouble ?? model.hint)
            .opacity(model.welcoming ? 0 : 1)
            if model.welcoming { Welcome { model.welcomed() }.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(.spring(duration: 0.5), value: model.welcoming)
        .alert("Camera is off for Pluck", isPresented: $model.cameraDenied) {
            Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
            Button("Not now", role: .cancel) {}
        }
    }
}

/// A button face big enough to hit with a thumb.
struct RoundIcon: View {
    let name: String
    var body: some View {
        Image(systemName: name).font(.title2.weight(.semibold)).foregroundStyle(.white)
            .frame(width: 60, height: 60).background(.black.opacity(0.35), in: .circle).contentShape(.circle)
    }
}

/// Arrows running down the glass, toward the person holding the phone.
struct PullCue: View {
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.animation(paused: still)) { time in
            let beat = time.date.timeIntervalSinceReferenceDate * 1.6
            VStack(spacing: -6) {
                ForEach(0..<3) { i in
                    Image(systemName: "chevron.down").font(.system(size: 40, weight: .heavy))
                        .opacity(still ? 1 : 0.25 + 0.75 * max(0, cos((beat - Double(i) * 0.22) * 2 * .pi)))
                }
            }
            .foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 6)
        }
        .accessibilityHidden(true)
    }
}
