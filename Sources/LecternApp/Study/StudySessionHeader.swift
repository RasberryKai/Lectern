import LecternCore
import SwiftUI

struct StudySessionHeader: View {
    let scopeLabel: String
    var custom = StudyCustomOptions()
    let backLabel: String
    let totalCount: Int
    let completedCount: Int
    let isStudying: Bool
    let isEditing: Bool
    let isPaneOpen: Bool
    let goBack: () -> Void
    let togglePane: () -> Void

    var working = 0
    var showWorking: (() -> Void)?
    var practice = false
    var endSession: (() -> Void)?
    var practiceProgress = 0.0
    var practiceDone = false
    var skillCount = 0
    var showSkills: (() -> Void)?
    var showingSkills = false

    var body: some View {
        GeometryReader { geometry in
            let spacing: CGFloat = 16
            let columnWidth = max(0, (geometry.size.width - 2 * spacing) / 3)

            if practice { practiceHeader(width: geometry.size.width) }
            else { HStack(spacing: spacing) {
                sessionTitle.frame(width: columnWidth, alignment: .leading)
                Group {
                    if totalCount > 0 { progressGroup }
                    else { Color.clear.frame(height: 0) }
                }
                .frame(width: columnWidth)

                HStack(spacing: 12) {
                    if !custom.isEmpty {
                        Tag(custom.label, tone: .good, shape: .pill)
                            .help("This session’s study settings")
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Session settings: \(custom.accessibilitySummary)")
                    }
                    if let endSession {
                        if practice {
                            Button("End session", action: endSession).buttonStyle(SecondaryButtonStyle())
                        } else {
                            Button(action: endSession) {
                                HStack { Text("End session"); ShortcutKey(text: "Esc") }
                            }.buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                        }
                    }
                    if isStudying {
                        HStack(spacing: 8) {
                            if working > 0, let showWorking { WorkingChatsButton(count: working, action: showWorking) }
                            paneToggle
                        }
                    }
                }
                .frame(width: columnWidth, alignment: .trailing)
            }
            .frame(maxHeight: .infinity) }
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
        .transaction {
            guard !practice else { return }
            $0.animation = nil
            $0.disablesAnimations = true
        }
    }

    private func practiceHeader(width: CGFloat) -> some View {
        // Reserve the fixed controls first. The title and actions share the rest,
        // with space for both buttons before the track shrinks in narrow windows.
        let track = min(200, max(50, width - 600))
        let available = width - 38 - 4 * 16 - track - 98
        let trailing = max(available / 2, skillCount > 0 ? 268 : 110)
        return HStack(spacing: 16) {
            WorkspaceBackButton(label: "Back to \(backLabel)", action: goBack).disabled(isEditing)
                .frame(width: 38)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Practice").font(Theme.heading(17)).tracking(-0.3).fixedSize()
                PracticeText(scopeLabel, ink: Theme.quiet).foregroundStyle(Theme.quiet).lineLimit(1)
            }.frame(width: max(0, available - trailing), alignment: .leading)
            PracticeProgressTrack(fraction: practiceProgress).frame(width: track)
            Text(practiceDone ? "Done" : "Exercise \(completedCount) of \(totalCount)")
                .monospacedDigit().fixedSize().frame(width: 98, alignment: .leading)
            HStack(spacing: 10) {
                if skillCount > 0, let showSkills {
                    Button(action: showSkills) {
                        HStack(spacing: 6) {
                            Text("Skills this run")
                            Text("\(skillCount)").foregroundStyle(Theme.quiet).monospacedDigit()
                        }
                    }.buttonStyle(SecondaryButtonStyle()).accessibilityValue(showingSkills ? "Expanded" : "Collapsed")
                }
                if let endSession {
                    Button("End session", action: endSession).buttonStyle(SecondaryButtonStyle()).disabled(isEditing)
                }
            }.fixedSize().frame(width: trailing, alignment: .trailing)
        }.font(Theme.body).frame(maxHeight: .infinity)
    }

    private var sessionTitle: some View {
        HStack(spacing: 10) {
            WorkspaceBackButton(label: "Back to \(backLabel)", action: goBack)
                .disabled(isEditing)
                .fixedSize()
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(practice ? "Practice" : "Study").font(Theme.heading(practice ? 18 : 17)).layoutPriority(1)
                PracticeText(scopeLabel, ink: Theme.quiet, enabled: practice).font(Theme.body).foregroundStyle(Theme.quiet).truncationMode(.tail)
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
        }
    }

    private var progressGroup: some View {
        HStack(spacing: 10) {
            ProgressBar(value: Double(completedCount), total: Double(totalCount), tone: .accent)
                .frame(minWidth: 0, maxWidth: practice ? 200 : 220)
                .accessibilityHidden(true)
            Text("\(totalCount) of \(totalCount)")
                .fixedSize()
                .hidden()
                .overlay(alignment: .trailing) {
                    Text("\(completedCount) of \(totalCount)")
                        .accessibilityLabel("\(completedCount) of \(totalCount) \(practice ? "tasks" : "cards completed")")
                }
                .font(Theme.body.monospacedDigit())
        }
    }

    private var paneToggle: some View {
        Button(action: togglePane) {
            Image(systemName: "sidebar.right").frame(width: 14, height: 16)
        }
        .buttonStyle(SecondaryButtonStyle())
        .accessibilityLabel(isPaneOpen ? "Hide right pane" : "Show right pane")
        .help("Toggle right pane · ⌘⌥B")
        .disabled(isEditing)
    }
}
