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
    @State private var composerHeight = ChatComposerTextView.minimumHeight
    @State private var composerHasContentAbove = false
    @State private var composerChipHeight: CGFloat = 23
    @State private var explicitlyFollowsScreen = false
    @State private var explicitlyPinnedStudyCards: Set<UUID> = []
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

    private var streamingAnswer: ChatTranscriptRow? {
        guard !model.isStoppingChat, let job = model.displayedRunningChat, !job.runsCardCreation,
              let progress = model.progress(job.id), progress.stage != "Persistence failed" else { return nil }
        return ChatTranscriptRow.streaming(jobID: job.id, text: progress.streamedText)
    }

    private var mentionQuery: String? {
        guard focus.wrappedValue == .ask, dismissedMentionDraft != model.chatDraft,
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
    private func transcriptRows(messages: [ChatMessage], streaming: ChatTranscriptRow?) -> [ChatTranscriptRow] {
        let saved = messages.map { ChatTranscriptRow(message: $0) }
        guard let streaming, !saved.contains(where: { $0.id == streaming.id }) else { return saved }
        return saved + [streaming]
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
        return sources.inheritingFullSelections(from: model.displayedChat.sources)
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
            if streamingAnswer != nil { return "Answering" }
            return model.chatWorkingHint(progress, sourceLabel: workingSourceLabel(for: job.id))?.doing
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
            guard model.currentWaitTower == nil, !model.readOnly else { return }
            focus.wrappedValue = .ask
        }
        .onChange(of: announcedChatStage) { _, stage in
            if let stage { AccessibilityNotification.Announcement(stage).post() }
        }
        .onChange(of: model.displayedChat.id) { _, _ in
            sourcePickerPresented = false
            model.chatAttachmentPreview = nil
            mentionNavigation.reset()
            explicitlyFollowsScreen = false
            explicitlyPinnedStudyCards.removeAll()
        }
        .onDisappear { model.chatAttachmentPreview = nil }
        .onChange(of: model.currentWaitTower != nil) { _, showing in
            if showing {
                model.chatAttachmentPreview = nil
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
                    let streaming = waitingFlashcard == nil ? streamingAnswer : nil
                    let rows = transcriptRows(messages: messages, streaming: streaming)
                    let showsEmptyIntro = messages.isEmpty && model.displayedRunningChat == nil
                        && !model.isStartingChat && model.chatPreparationFailure == nil && model.chatFailures.isEmpty
                    let latestUserIndex = messages.lastIndex { $0.role == .user }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            if showsEmptyIntro { emptyState }
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                let message = row.message
                                ChatMessageView(model: model, message: message,
                                                hasLaterUserMessage: latestUserIndex.map { $0 > index } == true,
                                                streaming: row.isStreaming, openAttachment: { attachment in
                                                    openAttachment(attachment, isDraft: false)
                                                })
                                    .id(row.id)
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
                            if waitingFlashcard == nil, streaming == nil { runningStatus }
                            errors
                            if !showsEmptyIntro { Color.clear.frame(height: 1).id("chat-end") }
                        }.padding(.horizontal, 18).padding(.vertical, 18)
                    }
                    .scrollIndicators(showsEmptyIntro ? .hidden : .automatic)
                    .scrollBounceBehavior(.basedOnSize)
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
                        if let row = rows.first(where: { $0.message.id == target }) {
                            followsTranscript = false
                            withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(row.id, anchor: .top) }
                        }
                    }
                    .onChange(of: model.displayedChat.id) { _, _ in
                        followsTranscript = true
                        proxy.scrollTo("chat-end", anchor: .bottom)
                    }
                }
                // Let the menu cover the transcript without changing its viewport.
                .overlay(alignment: .bottom) {
                    if let query = mentionQuery, let menu = matchedMentions {
                        mentionMenu(menu).id(query)
                            .padding(.horizontal, 12)
                    }
                }
                composer(maximumChipHeight: chipTrayLimit(for: geometry.size.height))
            }
            .allowsHitTesting(model.chatAttachmentPreview == nil)
            .accessibilityHidden(model.chatAttachmentPreview != nil)
            .overlay {
                if let preview = model.chatAttachmentPreview {
                    ChatAttachmentPreview(model: model, attachment: preview.attachment, close: closeAttachment,
                                          remove: preview.isDraft && canRemoveDraftAttachment ? {
                        model.removeChatImage(preview.attachment.id)
                        closeAttachment()
                    } : nil)
                    .id(preview.attachment.id)
                }
            }
        }
    }

    private func flashcard(_ review: AskFlashcardReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !answerReady,
               let hint = model.chatWorkingHint(waitingJobID.flatMap { model.progress($0) },
                                                sourceLabel: workingSourceLabel(for: waitingJobID)) {
                ChatWorkingIndicator(hint)
            }
            AskFlashcardView(review: review, answerReady: answerReady, reveal: model.revealAskFlashcard) { rating in
                Task { await model.gradeAskFlashcard(rating) }
            }
        }
    }
    private var screenCardNumber: Int? { cardID.flatMap { model.cardNumbers[$0] } }
    private var screenPage: Int? {
        // Review can page through a card’s source slides inside the sidebar.
        if let slide = model.screenChatContext.compactMap({ ref -> Int? in
            if case let .slide(number) = ref { return number }
            return nil
        }).first { return slide }
        return page > 0 ? page : nil
    }
    private var emptyLecture: Bool {
        !model.isStudyChat && model.lecture.pageCount == 0 && model.activeCards.isEmpty
    }
    private var screenEyebrow: String {
        if emptyLecture {
            let slot = model.app.module(model.ref.moduleID)?.lectureSlots[model.ref.lectureID]
            return "Lecture \(Format.lectureName(model.lecture.name, slotNumber: slot)) · No slides"
        }
        let mode = model.isStudyChat ? "Study" : model.mode == .review ? "Review" : "Prepare"
        let context = [screenCardNumber.map { "Card \($0)" }, screenPage.map { "Slide \($0)" }].compactMap { $0 }
        return ([mode] + (context.isEmpty ? [model.lecture.name] : context)).joined(separator: " · ")
    }
    private var emptyTitle: String {
        if emptyLecture { return "Ask, or make cards" }
        if let number = screenCardNumber { return "Ask about card \(number)" }
        if cardID != nil { return "Ask about this card" }
        return screenPage.map { "Ask about slide \($0)" } ?? "Ask about this lecture"
    }
    private var emptyLine: String {
        if model.readOnly { return "Resume this chat to ask a question." }
        if emptyLecture { return "Paste a screenshot, drop a file, or just describe it. Ask for cards and they land in Review." }
        if cardID != nil {
            if model.mode == .review, !model.isStudyChat {
                return "Ask about it, or tell it what to change on the card."
            }
            return "Ask for an explanation or work through what’s on the card."
        }
        return screenPage == nil ? "Ask about the material in this lecture." : "Ask about this slide or how it connects to the lecture."
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: Radius.l).fill(Theme.ink)
                .overlay(LogoMark().fill(Theme.surface).frame(width: 19, height: 19))
                .frame(width: 47, height: 47)
                .accessibilityHidden(true)
            Text(screenEyebrow)
                .font(Theme.eyebrow).tracking(0.65).textCase(.uppercase)
                .foregroundStyle(Theme.quiet).padding(.top, 19)
            Text(emptyTitle)
                .font(Theme.heading(emptyLecture ? 24 : 27)).tracking(-0.9).foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader).padding(.top, 7)
            Text(emptyLine)
                .font(.system(size: 13.5)).foregroundStyle(Theme.quiet)
                .lineSpacing(2).frame(maxWidth: 250).padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .containerRelativeFrame(.vertical) { length, _ in max(0, length - 36) }
        .accessibilityElement(children: .combine)
    }
    @ViewBuilder private var runningStatus: some View {
        if let job = model.displayedRunningChat {
            let progress = model.progress(job.id)
            VStack(alignment: .leading, spacing: 10) {
                if progress?.stage == "Persistence failed" {
                    Banner(.bad, title: "Couldn’t save the answer", message: progress?.warning ?? "")
                } else if model.isStoppingChat {
                    ChatWorkingIndicator(doing: "Stopping", done: nil)
                } else if job.runsCardCreation {
                    CardRunBlock(model: model, job: job)
                } else if let hint = model.chatWorkingHint(progress, sourceLabel: workingSourceLabel(for: job.id)) {
                    ChatWorkingIndicator(hint)
                }
            }
        } else if model.isStartingChat {
            ChatWorkingIndicator(doing: model.isStoppingChat ? "Stopping" : "Preparing your question", done: nil)
        }
    }
    @ViewBuilder private var errors: some View {
        if let failure = model.chatPreparationFailure, failure.chatID == model.displayedChat.id {
            Banner(.bad, title: failure.wasStopped ? "Stopped" : "Couldn’t prepare your question",
                   message: failure.message) {
                HStack {
                    Button("Try again") { Task { await model.sendChat(retrying: failure) } }.buttonStyle(SecondaryButtonStyle())
                    if needsSettings(failure.message) { Button("Open Settings") { model.app.showSettings = true }.buttonStyle(SecondaryButtonStyle()) }
                    Button("Dismiss") { model.chatPreparationFailure = nil }.buttonStyle(QuietButtonStyle(size: .sm))
                }.disabled(model.readOnly || model.isStartingChat || model.runningChat != nil || waitingFlashcard != nil)
            }
        }
        ForEach(model.chatFailures) { job in
            Banner(.bad, title: "AI couldn’t finish",
                   message: job.error ?? "Lectern closed before the answer finished.") {
                HStack {
                    Button("Try again") { Task { await model.retry(job.id) } }.buttonStyle(SecondaryButtonStyle())
                    if needsSettings(job.error ?? "") {
                        Button("Open Settings") { model.app.showSettings = true }.buttonStyle(SecondaryButtonStyle())
                    }
                    Button("Dismiss") { model.dismissedJobIDs.insert(job.id) }.buttonStyle(QuietButtonStyle(size: .sm))
                }.disabled(model.readOnly || waitingFlashcard != nil)
            }
        }
    }
    private func needsSettings(_ message: String) -> Bool {
        ["login", "auth", "sign in", "subscription profile", "configure", "api key"].contains { message.localizedCaseInsensitiveContains($0) }
    }
    private func composer(maximumChipHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let suggestion = sourceSuggestion {
                sourceChip(suggestion, suggested: true)
                    .accessibilityHint("Suggested from your message")
            }
            VStack(spacing: 0) {
                if waitingFlashcard == nil && !model.newChatLearningPoints.isEmpty {
                    LearningPointDrawer(model: model, expanded: $learningPointsExpanded)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        .zIndex(0)
                }
                composerBox(maximumChipHeight: maximumChipHeight).zIndex(1)
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: model.newChatLearningPoints.map(\.id))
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
            .onChange(of: model.chatContext.pins) { _, pins in
                explicitlyPinnedStudyCards = explicitlyPinnedStudyCards.filter { pins.contains(.card($0)) }
            }
            .onChange(of: mentionQuery) { _, query in
                mentionNavigation.reset(unlessQueryIs: query)
            }
            .task(id: needsSourceCatalog ? model.displayedChat.id : nil) {
                if needsSourceCatalog { await loadSourceCatalog() }
            }
    }
    private var composerPlaceholder: String { canStop ? "Ask a follow-up" : "@ adds slides, cards, lectures" }
    private var canStop: Bool { model.runningChat != nil || model.chatPreparationTask != nil }
    private var canSend: Bool {
        !model.readOnly && model.pendingNewChat == nil && !model.isStartingChat && !model.isImportingChatImages
            && (!model.usesTickedSlides || (1...100).contains(model.generationPages.count))
            && model.canSendStudyFocus && waitingFlashcard == nil && !canStop
            && (model.chatDraft.contains { !$0.isWhitespace } || !model.chatDraftAttachments.isEmpty)
    }
    private var explicitPins: [ContextRef] {
        model.chatContext.pins.filter { ref in
            // Study’s current card is part of the default request context.
            guard model.isStudyChat, case let .card(id) = ref, id == cardID else { return true }
            return explicitlyPinnedStudyCards.contains(id)
        }
    }

    private func chipTrayLimit(for sidebarHeight: CGFloat) -> CGFloat {
        let rowStride = ChatComposerChip<Text>.height + 5
        let rows = min(5, max(1, Int((sidebarHeight * 0.28 + 5) / rowStride)))
        return CGFloat(rows) * rowStride - 5
    }

    @ViewBuilder private func composerChips(maximumHeight: CGFloat) -> some View {
        let sources = model.displayedChat.sources
        let pins = model.usesTickedSlides ? [] : explicitPins
        let follows = !model.usesTickedSlides && explicitlyFollowsScreen && model.chatContext.followsScreen
        if model.usesTickedSlides {
            ChatComposerChip(isSource: true, title: "ticked slides", remove: model.readOnly ? nil : {
                Task { await model.setSlideDraft(enabled: false) }
            }) {
                Label(Format.count(model.generationPages.count, "ticked slide"), systemImage: "checkmark.square")
            }
            .padding(.horizontal, 9).padding(.top, 8)
            .help("Slides " + model.generationPages.map(String.init).joined(separator: ", "))
        }
        if follows || sources?.isEmpty == false || !pins.isEmpty {
            ScrollView {
                chipRows(sources: sources, pins: pins, follows: follows)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerChipHeight = $0 }
            }
            .frame(height: min(composerChipHeight, maximumHeight))
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(composerChipHeight > maximumHeight ? .automatic : .hidden)
            .padding(.horizontal, 9)
            .padding(.top, 8)
        }
    }

    private func chipRows(sources: ChatSources?, pins: [ContextRef], follows: Bool) -> some View {
        ChatChipFlow(horizontalSpacing: 5, verticalSpacing: 5) {
            if let sources, !sources.isEmpty { sourceChip(sources) }
            if follows {
                let title = "What I’m looking at"
                ChatComposerChip(title: title, remove: model.readOnly ? nil : {
                    model.chatContext.followsScreen = false
                    explicitlyFollowsScreen = false
                }) { Text(title) }
            }
            ForEach(pins, id: \.self) { ref in
                let title = model.contextLabel(ref)
                ChatComposerChip(title: title, remove: model.readOnly ? nil : {
                    model.chatContext.pins.removeAll { $0 == ref }
                }) { Text(title) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func composerBox(maximumChipHeight: CGFloat) -> some View {
        let focused = focus.wrappedValue == .ask
        return composerSurface(maximumChipHeight: maximumChipHeight, focused: focused)
            .onChange(of: sourcePickerPresented) { _, isPresented in
                if !isPresented, !model.readOnly, !model.app.showSettings { focus.wrappedValue = .ask }
            }
            .popover(isPresented: $sourcePickerPresented, arrowEdge: .bottom) {
                composerSourcesPicker
            }
    }

    private func composerSurface(maximumChipHeight: CGFloat, focused: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.l)
        return VStack(alignment: .leading, spacing: 0) {
            composerAttachmentStrip
            composerChips(maximumHeight: maximumChipHeight)
            HStack(alignment: .bottom, spacing: 7) {
                composerEditor(focused: focused)
                if canStop { stopButton }
                else { composerAction(icon: "arrow.up", label: "Send", disabled: !canSend, action: send) }
            }
            .padding(.leading, 13).padding(.trailing, 9).padding(.vertical, 9)
        }
        .background { shape.fill(Theme.surface) }
        .overlay {
            if focused {
                shape.strokeBorder(Theme.aiWash, lineWidth: 3).padding(-2)
            }
            shape.strokeBorder(focused ? Theme.ai : Theme.borderStrong)
        }
    }

    @ViewBuilder private var composerAttachmentStrip: some View {
        if !model.chatDraftAttachments.isEmpty || model.isImportingChatImages || model.chatAttachmentError != nil {
            let remove: ((UUID) -> Void)? = canRemoveDraftAttachment ? { model.removeChatImage($0) } : nil
            ChatAttachmentStrip(model: model, attachments: model.chatDraftAttachments, isDraft: true,
                                pendingCount: model.pendingChatAttachmentCount, error: model.chatAttachmentError,
                                remove: remove,
                                dismissError: dismissAttachmentError) { attachment in
                openAttachment(attachment, isDraft: true)
            }
            .padding(.horizontal, 6)
            .padding(.top, 8)
        }
    }

    private func composerEditor(focused: Bool) -> some View {
        ZStack(alignment: .leading) {
            if model.chatDraft.isEmpty {
                Text(composerPlaceholder)
                    .font(.system(size: ChatComposerTextView.fontSize)).foregroundStyle(Theme.faint)
                    .lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
            }
            ChatComposerTextView(
                text: Binding(get: { model.chatDraft }, set: { model.setChatDraft($0) }),
                height: $composerHeight, hasContentAbove: $composerHasContentAbove,
                placeholder: composerPlaceholder, sourceRange: promptSourceRange,
                focused: focused, editable: !model.readOnly && model.chatAttachmentPreview == nil,
                onFocus: { hasFocus in
                    if hasFocus { focus.wrappedValue = .ask }
                    else if focus.wrappedValue == .ask { focus.wrappedValue = nil }
                }, onSend: send, onMenuKey: menuKey,
                onFlashcardKey: model.handleAskFlashcardKey,
                onImages: { images in Task { await model.importChatImages(images) } },
                onPastedTextAttachment: { text in Task { await model.importChatText(text) } })
                .focused(focus, equals: .ask)
                .frame(height: composerHeight)
                .mask(alignment: .top) { composerEditorMask }
        }
    }

    @ViewBuilder private var composerEditorMask: some View {
        if composerHasContentAbove {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 10)
                Color.black
            }
        } else {
            Color.black
        }
    }

    private var composerSourcesPicker: some View {
        ChatSourcesPicker(model: model, isPresented: $sourcePickerPresented, catalog: $sourceCatalog,
                          initialSelection: pickerInitialSelection ?? model.displayedChat.sources,
                          onSaved: {
                              if let draft = pickerSuggestedDraft { dismissedSourceSuggestionDraft = draft }
                              pickerSuggestedDraft = nil
                          })
    }

    private func composerAction(icon: String, label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .foregroundStyle(Theme.surface)
                .background(disabled ? Theme.borderStrong : Theme.ink, in: .rect(cornerRadius: Radius.m))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(label)
        .accessibilityLabel(label)
    }

    private var stopButton: some View {
        composerAction(icon: "stop.fill", label: model.isStoppingChat ? "Stopping…" : "Stop answer",
                       disabled: model.isStoppingChat, action: stop)
    }

    private func stop() { Task { await model.stopCurrentChat() } }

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
    private var canRemoveDraftAttachment: Bool { !model.readOnly && !model.isStartingChat }

    private func openAttachment(_ attachment: ChatAttachment, isDraft: Bool) {
        model.chatAttachmentPreview = ChatAttachmentPreviewSelection(attachment: attachment, isDraft: isDraft)
        if focus.wrappedValue == .ask { focus.wrappedValue = nil }
    }

    private func closeAttachment() {
        model.chatAttachmentPreview = nil
        if !model.readOnly, !model.app.showSettings { focus.wrappedValue = .ask }
    }

    private func dismissAttachmentError() { model.chatAttachmentError = nil }

    @ViewBuilder private var attachmentError: some View {
        if let error = model.chatAttachmentError {
            Text(error).font(Theme.caption).foregroundStyle(Theme.bad)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func mentionMenu(_ menu: ChatMentionMenu) -> some View {
        let rowHeight: CGFloat = 30
        let padding: CGFloat = 4
        let dividerHeight: CGFloat = 7
        let hasDivider = menu.rows.contains { $0.action == .attachFile }
            && menu.rows.contains { $0.action != .attachFile }
        let menuHeight = CGFloat(max(1, menu.rows.count)) * rowHeight + padding * 2
            + (hasDivider ? dividerHeight : 0)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if menu.rows.isEmpty {
                        Text("No matching context").font(Theme.small)
                            .padding(.horizontal, 9).frame(height: rowHeight)
                    }
                    ForEach(menu.rows) { mention in
                        if hasDivider && mention.action == .attachFile {
                            Divider().padding(.horizontal, 6).frame(height: dividerHeight)
                        }
                        mentionRow(mention, highlighted: mention.id == menu.highlighted?.id)
                            .frame(height: rowHeight)
                            .id(mention.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(padding)
            }
            .frame(maxHeight: min(menuHeight, 190))
            .scrollBounceBehavior(.basedOnSize)
            .focusable(false)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.m))
            .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.border).allowsHitTesting(false))
            .onChange(of: menu.highlighted?.id, initial: true) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func mentionRow(_ mention: ChatMention, highlighted: Bool) -> some View {
        let scopeBackground = mention.isSelected ? Theme.aiWash : Color.clear
        return Button { pick(mention) } label: {
            HStack {
                Image(systemName: mention.icon)
                Text(mention.action == .openSources ? "Sources…" : mention.label).lineLimit(1)
                Spacer(minLength: 4)
                if let detail = mentionDetail(mention) {
                    Text(detail).font(Theme.caption).foregroundStyle(Theme.quiet).lineLimit(1)
                }
                if mention.isSelected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .font(Theme.small).padding(.horizontal, 9).frame(maxHeight: .infinity)
            .foregroundStyle(mention.isSelected ? Theme.ai : Theme.ink)
            .background(highlighted ? Theme.borderStrong.opacity(0.55) : scopeBackground,
                        in: RoundedRectangle(cornerRadius: Radius.s))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false).disabled(mention.isSelected)
        .accessibilityAddTraits(mention.isSelected ? .isSelected : [])
    }

    private func mentionDetail(_ mention: ChatMention) -> String? {
        switch mention.action {
        case .followScreen:
            return [screenCardNumber.map { "Card \($0)" }, screenPage.map { "Slide \($0)" }]
                .compactMap { $0 }.joined(separator: " · ")
        case .pin(.allSlides): return String(model.lecture.pageCount)
        case .pin(.allCards): return String(model.scopedCards.count)
        case .openSources: return "other lectures"
        case .attachFile: return "or paste, drop"
        default: return nil
        }
    }

    private func sourceChip(_ sources: ChatSources, suggested: Bool = false) -> some View {
        let caption = ChatSourceLabel.selection(sources, catalog: sourceCatalog, currentLectureID: model.ref.lectureID)
        let title = caption.isEmpty ? "Lecture sources" : caption
        return ChatComposerChip(isSource: true, title: title, remove: model.canPickChatSources ? {
            if suggested {
                dismissedSourceSuggestionDraft = model.chatDraft
            } else {
                let chatID = model.displayedChat.id
                Task {
                    do {
                        try await model.session.setChatSources(ChatSources(), chatID: chatID)
                        try await model.session.refresh()
                    } catch { model.errorMessage = LectureWindowModel.describe(error) }
                }
            }
        } : nil) {
            Button { openSourcePicker(preferSuggestion: suggested) } label: {
                Label(title, systemImage: "books.vertical").lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(.plain)
            .help(suggested ? "Review suggested sources" : "Edit lecture sources")
            .disabled(!model.canPickChatSources)
        }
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
        if key == Key.escape {
            if model.chatAttachmentPreview != nil {
                closeAttachment()
                return true
            }
            if sourcePickerPresented {
                sourcePickerPresented = false
                return true
            }
            if mentionQuery == nil, canStop {
                stop()
                return true
            }
        }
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
            explicitlyFollowsScreen = true
            focus.wrappedValue = .ask
        case .pin(let ref):
            model.chatContext.pin(ref)
            if case let .card(id) = ref, model.isStudyChat { explicitlyPinnedStudyCards.insert(id) }
            focus.wrappedValue = .ask
        case .openSources:
            dismissedMentionDraft = model.chatDraft
            openSourcePicker(preferSuggestion: true)
        case .attachFile:
            model.chooseChatAttachments()
        }
    }
    private func send() {
        guard !sourcePickerPresented, model.chatAttachmentPreview == nil, canSend else { return }
        let selection = sourceSuggestion
        let resolveSources = !sourceCatalogLoaded && parsedSourceRange != nil
        Task {
            await model.sendChat(sources: selection, resolveSources: resolveSources, offersAskActivity: offersAskActivity)
        }
    }
}

/// A live answer and its saved message occupy the same transcript row.
struct ChatTranscriptRow: Identifiable {
    enum ID: Hashable {
        case message(UUID)
        case answer(UUID)
    }

    let message: ChatMessage
    var isStreaming = false

    var id: ID {
        if message.role == .assistant, let jobID = message.editJobID { return .answer(jobID) }
        return .message(message.id)
    }

    static func streaming(jobID: UUID, text: String) -> Self? {
        let markdown = ChatMarkdown.completedPrefix(text)
        guard markdown.contains(where: { !$0.isWhitespace }) else { return nil }
        var message = ChatMessage(id: jobID, role: .assistant, text: markdown)
        message.editJobID = jobID
        return Self(message: message, isStreaming: true)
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
                .disabled(model.readOnly || model.pendingNewChat != nil || model.isStartingChat || model.isImportingChatImages || model.isShowingAskActivity)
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
                                }.buttonStyle(.plain).disabled(model.pendingNewChat != nil || model.isStartingChat || model.isImportingChatImages || model.isShowingAskActivity)
                                if model.lecture.hasRunningAnswer(in: chat.id) {
                                    SketchGlyph().accessibilityLabel("Running")
                                } else {
                                    Button { deleting = chat.id } label: { Image(systemName: "trash").foregroundStyle(Theme.faint) }.buttonStyle(.plain).help("Delete chat").disabled(model.readOnly || model.pendingNewChat != nil)
                                }
                            }
                            if deleting == chat.id {
                                HStack { Text("Delete this chat?").font(Theme.small); Spacer(); Button("Cancel") { deleting = nil }; Button("Delete", role: .destructive) { Task { await model.deleteChat(chat.id); deleting = nil } } }.font(Theme.small)
                            }
                        }.padding(9).background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.m))
                    }
                }
            }.frame(maxHeight: 330)
        }.padding(16).frame(width: 310)
    }
}

struct TopicAskPanel: View {
    @Environment(AppModel.self) private var app
    let controller: TopicController
    let map: TopicMap
    let close: () -> Void
    @State private var question = ""
    @State private var sent: String?
    @FocusState private var focused: Bool

    private var busy: Bool { controller.working || controller.generating }
    private var prompt: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("Ask AI").font(Theme.body.weight(.semibold))
                Text("· Topic map").font(Theme.small).foregroundStyle(Theme.quiet)
                Spacer()
                Button { controller.newChat(app) } label: { Image(systemName: "square.and.pencil").frame(width: 28, height: 28) }
                    .buttonStyle(QuietButtonStyle()).disabled(busy || map.messages.isEmpty).help("New chat").accessibilityLabel("New chat")
                Button(action: close) { Image(systemName: "xmark").frame(width: 28, height: 28) }
                    .buttonStyle(QuietButtonStyle()).help("Close").accessibilityLabel("Close Ask AI")
            }.padding(.leading, 20).padding(.trailing, 10).frame(height: 52)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(map.messages.indices, id: \.self) { index in
                        if index.isMultiple(of: 2) { bubble(map.messages[index]) }
                        else { Text(map.messages[index]).font(Theme.body).lineSpacing(4).textSelection(.enabled) }
                        if index == map.changedMessage, !map.changes.isEmpty { changeCard }
                    }
                    if let sent {
                        bubble(sent)
                        Text("Reading…").font(Theme.body).foregroundStyle(Theme.quiet)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }.defaultScrollAnchor(.bottom, for: .sizeChanges)
            composer
        }
    }

    private func bubble(_ text: String) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: Radius.l, bottomLeadingRadius: Radius.l,
                                           bottomTrailingRadius: Radius.s, topTrailingRadius: Radius.l)
        return Text(text).font(Theme.body).lineSpacing(3).textSelection(.enabled)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.inset, in: shape).overlay(shape.stroke(Theme.border))
            .frame(maxWidth: 310, alignment: .trailing).frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var changeCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(map.changes.indices, id: \.self) { index in
                    let change = map.changes[index]
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(change.title).fontWeight(.semibold)
                        if let before = change.before { Text(before).strikethrough().foregroundStyle(Theme.faint) }
                        ForEach(change.after, id: \.self) { name in
                            Text(name).foregroundStyle(Theme.accentText).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Theme.goodWash, in: RoundedRectangle(cornerRadius: Radius.s))
                        }
                    }.padding(.vertical, 10)
                }
            }.padding(.horizontal, 14)
            Divider()
            HStack {
                Text("On the map").foregroundStyle(Theme.quiet)
                Spacer()
                if map.canUndo {
                    Button("Undo") { controller.acknowledge(app, undo: true) }.buttonStyle(SecondaryButtonStyle()).disabled(busy)
                }
            }.padding(.horizontal, 14).padding(.vertical, 9)
        }.font(Theme.body).panel(padding: 0, stroke: Theme.borderStrong)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask or change the topic map…", text: $question, axis: .vertical)
                .textFieldStyle(.plain).font(Theme.body).lineLimit(1...6).focused($focused).onSubmit(send).padding(.vertical, 7)
            Button(action: send) {
                Image(systemName: "arrow.up").font(Theme.body.weight(.semibold)).foregroundStyle(Theme.surface)
                    .frame(width: 30, height: 30)
                    .background(prompt.isEmpty || busy ? Theme.borderStrong : Theme.accent, in: RoundedRectangle(cornerRadius: Radius.m))
            }.buttonStyle(.plain).disabled(prompt.isEmpty || busy).accessibilityLabel("Send")
        }.padding(.leading, 14).padding([.trailing, .vertical], 10)
            .panel(padding: 0, stroke: focused ? Theme.ai : Theme.borderStrong)
            .padding(.horizontal, 16).padding(.bottom, 16)
    }

    private func send() {
        let text = prompt
        guard !text.isEmpty, !busy else { return }
        sent = text
        question = ""
        controller.update(app) {
            defer { sent = nil }
            do {
                return try await app.runner.askMap(text, in: controller.moduleID, backend: app.settings.backend, model: app.settings.selectedModel)
            } catch {
                question = text
                throw error
            }
        }
    }
}
