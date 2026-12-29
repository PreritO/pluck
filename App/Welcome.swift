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
                    step("hand.tap", "Hold your thumb on something", "Point your phone at any screen: a shop, a photo, a video.")
                    step("arrow.down.backward.and.arrow.up.forward", "Pull your phone back", "When it buzzes, pull towards you. It pops out.")
                    step("sofa", "Let go over the floor or a table", "Walk around it. Pinch if the size looks off.")
                    step("laptopcomputer", "Have a Mac?", "Point at the code in Pluck for Mac, and Claude rebuilds what you pull out in full 3D.")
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
