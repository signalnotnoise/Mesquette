import SwiftUI

/// Keep the studio mounted while the shared session prepares its first load.
struct AppLaunchView<Content: View>: View {
    let content: Content
    @State private var showSplash = true

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ZStack {
            content
                .opacity(showSplash ? 0 : 1)
                .accessibilityHidden(showSplash)
                .allowsHitTesting(!showSplash)
            if showSplash {
                SplashView { showSplash = false }
            }
        }
        .tint(.mqAccent)
    }
}

struct SplashView: View {
    let onFinished: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now
    @State private var fraction = 0.0

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            if reduceMotion {
                mark(progress: 1)
            } else {
                TimelineView(.explicit((0...35).map { start.addingTimeInterval(Double($0) / 30) })) { timeline in
                    mark(progress: min(1, max(0, timeline.date.timeIntervalSince(start) / 1.15)))
                }
                .allowsHitTesting(false)
            }
            Text(AppIdentity.name)
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(Color.mqTextPrimary)
                .accessibilityAddTraits(.isHeader)
            if fraction > 0 && fraction < 1 {
                ProgressView(value: fraction)
                    .frame(maxWidth: 200)
                Text("Downloading model… \(Int(fraction * 100))%")
                    .monospacedDigit()
            } else {
                Text("Preparing engine…")
            }
            Button("Skip", action: onFinished)
            Spacer()
            Text(AppIdentity.copyrightCredit)
                .font(.caption)
                .multilineTextAlignment(.center)
        }
        .font(.callout)
        .foregroundStyle(Color.mqTextSecondary)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.mqBackground.ignoresSafeArea())
        .task {
            guard !RuntimeLaunchContext.isXcodePreview else { return }
            await GenerationSessionStore.shared.waitUntilLoadFinishes { value in
                Task { @MainActor in fraction = max(fraction, value) }
            }
            guard !Task.isCancelled else { return }
            onFinished()
        }
    }

    private func mark(progress: Double) -> some View {
        ZStack {
            Image("BrandLogoMiddle")
                .resizable()
                .scaledToFit()
                .opacity(max(0, (progress - 0.62) / 0.38))
            Image("BrandLogoFront")
                .resizable()
                .scaledToFit()
                .opacity(max(0, (progress - 0.88) / 0.12))
            if progress < 1 {
                Canvas { context, size in
                    let ease = 1 - pow(1 - progress, 3)
                    for point in Self.dust {
                        let x = (point.origin.x + (point.target.x - point.origin.x) * ease) * size.width
                        let y = (point.origin.y + (point.target.y - point.origin.y) * ease) * size.height
                        context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 2.3, height: 2.3)),
                                     with: .color(.mqTextSecondary))
                    }
                }
                .opacity(min(1, (1 - progress) * 4))
            }
        }
        .frame(width: 208, height: 208)
        .accessibilityHidden(true)
    }

    /// Fixed samples of the M face keep the particle field stable between frames.
    private static let dust: [(origin: CGPoint, target: CGPoint)] = {
        let outline = Path { path in
            path.addLines([CGPoint(x: 0.17, y: 0.29), CGPoint(x: 0.31, y: 0.29),
                           CGPoint(x: 0.50, y: 0.47), CGPoint(x: 0.67, y: 0.31),
                           CGPoint(x: 0.82, y: 0.32), CGPoint(x: 0.80, y: 0.71),
                           CGPoint(x: 0.66, y: 0.69), CGPoint(x: 0.67, y: 0.52),
                           CGPoint(x: 0.50, y: 0.62), CGPoint(x: 0.32, y: 0.50),
                           CGPoint(x: 0.32, y: 0.66), CGPoint(x: 0.17, y: 0.64)])
            path.closeSubpath()
        }
        return (0..<800).compactMap { i in
            let target = CGPoint(x: Double(i % 40) / 40, y: 0.25 + Double(i / 40) / 40)
            guard outline.contains(target) else { return nil }
            let angle = Double(i) * 2.39996
            let radius = 0.24 + Double(i % 23) / 90
            return (CGPoint(x: 0.5 + radius * cos(angle), y: 0.5 + radius * sin(angle)), target)
        }
    }()
}
