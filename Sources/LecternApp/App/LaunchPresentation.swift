import AppKit
import SwiftUI

struct LaunchPresentation: View {
    let libraryPhase: AppModel.Phase
    @Binding var finished: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var start = ContinuousClock.now
    private var coversWindow: Bool { !finished && libraryPhase == .loading && !reduced }

    var body: some View {
        LibraryWindow()
            .accessibilityHidden(coversWindow)
            .overlay {
                if coversWindow {
                    GeometryReader { geometry in
                        TimelineView(.animation) { _ in
                            LaunchFrame(elapsed: seconds(start.duration(to: .now)), size: geometry.size)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Opening your library")
                    }
                    .background(LaunchInputMonitor { finished = true })
                    .allowsHitTesting(false)
                }
            }
            .onChange(of: libraryPhase) { _, phase in
                if phase != .loading { finished = true }
            }
            .onDisappear { finished = true }
    }

    private func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) * 1e-18
    }
}

private struct LaunchFrame: View {
    let elapsed: Double
    let size: CGSize

    private func unit(_ value: Double) -> Double { min(1, max(0, value)) }
    private func smooth(_ value: Double) -> Double {
        let t = unit(value)
        return t * t * (3 - 2 * t)
    }
    private func easeOut(_ value: Double) -> Double { 1 - pow(1 - unit(value), 3) }

    var body: some View {
        let center = CGPoint(x: size.width / 2, y: size.height / 2 - 16)
        let word = easeOut((elapsed - 0.30) / 0.40)
        let scale = 2.4
        ZStack(alignment: .topLeading) {
            Theme.canvasGrid.ignoresSafeArea(edges: .top)
            Text("Opening your library…")
                .font(Theme.body).foregroundStyle(Theme.quiet)
                .position(x: center.x, y: center.y + 60)
                .opacity(smooth((elapsed - 1.30) / 0.30))
            HStack(spacing: 8 * scale) {
                mark.frame(width: 23 * scale * 1.05, height: 23 * scale * 1.05)
                Text("Lectern").font(Theme.serif(23 * scale)).foregroundStyle(Theme.ink)
                    .offset(x: -6 * (1 - word))
                    .mask(alignment: .leading) {
                        GeometryReader { bounds in
                            Rectangle().frame(width: bounds.size.width * word)
                        }
                    }
                    .opacity(smooth(word * 1.5))
            }
            .fixedSize()
            .position(center)
        }
    }

    private var mark: some View {
        let stamp = unit((elapsed - 0.45) / 0.6)
        let glint = max(0, elapsed - 0.90).truncatingRemainder(dividingBy: 1.4) / 1.4
        let stroke = StrokeStyle(lineWidth: 0.85, lineCap: .round, lineJoin: .round)
        return ZStack {
            Circle().stroke(Theme.accent, lineWidth: 1)
                .scaleEffect(1 + 1.9 * easeOut(stamp))
                .opacity(elapsed >= 0.45 ? 0.5 * (1 - stamp) : 0)
            LogoMark().fill(Theme.accent).opacity(smooth((elapsed - 0.33) / 0.22))
            LogoMark().trim(from: 0, to: smooth(elapsed / 0.45)).stroke(Theme.accent, style: stroke)
                .opacity(1 - smooth((elapsed - 0.55) / 0.15))
            ZStack {
                LogoMark().trim(from: glint, to: min(1, glint + 0.18)).stroke(Theme.launchGlint, style: stroke)
                LogoMark().trim(from: 0, to: max(0, glint - 0.82)).stroke(Theme.launchGlint, style: stroke)
            }
            .opacity(smooth((elapsed - 0.9) / 0.3))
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
