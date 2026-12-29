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
            VStack {
                if model.showStats {
                    Text(model.stats).font(.caption.monospaced()).padding(8)
                        .background(.black.opacity(0.6), in: .rect(cornerRadius: 8))
                }
                if let hint = model.hint, !model.filming {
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
                        Toggle("Hide hints for filming", isOn: $model.filming)
                        Toggle("Show stats", isOn: $model.showStats)
                    } label: { RoundIcon(name: "ellipsis").opacity(model.filming ? 0.02 : 1) }
                        .accessibilityLabel("Options")
                }
                .padding(20)
            }
            .animation(.easeInOut(duration: 0.25), value: model.hint)
        }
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
