import LecternCore
import SwiftUI

extension PracticeAssessment.Rating {
    var title: String {
        switch self {
        case .correct: "Correct"
        case .partial: "Partly correct"
        case .incorrect: "Incorrect"
        case .unassessed: "Unable to assess"
        }
    }

    var color: Color {
        switch self {
        case .correct: Theme.good
        case .partial: Theme.amber
        case .incorrect: Theme.bad
        case .unassessed: Theme.quiet
        }
    }
}

struct PracticeReview: View {
    @Environment(AppModel.self) private var app
    @Bindable var session: PracticeSession
    let item: PracticeSession.Item
    let controller: TopicController
    let review: PracticeSession.Review

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            if !review.hasWork || review.helped {
                Text(review.helped ? "Assisted work won’t change your skill ratings."
                     : "No work submitted. These skills will stay unassessed.")
                    .foregroundStyle(Theme.quiet)
            } else if session.grading != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking your answer…")
                    Button("Cancel", action: session.cancelGrading).buttonStyle(QuietButtonStyle())
                }
            } else {
                if let assessment = review.assessment {
                    Text(assessment.rating.title).font(Theme.heading(20)).foregroundStyle(assessment.rating.color)
                    Text(verbatim: assessment.feedback).textSelection(.enabled)
                } else if review.failure || review.cancelled {
                    Text(review.failure ? "Couldn’t verify the AI feedback." : "Check cancelled.")
                        .foregroundStyle(review.failure ? Theme.bad : Theme.quiet)
                    Button("Retry with \(app.settings.backend.displayName)") {
                        guard let module = app.module(controller.moduleID) else { return }
                        session.grade(item, controller: controller, module: module, runner: app.runner,
                                      backend: app.settings.backend, model: app.settings.selectedModel,
                                      template: PracticePrompt.grading.effective())
                    }.buttonStyle(SecondaryButtonStyle()).disabled(session.saving)
                }
                let primary = review.rows.filter { $0.verdict != nil || $0.proposal != nil }
                let others = review.rows.filter { !primary.contains($0) }
                if primary.isEmpty {
                    Text("No skill ratings will change.").font(Theme.small).foregroundStyle(Theme.quiet)
                } else {
                    Text("Review skills before confirming").eyebrow()
                    ForEach(primary) { row in skill(row) }
                }
                if !others.isEmpty {
                    DisclosureGroup("Unassessed skills · \(others.count)") {
                        ForEach(others) { row in skill(row) }
                    }.tint(Theme.quiet)
                }
            }
        }
    }

    private func skill(_ row: PracticeObservation) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let rubric = item.part.rubrics?.first(where: { $0.id == row.id }) {
                Text(verbatim: rubric.title).font(Theme.selectionLabel.bold())
                if session.variant != nil {
                    PracticeText(rubric.criterion, ink: Theme.quiet).font(Theme.small)
                }
            }
            if !row.quote.isEmpty {
                Text(verbatim: "“\(row.quote)”").font(Theme.body).textSelection(.enabled)
            }
            if !row.reason.isEmpty {
                Text(verbatim: row.reason).font(Theme.small).foregroundStyle(Theme.quiet)
            }
            SegmentedControl(options: [(nil, "Unassessed"), (.gotIt, "Got it"), (.missed, "Missed")],
                             selection: Binding<PracticeVerdict?>(get: { row.verdict }, set: { value in
                guard session.isCurrent(item), session.grading == nil, !session.saving,
                      let index = session.review?.rows.firstIndex(where: { $0.id == row.id }) else { return }
                session.review?.rows[index].verdict = value
            }), size: .sm).disabled(session.grading != nil || session.saving)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
    }
}
