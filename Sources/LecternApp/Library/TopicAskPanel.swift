import LecternCore
import SwiftUI

/// The app's Ask AI sidebar on the topic map. It answers about the whole module and can change the map.
struct TopicAskPanel: View {
    @Environment(AppModel.self) private var app
    @Bindable var controller: TopicController
    let map: TopicMap
    let topicID: UUID?
    @State private var preview: ChatAttachmentPreviewSelection?
    @State private var dismissedMentionDraft: String?
    @State private var followsTranscript = true
    @State private var hoveredAnswer: Int?
    @FocusState private var focus: EditorField?

    private var busy: Bool { controller.working || controller.generating || controller.importingAskFiles }
    private var prompt: String { controller.askDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var question: String? { controller.asking ?? controller.askFailure?.question }

    private var imageHandler: (([ChatImageInput]) -> Bool)? {
        guard !busy, preview == nil else { return nil }
        return { receiveDrop($0) }
    }

    var body: some View {
        WorkspaceSidebar(chatImageHandler: imageHandler) {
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
            VStack(spacing: 0) {
                transcript.overlay(alignment: .bottom) {
                    if let menu = fileMenu {
                        ChatMentionPicker(menu: menu, mentionDetail: { _ in "or paste, drop" }, pick: { _ in pickFile() })
                            .padding(.horizontal, 12)
                    }
                }
                composer
            }
            .allowsHitTesting(preview == nil)
            .accessibilityHidden(preview != nil)
            .overlay {
                if let preview {
                    ChatAttachmentPreview(model: controller, attachment: preview.attachment, close: closePreview,
                                          remove: preview.isDraft ? {
                        removeFile(preview.attachment.id)
                        closePreview()
                    } : nil).id(preview.attachment.id)
                }
            }
        }
        .onChange(of: controller.askDraft) { _, draft in
            if draft != dismissedMentionDraft { dismissedMentionDraft = nil }
        }
        .task { focus = .ask }
        .background(KeyMonitor { event, _ in
            guard !app.showSettings, Key.modifiers(event) == .command, Key.letter(event) == "n" else { return false }
            newChat()
            return true
        })
    }

    private var showsEmptyIntro: Bool {
        map.messages.isEmpty && question == nil && controller.mapProposal == nil &&
            controller.pendingHide == nil && controller.cancelledTurns.isEmpty
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if showsEmptyIntro {
                        ChatEmptyState(eyebrow: "Topic map · \(Format.count(map.lectureCount, "lecture"))",
                                       title: "Ask about your topics",
                                       line: "Ask what to focus on, or tell it what to change on the map.")
                    }
                    ForEach(map.messages.indices, id: \.self) { index in
                        if index.isMultiple(of: 2) {
                            cancelled(at: index)
                            bubble(map.messages[index], at: index)
                        } else { answer(index) }
                    }
                    cancelled(at: map.messages.count)
                    if let question { bubble(question, at: map.messages.count) }
                    if let proposal = controller.mapProposal {
                        bubble(proposal.question, at: map.messages.count)
                        proposalCard(proposal).id(proposal.id)
                    }
                    if let pending = controller.pendingHide {
                        bubble(pending.question, at: map.messages.count)
                        ChatChangeCard {
                            ChatChangeHeader { Text("Which skill?") }
                            Text("Send its exact title in the same topic.").font(Theme.body).chatChangeSection()
                            ChatChangeButtons {
                                Button("Cancel") { controller.pendingHide = nil }.buttonStyle(QuietButtonStyle(size: .sm))
                            }
                        }
                    }
                    if let hint { ChatWorkingIndicator(hint) }
                    if let failure = controller.askFailure { banner(failure) }
                    if !showsEmptyIntro { Color.clear.frame(height: 1).id("chat-end") }
                }.padding(18)
            }
            .chatTranscriptScroll(empty: showsEmptyIntro, follows: $followsTranscript)
            .onChange(of: controller.asking) { _, value in
                if value != nil { followsTranscript = true; proxy.scrollTo("chat-end", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private func cancelled(at index: Int) -> some View {
        let questions = controller.cancelledTurns[index, default: []]
        ForEach(questions.indices, id: \.self) { i in
            bubble(questions[i], at: nil)
            ChatChangeReceipt(symbol: "xmark") { Text("Change cancelled") }
        }
    }

    private func proposalCard(_ proposal: MapProposal) -> some View {
        ChatChangeCard {
            ChatChangeHeader { Text(proposal.lines.count == 1 ? "Change the topic map?" : "Apply these changes?") }
            ForEach(proposal.lines.indices, id: \.self) { index in
                ChatChangeDivider()
                Text(proposal.lines[index]).font(Theme.body).fixedSize(horizontal: false, vertical: true).chatChangeSection()
            }
            ChatChangeButtons {
                Button("Apply") { controller.applyProposal(app, id: proposal.id) }
                    .buttonStyle(PrimaryButtonStyle()).disabled(busy)
                Button("Cancel") { controller.cancelProposal(proposal.id) }
                    .buttonStyle(QuietButtonStyle(size: .sm))
            }
        }
    }

    private func bubble(_ text: String, at index: Int?) -> some View {
        HStack {
            Spacer(minLength: 28)
            VStack(alignment: .trailing, spacing: 5) {
                if let index, let files = controller.sentFiles[index] {
                    ChatAttachmentStrip(model: controller, attachments: files.map(\.metadata)) { openPreview($0, draft: false) }
                }
                ChatQuestionBubble(text: text)
            }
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
        let retry = controller.canRetry(failure)
        let message = failure.revision != controller.workspace.revision
            ? "The topic map changed. Check the selected topic before sending again." : failure.message
        return Banner(.bad, title: failure.stopped ? "Stopped" : "AI couldn’t finish", message: message) {
            ChatChipFlow {
                if retry {
                    Button("Try again") { controller.retryAsk(app, failure: failure) }.buttonStyle(SecondaryButtonStyle())
                } else {
                    Button("Review message") {
                        controller.reviewAsk(failure)
                        focus = .ask
                    }.buttonStyle(SecondaryButtonStyle())
                        .disabled(!controller.askDraft.isEmpty && controller.askDraft != failure.question)
                        .help("Clear any other draft first. Review the message, choose a topic and press Send.")
                }
                if ChatFailure.needsSettings(failure.message) {
                    Button("Open Settings") { app.showSettings = true }.buttonStyle(SecondaryButtonStyle())
                }
                Button("Dismiss") { controller.dismissAskFailure() }.buttonStyle(QuietButtonStyle(size: .sm))
            }.disabled(busy)
        }
    }

    private var changeCard: some View {
        ChatChangeReceipt(symbol: map.canRedo ? "arrow.uturn.backward" : "checkmark") {
            Text(map.canRedo ? "Undone" : "Done").fontWeight(.semibold)
            if map.canRedo {
                Button("Redo") { controller.redo(app) }.buttonStyle(LinkButtonStyle(size: .sm)).disabled(busy)
            } else if map.canUndo {
                Button("Undo") { controller.acknowledge(app, undo: true) }.buttonStyle(LinkButtonStyle(size: .sm)).disabled(busy)
            }
        }
    }

    private func receiveDrop(_ inputs: [ChatImageInput]) -> Bool {
        guard !busy, !inputs.isEmpty else { return false }
        attach(inputs)
        return true
    }

    private func openPreview(_ file: ChatAttachment, draft: Bool) {
        preview = ChatAttachmentPreviewSelection(attachment: file, isDraft: draft)
        focus = nil
    }

    private func closePreview() {
        preview = nil
        focus = .ask
    }

    private func removeFile(_ id: UUID) {
        controller.askFiles.removeAll { $0.id == id }
    }

    private var fileMenu: ChatMentionMenu? {
        let draft = controller.askDraft
        guard focus == .ask, !busy, dismissedMentionDraft != draft,
              let at = draft.lastIndex(of: "@") else { return nil }
        let query = String(draft[draft.index(after: at)...])
        let menu = ChatMentionMenu(choices: [.attachment], query: query)
        return menu.rows.isEmpty ? nil : menu
    }

    private func pickFile() {
        guard let at = controller.askDraft.lastIndex(of: "@") else { return }
        controller.askDraft = String(controller.askDraft[..<at])
        attach(ChatImageInput.chooseFiles())
        focus = .ask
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
        VStack(alignment: .leading, spacing: 8) {
            ChatComposerSurface(focused: focus == .ask) {
                if !controller.askFiles.isEmpty || controller.importingAskFiles || controller.askFileError != nil {
                    ChatAttachmentStrip(model: controller, attachments: controller.askFiles.map(\.metadata), isDraft: true,
                                        pendingCount: controller.importingAskFiles ? 1 : 0, error: controller.askFileError,
                                        remove: removeFile, dismissError: { controller.askFileError = nil }) {
                        openPreview($0, draft: true)
                    }.padding(.horizontal, 6).padding(.top, 8)
                }
                ChatComposerRow {
                    ChatComposerInput(text: $controller.askDraft,
                                      placeholder: controller.asking == nil ? "Ask about topics · @ adds files" : "Ask a follow-up",
                                      editable: preview == nil, focus: $focus, onSend: send, onMenuKey: menuKey,
                                      onImages: { attach($0) }, onPastedTextAttachment: { pasteText($0) })
                } action: {
                    if controller.asking != nil {
                        ChatComposerAction(icon: "stop.fill", label: controller.stoppingAsk ? "Stopping…" : "Stop answer",
                                           disabled: controller.stoppingAsk, action: controller.stopAsking)
                    } else {
                        ChatComposerAction(icon: "arrow.up", label: "Send", disabled: prompt.isEmpty || busy, action: send)
                    }
                }
            }
            if let error = controller.askFileError {
                Text(error).font(Theme.caption).foregroundStyle(Theme.bad).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(.horizontal, 12).padding(.bottom, 12).padding(.top, 8)
    }

    private func menuKey(_ key: UInt16) -> Bool {
        if fileMenu != nil {
            switch key {
            case Key.escape: dismissedMentionDraft = controller.askDraft
            case Key.returnKey, Key.enter: pickFile()
            case Key.up, Key.down: break
            default: return false
            }
            return true
        }
        guard key == Key.escape, controller.asking != nil else { return false }
        controller.stopAsking()
        return true
    }

    private func newChat() {
        focus = .ask
        guard !busy, !map.messages.isEmpty || controller.askFailure != nil || controller.pendingHide != nil || controller.mapProposal != nil || !controller.askFiles.isEmpty || !controller.cancelledTurns.isEmpty else { return }
        controller.newChat(app)
    }

    private func send() {
        let text = prompt
        guard !text.isEmpty, !busy else { return }
        controller.askDraft = ""
        controller.ask(app, text, topicID: topicID)
    }
}
