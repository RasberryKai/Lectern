import LecternCore
import SwiftUI

struct ModulePracticeAction: View {
    let queue: ModulePractice
    let targets: [PracticeCatalog.Target]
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
                    .disabled(start == nil || (plan.count == 0 && targets.isEmpty))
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
            Text(Self.caption(plan, targets: targets))
                .font(Theme.selectionDetail).foregroundStyle(Theme.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func caption(_ plan: ModulePractice.Plan, targets: [PracticeCatalog.Target]) -> String {
        if plan.count == 0 {
            if targets.isEmpty { return "Link lecture slides or exercises to visible skills and update the topic map." }
            return targets.contains(where: \.hasSlides)
                ? "AI practice based on your lecture slides."
                : "AI practice from your completed exercises."
        }
        if PracticeScheduling.current == .disabled {
            return "Linked exercises first, then AI practice for remaining skills."
        }
        if plan.repeating { return "Nothing due. Repeat earlier questions anytime." }
        if plan.reviews == 0 { return "New questions from linked exercises." }
        if plan.reviews == plan.count { return "Revisit skills due for practice." }
        return "\(plan.reviews) to revisit · \(plan.count - plan.reviews) new"
    }
}
