import Accessibility
import AppKit
import LecternCore
import SwiftUI

/// One lecture conversation, kept alive across slide navigation and Prepare/Review.
struct AskPanel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: LectureWindowModel
    let page: Int
    let cardID: UUID?
    var focus: FocusState<EditorField?>.Binding
    var offersAskActivity = false
    @State private var composerHeight: CGFloat = 76
    @State private var mentionNavigation = ChatMentionNavigation<ChatMention.ID>()
    @State private var dismissedMentionDraft: String?
    @State private var learningPointsExpanded = false
    @State private var sourcePickerPresented = false
    @State private var sourceCatalog: [ChatSourceModule] = []
    @State private var sourceCatalogLoaded = false
    @State private var dismissedSourceSuggestionDraft: String?
    @State private var pickerInitialSelection: ChatSources?
    @State private var pickerSuggestedDraft: String?
    @State private var followsTranscript = true

    private struct AnswerPreview: Equatable {
        let jobID: UUID
        let markdown: String
    }
    @State private var lastPreview: AnswerPreview?

    private var answerPreview: AnswerPreview? {
        guard let job = model.displayedRunningChat else { return nil }
        return AnswerPreview(jobID: job.id, markdown: ChatMarkdown.completedPrefix(model.progress(job.id)?.streamedText ?? ""))
    }

    private func revealAfter(_ message: ChatMessage) -> Int? {
        guard !message.stopped, let lastPreview, message.editJobID == lastPreview.jobID else { return nil }
        return ChatMarkdown.blocks(lastPreview.markdown).count
    }

    private var mentionQuery: String? {
        guard dismissedMentionDraft != model.chatDraft,
              let at = model.chatDraft.range(of: "@", options: .backwards) else { return nil }
        let query = String(model.chatDraft[at.upperBound...])
        return query.contains("\n") ? nil : query
    }
    private var matchedMentions: ChatMentionMenu? {
        guard let query = mentionQuery else { return nil }
        return ChatMentionMenu(choices: model.chatMentions, query: query, navigation: mentionNavigation)
    }
    private var waitingFlashcard: AskFlashcardReview? { model.currentAskFlashcard }
    private var waitingJobID: UUID? { waitingFlashcard == nil ? nil : model.askFlashcardJobID }
    private var answerReady: Bool {
        guard let waitingJobID else { return false }
        guard model.lecture.jobs.contains(where: { $0.id == waitingJobID && $0.state == .succeeded }) else { return false }
        return model.chatMessages.contains { $0.role == .assistant && $0.editJobID == waitingJobID && !$0.stopped }
    }
    private var visibleMessages: [ChatMessage] {
        guard let waitingJobID else { return model.chatMessages }
        return model.chatMessages.filter { $0.role != .assistant || $0.editJobID != waitingJobID }
    }
    private var parsedSourceRange: ChatSourceRange? {
        guard dismissedSourceSuggestionDraft != model.chatDraft else { return nil }
        return ChatSourceRange.parse(model.chatDraft, catalog: sourceCatalog)
    }
    private var needsSourceCatalog: Bool {
        model.displayedChat.sources?.isEmpty == false || parsedSourceRange != nil
    }
    private var sourceSuggestion: ChatSources? {
        guard case let .resolved(sources, _)? = parsedSourceRange else { return nil }
        return sources
    }
    private var hasUnresolvedSourceRange: Bool {
        if case .unresolved? = parsedSourceRange { return true }
        return false
    }
    private var promptSourceRange: NSRange? {
        guard case let .resolved(_, range)? = parsedSourceRange else { return nil }
        return range
    }
    private var currentSourceLabel: String {
        ChatSourceLabel.selection(model.displayedChat.sources, catalog: sourceCatalog, currentLectureID: model.ref.lectureID)
    }
    private func workingSourceLabel(for jobID: UUID?) -> String {
        guard let jobID else { return currentSourceLabel }
        if let userMessage = model.chatMessages.first(where: { $0.role == .user && $0.editJobID == jobID }) {
            guard let lectures = userMessage.sourceLectures, !lectures.isEmpty else { return "" }
            return ChatSourceLabel.messages(lectures)
        }
        return currentSourceLabel
    }

    private var announcedChatStage: String? {
        if model.isStoppingChat { return "Stopping" }
        if let job = model.displayedRunningChat {
            let progress = model.progress(job.id)
            if progress?.stage == "Persistence failed" { return "Couldn’t save the answer" }
            if answerPreview?.markdown.contains(where: { !$0.isWhitespace }) == true { return "Answering" }
            return writingHint(progress, jobID: job.id).doing
        }
        if model.isStartingChat { return "Preparing your question" }
        if let failure = model.chatPreparationFailure { return failure.wasStopped ? "Stopped" : "Couldn’t prepare your question" }
        if !model.chatFailures.isEmpty { return "AI couldn’t finish" }
        return nil
    }

    var body: some View {
        Group {
            if let tower = model.currentWaitTower {
                let status = model.waitTowerStatus(tower)
                WaitTowerView(round: tower.round, status: status.text, answerReady: status.ready)
                    .accessibilityAction(.escape) { model.leaveWaitTower() }
                    .overlay(alignment: .topTrailing) {
                        if model.runningChat != nil || model.chatPreparationTask != nil { stopButton.padding(12) }
                    }
            } else {
                transcript
            }
        }
        .task(id: model.displayedChat.id) {
            guard model.currentWaitTower == nil, !model.readOnly,
                  !(model.mode == .review && model.runningGenerate != nil) else { return }
            focus.wrappedValue = .ask
        }
        .onChange(of: announcedChatStage) { _, stage in
            if let stage { AccessibilityNotification.Announcement(stage).post() }
        }
        .onChange(of: model.displayedChat.id) { _, _ in
            sourcePickerPresented = false
            mentionNavigation.reset()
            lastPreview = nil
        }
        .onChange(of: answerPreview, initial: true) { _, preview in
            if let preview { lastPreview = preview }
        }
        .onChange(of: model.currentWaitTower != nil) { _, showing in
            if showing {
                if focus.wrappedValue == .ask { focus.wrappedValue = nil }
            } else if !model.readOnly, !model.app.showSettings, focus.wrappedValue == nil {
                focus.wrappedValue = .ask
            }
        }
    }

    private var transcript: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    let messages = visibleMessages
                    let latestUserIndex = messages.lastIndex { $0.role == .user }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            if model.chatMessages.isEmpty && model.displayedRunningChat == nil { emptyState }
                            ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                                ChatMessageView(model: model, message: message,
                                                hasLaterUserMessage: latestUserIndex.map { $0 > index } == true,
                                                revealAfter: revealAfter(message))
                                    .id(message.id)
                                let ended = model.pointsEnding(at: message.id)
                                if !ended.isEmpty { ConceptEndLine(points: ended) }
                                if let review = waitingFlashcard, review.questionID == message.id {
                                    flashcard(review)
                                } else if let receipt = model.askFlashcardReceipts[message.id] {
                                    Text(receipt.summary).font(Theme.caption).foregroundStyle(Theme.quiet)
                                } else if let receipt = model.waitTowerReceipts[message.id] {
                                    Text(receipt).font(Theme.caption).foregroundStyle(Theme.quiet)
                                }
                            }
                            if waitingFlashcard == nil { runningAnswer }
                            errors
                            Color.clear.frame(height: 1).id("chat-end")
                        }.padding(.horizontal, 18).padding(.vertical, 18)
                    }
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .defaultScrollAnchor(followsTranscript ? .bottom : nil, for: .sizeChanges)
                    .onScrollPhaseChange { old, new, context in
                        switch new {
                        case .interacting, .decelerating:
                            followsTranscript = false
                        case .idle where old != .animating:
                            followsTranscript = context.geometry.visibleRect.maxY >= context.geometry.contentSize.height - 28
                        default: break
                        }
                    }
                    .onChange(of: model.pendingChatMessage?.message.id) { _, id in
                        guard id != nil else { return }
                        followsTranscript = true
                        proxy.scrollTo("chat-end", anchor: .bottom)
                    }
                    .onChange(of: model.chatScrollTarget, initial: true) { _, target in
                        if let target {
                            followsTranscript = false
                            withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(target, anchor: .top) }
                        }
                    }
                    .onChange(of: model.displayedChat.id) { _, _ in
                        followsTranscript = true
                        proxy.scrollTo("chat-end", anchor: .bottom)
                    }
                }
                composer(maximumHeight: max(100, geometry.size.height * 0.45))
            }
        }
    }

    private func flashcard(_ review: AskFlashcardReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !answerReady {
                let hint = model.chatWorkingHint(waitingJobID.flatMap { model.progress($0) }, sourceLabel: workingSourceLabel(for: waitingJobID))
                ChatWorkingIndicator(hint)
            }
            AskFlashcardView(review: review, answerReady: answerReady, reveal: model.revealAskFlashcard) { rating in
                Task { await model.gradeAskFlashcard(rating) }
            }
        }
    }
    private var emptyTitle: String {
        if model.mode == .review, let id = model.selectedCardID { return "Ask about card \(model.cardNumbers[id] ?? 1)" }
        return model.focusedPage.map { "Ask about slide \($0)" } ?? "Ask about this lecture"
    }
    private var composerPlaceholder: String { "Ask anything · @ adds slides or cards" }
    private var emptyLine: String {
        if model.mode == .review, model.selectedCardID != nil { return "Ask about it, or tell it what to change on the card." }
        return model.focusedPage == nil ? "It finds what it needs in the lecture on its own." : "It sees this slide and finds the rest of the lecture on its own."
    }
    /// Calm, centred empty chat: the mark on a white tile inside faint rings, a title that follows the screen, one line.
    private var emptyState: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle().strokeBorder(Theme.border, lineWidth: 1).frame(width: 200, height: 200)
                Circle().strokeBorder(Theme.borderStrong.opacity(0.6), lineWidth: 1).frame(width: 132, height: 132)
                Circle().fill(Theme.aiWash).frame(width: 68, height: 68)
                RoundedRectangle(cornerRadius: 15).fill(Theme.surface)
                    .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(Theme.ai.opacity(0.18)))
                    .shadow(color: Theme.ai.opacity(0.14), radius: 8, y: 6)
                    .overlay(LogoMark().fill(Theme.ai).frame(width: 26, height: 26))
                    .frame(width: 52, height: 52)
                Circle().fill(Theme.ai.opacity(0.4)).frame(width: 6, height: 6).offset(x: 59, y: -67)
                Circle().fill(Theme.borderStrong).frame(width: 4, height: 4).offset(x: -76, y: 54)
            }
            .frame(width: 200, height: 200)
            .accessibilityHidden(true)
            Text(emptyTitle).font(Theme.serif(25)).foregroundStyle(Theme.ink).padding(.top, 6)
            Text(emptyLine).font(.system(size: 13)).foregroundStyle(Theme.quiet).multilineTextAlignment(.center)
                .lineSpacing(2).frame(maxWidth: 230).padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .containerRelativeFrame(.vertical) { length, _ in max(0, length - 36) }
        .accessibilityElement(children: .combine)
    }
    @ViewBuilder private var runningAnswer: some View {
        if let job = model.displayedRunningChat {
            let progress = model.progress(job.id)
            let text = answerPreview?.markdown ?? ""
            let answering = text.contains { !$0.isWhitespace }
            VStack(alignment: .leading, spacing: 10) {
                if progress?.stage == "Persistence failed" {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Couldn’t save the answer", systemImage: "exclamationmark.triangle").font(.system(size: 12.5, weight: .semibold))
                        if let warning = progress?.warning { Text(warning).font(Theme.small).textSelection(.enabled) }
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.badWash, in: RoundedRectangle(cornerRadius: 9))
                } else if model.isStoppingChat {
                    ChatWorkingIndicator(doing: "Stopping", done: nil)
                } else if answering {
                    if let progress { answerReceipt(progress) }
                    ChatCitedMarkdownView(model: model, text: text, jobID: job.id, streaming: true)
                        .id(job.id)
                } else {
                    ChatWorkingIndicator(writingHint(progress, jobID: job.id))
                }
            }
        } else if model.isStartingChat {
            ChatWorkingIndicator(doing: model.isStoppingChat ? "Stopping" : "Preparing your question", done: nil)
        }
    }
    private func writingHint(_ progress: JobProgress?, jobID: UUID) -> ChatWorkHint {
        var hint = model.chatWorkingHint(progress, sourceLabel: workingSourceLabel(for: jobID))
        if progress?.streamedText.contains(where: { !$0.isWhitespace }) == true, hint.glyph != .writing {
            hint.doing = "Writing the answer"
            hint.glyph = .writing
            hint.detail = nil
            hint.chips = []
        }
        return hint
    }

    @ViewBuilder private func answerReceipt(_ progress: JobProgress) -> some View {
        let completed = Set(progress.activity.compactMap { step -> ContextRef? in
            if case .reading(let ref) = step { return ref }
            return nil
        })
        let read = progress.read.filter { completed.contains($0) }
        let included = progress.read.filter { !completed.contains($0) }
        let webReceipt = progress.webReceipt?.activityLabels ?? []
        if !progress.read.isEmpty || !webReceipt.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark")
                    receiptContext(read, label: "Read")
                    receiptContext(included, label: "Included")
                    ForEach(webReceipt, id: \.self) { Text($0) }
                }
                let context = [read.isEmpty ? nil : "Read " + model.chatContextLabel(read),
                               included.isEmpty ? nil : "Included " + model.chatContextLabel(included)].compactMap { $0 }
                Text((context + webReceipt).joined(separator: " · "))
            }
            .font(.system(size: 11)).foregroundStyle(Theme.faint)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func receiptContext(_ refs: [ContextRef], label: String) -> some View {
        if !refs.isEmpty {
            let chips = refs.compactMap(model.chatActivityChip)
            if chips.count == refs.count {
                Text(label)
                ForEach(chips, id: \.self) { ChatActivityChip(label: $0) }
            } else {
                Text(label + " " + model.chatContextLabel(refs))
            }
        }
    }

    @ViewBuilder private var errors: some View {
        if let failure = model.chatPreparationFailure, failure.chatID == model.displayedChat.id {
            VStack(alignment: .leading, spacing: 9) {
                Label(failure.wasStopped ? "Stopped" : "Couldn’t prepare your question",
                      systemImage: failure.wasStopped ? "stop.fill" : "exclamationmark.triangle")
                    .font(.system(size: 12.5, weight: .semibold))
                Text(failure.message).font(Theme.small).textSelection(.enabled)
                HStack {
                    Button("Try again") { Task { await model.sendChat(retrying: failure) } }.buttonStyle(SecondaryButtonStyle())
                    if needsSettings(failure.message) { Button("Open Settings") { model.app.showSettings = true }.buttonStyle(SecondaryButtonStyle()) }
                    Button("Dismiss") { model.chatPreparationFailure = nil }.buttonStyle(.plain)
                }.disabled(model.readOnly || model.isStartingChat || model.runningChat != nil || waitingFlashcard != nil)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.badWash, in: RoundedRectangle(cornerRadius: 9))
        }
        ForEach(model.chatFailures) { job in
            VStack(alignment: .leading, spacing: 9) {
                Label("AI couldn’t finish", systemImage: "exclamationmark.triangle").font(.system(size: 12.5, weight: .semibold))
                Text(job.error ?? "Lectern closed before the answer finished.").font(Theme.small).textSelection(.enabled)
                HStack {
                    Button("Try again") { Task { await model.retry(job.id) } }.buttonStyle(SecondaryButtonStyle())
                    if needsSettings(job.error ?? "") {
                        Button("Open Settings") { model.app.showSettings = true }.buttonStyle(SecondaryButtonStyle())
                    }
                    Button("Dismiss") { model.dismissedJobIDs.insert(job.id) }.buttonStyle(.plain)
                }.disabled(model.readOnly || waitingFlashcard != nil)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.badWash, in: RoundedRectangle(cornerRadius: 9))
        }
    }
    private func needsSettings(_ message: String) -> Bool {
        ["login", "auth", "sign in", "subscription profile", "configure", "api key"].contains { message.localizedCaseInsensitiveContains($0) }
    }
    private func composer(maximumHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let query = mentionQuery, let menu = matchedMentions {
                mentionMenu(menu).id(query)
            }
            VStack(spacing: 0) {
                if mentionQuery == nil && waitingFlashcard == nil && !model.newChatLearningPoints.isEmpty {
                    LearningPointDrawer(model: model, expanded: $learningPointsExpanded)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        .zIndex(0)
                }
                composerBox(maximumHeight: maximumHeight).zIndex(1)
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: model.newChatLearningPoints.map(\.id))
            .clipped()
            if sourceCatalogLoaded, hasUnresolvedSourceRange {
                HStack(spacing: 4) {
                    Text("Couldn’t match that lecture range.").foregroundStyle(Theme.quiet)
                    Button("Pick sources") { openSourcePicker(preferSuggestion: true) }.buttonStyle(.plain).foregroundStyle(Theme.ai)
                }.font(.system(size: 11)).padding(.top, 1)
            }
            attachmentError
            if model.pendingNewChat != nil { newChatError }
        }.padding(.horizontal, 12).padding(.bottom, 12).padding(.top, 8)
            .onChange(of: model.chatDraft) { _, draft in
                if draft != dismissedMentionDraft { dismissedMentionDraft = nil }
                if draft != dismissedSourceSuggestionDraft { dismissedSourceSuggestionDraft = nil }
            }
            .onChange(of: mentionQuery) { _, query in
                mentionNavigation.reset(unlessQueryIs: query)
            }
            .task(id: needsSourceCatalog ? model.displayedChat.id : nil) {
                if needsSourceCatalog { await loadSourceCatalog() }
            }
    }
    private func composerBox(maximumHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    if model.chatContext.followsScreen && !model.visibleScreenChatContext.isEmpty {
                        contextChip(model.chatContextLabel(model.visibleScreenChatContext), automatic: true) { model.chatContext.followsScreen = false }
                    }
                    if let sourceSuggestion {
                        sourceChip(sourceSuggestion, suggested: true)
                    } else if let sources = model.displayedChat.sources, !sources.isEmpty {
                        sourceChip(sources)
                    }
                    ForEach(model.chatContext.pins, id: \.self) { ref in contextChip(model.contextLabel(ref)) { model.chatContext.pins.removeAll { $0 == ref } } }
                }.padding(.horizontal, 10).padding(.top, 9)
            }
            if sourceSuggestion != nil {
                Text("from your message").font(.system(size: 10.5)).foregroundStyle(Theme.quiet).padding(.horizontal, 14).padding(.top, 3)
            }
            if !model.chatDraftAttachments.isEmpty {
                ChatAttachmentStrip(model: model, attachments: model.chatDraftAttachments, remove: model.readOnly || model.isStartingChat ? nil : { model.removeChatImage($0) })
                    .padding(.horizontal, 9).padding(.top, 7)
            }
            ZStack(alignment: .topLeading) {
                if model.chatDraft.isEmpty { Text(composerPlaceholder).font(.system(size: 13.5)).foregroundStyle(Theme.faint).padding(.horizontal, 12).padding(.top, 10).allowsHitTesting(false) }
                ChatComposerTextView(text: Binding(get: { model.chatDraft }, set: { model.setChatDraft($0) }), height: $composerHeight, sourceRange: promptSourceRange,
                                     focused: focus.wrappedValue == .ask, editable: !model.readOnly, maximumHeight: max(76, maximumHeight - 80),
                                     onFocus: { focus.wrappedValue = $0 ? .ask : nil }, onSend: send, onMenuKey: menuKey,
                                     onFlashcardKey: model.handleAskFlashcardKey,
                                     onImages: { images in Task { await model.importChatImages(images) }; focus.wrappedValue = .ask },
                                     onPastedTextAttachment: { text in Task { await model.importChatText(text) }; focus.wrappedValue = .ask })
                    .focused(focus, equals: .ask)
                    .frame(height: composerHeight).padding(.horizontal, 5)
            }
            HStack {
                Button { model.setChatDraft(model.chatDraft + "@"); focus.wrappedValue = .ask } label: { Image(systemName: "at") }
                    .buttonStyle(.plain).help("Attach context").disabled(model.readOnly)
                Button { model.chooseChatImages() } label: { Image(systemName: "paperclip").frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("Attach images · paste or drop anywhere in this pane")
                    .accessibilityLabel("Attach images").disabled(!model.canAttachChatImages)
                Button { openSourcePicker(preferSuggestion: true) } label: {
                    Label("Sources", systemImage: "books.vertical").font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(model.displayedChat.sources?.isEmpty == false ? Theme.aiWash : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.displayedChat.sources?.isEmpty == false ? Theme.ai : Theme.quiet)
                .help("Choose read-only lecture sources")
                .disabled(!model.canPickChatSources)
                .popover(isPresented: $sourcePickerPresented, arrowEdge: .bottom) {
                    ChatSourcesPicker(model: model, isPresented: $sourcePickerPresented, catalog: $sourceCatalog,
                                      initialSelection: pickerInitialSelection ?? model.displayedChat.sources,
                                      onSaved: {
                                          if let draft = pickerSuggestedDraft { dismissedSourceSuggestionDraft = draft }
                                          pickerSuggestedDraft = nil
                                      })
                }
                if model.isImportingChatImages { ProgressView().controlSize(.mini).accessibilityLabel("Preparing attachment") }
                Spacer()
                if model.runningChat != nil || model.chatPreparationTask != nil {
                    stopButton
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up").font(.system(size: 13, weight: .semibold))
                            .frame(width: 27, height: 27).background(Theme.ai, in: Circle()).foregroundStyle(.white)
                    }
                    .buttonStyle(.plain).disabled((model.chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.chatDraftAttachments.isEmpty) || model.readOnly || model.pendingNewChat != nil || model.isStartingChat || model.isImportingChatImages || waitingFlashcard != nil).help("Send")
                }
            }.padding(.horizontal, 12).padding(.bottom, 9)
        }
        .background { RoundedRectangle(cornerRadius: 13).fill(Theme.surface) }
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(focus.wrappedValue == .ask ? Theme.ai : Theme.borderStrong))
    }
    private var stopButton: some View {
        Button { Task { await model.stopCurrentChat() } } label: {
            Label(model.isStoppingChat ? "Stopping…" : "Stop", systemImage: "stop.fill")
        }
        .disabled(model.isStoppingChat)
        .buttonStyle(.plain).foregroundStyle(Theme.ai).help("Stop and keep the partial answer")
    }

    @ViewBuilder private var newChatError: some View {
        if let message = model.newChatSaveError {
            HStack(alignment: .top) {
                Text(message).font(Theme.caption).foregroundStyle(Theme.bad).textSelection(.enabled)
                Spacer(minLength: 4)
                Button("Retry saving chat") { Task { await model.retryNewChat() } }
                    .buttonStyle(.plain).foregroundStyle(Theme.ai).disabled(model.readOnly)
            }
        }
    }
    @ViewBuilder private var attachmentError: some View {
        if let error = model.chatAttachmentError {
            HStack(alignment: .top) {
                Text(error).font(Theme.caption).foregroundStyle(Theme.bad)
                Spacer(minLength: 4)
                Button { model.chatAttachmentError = nil } label: { Image(systemName: "xmark").font(.system(size: 10)) }
                    .buttonStyle(.plain).help("Dismiss attachment error")
            }
        }
    }
    private func mentionMenu(_ menu: ChatMentionMenu) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if menu.rows.isEmpty { Text("No matching context").font(Theme.small).padding(9) }
                    ForEach(menu.rows) { mention in
                        let isHighlighted = mention.id == menu.highlighted?.id
                        let scopeBackground = mention.isSelected ? Theme.aiWash : Color.clear
                        Button { pick(mention) } label: {
                            HStack {
                                Image(systemName: mention.icon)
                                Text(mention.label).lineLimit(1)
                                Spacer()
                                if mention.isSelected { Image(systemName: "checkmark").accessibilityHidden(true) }
                            }
                            .font(Theme.small).padding(.horizontal, 9).padding(.vertical, 7)
                            .foregroundStyle(mention.isSelected ? Theme.ai : Theme.ink)
                            .background(isHighlighted ? Theme.border : scopeBackground, in: RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain).focusable(false).disabled(mention.isSelected)
                        .accessibilityAddTraits(mention.isSelected ? .isSelected : [])
                    }
                }.padding(4)
            }.focusable(false)
                .frame(maxHeight: 190).background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border))
                .onChange(of: menu.highlighted?.id, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
        }
    }
    private func contextChip(_ title: String, automatic: Bool = false, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            if automatic { Circle().fill(Theme.ai).frame(width: 5, height: 5) }
            Text(title).lineLimit(1)
            Button(action: remove) { Image(systemName: "xmark").font(.system(size: 8, weight: .semibold)) }.buttonStyle(.plain)
        }.font(.system(size: 10.5)).foregroundStyle(Theme.ai).padding(.horizontal, 7).padding(.vertical, 4).background(Theme.aiWash, in: RoundedRectangle(cornerRadius: 5))
    }
    private func sourceChip(_ sources: ChatSources, suggested: Bool = false) -> some View {
        let groups = ChatSourceLabel.groups(sources, catalog: sourceCatalog, currentLectureID: model.ref.lectureID)
        let title = ChatSourceLabel.selection(sources, catalog: sourceCatalog, currentLectureID: model.ref.lectureID)
        return HStack(spacing: 5) {
            Button { openSourcePicker(preferSuggestion: suggested) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "books.vertical")
                    if groups.count == 1, let group = groups.first {
                        Text(group.moduleName).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                        Text(group.range).fixedSize().layoutPriority(1)
                    } else if groups.count > 1 {
                        Text("\(groups.count) modules").lineLimit(1).frame(maxWidth: 100, alignment: .leading)
                        Text(multiModuleRangeSummary(groups)).lineLimit(1).fixedSize().layoutPriority(1)
                    } else {
                        Text("Sources").lineLimit(1)
                    }
                }
                .frame(maxWidth: 240)
            }
            .buttonStyle(.plain).help(title.isEmpty ? "Edit sources" : title)
            Button {
                if suggested {
                    dismissedSourceSuggestionDraft = model.chatDraft
                    return
                }
                Task {
                    do {
                        try await model.session.setChatSources(ChatSources(), chatID: model.lecture.currentChat.id)
                        try await model.session.refresh()
                    } catch { model.errorMessage = LectureWindowModel.describe(error) }
                }
            } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .semibold)) }
                .buttonStyle(.plain).help(suggested ? "Ignore sources from this message" : "Clear sources")
                .disabled(model.readOnly || model.isStartingChat || model.runningChat != nil)
        }
        .font(.system(size: 10.5)).foregroundStyle(Theme.ai)
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(Theme.aiWash, in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.ai, style: StrokeStyle(lineWidth: 1, dash: suggested ? [3, 2] : [])))
    }
    private func multiModuleRangeSummary(_ groups: [ChatSourceLabel.Group]) -> String {
        guard let first = groups.first else { return "" }
        return groups.count == 1 ? first.range : "\(first.range) +\(groups.count - 1)"
    }
    private func loadSourceCatalog() async {
        do {
            let catalog = try await model.app.store.chatSourceCatalog()
            try Task.checkCancellation()
            sourceCatalog = catalog
            sourceCatalogLoaded = true
        } catch is CancellationError {
        } catch {
            sourceCatalogLoaded = false
            model.errorMessage = LectureWindowModel.describe(error)
        }
    }
    private func openSourcePicker(preferSuggestion: Bool) {
        if preferSuggestion, let sourceSuggestion {
            pickerInitialSelection = sourceSuggestion
        } else {
            pickerInitialSelection = model.displayedChat.sources ?? ChatSources()
        }
        pickerSuggestedDraft = sourceSuggestion == nil ? nil : model.chatDraft
        sourcePickerPresented = true
    }
    private func menuKey(_ key: UInt16) -> Bool {
        guard let query = mentionQuery else { return false }
        switch key {
        case Key.escape:
            dismissedMentionDraft = model.chatDraft
            mentionNavigation.reset()
        case Key.down, Key.up:
            guard let menu = matchedMentions, !menu.rows.isEmpty else { return false }
            mentionNavigation.move(by: key == Key.down ? 1 : -1, query: query, rowIDs: menu.enabledRowIDs)
        case Key.returnKey, Key.enter:
            if let row = matchedMentions?.highlighted { pick(row) }
        default:
            return false
        }
        return true
    }
    private func pick(_ mention: ChatMention) {
        guard matchedMentions?.rows.contains(where: { $0.id == mention.id && !$0.isSelected }) == true,
              let at = model.chatDraft.range(of: "@", options: .backwards) else { return }
        mentionNavigation.reset()
        model.setChatDraft(String(model.chatDraft[..<at.lowerBound]))
        switch mention.action {
        case .followScreen:
            model.chatContext.followsScreen = true
            focus.wrappedValue = .ask
        case .pin(let ref):
            model.chatContext.pin(ref)
            focus.wrappedValue = .ask
        case .openSources:
            dismissedMentionDraft = model.chatDraft
            openSourcePicker(preferSuggestion: true)
        }
    }
    private func send() {
        guard !sourcePickerPresented, model.pendingNewChat == nil, model.runningChat == nil, waitingFlashcard == nil else { return }
        let selection = sourceSuggestion
        let resolveSources = !sourceCatalogLoaded && parsedSourceRange != nil
        Task {
            await model.sendChat(sources: selection, resolveSources: resolveSources, offersAskActivity: offersAskActivity)
        }
    }
}

/// Marks where a discussion ended and what it left for the cards.
struct ConceptEndLine: View {
    let points: [LearningPoint]
    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Theme.border).frame(height: 1)
            HStack(spacing: 4) {
                Text(verdict).fontWeight(.semibold).foregroundStyle(Theme.good)
                Text("· \(Format.count(points.count, "card draft"))").foregroundStyle(Theme.faint)
            }.font(.system(size: 10.5)).fixedSize()
            Rectangle().fill(Theme.border).frame(height: 1)
        }
        .accessibilityElement(children: .combine)
    }
    private var verdict: String {
        if points.contains(where: { $0.kind == .misconception }) { return "Misconception cleared up" }
        if points.contains(where: { $0.kind == .ownWords }) { return "In your words" }
        let tries = (points.compactMap(\.difficulty).max() ?? 0) + 1
        return tries > 1 ? "Clicked after \(tries) tries" : "Clicked"
    }
}

struct ChatHistoryControls: View {
    @Bindable var model: LectureWindowModel
    @State private var history = false
    @State private var deleting: UUID?
    var body: some View {
        HStack(spacing: 10) {
            Button { history.toggle() } label: { Image(systemName: "clock.arrow.circlepath") }
                .help("Earlier chats").popover(isPresented: $history, arrowEdge: .bottom) { historyList }
            Button { Task { await model.newChat() } } label: { Image(systemName: "square.and.pencil") }
                .help("New chat · ⌘N").accessibilityLabel("New chat")
                .disabled(model.readOnly || model.pendingNewChat != nil || model.runningChat != nil || model.isStartingChat || model.isImportingChatImages || model.isShowingAskActivity)
        }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.quiet)
    }
    private var historyList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Earlier chats").font(.system(size: 14, weight: .semibold))
            if model.earlierChats.isEmpty { Text("Your previous chats will appear here.").font(Theme.small).foregroundStyle(Theme.quiet) }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(model.earlierChats) { chat in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Button { Task { await model.resumeChat(chat.id); history = false } } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(chat.title.isEmpty ? "Untitled chat" : chat.title).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                                        Text("\(chat.updatedAt.formatted(date: .abbreviated, time: .omitted)) · \(chat.messages.count) messages").font(Theme.caption).foregroundStyle(Theme.faint)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.plain).disabled(model.pendingNewChat != nil || model.runningChat != nil || model.isStartingChat || model.isImportingChatImages || model.isShowingAskActivity)
                                Button { deleting = chat.id } label: { Image(systemName: "trash").foregroundStyle(Theme.faint) }.buttonStyle(.plain).help("Delete chat").disabled(model.readOnly || model.pendingNewChat != nil)
                            }
                            if deleting == chat.id {
                                HStack { Text("Delete this chat?").font(Theme.small); Spacer(); Button("Cancel") { deleting = nil }; Button("Delete", role: .destructive) { Task { await model.deleteChat(chat.id); deleting = nil } } }.font(Theme.small)
                            }
                        }.padding(9).background(Theme.inset, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }.frame(maxHeight: 330)
        }.padding(16).frame(width: 310)
    }
}
