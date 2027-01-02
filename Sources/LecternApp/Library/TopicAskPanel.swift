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
    var advanceMoveHint: (() -> Void)?
    var focusRequest = 0
    @State private var links = ChatComposerSources()
    @State private var navigation = ChatMentionNavigation<ChatMention.ID>()
    private var moduleName: String { app.module(controller.moduleID)?.name ?? "Module" }
    @State private var preview: ChatAttachmentPreviewSelection?
    @State private var dismissedMentionDraft: String?
    @State private var followsTranscript = true
    @State private var examHintIndex: Int?
    @State private var hoveredAnswer: Int?
    @FocusState private var focus: EditorField?

    private var busy: Bool { controller.working || controller.generating || controller.importingAskFiles }
    private var prompt: String { controller.askDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var question: String? { controller.asking ?? controller.askFailure?.question }

    private var activeImport: ImportBatch? {
        guard let batch = controller.uploadBatch, batch.inProgress else { return nil }
        return batch
    }

    private var pendingQuestion: ChatQuestion? {
        controller.answering == nil ? map.pendingQuestion : nil
    }

    private var imageHandler: (([ChatImageInput]) -> Bool)? {
        guard pendingQuestion == nil, !busy, preview == nil else { return nil }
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
                if let batch = activeImport {
                    ImportBlock(controller: controller, batch: batch)
                        .padding(.horizontal, 18).padding(.vertical, 14)
                        .layoutPriority(1)
                    ChatChangeDivider()
                }
                transcript.overlay(alignment: .bottom) {
                    if let query = mentionQuery, let menu = fileMenu {
                        ChatMentionPicker(menu: menu, mentionDetail: { $0.action == .openSources ? "other lectures" : "or paste, drop" }, pick: pick).id(query)
                            .padding(.horizontal, 12)
                    }
                }
                if let advanceMoveHint {
                    ModuleMoveHint(step: 2, width: nil, pointerBelow: true, onNext: advanceMoveHint)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12).padding(.bottom, 4)
                }
                ChatQuestionSlot(prompt: pendingQuestion, working: controller.asking != nil || activeImport != nil, focus: $focus,
                                 allowsOther: !map.hasPendingImportConflict, enabled: !busy, submit: { answer in
                    controller.ask(app, answer.message, topicID: topicID, overview: overview, answer: answer)
                }) { composer }.layoutPriority(2)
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
        .onChange(of: controller.uploadBatch?.phase, initial: true) { _, phase in
            if phase == .finished, controller.uploadBatch?.dismissed == false {
                app.imports.dismiss(controller.moduleID)
            }
        }
        .task(id: onNotesPage) {
            guard onNotesPage else { examHintIndex = nil; return }
            do {
                if try await app.store.claimExamHint(moduleID: controller.moduleID), !Task.isCancelled {
                    examHintIndex = map.messages.count
                }
            } catch { app.errorMessage = error.localizedDescription }
        }
        .onKeyPress(".", phases: .down) { key in
            guard key.modifiers == .command, let task = controller.fileTask else { return .ignored }
            task.cancel()
            return .handled
        }
        .onChange(of: controller.askDraft) { _, draft in
            links.draftChanged(draft)
            if draft != dismissedMentionDraft { dismissedMentionDraft = nil }
        }
        .onChange(of: mentionQuery) { _, query in navigation.reset(unlessQueryIs: query) }
        .task(id: focusRequest) { if pendingQuestion == nil { focus = .ask } }
        .task(id: needsCatalog) {
            if needsCatalog { await links.load(app.store) { controller.askFileError = $0 } }
        }
        .background(KeyMonitor { event, _ in
            guard !app.showSettings, Key.modifiers(event) == .command, Key.letter(event) == "n" else { return false }
            newChat()
            return true
        })
    }

    static func isNoteAcknowledgement(_ reply: String) -> Bool {
        reply.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased() == "noted"
    }

    private var onNotesPage: Bool { overview && app.notesModuleID == controller.moduleID }
    private var externalReceipt: ModuleNoteReceipt? {
        guard onNotesPage, let module = app.module(controller.moduleID), let receipt = module.externalReceipt,
              !module.didUndo(receipt) else { return nil }
        return receipt
    }

    private var examHint: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Three weeks to go. If you’ve heard any of this by now, just write it here:")
            ForEach(["What you can bring", "Whether wrong ticks cost points", "What your professor stressed at the end"], id: \.self) { prompt in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•").foregroundStyle(Theme.quiet)
                    Text(prompt)
                }
            }
        }.font(Theme.body).foregroundStyle(Theme.ink).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var showsEmptyIntro: Bool {
        examHintIndex == nil && externalReceipt == nil &&
        controller.readingFile == nil && activeImport == nil && map.messages.isEmpty && question == nil &&
            controller.pendingHide == nil && controller.cancelledTurns.isEmpty && controller.moduleProposal == nil && controller.moduleChangeError == nil
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if showsEmptyIntro {
                        if overview {
                            ChatEmptyState(eyebrow: "Module · " + moduleName, title: "Tell or ask anything",
                                           line: "Heard something new about the exam? Just write it here.")
                        } else {
                            ChatEmptyState(eyebrow: "Topic map · \(Format.count(map.lectureCount, "lecture"))",
                                           title: "Ask about your topics",
                                           line: "Ask what to focus on, or tell it what to change on the map.")
                        }
                    }
                    if let externalReceipt {
                        KnowledgeReceipt(app: app, moduleID: controller.moduleID, receipt: externalReceipt)
                    }
                    ForEach(map.messages.indices, id: \.self) { index in
                        if onNotesPage && examHintIndex == index { examHint }
                        if let receipt = map.fileReceipts?[String(index)] {
                            FileReadingReceipt(controller: controller, receipt: receipt)
                        } else if index.isMultiple(of: 2) && map.fileReceipts?[String(index + 1)] != nil {
                            EmptyView()
                        } else if index.isMultiple(of: 2) {
                            cancelled(at: index)
                            if map.skippedAnswers?.contains(index) == true { SkippedChatQuestion() }
                            else { bubble(map.messages[index], at: index) }
                        } else if !map.messages[index].isEmpty && (pendingQuestion == nil || index != map.messages.count - 1) {
                            if let receipt = map.noteReceipts?[String(index)] {
                                KnowledgeReceipt(app: app, moduleID: controller.moduleID, receipt: receipt,
                                    open: overview && app.notesModuleID != controller.moduleID ? { app.notesModuleID = controller.moduleID } : nil)
                            }
                            // The receipt already says “Noted”. Keep substantive replies.
                            if map.noteReceipts?[String(index)] == nil || !Self.isNoteAcknowledgement(map.messages[index]) {
                                answer(index)
                            }
                        }
                    }
                    if onNotesPage && examHintIndex == map.messages.count { examHint }
                    cancelled(at: map.messages.count)
                    if let question {
                        if let answer = controller.answering ?? controller.askFailure?.answer, answer.text == nil { SkippedChatQuestion() }
                        else { bubble(question, at: map.messages.count) }
                    } else if let submitted = map.submittedAnswer,
                              controller.moduleProposal == nil, controller.cancelledTurns[map.messages.count] == nil {
                        if submitted.text == nil { SkippedChatQuestion() }
                        else { bubble(submitted.message, at: map.messages.count) }
                    }
                    if let proposal = controller.moduleProposal {
                        if proposal.noteReceipt == nil { proposalMessage(proposal.question) }
                        moduleCard(proposal).id(proposal.id)
                    }
                    if let message = controller.moduleChangeError {
                        Banner(.bad, title: "Check the module", message: message) {
                            Button("Dismiss") { controller.moduleChangeError = nil }.buttonStyle(QuietButtonStyle(size: .sm))
                        }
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
                    if let state = controller.readingFile { FileReadingBlock(state: state) }
                    else if controller.moduleActivity.current == .noting { NotingBlock() }
                    else if let hint { ChatWorkingIndicator(hint, module: overview) }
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

    @ViewBuilder private func proposalMessage(_ text: String) -> some View {
        if let submitted = map.submittedAnswer, submitted.text == nil, submitted.message == text {
            SkippedChatQuestion()
        } else { bubble(text, at: map.messages.count) }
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

    private func bubble(_ text: String, at index: Int?) -> some View {
        HStack {
            Spacer(minLength: 28)
            VStack(alignment: .trailing, spacing: 5) {
                if let index, let files = controller.sentFiles[index] {
                    ChatAttachmentStrip(model: controller, attachments: files.map(\.metadata)) { openPreview($0, draft: false) }
                } else if text.isEmpty {
                    // Upload previews are temporary. Keep the turn identifiable after a restart.
                    Label("Attachment", systemImage: "paperclip").font(Theme.caption).foregroundStyle(Theme.quiet)
                }
                if !text.isEmpty { ChatQuestionBubble(text: text) }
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
        if overview { return controller.moduleActivity.hint(map: map) }
        switch controller.askStep {
        case .searching, .module:
            return ChatWorkHint(doing: "Reading your topic map", glyph: .topicMap, detail: ModuleWorkProgress.mapDetail(map))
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
                } else if failure.answer == nil {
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
        guard pendingQuestion == nil, !busy else { return nil }
        return ChatMentionMenu.query(in: controller.askDraft, focused: focus == .ask, dismissed: dismissedMentionDraft)
    }

    private var fileMenu: ChatMentionMenu? {
        guard let query = mentionQuery else { return nil }
        return ChatMentionMenu(choices: overview ? [.sources, .attachment] : [.attachment], query: query, navigation: navigation)
    }

    private func pick(_ mention: ChatMention) {
        guard fileMenu?.enabledRowIDs.contains(mention.id) == true,
              let at = controller.askDraft.lastIndex(of: "@") else { return }
        navigation.reset()
        controller.askDraft = String(controller.askDraft[..<at])
        if mention.action == .openSources {
            dismissedMentionDraft = controller.askDraft
            openSources(preferSuggestion: true)
        } else {
            attach(ChatImageInput.chooseFiles())
            focus = .ask
        }
    }

    private func attach(_ inputs: [ChatImageInput]) {
        Task { await controller.importAskFiles(inputs) }
    }

    private func pasteText(_ text: String) {
        guard !busy else { controller.askDraft += text; return }
        do {
            let file = try MapAttachment(data: Data(text.utf8), filename: "Pasted text.txt", mediaType: "text/plain")
            try ChatAttachment.validateSelection((controller.askFiles + [file]).map(\.metadata))
            controller.askFiles.append(file)
            controller.askFileError = nil
        } catch { controller.askFileError = error.localizedDescription }
    }

    private var sourceRange: ChatSourceRange? {
        overview ? links.parse(controller.askDraft, overviewID: controller.moduleID) : nil
    }
    private var needsCatalog: Bool { overview && (!controller.sources.isEmpty || sourceRange != nil) }
    private var suggestion: ChatSources? { sourceRange?.suggestion(inheriting: controller.sources) }

    private func openSources(preferSuggestion: Bool) {
        links.show(controller.sources, suggestion: suggestion, draft: controller.askDraft, preferSuggestion: preferSuggestion)
    }

    private func sourceChip(_ sources: ChatSources, suggested: Bool = false) -> some View {
        links.chip(sources, suggestedBy: suggested ? controller.askDraft : nil, editable: !busy,
                   remove: { controller.draftSources = ChatSources() }, edit: { openSources(preferSuggestion: suggested) })
    }

    private var canSend: Bool {
        !busy && !links.presented && preview == nil && (!prompt.isEmpty || (overview && !controller.askFiles.isEmpty))
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let suggestion {
                sourceChip(suggestion, suggested: true).accessibilityHint("Suggested from your message")
            }
            ChatDraftComposer(model: controller, attachments: controller.askFiles.map(\.metadata),
                              pendingCount: controller.pendingAskFileCount, error: controller.askFileError,
                              remove: removeFile, dismissError: { controller.askFileError = nil },
                              open: { openPreview($0, draft: true) }, focused: focus == .ask,
                              pickingSources: $links.presented, refocus: { if !app.showSettings { focus = .ask } }) {
                if overview && !controller.sources.isEmpty {
                    sourceChip(controller.sources).padding(.horizontal, 9).padding(.top, 8)
                }
            } input: {
                ChatComposerInput(text: $controller.askDraft,
                                  placeholder: controller.asking == nil ? (overview ? "Tell or ask anything · @ adds files and sources" : "Ask about topics · @ adds files") : "Ask a follow-up",
                                  sourceRange: sourceRange?.highlight, editable: preview == nil, focus: $focus,
                                  onSend: send, onMenuKey: menuKey, onImages: attach, onPastedTextAttachment: pasteText)
            } action: {
                if let task = controller.fileTask {
                    ChatComposerAction(icon: "stop.fill", label: "Stop reading", disabled: false, action: { task.cancel() })
                } else if controller.asking != nil {
                    ChatComposerAction(icon: "stop.fill", label: controller.stoppingAsk ? "Stopping…" : "Stop answer",
                                       disabled: controller.stoppingAsk, action: controller.stopAsking)
                } else {
                    ChatComposerAction(icon: "arrow.up", label: "Send", disabled: !canSend, action: send)
                }
            } picker: {
                ChatSourcesPicker(store: app.store, overviewID: controller.moduleID, isPresented: $links.presented,
                                  catalog: $links.catalog, initialSelection: links.initialSelection ?? controller.sources) {
                    controller.draftSources = $0
                    links.saved()
                }
            }
            links.warning(sourceRange) { openSources(preferSuggestion: true) }
            if let error = controller.askFileError {
                Text(error).font(Theme.caption).foregroundStyle(Theme.bad).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(.horizontal, 12).padding(.bottom, 12).padding(.top, 8)

    }

    private func menuKey(_ key: UInt16) -> Bool {
        if key == Key.escape, links.presented { links.presented = false; return true }
        if let fileMenu {
            switch key {
            case Key.escape: dismissedMentionDraft = controller.askDraft; navigation.reset()
            case Key.returnKey, Key.enter:
                if let row = fileMenu.highlighted { pick(row) }
            case Key.up, Key.down:
                guard let query = mentionQuery, !fileMenu.rows.isEmpty else { return false }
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
        guard !busy, !links.presented, !map.messages.isEmpty || controller.askFailure != nil || controller.pendingHide != nil || controller.moduleProposal != nil || !controller.sources.isEmpty || !controller.askFiles.isEmpty || !controller.cancelledTurns.isEmpty else { return }
        controller.newChat(app)
    }

    private func send() {
        guard canSend else { return }
        if !links.loaded, sourceRange != nil {
            let draft = controller.askDraft
            Task {
                await links.load(app.store) { controller.askFileError = $0 }
                if links.loaded, controller.askDraft == draft { send() }
            }
            return
        }
        let text = prompt
        if let suggestion { controller.draftSources = suggestion }
        controller.askDraft = ""
        if activeImport != nil { controller.filesHidden = true }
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
