import LecternCore
import SwiftUI

struct ModulePracticeAction: View {
    let queue: ModulePractice
    let start: ((PracticeScope) -> Void)?
    var controller: TopicController?
    var recap = false
    @State private var showingSettings = false

    var body: some View {
        if PracticeScheduling.current == .spaced {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                content(queue.plan(now: context.date))
            }
        } else {
            content(queue.plan(now: .now))
        }
    }

    private func content(_ plan: ModulePractice.Plan) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { start?(.module) } label: {
                    HStack(spacing: 8) {
                        Text(recap ? "Practice more" : "Practice module").font(Theme.selectionLabel.bold())
                        Spacer(minLength: 0)
                        if plan.count > 0 {
                            Text(Format.count(plan.count, "question")).font(Theme.selectionDetail)
                        }
                    }
                }.buttonStyle(SecondaryButtonStyle())
                    .disabled(start == nil || plan.count == 0)
                if PracticeScheduling.current == .spaced, let controller {
                    let settings = controller.workspace.practiceSettings
                    Button { showingSettings = true } label: {
                        Image(systemName: "slider.horizontal.3").frame(width: 16, height: 22)
                    }.buttonStyle(settings == PracticeSettings() ? SecondaryButtonStyle() :
                        SecondaryButtonStyle(foreground: Theme.accentText, stroke: Theme.accentText.opacity(0.25), fill: Theme.goodWash))
                        .disabled(start == nil)
                        .accessibilityLabel("Practice settings")
                        .help("Practice settings")
                        .popover(isPresented: $showingSettings, arrowEdge: .bottom) {
                            PracticeSettingsPopover(controller: controller)
                        }
                }
            }
            Text(plan.count == 0 && controller?.catalog.sheets(for: .module).isEmpty == false
                 ? "All linked exercises are complete. Practice a topic for follow-ups." : Self.caption(plan))
                .font(Theme.selectionDetail).foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func caption(_ plan: ModulePractice.Plan) -> String {
        if plan.count == 0 { return "Add an Exercises PDF in Practice material and update the topic map." }
        if PracticeScheduling.current == .disabled {
            return "Remaining questions from linked exercises."
        }
        if plan.repeating { return "Nothing due. Repeat earlier questions anytime." }
        if plan.reviews == 0 { return "New questions from linked exercises." }
        if plan.reviews == plan.count { return "Revisit skills due for practice." }
        return "\(plan.reviews) to revisit · \(plan.count - plan.reviews) new"
    }
}
