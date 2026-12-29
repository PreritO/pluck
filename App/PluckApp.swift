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
    @State private var showClips = false

    var body: some View {
        ZStack {
            StageView(model: model).ignoresSafeArea()
            VStack {
                if model.showStats {
                    Text(model.stats).font(.caption.monospaced()).padding(8)
                        .background(.black.opacity(0.6), in: .rect(cornerRadius: 8))
                }
                if let prompt = model.recorder.prompt {
                    Text(prompt).font(.system(size: 54, weight: .heavy, design: .rounded))
                        .shadow(radius: 12).padding(.top, 40)
                }
                Spacer()
                if let hint = model.hint {
                    Text(hint).font(.headline).multilineTextAlignment(.center)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .background(.ultraThinMaterial, in: .capsule)
                        .transition(.opacity)
                }
                HStack {
                    Button("Bring it back", systemImage: "arrow.counterclockwise") { model.bringBack() }
                    Spacer()
                    Menu("Tools", systemImage: "ellipsis") {
                        Toggle("Show stats", isOn: $model.showStats)
                        Button("Record test clips", systemImage: "record.circle") { showClips = true }
                    }
                }
                .labelStyle(.iconOnly).font(.title2).tint(.white).padding(24)
            }
            .animation(.easeInOut(duration: 0.25), value: model.hint)
        }
        .confirmationDialog("Record three short clips", isPresented: $showClips, titleVisibility: .visible) {
            Button("Start (41 seconds)") { model.recorder.recordAll() }
        } message: {
            Text("Follow the words on screen. In the last clip, wave and point but never pinch. Clips stay on this phone until you copy them to your Mac.")
        }
        .alert("Camera is off for Pluck", isPresented: $model.cameraDenied) {
            Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
            Button("Not now", role: .cancel) {}
        }
    }
}
