import LecternCore
import SwiftUI

/// The app's Ask AI sidebar on the topic map. It answers about the whole module and can change the map.
struct TopicAskPanel: View {
    @Environment(AppModel.self) private var app
    @Bindable var controller: TopicController
    let map: TopicMap
    let topicID: UUID?
    @State private var choosingFiles = false
    @State private var hoveredAnswer: Int?
    @FocusState private var focus: EditorField?

    private var busy: Bool { controller.working || controller.generating || controller.importingAskFiles }
    private var prompt: String { controller.askDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var question: String? { controller.asking ?? controller.askFailure?.question }

    var body: some View {
        WorkspaceSidebar {
            SidebarHeader {
                AskSidebarTitle()
            } tools: {
                ChatHistoryButtons(
                    chats: map.earlierChats.map {
                        ChatHistoryEntry(id: $0.id, title: $0.title, updatedAt: $0.updatedAt, messageCount: $0.messages.count)
                    },
                    canStart: !busy, canResume: !busy, canDelete: !busy,
                    newChat: newChat, resume: { controller.resumeChat(app, $0) }, delete: { controller.deleteChat(app, $0) })
            }
        } content: {
            transcript
            if let proposal = controller.mapProposal {
                VStack(alignment: .leading, spacing: 8) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(proposal.lines.indices, id: \.self) { Text(proposal.lines[$0]).font(Theme.body) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 150).scrollBounceBehavior(.basedOnSize)
                    HStack {
                        Button("Apply") { controller.applyProposal(app) }.buttonStyle(PrimaryButtonStyle())
                        Button("Cancel") { controller.mapProposal = nil }.buttonStyle(SecondaryButtonStyle())
                    }.disabled(busy)
                }.panel(padding: 12).padding(12)
            } else {
                if controller.pendingHide != nil {
                    Text("Which skill? Send its exact title in the same topic.").font(Theme.body).padding(.horizontal, 12)
                    Button("Cancel") { controller.pendingHide = nil }.buttonStyle(QuietButtonStyle(size: .sm))
                }
                composer
            }
        }
        .task { focus = .ask }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: ChatImageInput.allowedTypes,
                      allowsMultipleSelection: true) { result in
            do { attach(try result.get().map(ChatImageInput.file)) }
            catch { controller.askFileError = error.localizedDescription }
        }
        .background(KeyMonitor { event, _ in
            guard !app.showSettings, Key.modifiers(event) == .command, Key.letter(event) == "n" else { return false }
            newChat()
            return true
        })
    }

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                if map.messages.isEmpty, question == nil {
                    ChatEmptyState(eyebrow: "Topic map · \(Format.count(map.lectureCount, "lecture"))",
                                   title: "Ask about your topics",
                                   line: "Ask what to focus on, or tell it what to change on the map.")
                }
                ForEach(map.messages.indices, id: \.self) { index in
                    if index.isMultiple(of: 2) { bubble(map.messages[index]) }
                    else { answer(index) }
                }
                if let question { bubble(question) }
                if let proposal = controller.mapProposal { bubble(proposal.question) }
                if let pending = controller.pendingHide { bubble(pending.question) }
                if let hint { ChatWorkingIndicator(hint) }
                if let failure = controller.askFailure { banner(failure) }
            }.padding(18)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
    }

    private func bubble(_ text: String) -> some View {
        HStack {
            Spacer(minLength: 28)
            ChatQuestionBubble(text: text)
        }
    }

    private func answer(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            let undone = index == map.changedMessage && map.canRedo
            let status = map.changes.count == 2 ? "Both changes are undone." :
                (map.changes.count == 1 ? "The change is undone." : "All changes are undone.")
            let text = undone ? status : map.messages[index]
            ChatMarkdownView(text: text) { _ in }
            if index == map.changedMessage, !map.changes.isEmpty { changeCard }
            ChatMessageAction.copy(text)
                .opacity(hoveredAnswer == index ? 1 : 0).accessibilityHidden(hoveredAnswer != index)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { hoveredAnswer = $0 ? index : hoveredAnswer == index ? nil : hoveredAnswer }
    }

    var hint: ChatWorkHint? {
        guard controller.asking != nil else { return nil }
        if controller.stoppingAsk { return ChatWorkHint(doing: "Stopping") }
        switch controller.askStep {
        case .searching:
            let topics = Format.count(map.topics.count { !$0.hidden }, "topic")
            let themes = map.themes.count
            let detail = themes == 0 ? topics : "\(topics) in \(Format.count(themes, "theme"))"
            return ChatWorkHint(doing: "Reading your topic map", glyph: .topicMap, detail: detail)
        case .answering(let pages):
            return ChatWorkHint(doing: pages == 0 ? "Writing the answer" : "Reading \(Format.count(pages, "page"))",
                                done: "Read your topic map", glyph: pages == 0 ? .writing : .slides, groups: 2)
        }
    }

    private func banner(_ failure: TopicController.AskFailure) -> some View {
        Banner(.bad, title: failure.stopped ? "Stopped" : "AI couldn’t finish", message: failure.message) {
            HStack {
                Button("Try again") { controller.ask(app, failure.question, retry: true) }.buttonStyle(SecondaryButtonStyle())
                if ChatFailure.needsSettings(failure.message) {
                    Button("Open Settings") { app.showSettings = true }.buttonStyle(SecondaryButtonStyle())
                }
                Button("Dismiss") { controller.dismissAskFailure() }.buttonStyle(QuietButtonStyle(size: .sm))
            }.disabled(busy)
        }
    }

    private var changeCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(map.changes.indices, id: \.self) { index in
                    let change = map.changes[index]
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(change.title).fontWeight(.semibold)
                        if let before = change.before {
                            Text(before).strikethrough(!map.canRedo).foregroundStyle(map.canRedo ? Theme.quiet : Theme.faint)
                        }
                        ForEach(change.after, id: \.self) { name in
                            if map.canRedo {
                                Text(name).strikethrough().foregroundStyle(Theme.faint)
                            } else {
                                Text(name).foregroundStyle(Theme.accentText).padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Theme.goodWash, in: RoundedRectangle(cornerRadius: Radius.s))
                            }
                        }
                    }.padding(.vertical, 12)
                }
            }.padding(.horizontal, 14)
            Divider()
            HStack {
                Text(map.canRedo ? "Undone" : "On the map").foregroundStyle(Theme.quiet)
                Spacer()
                if map.canRedo {
                    Button("Redo") { controller.redo(app) }.buttonStyle(SecondaryButtonStyle()).disabled(busy)
                } else if map.canUndo {
                    Button("Undo") { controller.acknowledge(app, undo: true) }.buttonStyle(SecondaryButtonStyle()).disabled(busy)
                }
            }.padding(.horizontal, 14).padding(.vertical, 9)
        }.font(Theme.body).panel(padding: 0, stroke: Theme.borderStrong)
    }

    private func attach(_ inputs: [ChatImageInput]) {
        Task { await controller.importAskFiles(inputs) }
    }

    private func pasteText(_ text: String) {
        guard !busy else { controller.askDraft += text; return }
        do {
            let file = try MapAttachment(data: Data(text.utf8), filename: "Pasted text", mediaType: "text/plain")
            try ChatAttachment.validateSelection((controller.askFiles + [file]).map(\.metadata))
            controller.askFiles.append(file)
            controller.askFileError = nil
        } catch { controller.askFileError = error.localizedDescription }
    }

    private var composer: some View {
        ChatComposerSurface(focused: focus == .ask) {
            if let error = controller.askFileError { Text(error).font(Theme.small).foregroundStyle(Theme.bad) }
            if controller.importingAskFiles { ProgressView().controlSize(.small) }
            ForEach(controller.askFiles) { file in
                HStack {
                    Text(file.metadata.filename).font(Theme.small).lineLimit(1)
                    Button("Remove") { controller.askFiles.removeAll { $0.id == file.id } }
                        .buttonStyle(QuietButtonStyle(size: .sm)).disabled(busy)
                }.padding(.horizontal, 12).padding(.top, 6)
            }
            ChatComposerRow {
                ChatComposerAction(icon: "paperclip", label: "Attach file for this message", disabled: busy) { choosingFiles = true }

                ChatComposerInput(text: $controller.askDraft,
                                  placeholder: controller.asking == nil ? "Ask or change the topic map" : "Ask a follow-up",
                                  editable: true, focus: $focus, onSend: send, onMenuKey: menuKey,
                                  onImages: { attach($0) }, onPastedTextAttachment: { pasteText($0) })
            } action: {
                if controller.asking != nil {
                    ChatComposerAction(icon: "stop.fill", label: controller.stoppingAsk ? "Stopping…" : "Stop answer",
                                       disabled: controller.stoppingAsk, action: controller.stopAsking)
                } else {
                    ChatComposerAction(icon: "arrow.up", label: "Send", disabled: prompt.isEmpty || busy, action: send)
                }
            }
        }.padding(.horizontal, 12).padding(.bottom, 12).padding(.top, 8)
    }

    private func menuKey(_ key: UInt16) -> Bool {
        guard key == Key.escape, controller.asking != nil else { return false }
        controller.stopAsking()
        return true
    }

    private func newChat() {
        focus = .ask
        guard !busy, !map.messages.isEmpty || controller.askFailure != nil || controller.pendingHide != nil || controller.mapProposal != nil || !controller.askFiles.isEmpty else { return }
        controller.newChat(app)
    }

    private func send() {
        let text = prompt
        guard !text.isEmpty, !busy else { return }
        controller.askDraft = ""
        controller.ask(app, text, topicID: topicID)
    }
}
