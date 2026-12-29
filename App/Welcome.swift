import SwiftUI

/// What to do, before the camera asks for permission.
struct Welcome: View {
    let start: () -> Void
    private let ink = Color(red: 0.12, green: 0.10, blue: 0.09)

    var body: some View {
        ZStack {
            Color(red: 0.955, green: 0.93, blue: 0.885).ignoresSafeArea()
            GeometryReader { g in
                let r = g.size.width * 0.62
                ZStack {
                    Circle().fill(Color(red: 0.93, green: 0.45, blue: 0.25)).frame(width: r * 1.7).position(x: g.size.width * 0.95, y: r * 0.1)
                    Circle().fill(ink).frame(width: r * 0.34).position(x: g.size.width * 0.52, y: r * 0.72)
                }
            }
            .ignoresSafeArea().accessibilityHidden(true)
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(alignment: .leading, spacing: -22) { Text("Pull"); Text("things"); Text("out.") }
                        .font(.system(size: 72, weight: .black)).kerning(-2)
                        .padding(.top, 190).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                    step("laptopcomputer", "Open Pluck on your Mac", "Point your phone at the code it shows.")
                    step("hand.tap", "Hold your thumb on something", "Then pull your phone back, towards you.")
                    step("sofa", "Let go over the floor", "It lands at its real size. Walk around it.")
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 28).padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom) {
                Button(action: start) {
                    Text("Start").font(.title3.bold()).frame(maxWidth: .infinity).padding(.vertical, 18)
                        .foregroundStyle(.white).background(ink, in: .capsule)
                }
                .padding(.horizontal, 28).padding(.bottom, 12)
            }
        }
        .foregroundStyle(ink)
        .environment(\.colorScheme, .light)
    }

    private func step(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon).font(.title2.weight(.semibold)).frame(width: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).opacity(0.7)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Four corners to line the Mac's code up in.
struct CodeFrame: View {
    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height) * 0.62
            Corners().stroke(.white, style: .init(lineWidth: 6, lineCap: .round))
                .shadow(color: .black.opacity(0.35), radius: 8)
                .frame(width: s, height: s)
                .position(x: g.size.width / 2, y: g.size.height / 2)
        }
        .accessibilityHidden(true)
    }

    private struct Corners: Shape {
        func path(in r: CGRect) -> Path {
            let round = r.width * 0.13, arm = r.width * 0.24
            return Path { p in
                for (x, y) in [(r.minX, r.minY), (r.maxX, r.minY), (r.maxX, r.maxY), (r.minX, r.maxY)] {
                    let dx: CGFloat = x == r.minX ? 1 : -1, dy: CGFloat = y == r.minY ? 1 : -1
                    p.move(to: CGPoint(x: x, y: y + dy * arm))
                    p.addLine(to: CGPoint(x: x, y: y + dy * round))
                    p.addQuadCurve(to: CGPoint(x: x + dx * round, y: y), control: CGPoint(x: x, y: y))
                    p.addLine(to: CGPoint(x: x + dx * arm, y: y))
                }
            }
        }
    }
}
