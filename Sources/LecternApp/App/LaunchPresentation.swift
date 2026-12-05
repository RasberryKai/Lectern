import SwiftUI

extension EnvironmentValues {
    @Entry var launchWordmarkIsInOverlay = false
}

struct LaunchWordmarkDestination: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct LaunchPresentation: View {
    let libraryPhase: AppModel.Phase
    @Binding var finished: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var start: ContinuousClock.Instant?

    private var showsOverlay: Bool {
        if case .failed = libraryPhase { return false }
        return !finished && !reduced
    }

    var body: some View {
        LibraryWindow()
            .environment(\.launchWordmarkIsInOverlay, showsOverlay)
            .overlayPreferenceValue(LaunchWordmarkDestination.self) { anchor in
                if showsOverlay {
                    GeometryReader { geometry in
                        let target = anchor.map { geometry[$0] }
                        TimelineView(.animation) { _ in
                            let elapsed = start.map { seconds($0.duration(to: .now)) } ?? 0
                            LaunchFrame(
                                elapsed: elapsed,
                                isLoading: libraryPhase == .loading,
                                target: target,
                                size: geometry.size
                            )
                        }
                    }
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                }
            }
            .task {
                guard showsOverlay else { return }
                // This clock governs only the decoration, not when the library can load or accept input.
                let presentationStart = ContinuousClock.now
                start = presentationStart
                do {
                    try await Task.sleep(until: presentationStart.advanced(by: LaunchFrame.lifetime),
                                         clock: .continuous)
                    finished = true
                } catch { /* The window closed. */ }
            }
            .onChange(of: libraryPhase, initial: true) { _, phase in
                if case .failed = phase { finished = true }
            }
            .onChange(of: reduced, initial: true) { _, value in
                if value { finished = true }
            }
            .onDisappear { finished = true }
    }

    private func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) * 1e-18
    }
}

private struct LaunchFrame: View {
    private static let flightDelay = 0.7
    private static let flightDuration = 0.42
    static let lifetime: Duration = .seconds(flightDelay + flightDuration + 0.02)

    let elapsed: Double
    let isLoading: Bool
    let target: CGRect?
    let size: CGSize

    private func unit(_ value: Double) -> Double { min(1, max(0, value)) }

    private func smooth(_ value: Double) -> Double {
        let t = unit(value)
        return t * t * (3 - 2 * t)
    }

    var body: some View {
        let center = CGPoint(x: size.width / 2, y: size.height / 2 - 16)
        let flight = max(0, elapsed - Self.flightDelay)
        let travel = target == nil ? 0 : smooth(flight / Self.flightDuration)
        let destination = target.map { CGPoint(x: $0.midX, y: $0.midY) } ?? center
        let ringProgress = unit(elapsed / Self.flightDelay)
        // Lay out at the displayed size instead of magnifying the small sidebar artwork.
        let magnification = CGFloat(2.4 - 1.4 * travel)
        let fontSize = 23 * magnification
        let markSize = fontSize * 1.05
        let ringDiameter = markSize * (0.95 + 2.05 * (1 - pow(1 - ringProgress, 2)))

        ZStack(alignment: .topLeading) {
            if isLoading {
                Theme.canvasGrid.ignoresSafeArea(edges: .top)
                Text("Opening your library…")
                    .font(Theme.body).foregroundStyle(Theme.quiet)
                    .position(x: center.x, y: center.y + 60)
            }
            HStack(spacing: 8 * magnification) {
                LogoMark().fill(Theme.accent)
                    .frame(width: markSize, height: markSize)
                    .background {
                        if ringProgress < 1 {
                            Circle().stroke(Theme.accent, lineWidth: 0.6 * magnification)
                                .frame(width: ringDiameter, height: ringDiameter)
                                .opacity(0.44 * pow(1 - ringProgress, 0.7))
                        }
                    }
                Text("Lectern").font(Theme.serif(fontSize)).foregroundStyle(Theme.ink)
            }
            .fixedSize()
            .position(x: center.x + (destination.x - center.x) * travel,
                      y: center.y + (destination.y - center.y) * travel)
            .opacity(target == nil ? 1 - smooth(flight / 0.28) : 1)
        }
    }
}
