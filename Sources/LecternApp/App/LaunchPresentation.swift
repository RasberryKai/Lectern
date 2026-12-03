import AppKit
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
    @State private var start = ContinuousClock.now
    @State private var handoff: ContinuousClock.Instant?

    private var showsOverlay: Bool { !finished && !reduced }

    var body: some View {
        LibraryWindow()
            .environment(\.launchWordmarkIsInOverlay, showsOverlay)
            .overlayPreferenceValue(LaunchWordmarkDestination.self) { anchor in
                if showsOverlay {
                    GeometryReader { geometry in
                        let target = anchor.map { geometry[$0] }
                        TimelineView(.animation) { _ in
                            let now = ContinuousClock.now
                            LaunchFrame(
                                elapsed: seconds(start.duration(to: now)),
                                flightElapsed: handoff.map { seconds($0.duration(to: now)) },
                                isLoading: libraryPhase == .loading,
                                target: target,
                                size: geometry.size
                            )
                        }
                    }
                    .background(LaunchInputMonitor { finished = true })
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                }
            }
            .task(id: libraryPhase) {
                guard showsOverlay, libraryPhase != .loading else { return }
                if case .failed = libraryPhase {
                    finished = true
                    return
                }
                // The library is already visible and interactive. Only the decorative
                // wordmark stays up while it travels to the sidebar.
                handoff = .now
                do {
                    try await Task.sleep(for: LaunchFrame.lifetime)
                    finished = true
                } catch { /* The window closed or the library phase changed. */ }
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
    static let lifetime: Duration = .milliseconds(440)

    let elapsed: Double
    let flightElapsed: Double?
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
        let flight = flightElapsed ?? 0
        let travel = target == nil ? 0 : smooth(flight / 0.42)
        let destination = target.map { CGPoint(x: $0.midX, y: $0.midY) } ?? center
        // A fast open can begin the flight before the introductory draw completes.
        let word = max(smooth(elapsed / 0.36), smooth(flight / 0.14))
        let fill = max(smooth((elapsed - 0.10) / 0.28), smooth(flight / 0.14))

        ZStack(alignment: .topLeading) {
            if isLoading {
                Theme.canvasGrid.ignoresSafeArea(edges: .top)
                Text("Opening your library…")
                    .font(Theme.body).foregroundStyle(Theme.quiet)
                    .position(x: center.x, y: center.y + 60)
                    .opacity(smooth((elapsed - 0.55) / 0.24))
            }
            HStack(spacing: 8) {
                ZStack {
                    LogoMark().fill(Theme.accent).opacity(fill)
                    LogoMark().trim(from: 0, to: max(0.35, smooth(elapsed / 0.30), smooth(flight / 0.10)))
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 0.6, lineCap: .round, lineJoin: .round))
                        .opacity(1 - fill)
                }
                .frame(width: 23 * 1.05, height: 23 * 1.05)
                Text("Lectern").font(Theme.serif(23)).foregroundStyle(Theme.ink)
                    .opacity(word)
            }
            .fixedSize()
            .scaleEffect(2.4 - 1.4 * travel)
            .position(x: center.x + (destination.x - center.x) * travel,
                      y: center.y + (destination.y - center.y) * travel)
            .opacity(target == nil ? 1 - smooth(flight / 0.28) : 1)
        }
    }
}

/// Observe the window's input without stealing keyboard focus or consuming the first click.
private struct LaunchInputMonitor: NSViewRepresentable {
    let skip: () -> Void

    final class MonitorView: NSView {
        var monitor: Any?
        var skip: (() -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
                if let self, let window = self.window, event.window === window { self.skip?() }
                return event
            }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.skip = skip
        return view
    }
    func updateNSView(_ view: MonitorView, context: Context) { view.skip = skip }
}
