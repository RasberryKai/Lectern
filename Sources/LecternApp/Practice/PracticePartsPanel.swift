import LecternCore
import SwiftUI

/// Local commands only. No exercise, draft, or key leaves this window.
struct PracticePartsPanel: View {
    @Environment(AppModel.self) private var app
    let session: PracticeSession
    let controller: TopicController
    let item: PracticeSession.Item
    let close: () -> Void
    @FocusState private var focus: EditorField?
    @State private var command = ""
    @State private var proposal: PartProposal?
    @State private var status: String?

    var body: some View {
        WorkspaceSidebar {
            SidebarHeader {
                Text("Edit exercise").font(Theme.heading(17))
            } tools: {
                Button("Close", action: close).buttonStyle(QuietButtonStyle()).disabled(session.saving)
            }
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(item.task.title).font(Theme.heading(18))
                    if item.task.parts.count > 1 {
                        Text("Local commands · only this question").eyebrow()
                        Text("Try “Remove Part B” or “Restore Part B”. Your PDF and past attempts stay unchanged.")
                            .foregroundStyle(Theme.quiet)
                        ForEach(item.task.parts.indices, id: \.self) { index in
                            let name = "Part " + String(UnicodeScalar(65 + index)!)
                            let visible = item.task.visibleParts.contains(index)
                            HStack {
                                Text(name)
                                Spacer()
                                Button(visible ? "Hide" : "Restore") {
                                    propose((visible ? "Hide " : "Restore ") + name)
                                }.buttonStyle(LinkButtonStyle())
                            }
                        }
                        if let proposal {
                            Text(proposal.message)
                            Text("Hidden parts won’t count toward this attempt.").foregroundStyle(Theme.quiet)
                            HStack(spacing: 8) {
                                Button("Apply") { apply(proposal) }.buttonStyle(PrimaryButtonStyle())
                                Button("Cancel") { self.proposal = nil }.buttonStyle(QuietButtonStyle())
                            }
                        } else if item.task.canUndoParts {
                            Button("Undo last change") { propose("Undo") }.buttonStyle(SecondaryButtonStyle())
                        }
                        if let status { Text(status).foregroundStyle(Theme.quiet) }
                    } else {
                        Text("This exercise has one answer. Only separate worksheet parts can be hidden.").foregroundStyle(Theme.quiet)
                    }
                }.font(Theme.body).frame(maxWidth: .infinity, alignment: .leading).padding(18)
            }
            if item.task.parts.count > 1 {
                ChatComposerSurface(focused: focus == .ask) {
                    ChatComposerRow {
                        ChatComposerInput(text: $command, placeholder: "Remove or restore a part",
                                          inputLabel: "Local exercise command",
                                          editable: !session.saving, focus: $focus, onSend: send, onMenuKey: { _ in false })
                    } action: {
                        ChatComposerAction(icon: "arrow.up", label: "Preview change", disabled: command.isEmpty, action: send)
                    }
                }.padding(.horizontal, 12).padding(.bottom, 12).padding(.top, 8)
            }
        }.disabled(session.saving).onAppear { focus = .ask }
    }

    private func send() {
        propose(command)
        command = ""
    }

    private func propose(_ text: String) {
        proposal = nil
        status = nil
        do { proposal = try PartProposal(command: text, task: item.task, revision: controller.workspace.revision) }
        catch { status = error.localizedDescription }
    }

    private func apply(_ change: PartProposal) {
        proposal = nil
        Task {
            do {
                try await session.apply(change, controller: controller, store: app.store)
                status = "Saved for this question."
            } catch {
                status = "Couldn’t apply this change. Reopen the question and review its current parts."
            }
        }
    }
}
