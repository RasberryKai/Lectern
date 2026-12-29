import Foundation
import LecternCore

struct ChatMention: Identifiable {
    enum Action: Hashable {
        case followScreen
        case pin(ContextRef)
        case openSources
        case attachFile
    }

    let label: String
    let icon: String
    let action: Action
    var isSelected = false
    var id: Action { action }

    static let sources = Self(label: "Sources", icon: "books.vertical", action: .openSources)
    static let attachment = Self(label: "Image or file…", icon: "paperclip", action: .attachFile)

    static func scopeChoices(context: ChatContext, cardsFirst: Bool, canPickSources: Bool) -> [Self] {
        let screen = Self(label: "What I’m looking at", icon: "viewfinder", action: .followScreen,
                          isSelected: context.followsScreen)
        let slides = Self(label: "All slides", icon: "rectangle.stack", action: .pin(.allSlides),
                          isSelected: context.pins.contains(.allSlides))
        let cards = Self(label: "All cards", icon: "rectangle.on.rectangle", action: .pin(.allCards),
                         isSelected: context.pins.contains(.allCards))
        var choices = cardsFirst ? [screen, cards, slides] : [screen, slides, cards]
        if canPickSources {
            choices.append(.sources)
        }
        return choices
    }
}

struct ChatMentionMenu {
    static func query(in draft: String, focused: Bool, dismissed: String?) -> String? {
        guard focused, dismissed != draft, let at = draft.lastIndex(of: "@") else { return nil }
        let query = String(draft[draft.index(after: at)...])
        return query.contains("\n") ? nil : query
    }

    let rows: [ChatMention]
    let enabledRowIDs: [ChatMention.ID]
    let highlighted: ChatMention?

    init(choices: [ChatMention], query: String, navigation: ChatMentionNavigation<ChatMention.ID> = .init()) {
        rows = choices.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) }
        enabledRowIDs = rows.filter { !$0.isSelected }.map(\.id)
        let highlight = navigation.highlight(query: query, rowIDs: enabledRowIDs)
        highlighted = rows.first { $0.id == highlight?.rowID }
    }
}

struct ChatPreparationFailure {
    let chatID: UUID
    let messageID: UUID
    let question: String
    let refs: [ContextRef]
    let attachments: [ChatAttachment]
    let allowsCardCreation: Bool
    let studyContext: String?
    let studyFocus: StudyChatFocus?
    let sourcePage: Int?
    let sources: ChatSources?
    let resolveSources: Bool
    let message: String
    let wasStopped: Bool
    var restoredInDraft: Bool
    var answer: ChatQuestion.Answer? = nil
}

struct PendingChatMessage {
    let chatID: UUID
    let message: ChatMessage
}

struct PendingNewChat {
    let chat = LectureChat()
    let leavingChatID: UUID
    let draft: String
    let attachments: [ChatAttachment]
}

extension LectureWindowModel {
    var displayedChat: LectureChat {
        if let pendingNewChat { return pendingNewChat.chat }
        if let id = readOnlyChatID, let chat = lecture.archivedChats.first(where: { $0.id == id }) { return chat }
        return lecture.currentChat
    }
    var earlierChats: [LectureChat] {
        var current = lecture.currentChat
        if let pendingNewChat, current.id == pendingNewChat.leavingChatID {
            current.draft = pendingNewChat.draft
            current.draftAttachments = pendingNewChat.attachments
        }
        return ([current] + lecture.archivedChats).filter { $0.id != displayedChat.id && (!$0.messages.isEmpty || !$0.draft.isEmpty || !$0.draftAttachments.isEmpty) }.sorted { $0.updatedAt > $1.updatedAt }
    }
    var chatMessages: [ChatMessage] {
        let messages = displayedChat.messages
        guard let pendingChatMessage, displayedChat.id == pendingChatMessage.chatID,
              !messages.contains(where: { $0.id == pendingChatMessage.message.id }) else { return messages }
        return messages + [pendingChatMessage.message]
    }
    var chatLearningPoints: [LearningPoint] { lecture.learningPoints }
    /// Card drafts from understood explanations the student hasn't added or skipped yet: what the drawer above the composer shows.
    /// Older points without a draft still wait here for Keep or Drop.
    var newChatLearningPoints: [LearningPoint] { lecture.learningPoints.filter { $0.included && !$0.reviewed && ($0.cardIDs ?? []).isEmpty } }
    /// Points whose discussion ended at this message: the chat marks the end of the concept there.
    func pointsEnding(at messageID: UUID) -> [LearningPoint] { lecture.learningPoints.filter { $0.episodeEndMessageID == messageID } }
    func cardNumber(replacedBy point: LearningPoint) -> Int? { point.draft?.replacesCardID.flatMap { cardNumbers[$0] } }
    var runningChat: Job? { runningJobs.first { ($0.kind == .chat || $0.kind == .ask || $0.isLectureChat == true) && $0.threadID == displayedChat.id } }
    var chatFailures: [Job] {
        lecture.jobs.filter { ($0.kind == .chat || $0.kind == .ask || $0.isLectureChat == true) && $0.threadID == displayedChat.id && [.failed, .interrupted].contains($0.state) && !dismissedJobIDs.contains($0.id) }
    }
    var screenChatContext: [ContextRef] {
        if mode == .review, let card = selectedCard {
            let pages = card.sourcePages
            let page = pages.isEmpty ? nil : pages[min(max(0, sourceIndex), pages.count - 1)]
            return [.card(card.id)] + (page.map { [.slide($0)] } ?? [])
        }
        return focusedPage.map { [.slide($0)] } ?? []
    }
    var canSendStudyFocus: Bool {
        !isStudyChat || !chatContext.followsScreen || currentStudyFocus?() != nil
    }
    var resolvedChatContext: [ContextRef] {
        let studyFocus = chatContext.followsScreen ? currentStudyFocus?() : nil
        let followsOtherLecture = studyFocus.map { $0.entry.lectureID != ref.lectureID } ?? false
        var refs = chatContext.followsScreen ? visibleScreenChatContext : []
        for pin in chatContext.pins where !refs.contains(pin) {
            if followsOtherLecture, pin == studyAutomaticCardID.map(ContextRef.card) { continue }
            refs.append(pin)
        }
        let ids = Set(scopedCards.map(\.id))
        return refs.filter { ref in
            if case .card(let id) = ref { return ids.contains(id) }
            return true
        }
    }
    var visibleScreenChatContext: [ContextRef] {
        let screen: [ContextRef]
        if isStudyChat {
            guard let focus = currentStudyFocus?(), focus.entry.lectureID == ref.lectureID else { return [] }
            screen = [.card(focus.entry.id)] + (focus.page.map { [.slide($0)] } ?? [])
        } else {
            screen = screenChatContext
        }
        return screen.filter { ref in
            switch ref {
            case .slide: !chatContext.pins.contains(.allSlides)
            case .card: !chatContext.pins.contains(.allCards)
            default: true
            }
        }
    }
    func contextLabel(_ ref: ContextRef) -> String {
        switch ref {
        case .slide(let page): "Slide \(page)"
        case .card(let id): cardNumbers[id].map { "Card \($0)" } ?? "Deleted card"
        case .allSlides: "All slides"
        case .allCards: "All cards"
        }
    }
    func chatContextLabel(_ refs: [ContextRef]) -> String { refs.map(contextLabel).joined(separator: " · ") }
    var canPickChatSources: Bool {
        !readOnly && pendingNewChat == nil && !isStartingChat && runningChat == nil
    }
    var chatMentions: [ChatMention] {
        ChatMention.scopeChoices(context: chatContext, cardsFirst: isStudyChat, canPickSources: canPickChatSources)
        + (canAttachChatImages ? [.attachment] : [])
    }
    func setChatDraft(_ text: String) {
        chatDraftEditID = UUID()
        chatPreparationFailure?.restoredInDraft = false
        chatDraft = text
        chatDraftSaveTask?.cancel()
        guard !readOnly, pendingNewChat == nil else { return }
        let chatID = lecture.currentChat.id
        let attachments = chatDraftAttachments
        chatDraftSaveTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
                guard let self, self.lecture.currentChat.id == chatID else { return }
                try await self.session.setChatDraft(text, attachments: attachments, chatID: chatID)
            } catch is CancellationError {} catch { self?.errorMessage = Self.describe(error) }
        }
    }
    func sendChat(retrying failure: ChatPreparationFailure? = nil, sources: ChatSources? = nil,
                  resolveSources: Bool = false, offersAskActivity: Bool = false, answering: ChatQuestion.Answer? = nil) async {
        let answer = failure?.answer ?? answering
        guard displayedChat.messages.last?.questionPrompt?.id == answer?.questionID else { return }
        guard !readOnly, pendingNewChat == nil, runningChat == nil, !isStartingChat, !isImportingChatImages, !isShowingAskActivity else { return }
        guard failure != nil || canSendStudyFocus else { return }
        let studyFocus = failure == nil ? (chatContext.followsScreen ? currentStudyFocus?() : nil) : failure?.studyFocus
        let question = answer?.message ?? failure?.question ?? chatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPrepare = mode == .prepare && !isStudyChat
        let pages = answer == nil && usesTickedSlides ? generationPages : nil
        let refs = pages?.map(ContextRef.slide) ?? failure?.refs ?? resolvedChatContext
        let attachments = failure?.attachments ?? (answer == nil ? chatDraftAttachments : [])
        let studyContext = failure == nil ? (studyFocus?.checkedExerciseContext ?? studySolveContext) : failure?.studyContext
        let followsOtherLecture = (studyFocus?.entry.lectureID ?? ref.lectureID) != ref.lectureID
        let allowsCardCreation = failure?.allowsCardCreation ?? (!isStudyChat && studyContext == nil && !followsOtherLecture)
        let sourceSelection = failure?.sources ?? sources ?? lecture.currentChat.sources ?? ChatSources()
        let shouldResolveSources = failure?.resolveSources ?? resolveSources
        let persistedChat = lecture.currentChat
        let chatID = persistedChat.id
        let backend = settings.backend
        let model = settings.selectedModel
        let lectureScreenPage = screenChatContext.compactMap { ref -> Int? in
            if case .slide(let page) = ref { return page }
            return nil
        }.first
        let sourcePage = failure == nil
            ? (studyFocus == nil ? lectureScreenPage : studyFocus?.page)
            : failure?.sourcePage
        guard failure == nil || failure?.chatID == chatID else { return }
        guard !question.isEmpty || !attachments.isEmpty else { return }
        let messageID = failure?.messageID ?? UUID()
        let turn = AskTurn(chatID: chatID, questionID: messageID)
        let activity = offersAskActivity && pages == nil && !Job.requestsCards(question) && failure == nil && app.adhdModeEnabled ? app.adhdModeActivity.activity() : nil
        let consumesDraft = answer == nil && (failure == nil ||
            (chatPreparationFailure?.messageID == messageID && chatPreparationFailure?.restoredInDraft == true))
        var message = ChatMessage(id: messageID, role: .user, text: question)
        if let answer, answer.text == nil { message.skippedQuestion = true }
        message.context = refs
        if followsOtherLecture { message.studyFocusLabel = studyFocus?.label }
        message.attachments = attachments
        pendingChatMessage = PendingChatMessage(chatID: chatID, message: message)
        chatPreparationFailure = nil
        isStartingChat = true
        waitTowerTask?.cancel()
        if activity == .tower { scheduleWaitTower(for: turn) }
        defer { isStartingChat = false; pendingChatMessage = nil; chatPreparationTask = nil }
        let submittedDraft = chatDraft
        let submittedDraftAttachments = chatDraftAttachments
        let editorRevision = chatDraftEditID
        // Clear the submitted content before any saving or context preparation can suspend.
        if consumesDraft {
            chatDraftSaveTask?.cancel()
            chatDraft = ""
            let sentIDs = Set(attachments.map(\.id))
            chatDraftAttachments.removeAll { sentIDs.contains($0.id) }
        }
        let draftSubmission = ChatDraftSubmission(persisted: persistedChat, editorText: submittedDraft, editorAttachments: submittedDraftAttachments,
                                                  remainingText: chatDraft, remainingAttachments: chatDraftAttachments, consumesDraft: consumesDraft)
        let preparation = Task {
            try await flushAllThrowing()
            try Task.checkCancellation()
            if activity == .flashcard, app.adhdModeEnabled {
                await beginAskFlashcard(turn: turn, sourcePage: followsOtherLecture ? nil : sourcePage)
            }
            var selection = sourceSelection
            if shouldResolveSources {
                let catalog = try await app.store.chatSourceCatalog()
                if case let .resolved(sources, _)? = ChatSourceRange.parse(question, catalog: catalog) {
                    selection = sources.inheritingFullSelections(from: sourceSelection)
                }
            }
            try Task.checkCancellation()
            if let pages {
                _ = try await session.generate(backend: backend, model: model, additionalInstructions: question,
                    includeReplacementDrafts: true, supportingSources: selection, expectedPrimaryPages: pages,
                    turn: GenerationTurn(chatID: chatID, messageID: messageID, submission: draftSubmission))
                try await session.refresh()
                return
            }
            let started = try await session.chat(question: question, contextRefs: refs, attachments: attachments,
                                       sources: selection, messageID: messageID, expectedChatID: chatID, draftSubmission: draftSubmission, backend: backend, model: model,
                                       allowsCardCreation: allowsCardCreation, isPrepareChat: isPrepare, studyExerciseContext: studyContext,
                                       preservesCardApproval: isStudyChat, studyFocus: studyFocus, answer: answer)
            studyChatStarted?(started)
        }
        chatPreparationTask = preparation
        do {
            try await preparation.value
        } catch {
            // A refresh can fail after the job was committed; first check for the saved message.
            try? await session.refresh()
            let stopped = error is CancellationError
            if lecture.currentChat.messages.contains(where: { $0.id == messageID }) {
                if !stopped { errorMessage = Self.describe(error) }
            } else {
                clearAskActivity()
                let retryText = failure == nil ? submittedDraft : question
                var restoredInDraft = false
                // The separate retry request survives any subsequent typing.
                if answer == nil, chatDraftEditID == editorRevision, chatDraft.isEmpty, chatDraftAttachments.isEmpty,
                   consumesDraft || (persistedChat.draft.isEmpty && persistedChat.draftAttachments.isEmpty) {
                    do {
                        let restored = try await session.restoreUnsentQuestion(retryText, attachments: attachments, chatID: chatID,
                                                                             messageID: messageID, submission: draftSubmission)
                        if restored, chatDraftEditID == editorRevision {
                            chatDraft = retryText
                            chatDraftAttachments = attachments
                            restoredInDraft = true
                        }
                    } catch { errorMessage = Self.describe(error) }
                }
                if !lecture.currentChat.messages.contains(where: { $0.id == messageID }) {
                    chatPreparationFailure = ChatPreparationFailure(chatID: chatID, messageID: messageID, question: question, refs: refs, attachments: attachments,
                                                                    allowsCardCreation: allowsCardCreation, studyContext: studyContext,
                                                                    studyFocus: studyFocus, sourcePage: sourcePage, sources: sourceSelection, resolveSources: shouldResolveSources,
                                                                    message: stopped ? "You can send this question again." : Self.describe(error),
                                                                    wasStopped: stopped, restoredInDraft: restoredInDraft, answer: answer)
                }
            }
        }
        app.scheduleReload()
    }

    func stopCurrentChat() async {
        guard !readOnly, !isStoppingChat, runningChat != nil || chatPreparationTask != nil else { return }
        isStoppingChat = true
        defer { isStoppingChat = false }
        if currentWaitTower != nil { leaveWaitTower() }
        if let job = runningChat {
            await cancel(job.id)
        } else if let chatPreparationTask {
            chatPreparationTask.cancel()
            _ = await chatPreparationTask.result
        }
    }
    func newChat() async {
        guard !readOnly, pendingNewChat == nil, newChatSaveTask == nil,
              !isStartingChat, !isImportingChatImages, !isShowingAskActivity else { return }
        chatDraftSaveTask?.cancel()
        pendingNewChat = PendingNewChat(leavingChatID: lecture.currentChat.id, draft: chatDraft, attachments: chatDraftAttachments)
        clearAskActivity()
        chatDraft = ""
        chatDraftAttachments = []
        chatScrollTarget = nil
        chatAttachmentError = nil
        chatPreparationFailure = nil
        chatContext = ChatContext()
        showAsk()
        await retryNewChat()
    }
    func retryNewChat() async {
        do { try await finishNewChatTransition() }
        catch { newChatSaveError = Self.describe(error) }
    }
    private func finishNewChatTransition() async throws {
        if let newChatSaveTask { return try await newChatSaveTask.value }
        guard let pendingNewChat else { return }
        newChatSaveError = nil
        let task = Task {
            let shouldDistil = try await session.commitNewChat(leavingChatID: pendingNewChat.leavingChatID, nextChatID: pendingNewChat.chat.id,
                                                               draft: pendingNewChat.draft, attachments: pendingNewChat.attachments)
            self.pendingNewChat = nil
            if !chatDraft.isEmpty { setChatDraft(chatDraft) }
            if shouldDistil {
                let backend = settings.backend
                let model = settings.selectedModel
                Task { [runner = session.runner, ref] in
                    try? await runner.endChatDiscussions(moduleID: ref.moduleID, lectureID: ref.lectureID, chatID: pendingNewChat.leavingChatID,
                                                         reason: .newChat, backend: backend, model: model)
                }
            }
        }
        newChatSaveTask = task
        defer { newChatSaveTask = nil }
        try await task.value
    }
    func flushChatDraft() async throws {
        if readOnly, pendingNewChat != nil {
            throw AIError.configuration("Restore editing access before saving the new conversation.")
        }
        guard !readOnly else { return }
        guard !isStartingChat else { throw AIError.configuration("Wait for the question to finish preparing, or stop it before closing.") }
        try await finishNewChatTransition()
        chatDraftSaveTask?.cancel()
        let chat = lecture.currentChat
        if chat.draft != chatDraft || chat.draftAttachments != chatDraftAttachments {
            try await session.setChatDraft(chatDraft, attachments: chatDraftAttachments, chatID: chat.id)
        }
    }
    func resumeChat(_ id: UUID) async {
        guard pendingNewChat == nil, !isStartingChat, !isImportingChatImages, !isShowingAskActivity else { return }
        if readOnly {
            readOnlyChatID = id == lecture.currentChat.id ? nil : id
            return
        }
        let leavingChatID = displayedChat.id
        chatDraftSaveTask?.cancel()
        await run { try await session.setChatDraft(chatDraft, attachments: chatDraftAttachments); try await session.openChat(id: id, backend: settings.backend, model: settings.selectedModel) }
        if displayedChat.id != leavingChatID { clearAskActivity() }
        chatDraft = lecture.currentChat.draft
        chatDraftAttachments = lecture.currentChat.draftAttachments
        chatAttachmentError = nil
        chatPreparationFailure = nil
        chatContext = ChatContext()
    }
    func deleteChat(_ id: UUID) async { guard !readOnly else { return }; await run { try await session.deleteArchivedChat(id: id) } }
    func removeChatLearningPoint(_ id: UUID) async {
        guard !readOnly else { return }
        await run { try await session.dispatch(.skipLearningPoint(pointID: id)) }
    }
    func keepChatLearningPoints(_ ids: [UUID]) async {
        guard !readOnly, !ids.isEmpty else { return }
        await run {
            _ = try await app.store.updateLecture(moduleID: ref.moduleID, lectureID: ref.lectureID) { lecture in
                for index in lecture.learningPoints.indices where ids.contains(lecture.learningPoints[index].id) { lecture.learningPoints[index].reviewed = true }
            }
            try await session.refresh()
        }
    }
    /// Adds the card (or applies it to the card it improves). Edited text replaces the draft.
    func addChatCardDraft(_ point: LearningPoint, front: String? = nil, back: String? = nil) async {
        guard !readOnly, let draft = point.draft else { return }
        await run {
            try await session.dispatch(.acceptLearningPointDraft(pointID: point.id, front: front ?? draft.front, back: back ?? draft.back,
                                                               preservesCardApproval: isStudyChat))
        }
    }
    func addAllChatCardDrafts() async {
        guard !readOnly else { return }
        let drafts = newChatLearningPoints.filter { $0.draft != nil }
        let legacy = newChatLearningPoints.filter { $0.draft == nil }.map(\.id)
        await run {
            for point in drafts {
                guard let draft = point.draft else { continue }
                try await session.dispatch(.acceptLearningPointDraft(pointID: point.id, front: draft.front, back: draft.back,
                                                                   preservesCardApproval: isStudyChat))
            }
        }
        await keepChatLearningPoints(legacy)
    }
    func toggleClicked(_ message: ChatMessage) async {
        guard !readOnly else { return }
        await run { try await session.setAnswerClicked(messageID: message.id, clicked: !message.clicked, backend: settings.backend, model: settings.selectedModel) }
    }
    func resolveSuggestion(_ message: ChatMessage, apply: Bool) async {
        guard !readOnly else { return }
        await run {
            try await session.flushEdits()
            try await session.dispatch(.resolveCardSuggestion(chatID: displayedChat.id, messageID: message.id, apply: apply,
                                                              preservesCardApproval: isStudyChat))
        }
        syncEditor(); app.scheduleReload()
    }
    func hasChat(forPage page: Int) -> Bool { firstChatMessage(forPage: page) != nil }
    func firstChatMessage(forPage page: Int) -> (chatID: UUID, messageID: UUID)? {
        // Card runs carry every ticked slide; only real questions mark a slide as discussed.
        let cardRuns = Set(lecture.jobs.filter { $0.kind == .generate }.map(\.id))
        for chat in [lecture.currentChat] + lecture.archivedChats.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            if let message = chat.messages.first(where: { message in
                if let id = message.editJobID, cardRuns.contains(id) { return false }
                return message.context.contains(.slide(page)) || message.read.contains(.slide(page)) || message.citedPages.contains(page)
            }) { return (chat.id, message.id) }
        }
        return nil
    }
    func showChat(forPage page: Int) {
        showAsk()
        guard let target = firstChatMessage(forPage: page) else { return }
        Task {
            if target.chatID != displayedChat.id { await resumeChat(target.chatID) }
            chatScrollTarget = nil
            chatScrollTarget = target.messageID
        }
    }
    /// Opens the chat at the discussion a learning point came from.
    func showChat(for point: LearningPoint) {
        showAsk()
        guard let target = chatLocation(for: point) else {
            errorMessage = "The source chat for this card is no longer available."
            return
        }
        Task {
            if target.chatID != displayedChat.id { await resumeChat(target.chatID) }
            guard displayedChat.id == target.chatID,
                  displayedChat.messages.contains(where: { $0.id == target.messageID }) else {
                errorMessage = "The source chat for this card is no longer available."
                return
            }
            chatScrollTarget = nil
            chatScrollTarget = target.messageID
        }
    }
    func canShowChat(for point: LearningPoint) -> Bool { chatLocation(for: point) != nil }
    private func chatLocation(for point: LearningPoint) -> (chatID: UUID, messageID: UUID)? {
        guard let messageID = point.episodeEndMessageID ?? point.evidence?.last?.messageID,
              let chat = ([lecture.currentChat] + lecture.archivedChats).first(where: { $0.messages.contains { $0.id == messageID } }) else { return nil }
        return (chat.id, messageID)
    }
    func fixFlagWithClaude(cardID: UUID) {
        guard !readOnly, pendingNewChat == nil, runningChat == nil, !isStartingChat, !isShowingAskActivity,
              let card = activeCards.first(where: { $0.id == cardID }) else { return }
        showAsk()
        let question = "Fix this flag on Card \(cardNumbers[cardID] ?? 0): \(card.flag ?? card.issue?.message ?? "Check this card for accuracy and clarity.")"
        let refs: [ContextRef] = [.card(cardID)] + card.sourcePages.map(ContextRef.slide)
        isStartingChat = true
        Task {
            defer { isStartingChat = false }
            await run {
                try await flushAllThrowing()
                _ = try await session.chat(question: question, contextRefs: refs, backend: settings.backend, model: settings.selectedModel)
            }
            app.scheduleReload()
        }
    }
    func dismissFlag(cardID: UUID) {
        guard !readOnly else { return }
        Task { await run {
            _ = try await app.store.updateLecture(moduleID: ref.moduleID, lectureID: ref.lectureID) { lecture in
                guard let index = lecture.cards.firstIndex(where: { $0.id == cardID }) else { return }; lecture.cards[index].flag = nil
            }
            try await session.refresh()
        } }
    }
    func openChatCitation(_ citation: ChatCitation, jobID: UUID?) {
        switch citation {
        case .slide(let page):
            guard page > 0, page <= lecture.pageCount else {
                errorMessage = "This cited slide is no longer available."
                return
            }
            jumpToPrepare(page: page)
            showAsk()
        case .card(let number):
            guard let id = lecture.chatCitationCardID(number: number, jobID: jobID) else {
                errorMessage = "This cited card is no longer available."
                return
            }
            openChatCard(id)
        case .source:
            break
        }
    }
    func previewLearningPointSlide(_ page: Int) {
        guard page > 0, page <= lecture.pageCount else { return }
        if mode == .prepare { focus(page - 1) } else { enlargedPage = page }
    }
    func openChatCard(_ id: UUID) {
        if isStudyChat {
            Task { await app.studySession?.openChatCard(id, from: self) }
            return
        }
        showReviewCard(id)
        showAsk()
    }
    func resolveChatDeletionSelection(chatID: UUID, messageID: UUID, pendingCardIDs: Set<UUID>, deleteCardIDs: Set<UUID>) async {
        guard !readOnly else { return }
        await run {
            try await session.flushEdits()
            do {
                try await session.dispatch(.resolveChatDeletionSelection(chatID: chatID, messageID: messageID,
                                                                         pendingCardIDs: pendingCardIDs, deleteCardIDs: deleteCardIDs))
            } catch {
                try? await session.refresh()
                throw error
            }
            chatContext.pins.removeAll { ref in
                if case .card(let id) = ref { return deleteCardIDs.contains(id) }
                return false
            }
        }
        syncEditor()
        app.scheduleReload()
    }
    func retryChatAnswer(_ message: ChatMessage) async {
        guard !readOnly, runningChat == nil, !isShowingAskActivity else { return }
        if askFlashcardJobID == message.editJobID { askFlashcard = nil }
        await run {
            try await session.retryChat(messageID: message.id, backend: settings.backend, model: settings.selectedModel)
            if let id = message.editJobID { studyChatStarted?(id) }
            try await session.refresh()
        }
    }
    func chatEditPending(_ job: Job) -> Bool { job.chatEditDisposition == .proposed }
    func chatEditHasFlipReplacement(_ job: Job) -> Bool {
        (job.chatEdits ?? []).contains(where: \.replacesFlipCard)
    }
    func chatEditHasCaseConflict(_ job: Job) -> Bool {
        (job.chatEdits ?? []).contains { edit in
            guard let caseEdits = edit.caseEdits, !caseEdits.isEmpty else { return false }
            guard let card = activeCards.first(where: { $0.id == edit.cardID }), let solve = card.solve else { return true }
            guard card.currentRevisionID == edit.baseRevisionID,
                  job.chatCardVersions?.first(where: { $0.cardID == card.id })?.matches(card) == true else { return true }
            return caseEdits.contains { change in
                guard let target = solve.cases.first(where: { $0.id == change.caseID }) else { return true }
                return target.retired || ChatSolveCaseEdit.contentHash(target.content) != change.baseContentHash
            }
        }
    }
    func chatEditConflicted(_ job: Job) -> Bool {
        // External proposals are checked against the live owner at Apply time.
        if job.studyEditTarget != nil { return false }
        if chatEditHasFlipReplacement(job) {
            if job.pdfLayoutRevision != lecture.pdfLayoutRevision { return true }
            let replacements = (job.chatEdits ?? []).filter(\.replacesFlipCard)
            if replacements.contains(where: { edit in
                !activeCards.contains(where: { $0.id == edit.cardID && $0.solve == nil })
            }) { return true }
        }
        if (job.chatEdits ?? []).contains(where: { edit in !activeCards.contains(where: { $0.id == edit.cardID && $0.currentRevisionID == edit.baseRevisionID }) }) { return true }
        if chatEditHasCaseConflict(job) { return true }
        return (job.chatCardVersions ?? []).contains { version in
            guard (job.chatEdits ?? []).contains(where: { $0.cardID == version.cardID }) else { return false }
            return !activeCards.contains(where: { version.matches($0) })
        }
    }
    func chatEditTargetChanged(_ job: Job, cardID: UUID) -> Bool {
        guard let edit = job.chatEdits?.first(where: { $0.cardID == cardID }),
              let card = activeCards.first(where: { $0.id == cardID }),
              card.currentRevisionID == edit.baseRevisionID else { return true }
        return job.chatCardVersions?.first(where: { $0.cardID == cardID })?.matches(card) == false
    }

    func chatEditDiffs(_ job: Job) -> [ChatEditDiff] {
        let cards = Dictionary(uniqueKeysWithValues: lecture.cards.map { ($0.id, $0) })
        let numbers = cardNumbers
        let frozenIDs = job.chatCitationCardIDs ?? job.chatCardVersions?.map(\.cardID) ?? []
        let originals = job.chatEditUndo ?? []
        let edits = job.chatEdits ?? []

        return (edits.isEmpty ? originals.map(\.cardID) : edits.map(\.cardID)).map { id in
            let edit = edits.first { $0.cardID == id }
            let card = job.studyEditTarget?.card ?? cards[id]
            let undo = originals.first { $0.cardID == id }
            let base = card?.history.first { $0.id == edit?.baseRevisionID }
            let applied = card?.history.first { $0.id == undo?.appliedRevisionID }
            let replacement = edit?.replacesFlipCard == true ? edit?.solve : nil
            let oldSolve = edit?.solve == nil || replacement != nil ? nil : undo?.solve?.draft ?? base?.solve ?? card?.solve?.draft
            let cases = (undo?.solve ?? card?.solve)?.cases ?? []
            let activeCases = cases.filter { !$0.retired }
            let caseDiffs = (edit?.caseEdits ?? []).map { change in
                let original = cases.first { $0.id == change.caseID }
                let ordinal = activeCases.count > 1 ? activeCases.firstIndex { $0.id == change.caseID }.map { $0 + 1 } : nil
                return ChatSolveCaseChangeDiff(caseID: change.caseID, ordinal: ordinal,
                                               oldContent: original?.content, newContent: change.content)
            }
            return ChatEditDiff(
                cardID: id, number: job.studyEditTarget?.number ?? frozenIDs.firstIndex(of: id).map { $0 + 1 } ?? numbers[id],
                isAvailable: job.studyEditTarget != nil || numbers[id] != nil,
                oldFront: oldSolve?.sample.staticQuestion ?? undo?.front ?? base?.front ?? card?.front ?? edit?.front ?? "",
                oldBack: oldSolve?.sample.staticAnswer ?? undo?.back ?? base?.back ?? card?.back ?? edit?.back ?? "",
                newFront: edit?.solve?.sample.staticQuestion ?? edit?.front ?? applied?.front ?? card?.front ?? "",
                newBack: edit?.solve?.sample.staticAnswer ?? edit?.back ?? applied?.back ?? card?.back ?? "",
                solveChanged: oldSolve != edit?.solve, caseEdits: caseDiffs, replacement: replacement
            )
        }
    }

    func resolveChatEdits(_ job: Job, apply: Bool, force: Bool = false) async {
        guard !readOnly,
              let message = chatMessages.first(where: { $0.role == .assistant && $0.editJobID == job.id }) else { return }
        if apply, chatEditHasFlipReplacement(job), chatEditConflicted(job) {
            errorMessage = job.pdfLayoutRevision != lecture.pdfLayoutRevision
                ? "The slide order changed. Dismiss this proposal and ask again."
                : "A card changed. Dismiss this proposal and ask again."
            chatEditErrorJob = job
            return
        }
        do {
            try await session.flushEdits()
            do {
                if apply, job.studyEditTarget != nil {
                    let owner = try await session.resolveStudyEdit(jobID: job.id, messageID: message.id, undo: false)
                    studyCardsChanged?(owner)
                } else {
                    try await session.resolveChatEdits(messageID: message.id, apply: apply, force: force,
                                                       preservesCardApproval: isStudyChat)
                }
            } catch {
                try? await session.refresh()
                throw error
            }
        } catch is CancellationError {
        } catch {
            errorMessage = Self.describe(error)
            if apply { chatEditErrorJob = job }
        }
        syncEditor(); app.scheduleReload()
    }
}
