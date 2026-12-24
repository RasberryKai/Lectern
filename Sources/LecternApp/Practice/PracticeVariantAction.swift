import LecternCore
import SwiftUI

struct PracticeVariantAction: View {
    @Environment(AppModel.self) private var app
    let controller: TopicController
    let scope: VariantScope
    let busy: Bool
    @Binding var active: UUID?
    var moduleSession = false
    let present: (PracticeSession) -> Void
    @State private var request: Task<Void, Never>?
    @State private var failure: String?
    @State private var token: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if moduleSession { Text(scope.skillName).font(Theme.selectionLabel.bold()) }
            if request != nil {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(scope.pending != nil ? "Opening exercise…" : "Creating exercise and solution…")
                    Button("Cancel", action: cancel).buttonStyle(QuietButtonStyle())
                }
            } else {
                if let failure { Text(failure).foregroundStyle(Theme.quiet) }
                Button(scope.pending != nil ? "Resume AI exercise" : failure != nil ? "Try again" : moduleSession ? "Generate a practice question" : "More practice on this skill",
                       action: start)
                    .buttonStyle(SecondaryButtonStyle()).disabled(busy || active != nil)
                if scope.pending == nil {
                    Text("AI creates an exercise and worked solution in one request using module instructions, linked questions and prior variants.")
                        .font(Theme.body).foregroundStyle(Theme.quiet)
                }
            }
        }.padding(.bottom, 14).onDisappear(perform: cancel)
    }

    private func cancel() {
        request?.cancel()
        request = nil
        if active == token { active = nil }
        token = nil
    }

    private func start() {
        guard request == nil, active == nil else { return }
        let id = UUID()
        active = id
        token = id
        failure = nil
        request = Task {
            defer { if token == id { cancel() } }
            do {
                let (variant, saved) = try await app.runner.practiceVariant(scope, backend: app.settings.backend,
                                                                           model: app.settings.selectedModel,
                                                                           template: PracticePrompt.generation.effective())
                guard !Task.isCancelled, token == id, saved.revision >= controller.workspace.revision,
                      let next = PracticeSession.generated(variant, workspace: saved, moduleSession: moduleSession) else { return }
                controller.workspace = saved
                present(next)
            } catch {
                guard !Task.isCancelled, token == id else { return }
                failure = error as? VariantFailure == .unsuitable
                    ? "The generated exercise was incomplete or invalid. You can repeat the worksheet with Practice topic."
                    : "Couldn’t prepare an exercise. Check the source and AI settings, or repeat the worksheet."
            }
        }
    }
}
