import SwiftUI

enum ChatMotion {
    static func phase(_ elapsed: Double) -> Double {
        let cycle = elapsed.truncatingRemainder(dividingBy: 1.6)
        return UnitCurve.easeInOut.value(at: min(1, max(0, cycle / 0.96)))
    }

    static func scale(_ elapsed: Double) -> Double {
        if elapsed < 0.18 { return 1.5 * UnitCurve.easeOut.value(at: max(0, elapsed / 0.18)) }
        return 1.5 - 0.5 * UnitCurve.easeOut.value(at: min(1, (elapsed - 0.18) / 0.12))
    }
}

private struct WorkingChatMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(paused: reduced)) { tick in
            // Fit Theme's 256-unit mark to the board's 36 18 184 218 viewBox.
            let scale = 14.0 / 218
            let dash = 640 * scale
            let phase = ChatMotion.phase(tick.date.timeIntervalSince(start))
            LogoMark().path(in: CGRect(x: 7 - 128 * scale, y: 7 - 127 * scale,
                                       width: 256 * scale, height: 256 * scale))
                .stroke(Theme.ai, style: StrokeStyle(lineWidth: 26 * scale, lineJoin: .round,
                                                    dash: reduced ? [] : [dash], dashPhase: dash * (1 - phase)))
        }.frame(width: 14, height: 14).accessibilityHidden(true)
    }
}

struct AIUpdateDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(paused: reduced || finished)) { tick in
            Circle().fill(Theme.ai)
                .scaleEffect(reduced || finished ? 1 : ChatMotion.scale(tick.date.timeIntervalSince(start)))
        }
        .frame(width: 7, height: 7)
        .accessibilityLabel("Updated by AI").help("Updated by AI")
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { finished = true }
        }
    }

    @State private var finished = false
}

struct WorkingChatsButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        let label = "\(count) working in the background"
        Button(action: action) {
            HStack(spacing: 6) {
                WorkingChatMark()
                Text("\(count) working").monospacedDigit()
            }
        }
        .buttonStyle(SecondaryButtonStyle()).fixedSize()
        .accessibilityLabel(label).help(label)
    }
}

private struct WorkingChatRow: View {
    let run: BackgroundChats.Run
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 10) {
                WorkingChatMark().frame(height: 17)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: run.chat.title.isEmpty ? "Untitled chat" : run.chat.title)
                        .font(Theme.body.weight(.semibold)).foregroundStyle(Theme.ink)
                    TimelineView(.periodic(from: run.chat.startedAt, by: 1)) { tick in
                        HStack(spacing: 0) {
                            Text(verbatim: run.step)
                            Text(" · \(run.elapsed(tick.date))").fixedSize()
                        }.font(Theme.small).monospacedDigit().foregroundStyle(Theme.quiet)
                    }
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 9).padding(.horizontal, 10)
            .background(hovering ? Theme.inset : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }
    }
}

struct WorkingChatsMenu: ViewModifier {
    let runs: [BackgroundChats.Run]
    @Binding var expanded: Bool
    let open: (BackgroundChats.Run) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(runs) { run in
                WorkingChatRow(run: run) { expanded = false; open(run) }
            }
        }
    }

    func body(content: Content) -> some View {
        let showing = expanded && runs.count > 1
        // A full-size dismissal layer in the same overlay centers the menu.
        content.overlay {
            if showing { Color.clear.contentShape(Rectangle()).onTapGesture { expanded = false } }
        }
        .overlay(alignment: .topTrailing) {
            if showing {
                ViewThatFits(in: .vertical) {
                    rows.fixedSize(horizontal: false, vertical: true)
                    ScrollView { rows }
                }
                .padding(6).frame(width: 320)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.l))
                .overlay(RoundedRectangle(cornerRadius: Radius.l).stroke(Theme.borderStrong))
                .shadow(color: Theme.shadow.opacity(0.16), radius: 14, y: 10)
                .padding(.trailing, 16).padding(.top, 51).padding(.bottom, 12)
                .transition(reduced ? .identity : .asymmetric(
                    insertion: .opacity.combined(with: .offset(y: -4)).animation(.timingCurve(0, 0, 0.58, 1, duration: 0.15)),
                    removal: .identity))
            }
        }
        .onChange(of: runs.count) { if runs.count < 2 { expanded = false } }
    }
}
