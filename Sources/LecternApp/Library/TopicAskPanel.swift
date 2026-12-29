import LecternCore
import SwiftUI

/// The app's Ask AI sidebar on the topic map. It answers about the whole module and can change the map.
struct TopicAskPanel: View {
    @Environment(AppModel.self) private var app
    @Bindable var controller: TopicController
    let map: TopicMap
    let topicID: UUID?
    var overview = false
    var requestRemoval: ((ModuleProposal) -> Void)?
    @State private var showingSources = false
    @State private var catalog: [ChatSourceModule] = []
    @State private var navigation = ChatMentionNavigation<ChatMention.ID>()
    private var moduleName: String { app.module(controller.moduleID)?.name ?? "Module" }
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
                        ChatMentionPicker(menu: menu, mentionDetail: { $0.action == .openSources ? "other lectures" : "or paste, drop" }, pick: pick)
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
            navigation.reset(unlessQueryIs: mentionQuery)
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
            controller.pendingHide == nil && controller.cancelledTurns.isEmpty && controller.moduleProposal == nil && controller.moduleChangeError == nil
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if showsEmptyIntro {
                        if overview {
                            ChatEmptyState(eyebrow: moduleName, title: "Ask about this module",
                                           line: "Explore lectures, flashcards and topics, or ask to change your module settings.")
                        } else {
                            ChatEmptyState(eyebrow: "Topic map · \(Format.count(map.lectureCount, "lecture"))",
                                           title: "Ask about your topics",
                                           line: "Ask what to focus on, or tell it what to change on the map.")
                        }
                    }
                    ForEach(map.messages.indices, id: \.self) { index in
                        if index.isMultiple(of: 2) {
                            cancelled(at: index)
                            bubble(map.messages[index], at: index)
                        } else { answer(index) }
                    }
                    cancelled(at: map.messages.count)
                    if let question { bubble(question, at: map.messages.count) }
                    if let proposal = controller.moduleProposal {
                        bubble(proposal.question, at: map.messages.count)
                        moduleCard(proposal).id(proposal.id)
                    }
                    if let message = controller.moduleChangeError {
                        Banner(.bad, title: "Check the module", message: message) {
                            Button("Dismiss") { controller.moduleChangeError = nil }.buttonStyle(QuietButtonStyle(size: .sm))
                        }
                    }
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

    private func moduleCard(_ proposal: ModuleProposal) -> some View {
        ChatChangeCard {
            ChatChangeHeader { Text(overview ? "Change \(moduleName)?" : "Review in the module overview") }
            ForEach(proposal.lines.indices, id: \.self) { index in
                ChatChangeDivider()
                Text(verbatim: proposal.lines[index]).font(Theme.body).fixedSize(horizontal: false, vertical: true).chatChangeSection()
            }
            ChatChangeButtons {
                if overview {
                    if proposal.removesLecture {
                        Button("Remove Lecture…") { requestRemoval?(proposal) }.buttonStyle(SecondaryButtonStyle())
                    } else {
                        Button("Apply") { controller.applyModuleChange(app, id: proposal.id) }.buttonStyle(PrimaryButtonStyle())
                    }
                }
                Button("Cancel") { controller.cancelModuleChange(proposal.id) }.buttonStyle(QuietButtonStyle(size: .sm))
            }.disabled(busy)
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
        if overview { return ChatWorkHint(doing: "Checking your module") }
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

    private var mentionQuery: String? {
        let draft = controller.askDraft
        guard let at = draft.lastIndex(of: "@") else { return nil }
        return String(draft[draft.index(after: at)...])
    }

    private var fileMenu: ChatMentionMenu? {
        let draft = controller.askDraft
        guard focus == .ask, !busy, dismissedMentionDraft != draft,
              let query = mentionQuery else { return nil }
        let sources = ChatMention(label: "Sources", icon: "books.vertical", action: .openSources)
        let menu = ChatMentionMenu(choices: overview ? [sources, .attachment] : [.attachment], query: query, navigation: navigation)
        return menu.rows.isEmpty ? nil : menu
    }

    private func pick(_ mention: ChatMention) {
        guard let at = controller.askDraft.lastIndex(of: "@") else { return }
        controller.askDraft = String(controller.askDraft[..<at])
        if mention.action == .openSources { showingSources = true }
        else { attach(ChatImageInput.chooseFiles()); focus = .ask }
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

    private var moduleAttachments: some View {
        HStack(spacing: 8) {
            Button { attach(ChatImageInput.chooseFiles()) } label: {
                Image(systemName: "paperclip")
            }.buttonStyle(QuietButtonStyle(size: .sm)).accessibilityLabel("Attach image or file")
            let caption = ChatSourceLabel.selection(controller.sources, catalog: catalog, currentLectureID: nil)
            if controller.sources.isEmpty {
                Button { showingSources = true } label: {
                    Label("Sources", systemImage: "books.vertical")
                }.buttonStyle(QuietButtonStyle(size: .sm))
            } else {
                let label = caption.isEmpty ? "Linked sources" : caption
                ChatComposerChip(isSource: true, title: label, remove: { controller.draftSources = ChatSources() }) {
                    Button(label) { showingSources = true }.buttonStyle(.plain).help(label)
                }
            }
            Spacer(minLength: 0)
        }
        .disabled(busy)
        .popover(isPresented: $showingSources, arrowEdge: .bottom) {
            ChatSourcesPicker(store: app.store, overviewID: controller.moduleID, isPresented: $showingSources,
                              catalog: $catalog, initialSelection: controller.sources) { controller.draftSources = $0 }
        }
        .onChange(of: showingSources) { _, showing in if !showing { focus = .ask } }
        .task(id: controller.sources) {
            if !controller.sources.isEmpty && catalog.isEmpty {
                catalog = (try? await app.store.chatSourceCatalog()) ?? []
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if overview { moduleAttachments }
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
                                      placeholder: controller.asking == nil ? (overview ? "Ask about this module" : "Ask about topics · @ adds files") : "Ask a follow-up",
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
        if let fileMenu {
            switch key {
            case Key.escape: dismissedMentionDraft = controller.askDraft
            case Key.returnKey, Key.enter:
                if let row = fileMenu.highlighted { pick(row) }
            case Key.up, Key.down:
                guard let query = mentionQuery else { return false }
                navigation.move(by: key == Key.up ? -1 : 1, query: query, rowIDs: fileMenu.enabledRowIDs)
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
        guard !busy, !map.messages.isEmpty || controller.askFailure != nil || controller.pendingHide != nil || controller.mapProposal != nil || controller.moduleProposal != nil || !controller.sources.isEmpty || !controller.askFiles.isEmpty || !controller.cancelledTurns.isEmpty else { return }
        controller.newChat(app)
    }

    private func send() {
        let text = prompt
        guard !text.isEmpty, !busy else { return }
        controller.askDraft = ""
        controller.ask(app, text, topicID: topicID, overview: overview)
    }
}

struct ModuleAskButton: View {
    @Binding var asking: Bool
    var body: some View {
        Button { asking.toggle() } label: {
            HStack(spacing: 6) {
                LogoMark().stroke(lineWidth: 1.1).frame(width: 14, height: 14).accessibilityHidden(true)
                Text("Ask AI").fontWeight(asking ? .semibold : .medium)
                ShortcutKey(text: "⌘⇧A")
            }
        }.buttonStyle(SecondaryButtonStyle(foreground: asking ? Theme.accentText : Theme.ink,
                                           stroke: asking ? Theme.accentText.opacity(0.25) : Theme.borderStrong,
                                           fill: asking ? Theme.goodWash : Theme.surface))
            .accessibilityAddTraits(asking ? .isSelected : [])
            .keyboardShortcut("a", modifiers: [.command, .shift])
    }
}
