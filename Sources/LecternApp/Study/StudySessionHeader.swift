import SwiftUI

struct StudySessionHeader: View {
    let scopeLabel: String
    let backLabel: String
    let totalCount: Int
    let completedCount: Int
    let againCount: Int
    let isStudying: Bool
    let isEditing: Bool
    let isPaneOpen: Bool
    let cannotEndSession: Bool
    let goBack: () -> Void
    let togglePane: () -> Void
    let endSession: () -> Void
    var timeControl: StudyTimerHeaderControl?
    var paceTick: Double?
    var isBehindPace = false
    var isTimerManuallyPaused = false

    var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 10) {
                WorkspaceBackButton(label: "Back to \(backLabel)", action: goBack)
                    .disabled(isEditing)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Study").font(Theme.heading(17))
                    Text(scopeLabel).font(Theme.body).foregroundStyle(Theme.quiet).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }

            Spacer(minLength: 0)
            if totalCount > 0 { progressGroup }
            Spacer(minLength: 0)

            // Keep the progress proposal and position stable after the controls disappear.
            if isStudying {
                sessionControls
            } else {
                sessionControls
                    .hidden()
                    .accessibilityElement(children: .ignore)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
        .transaction {
            $0.animation = nil
            $0.disablesAnimations = true
        }
    }

    private var progressGroup: some View {
        HStack(spacing: 10) {
            progressTrack
                .frame(minWidth: 72, maxWidth: 220)
                .accessibilityHidden(true)
            HStack(spacing: 0) {
                Text("\(totalCount) of \(totalCount)")
                    .fixedSize()
                    .hidden()
                    .overlay(alignment: .trailing) {
                        Text("\(completedCount) of \(totalCount)")
                            .accessibilityLabel("\(completedCount) of \(totalCount) cards completed")
                    }
                    .font(Theme.body.monospacedDigit())
                timeControl
            }
            studyBadge("\(totalCount) again", fill: Theme.amberWash, text: Theme.amber)
                .hidden()
                .overlay(alignment: .trailing) {
                    if isStudying && againCount > 0 {
                        studyBadge("\(againCount) again", fill: Theme.amberWash, text: Theme.amber)
                    }
                }
        }
    }

    @ViewBuilder private var progressTrack: some View {
        if let paceTick {
            GeometryReader { geometry in
                let width = geometry.size.width
                let fill = width * (Double(completedCount) / Double(totalCount))
                let tick = width * paceTick
                ZStack(alignment: .leading) {
                    Rectangle().fill(Theme.inset)
                    Rectangle().fill(Theme.accent).frame(width: fill)
                    if isBehindPace && tick > fill {
                        Rectangle().fill(Theme.amber).frame(width: tick - fill).offset(x: fill)
                    }
                    Rectangle().fill(Theme.ink).frame(width: 2)
                        .offset(x: min(max(0, width - 2), max(0, tick - 1)))
                }
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 0.5))
            }
            .frame(height: 6)
        } else {
            ProgressView(value: Double(completedCount), total: Double(totalCount)).tint(Theme.accent)
        }
    }

    private var sessionControls: some View {
        HStack(spacing: 16) {
            Button(action: endSession) {
                HStack(spacing: 6) { Text("End session"); ShortcutKey(text: "Esc").accessibilityHidden(true) }
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(isEditing || cannotEndSession)

            Button(action: togglePane) {
                Image(systemName: "sidebar.right").frame(width: 14, height: 16)
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityLabel(isPaneOpen ? "Hide right pane" : "Show right pane")
            .help("Toggle right pane · ⌘⌥B")
            .disabled(isEditing || isTimerManuallyPaused)
        }
    }
}

@MainActor private func studyBadge(_ label: String, fill: Color, text: Color) -> some View {
    Text(label).font(Theme.caption.weight(.semibold).monospacedDigit()).foregroundStyle(text)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(fill, in: Capsule())
        .fixedSize()
}
