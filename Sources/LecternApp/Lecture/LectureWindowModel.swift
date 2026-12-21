import AppKit
import LecternCore
import Observation
import os
import SwiftUI

nonisolated enum PrepareFilter: Hashable { case all, selected, noCards }

/// Window-local state around one `LectureSession`.
///
/// Navigation (mode, focused slide, filters, selected card) lives here and is written back
/// as one `.setViewPreferences` when the window closes, so arrow-key browsing neither writes
/// to disk per keystroke nor fills the undo stack, and archived lectures stay readable
/// without any persisted change. Card sets save on selection so the library can track them.
@Observable
final class LectureWindowModel {
    let ref: LectureRef
    let session: LectureSession
    let app: AppModel
    let openedAt = Date()
    private static let reviewPerformance = OSSignposter(subsystem: "com.lectern.mac", category: "Responsiveness")

    var mode: LectureMode
    var focusedPageIndex: Int?
    var prepareFilter: PrepareFilter
    var reviewSearch = ""
    var reviewFilter: ReviewFilter
    private(set) var reviewCardScope: ReviewCardScope
    @ObservationIgnored private var reviewScopeSaveTask: Task<Void, Never>?
    @ObservationIgnored private var reviewSelections: [ReviewCardScope: UUID] = [:]
    var selectedCardID: UUID? {
        didSet { if oldValue != selectedCardID { reviewSelectionVersion += 1 } }
    }
    @ObservationIgnored private var reviewSelectionVersion = 0
    private var pendingReview: [PendingReview] = []
    private var isUndoingReview = false
    @ObservationIgnored private var reviewUndoHistory: [PendingReview] = []
    private var reviewFailures: [ReviewFailure] = []
    var reviewFailure: ReviewFailure? { reviewFailures.first }

    private struct PendingReview {
        let id: UUID
        let cardID: UUID
        let verdict: CardVerdict
        let scope: ReviewCardScope
    }

    struct ReviewFailure {
        let cardID: UUID
        let verdict: CardVerdict
        let message: String
        let conflictsWithSavedEdit: Bool
    }
    var thumbnailSize: ThumbnailSize
    var notesVisible = false
    var thumbnailsVisible: Bool
    /// Coverage shows card backs under the fronts. Saved per lecture.
    var coverageShowsBacks: Bool
    private(set) var coverageEntryPage: Int?
    var rightPaneVisible = false
    var reviewSidebarTab: CardSidebarTab = .ask
    var reviewShowsSources: Bool { activeReviewSidebarTab == .slide }
    var activeReviewSidebarTab: CardSidebarTab {
        if reviewSidebarTab == .variations && selectedCard?.solve != nil { return .variations }
        return reviewSidebarTab == .ask || lecture.pageCount == 0 ? .ask : .slide
    }
    var panes = LecturePaneState()
    var chatContext = ChatContext()
    var chatScrollTarget: UUID?
    var readOnlyChatID: UUID?
    var chatDraft = ""
    var chatDraftAttachments: [ChatAttachment] = []
    var chatAttachmentError: String?
    var chatAttachmentPreview: ChatAttachmentPreviewSelection?
    var pendingChatAttachmentCount = 0
    var isImportingChatImages: Bool { pendingChatAttachmentCount > 0 }
    var chatPreparationFailure: ChatPreparationFailure?
    var pendingChatMessage: PendingChatMessage?
    var isStartingChat = false
    var isStoppingChat = false
    var chatPreparationTask: Task<Void, Error>?
    var pendingNewChat: PendingNewChat?
    var newChatSaveError: String?
    @ObservationIgnored var newChatSaveTask: Task<Void, Error>?
    var askFlashcard: AskFlashcardReview?
    var askFlashcardReceipts: [UUID: AskFlashcardReceipt] = [:]
    var waitTower: AskWaitTower?
    var waitTowerReceipts: [UUID: String] = [:]
    @ObservationIgnored var waitTowerTask: Task<Void, Never>?
    @ObservationIgnored var chatDraftSaveTask: Task<Void, Never>?
    @ObservationIgnored var chatDraftEditID = UUID()
    var titleDraft: String?
    private(set) var isSavingTitle = false
    @ObservationIgnored private var titleSaveTask: Task<Void, Error>?

    func commitTitle() async throws {
        if let titleSaveTask { try await titleSaveTask.value; return }
        guard let draft = titleDraft else { return }
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != lecture.name else { titleDraft = nil; return }
        isSavingTitle = true
        let task = Task { try await app.renameLecture(ref, name: name) }
        titleSaveTask = task
        defer { titleSaveTask = nil; isSavingTitle = false }
        try await task.value
        titleDraft = nil
    }

    var errorMessage: String? = nil {
        didSet { chatEditErrorJob = nil }
    }
    var chatEditErrorJob: Job? = nil
    var dismissedSessionError: String? = nil
    var showsGeneratePane = false {
        didSet {
            if !showsGeneratePane {
                isPickingGenerationSources = false
                generationPreviewID = nil
            }
        }
    }
    var isPickingGenerationSources = false
    var generationDraft = GenerationComposerDraft()
    var isStartingGeneration = false
    var pendingGenerationFileCount = 0
    var generationPreviewID: UUID?
    var enlargedPage: Int? = nil
    var sourceIndex = 0
    var dismissedJobIDs: Set<UUID> = []
    var proposeResult: String? = nil
    let isStudyChat: Bool
    var studySolveContext: String? = nil
    var studyCardsChanged: ((Lecture) -> Void)?
    var currentStudyFocus: (() -> StudyChatFocus?)?
    var studyAutomaticCardID: UUID?

    // Note buffer (zero-based page index).
    private(set) var noteDraftPage: Int? = nil
    private(set) var noteDraft = ""
    @ObservationIgnored private var noteTask: Task<Void, Never>? = nil

    // Card editor buffer.
    private(set) var editorCardID: UUID? = nil
    var editorFront = ""
    var editorBack = ""
    var editorSources = ""

    // Ask drafts per anchor page.
    var askDrafts: [Int: String] = [:]
    var askContexts: [Int: ThreadContext] = [:]
    var askFlashcardContexts: [Int: FlashcardContext] = [:]

    private(set) var isClosing = false

    init(ref: LectureRef, session: LectureSession, app: AppModel, isStudyChat: Bool = false) {
        self.ref = ref
        self.session = session
        self.app = app
        self.isStudyChat = isStudyChat
        let prefs = session.lecture.viewPreferences
        let lecture = session.lecture
        mode = lecture.pageCount == 0 ? .review : prefs.mode
        focusedPageIndex = lecture.pageCount > 0 ? (prefs.focusedPageIndex ?? 0) : nil
        prepareFilter = prefs.filter == .selected ? .selected : .all
        reviewFilter = (prefs.reviewFilter == .unreviewed || prefs.reviewFilter == .needsAdjustment) ? .unreviewed : .all
        reviewCardScope = lecture.selectedReviewCardScope
        selectedCardID = prefs.selectedCardID
        thumbnailSize = prefs.thumbnailSize
        thumbnailsVisible = prefs.sidebarVisible
        coverageShowsBacks = prefs.coverageShowsBacks
        if !visibleCards.contains(where: { $0.id == selectedCardID }) { selectedCardID = visibleCards.first?.id }
        if !isStudyChat && lecture.pageCount == 0 && activeCards.isEmpty { showAsk() }
        chatDraft = lecture.currentChat.draft
        chatDraftAttachments = lecture.currentChat.draftAttachments
        loadEditor()
    }

    var lecture: Lecture { session.lecture }
    var readOnly: Bool { app.isArchived(ref.moduleID) || isClosing }
    var moduleName: String { app.module(ref.moduleID)?.name ?? "" }
    var settings: AISettings { app.settings }
    var hasVisibleRightPane: Bool { (mode == .prepare && showsGeneratePane) || rightPaneVisible }
    var isAskVisible: Bool {
        !showsGeneratePane && rightPaneVisible && (mode == .prepare || (mode == .review && activeReviewSidebarTab == .ask))
    }

    func closeRightPane() {
        showsGeneratePane = false
        rightPaneVisible = false
    }

    func toggleRightPane() {
        if hasVisibleRightPane { closeRightPane() }
        else { rightPaneVisible = true }
    }

    func showAsk() {
        showsGeneratePane = false
        if mode == .review { reviewSidebarTab = .ask }
        rightPaneVisible = true
    }

    // MARK: Errors

    func run(_ operation: () async throws -> Void) async {
        do { try await operation() } catch is CancellationError {
        } catch { errorMessage = Self.describe(error) }
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? LectureError {
            switch error {
            case .invalidApproval: return "This card can't be approved yet. Fix the issues shown on it first."
            case .invalidProposal: return "This proposal can no longer be applied. Discard it and ask again."
            case .staleSnapshot: return "The lecture changed in another window. It has been reloaded; try again."
            case .missingCard: return "That card no longer exists."
            case .invalidMetadata(let message): return message
            default: return "The lecture could not be updated (\(error))."
            }
        }
        return error.localizedDescription
    }

    func dispatch(_ action: LectureAction) async {
        guard !readOnly else { errorMessage = "This module is archived and read-only."; return }
        await run { try await session.dispatch(action) }
        app.scheduleReload()
    }

    // MARK: Derived lecture values

    func slide(_ pageIndex: Int) -> SlideState? { lecture.slides.indices.contains(pageIndex) ? lecture.slides[pageIndex] : nil }
    func thread(page: Int) -> SlideThread? { lecture.threads.first { $0.anchorPage == page } }
    var focusedPage: Int? { focusedPageIndex.map { $0 + 1 } }

    var filteredSlides: [SlideState] {
        switch prepareFilter {
        case .all: lecture.slides
        case .selected: lecture.slides.filter(\.isSelected)
        case .noCards: lecture.slides.filter { lecture.coverage(page: $0.pageIndex + 1) == 0 }
        }
    }

    var reviewScopes: [(scope: ReviewCardScope, title: String)] {
        var scopes: [(scope: ReviewCardScope, title: String)] = [(.all, "All cards")]
        let generationIDs = lecture.cardGenerationIDs
        let cards = activeCards
        var activeGenerationIDs = Set(cards.compactMap { generationIDs[$0.id] })
        if case .generation(let id) = reviewCardScope, generationIDs.values.contains(id) { activeGenerationIDs.insert(id) }
        let hasOther = cards.contains { generationIDs[$0.id] == nil }
            || (reviewCardScope == .other && lecture.cards.contains { generationIDs[$0.id] == nil })
        guard reviewCardScope != .all || activeGenerationIDs.count + (hasOther ? 1 : 0) > 1 else { return scopes }

        for (offset, id) in lecture.orderedCardGenerationIDs(generationIDs).enumerated() where activeGenerationIDs.contains(id) {
            scopes.append((.generation(id), "Set \(offset + 1)"))
        }
        if hasOther { scopes.append((.other, "Other cards")) }
        return scopes
    }

    var scopedCards: [Card] {
        let cards = lecture.cards(in: reviewCardScope)
        guard !pendingReview.isEmpty else { return cards }
        let verdicts = Dictionary(uniqueKeysWithValues: pendingReview.map { ($0.cardID, $0.verdict) })
        return cards.map { card in
            guard let verdict = verdicts[card.id] else { return card }
            var preview = card
            preview.verdict = verdict
            return preview
        }
    }

    var canUndoReview: Bool { !readOnly && !isUndoingReview && (!pendingReview.isEmpty || session.canUndo) }

    var visibleCards: [Card] {
        var copy = lecture
        let scoped = scopedCards
        copy.cards = scoped
        copy.viewPreferences.reviewFilter = reviewFilter
        let matching = reviewFilter == .aiFlagged
            ? scoped.filter { $0.flag != nil || $0.proposal != nil } : copy.visibleCards
        let ids = Set(matching.map(\.id))
        return scoped.filter { card in
            ids.contains(card.id) && (reviewSearch.isEmpty || card.front.localizedCaseInsensitiveContains(reviewSearch)
                                     || card.back.localizedCaseInsensitiveContains(reviewSearch))
        }
    }

    var scopedUnreviewedCount: Int { scopedCards.filter { $0.verdict.isAwaitingReview }.count }
    var approvedCount: Int { scopedCards.count { $0.verdict == .good } }
    var activeCards: [Card] { lecture.cards.filter { !$0.isSuperseded } }

    var scopedReviewProgress: (reviewed: Int, total: Int) {
        let cards = scopedCards
        return (reviewed: cards.count { !lecture.needsReview($0) }, total: cards.count)
    }

    /// Stable display numbers in lecture order ("Card 19").
    var cardNumbers: [UUID: Int] {
        Dictionary(uniqueKeysWithValues: activeCards.enumerated().map { ($0.element.id, $0.offset + 1) })
    }

    var selectedCard: Card? {
        guard let id = selectedCardID else { return nil }
        return lecture.cards.first { $0.id == id && !$0.isSuperseded }
    }

    func cards(from page: Int) -> [Card] { activeCards.filter { $0.sourcePages.contains(page) } }

    var runningJobs: [Job] { lecture.jobs.filter { $0.state == .running } }
    var runningGenerate: Job? { runningJobs.first { $0.kind == .generate } }

    func progress(_ jobID: UUID) -> JobProgress? { session.jobs[jobID] }

    /// Failed, cancelled and interrupted jobs from this lecture that the user has not dismissed.
    var attentionJobs: [Job] {
        lecture.jobs.filter { job in
            [.failed, .interrupted].contains(job.state) && !dismissedJobIDs.contains(job.id)
                && (job.state == .interrupted || (job.finishedAt ?? .distantPast) > openedAt.addingTimeInterval(-3600))
        }
    }

    /// The latest Generate that landed while this window was open, until dismissed.
    var landedGenerate: Job? {
        guard let latest = lecture.jobs.filter({ $0.kind == .generate && $0.state == .succeeded })
            .max(by: { ($0.finishedAt ?? .distantPast) < ($1.finishedAt ?? .distantPast) }),
              (latest.finishedAt ?? .distantPast) > openedAt, !dismissedJobIDs.contains(latest.id) else { return nil }
        return latest
    }

    // MARK: Navigation

    func setMode(_ new: LectureMode) {
        guard new != mode else { return }
        if new != .review && lecture.pageCount == 0 { errorMessage = "This lecture has no slides."; return }
        if new == .coverage && mode == .review {
            let sources = selectedCard.map { session.pendingCardEdit(cardID: $0.id)?.sourcePages ?? $0.sourcePages } ?? []
            coverageEntryPage = sources.first { $0 > 0 && slide($0 - 1) != nil }
        } else {
            coverageEntryPage = nil
        }
        Task { await flushAll() }
        mode = new
        if new != .prepare { showsGeneratePane = false }
        if new == .review, selectedCardID == nil || selectedCard == nil { selectedCardID = visibleCards.first?.id; loadEditor() }
    }

    func moveFocus(_ delta: Int) {
        let slides = filteredSlides
        guard !slides.isEmpty else { return }
        let current = slides.firstIndex { $0.pageIndex == focusedPageIndex } ?? (delta > 0 ? -1 : slides.count)
        let next = min(max(current + delta, 0), slides.count - 1)
        focus(slides[next].pageIndex)
    }

    /// Keep the stage inside the visible set after filtering or deselecting a slide.
    func reconcilePrepareFocus() {
        let pages = filteredSlides.map(\.pageIndex)
        guard !pages.contains(where: { $0 == focusedPageIndex }) else { return }
        let next = pages.first { $0 >= (focusedPageIndex ?? 0) } ?? pages.last
        flushNote()
        focusedPageIndex = next
    }

    func focus(_ pageIndex: Int) {
        guard pageIndex != focusedPageIndex else { return }
        flushNote()
        focusedPageIndex = pageIndex
    }

    func toggleSelection(_ pageIndex: Int) async {
        guard let slide = slide(pageIndex) else { return }
        await dispatch(.setSlideSelection(pageIndex: pageIndex, !slide.isSelected))
    }

    func setAllSelected(_ selected: Bool) async {
        guard !readOnly else { return }
        await run {
            for slide in lecture.slides where slide.isSelected != selected {
                try await session.dispatch(.setSlideSelection(pageIndex: slide.pageIndex, selected))
            }
        }
        app.scheduleReload()
    }

    /// Review → Prepare at the card's linked slide (G).
    func jumpToPrepare(page: Int) {
        guard lecture.pageCount > 0, (1...lecture.pageCount).contains(page) else { return }
        flushAllInBackground()
        mode = .prepare
        if prepareFilter != .all && !filteredSlides.contains(where: { $0.pageIndex == page - 1 }) { prepareFilter = .all }
        focusedPageIndex = page - 1
    }

    /// Prepare → Review showing the cards from one slide.
    func showCards(fromPage page: Int) {
        flushNote()
        if let card = cards(from: page).first { showReviewCard(card.id) }
        else { setMode(.review); showAllReviewCards() }
    }

    func showReviewCard(_ id: UUID) {
        guard let card = activeCards.first(where: { $0.id == id }) else { return }
        reviewSearch = ""
        reviewFilter = .all
        setMode(.review)
        let generationID = lecture.cardGenerationIDs[id]
        let scope = generationID.map(ReviewCardScope.generation) ?? .other
        if !reviewCardScope.contains(card, generationID: generationID) { setReviewScope(scope) }
        selectCard(id)
    }

    func selectCard(_ id: UUID?) {
        guard id != selectedCardID else { return }
        flushCardInBackground()
        selectedCardID = id
        revealedCardID = nil
        sourceIndex = 0
        loadEditor()
    }

    func stepCard(_ delta: Int) {
        let cards = visibleCards
        guard !cards.isEmpty else { return }
        let index = cards.firstIndex { $0.id == selectedCardID } ?? (delta > 0 ? -1 : cards.count)
        selectCard(cards[min(max(index + delta, 0), cards.count - 1)].id)
    }

    func setReviewFilter(_ filter: ReviewFilter) {
        reviewFilter = filter
        if let id = selectedCardID, visibleCards.contains(where: { $0.id == id }) { return }
        selectCard(visibleCards.first?.id)
    }

    func setReviewScope(_ scope: ReviewCardScope) {
        guard reviewCardScope != scope else { return }
        guard scope == .all || reviewScopes.contains(where: { $0.scope == scope }) else { return }
        reviewSelections[reviewCardScope] = selectedCardID
        reviewCardScope = scope
        let cards = visibleCards
        let previousID = reviewSelections[scope]
        selectCard(cards.first(where: { $0.id == previousID })?.id ?? cards.first?.id)
        guard !readOnly, !isStudyChat else { return }
        let previousSave = reviewScopeSaveTask
        reviewScopeSaveTask = Task { [weak self] in
            await previousSave?.value
            guard let self, self.reviewCardScope == scope else { return }
            await self.dispatch(.setReviewCardScope(scope))
        }
    }

    func showAllReviewCards() {
        setReviewScope(.all)
        setReviewFilter(.all)
    }

    // MARK: Test mode

    /// Review as flashcards: the back, readable sources and AI notes wait for the answer.
    private(set) var testMode = UserDefaults.standard.bool(forKey: "v2.review.testMode")
    /// The card whose answer is showing. Keyed by card so moving to another card hides it again.
    private(set) var revealedCardID: UUID?

    var answerHidden: Bool { testMode && selectedCard != nil && revealedCardID != selectedCardID }

    func setTestMode(_ on: Bool) {
        guard on != testMode else { return }
        flushCardInBackground()
        testMode = on
        revealedCardID = nil
        UserDefaults.standard.set(on, forKey: "v2.review.testMode")
        // Flip review starts with unreviewed cards. Solve review tests the displayed sample.
        if on, selectedCard?.solve == nil, reviewFilter == .all, scopedUnreviewedCount > 0 {
            setReviewFilter(.unreviewed)
        }
    }

    func revealAnswer() {
        withAnimation(.easeOut(duration: 0.15)) { revealedCardID = selectedCardID }
    }

    // MARK: Notes

    func noteText(for pageIndex: Int) -> String {
        noteDraftPage == pageIndex ? noteDraft : (slide(pageIndex)?.note ?? "")
    }

    func editNote(_ text: String, pageIndex: Int) {
        guard !readOnly else { return }
        if noteDraftPage != pageIndex { flushNote() }
        noteDraftPage = pageIndex
        noteDraft = text
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flushNote()
        }
    }

    /// Typing on a focused thumbnail opens the note and keeps the first character.
    func appendToNote(_ text: String) -> Bool {
        guard !readOnly, let page = focusedPageIndex else { return false }
        notesVisible = true
        editNote(noteText(for: page) + text, pageIndex: page)
        return true
    }

    func flushNote() {
        noteTask?.cancel(); noteTask = nil
        guard let page = noteDraftPage else { return }
        let text = noteDraft
        if slide(page)?.note == text { noteDraftPage = nil; return }
        Task { [weak self] in
            guard let self else { return }
            await self.dispatch(.updateNote(pageIndex: page, text))
            if self.noteDraftPage == page && self.noteDraft == text { self.noteDraftPage = nil }
        }
    }

    func flushNoteNow() async throws {
        noteTask?.cancel(); noteTask = nil
        guard let page = noteDraftPage else { return }
        let text = noteDraft
        if slide(page)?.note != text, !app.isArchived(ref.moduleID) {
            try await session.dispatch(.updateNote(pageIndex: page, text))
        }
        if noteDraftPage == page && noteDraft == text { noteDraftPage = nil }
    }

    // MARK: Card editor

    func loadEditor() {
        let card = selectedCard
        editorCardID = card?.id
        let pending = card.flatMap { session.pendingCardEdit(cardID: $0.id) }
        editorFront = pending?.front ?? card?.front ?? ""
        editorBack = pending?.back ?? card?.back ?? ""
        editorSources = (pending?.sourcePages ?? card?.sourcePages ?? []).map(String.init).joined(separator: ", ")
    }

    /// Called when the session's lecture changes. Keeps the user's in-flight typing, but picks
    /// up text that changed elsewhere (accepted proposal, restore, undo, another window).
    func syncEditor() {
        // The first chat landing has no prior selection. Preserve an existing
        // selection (and any pending edits) on every subsequent landing.
        if selectedCardID == nil, mode == .review, let first = visibleCards.first {
            selectCard(first.id)
            return
        }
        if !reviewScopes.contains(where: { $0.scope == reviewCardScope }) { setReviewScope(.all) }
        if let card = selectedCard, !scopedCards.contains(where: { $0.id == card.id }) {
            selectCard(visibleCards.first?.id)
        }
        if selectedCardID != nil && selectedCard == nil {
            // Selected card was split, undone or removed: fall back to a visible card.
            selectCard(visibleCards.first?.id)
            return
        }
        guard let card = selectedCard, card.id == editorCardID else { loadEditor(); return }
        // A job refresh or an older autosave may publish before the latest draft is committed.
        guard session.pendingCardEdit(cardID: card.id) == nil else { return }
        if editorFront != card.front { editorFront = card.front }
        if editorBack != card.back { editorBack = card.back }
        if parsedSources != card.sourcePages {
            editorSources = card.sourcePages.map(String.init).joined(separator: ", ")
        }
    }

    var parsedSources: [Int] {
        editorSources.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" }).compactMap { Int($0) }
    }

    func editorChanged() {
        guard !readOnly, let id = editorCardID else { return }
        session.stageCardEdit(cardID: id, front: editorFront, back: editorBack, sourcePages: parsedSources)
    }

    private func flushCardInBackground() {
        Task {
            await run { try await session.flushEdits() }
        }
    }

    private func flushAllInBackground() { Task { await flushAll() } }

    func flushAll() async {
        await run {
            try await flushNoteNow()
            try await session.flushEdits()
        }
    }

    /// Throwing variant for archive and close paths, which must not proceed on failure.
    func flushAllThrowing() async throws {
        try await flushNoteNow()
        try await session.flushEdits()
    }

    func flushForAnkiExport() async throws {
        await reviewScopeSaveTask?.value
        try await flushAllThrowing()
        if let reviewFailure { throw LibraryError.invalid(reviewFailure.message) }
        guard reviewCardScope == lecture.selectedReviewCardScope else {
            throw LibraryError.invalid("The selected flashcard set couldn’t be saved. Check the lecture and try again.")
        }
    }

    // MARK: Review actions

    func setVerdict(_ verdict: CardVerdict) async {
        guard let card = selectedCard else { return }
        await submitVerdict(verdict, for: card.id, advanceSelection: true)
    }

    func retryReviewVerdict() async {
        guard let failure = reviewFailure else { return }
        await submitVerdict(failure.verdict, for: failure.cardID, advanceSelection: false)
    }

    func dismissReviewFailure() {
        if !reviewFailures.isEmpty { reviewFailures.removeFirst() }
    }

    func useSavedReviewCard() {
        guard let failure = reviewFailure, failure.conflictsWithSavedEdit else { return }
        session.discardPendingCardEdit(cardID: failure.cardID)
        if selectedCardID == failure.cardID { loadEditor() }
        dismissReviewFailure()
    }

    private func recordReviewFailure(_ error: Error, cardID: UUID, verdict: CardVerdict) {
        let number = cardNumbers[cardID].map { "Card \($0)" } ?? "Card"
        let stale = error as? LectureError == .staleSnapshot
        let conflict = stale && session.pendingCardEdit(cardID: cardID) != nil
        let detail = stale ? "The saved card changed before this verdict could be applied." : Self.describe(error)
        let failure = ReviewFailure(cardID: cardID, verdict: verdict, message: "\(number) was not saved. \(detail)",
                                    conflictsWithSavedEdit: conflict)
        if let index = reviewFailures.firstIndex(where: { $0.cardID == cardID }) { reviewFailures[index] = failure }
        else { reviewFailures.append(failure) }
    }


    private func submitVerdict(_ verdict: CardVerdict, for cardID: UUID, advanceSelection: Bool) async {
        guard !readOnly, !pendingReview.contains(where: { $0.cardID == cardID }) else { return }
        let command: LectureSession.ReviewVerdictCommand
        do {
            guard let prepared = try session.prepareReviewVerdict(cardID: cardID, verdict: verdict) else { return }
            command = prepared
        } catch {
            if error as? LectureError == .staleSnapshot {
                recordReviewFailure(error, cardID: cardID, verdict: verdict)
                try? await session.refresh()
            } else {
                errorMessage = Self.describe(error)
            }
            return
        }
        let intent = PendingReview(id: command.id, cardID: cardID, verdict: verdict, scope: reviewCardScope)
        let before = advanceSelection ? visibleCards : []
        pendingReview.append(intent)
        errorMessage = nil
        if advanceSelection { advance(from: cardID, previous: before) }

        let signposter = Self.reviewPerformance
        let commit = signposter.beginInterval("Commit review verdict", id: signposter.makeSignpostID())
        defer {
            signposter.endInterval("Commit review verdict", commit)
            pendingReview.removeAll { $0.id == command.id }
        }
        do {
            try await session.commitReviewVerdict(command)
            reviewFailures.removeAll { $0.cardID == cardID }
            reviewUndoHistory.append(intent)
            if reviewUndoHistory.count > 50 { reviewUndoHistory.removeFirst() }
            app.scheduleReload()
        } catch {
            pendingReview.removeAll { $0.id == command.id }
            recordReviewFailure(error, cardID: cardID, verdict: verdict)
            try? await session.refresh()
        }
    }

    /// After a verdict, move to the next card in the list as it was before the change.
    private func advance(from id: UUID, previous: [Card]) {
        guard let index = previous.firstIndex(where: { $0.id == id }) else { return }
        let remaining = visibleCards
        for candidate in previous[(index + 1)...] where remaining.contains(where: { $0.id == candidate.id }) {
            selectCard(candidate.id); return
        }
        if !remaining.contains(where: { $0.id == id }) { selectCard(remaining.first?.id) }
    }

    func acceptProposal(approve: Bool) async {
        guard let card = selectedCard, card.proposal?.state == .ready else { return }
        await run { try await session.flushEdits() }
        await dispatch(.acceptProposal(cardID: card.id, approve: approve))
        syncEditor()
    }

    func discardProposal() async {
        guard let card = selectedCard, card.proposal != nil else { return }
        await dispatch(.discardProposal(cardID: card.id))
    }

    /// "Edit first": take the proposal into the editors without accepting it.
    func editProposalFirst() async {
        guard let card = selectedCard, card.solve == nil, let draft = card.proposal?.cards.first,
              draft.solve == nil, card.proposal?.cards.count == 1 else { return }
        editorFront = draft.front
        editorBack = draft.back
        editorSources = draft.sourcePages.map(String.init).joined(separator: ", ")
        editorChanged()
        await dispatch(.discardProposal(cardID: card.id))
    }

    func restoreOriginal() async {
        guard let card = selectedCard else { return }
        await run { try await session.flushEdits() }
        await dispatch(.restoreOriginal(cardID: card.id))
        loadEditor()
    }

    func undo() async {
        guard canUndoReview else { return }
        let review = pendingReview.last ?? reviewUndoHistory.last { $0.id == session.nextReviewUndoID }
        let selectionVersion = reviewSelectionVersion
        let scope = reviewCardScope
        isUndoingReview = true
        defer { isUndoingReview = false }
        do {
            try await session.undo(reviewOperationID: review?.id)
            if let review {
                reviewUndoHistory.removeAll { $0.id == review.id }
                if selectionVersion == reviewSelectionVersion, scope == reviewCardScope, scope == review.scope,
                   visibleCards.contains(where: { $0.id == review.cardID }) {
                    selectCard(review.cardID)
                }
            } else {
                reviewFilter = .all
            }
            syncEditor()
            app.scheduleReload()
        } catch {
            errorMessage = Self.describe(error)
            try? await session.refresh()
        }
    }

    // MARK: AI

    private var backend: AIBackend { settings.backend }
    private var model: String { settings.selectedModel }

    private var selectedSolveEntry: StudyCard? {
        guard let card = selectedCard, card.solve != nil, card.verdict == .good else { return nil }
        return StudyCard(moduleID: ref.moduleID, lectureID: ref.lectureID, lectureName: lecture.name,
                         moduleName: moduleName, card: card, memory: nil)
    }

    var solveRefillError: String? {
        selectedSolveEntry.flatMap { app.solveRefillStatus(for: $0).error }
    }

    var isRefillingSolveCases: Bool {
        selectedSolveEntry.map { app.solveRefillStatus(for: $0).running } ?? false
    }

    func refillSolveCases() {
        guard !readOnly, let entry = selectedSolveEntry else { return }
        app.prepareSolveCases(for: entry, requested: true)
    }

    func retireSolveCase(_ id: UUID) async {
        guard !readOnly, let entry = selectedSolveEntry else { return }
        await run {
            _ = try await app.store.retireSolveCase(entry, caseID: id)
            try await session.refresh()
        }
        app.scheduleReload()
    }

    func requestSolveRevision(_ feedback: String) async {
        guard !readOnly, let card = selectedCard, !feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        await run {
            try await flushNoteNow()
            _ = try await session.revise(cardID: card.id, feedback: feedback, backend: backend, model: model)
            try await session.refresh()
        }
        app.scheduleReload()
    }

    func submitGeneration() async {
        guard canSubmitGeneration else { return }
        let draft = generationDraft
        let pages = generationPages
        isStartingGeneration = true
        errorMessage = nil
        defer { isStartingGeneration = false }
        var startedJobID: UUID?
        await run {
            try await flushNoteNow()
            startedJobID = try await session.generate(backend: backend, model: model,
                additionalInstructions: draft.instructions, createNewSet: true,
                supportingSources: draft.sources, supportingFiles: draft.files, expectedPrimaryPages: pages)
            try await session.refresh()
        }
        app.scheduleReload()
        if let startedJobID {
            generationDraft = GenerationComposerDraft()
            showsGeneratePane = false
            // Review shows the generation overlay until the cards land.
            setMode(.review)
            revealGenerated(startedJobID)
        }
    }

    /// Called when a Generate stops running. In Review, show the new cards; with none,
    /// leave the job undismissed so Prepare's landing banner can explain the skipped slides.
    func revealGenerated(_ jobID: UUID) {
        guard mode == .review, let job = lecture.jobs.first(where: { $0.id == jobID }), job.state == .succeeded else { return }
        let generationIDs = lecture.cardGenerationIDs
        let generated = activeCards.filter { generationIDs[$0.id] == jobID }
        guard let first = generated.first else { return }
        dismissedJobIDs.insert(jobID)
        reviewSearch = ""
        let firstPending = generated.first(where: { $0.verdict.isAwaitingReview })
        let filter: ReviewFilter = firstPending == nil ? .all : .unreviewed
        reviewFilter = filter
        setReviewScope(.generation(jobID))
        if reviewCardScope != .generation(jobID) { setReviewScope(.all) }
        setReviewFilter(filter)
        selectCard(firstPending?.id ?? first.id)
    }

    func askContext(for page: Int) -> ThreadContext {
        let context = askContexts[page] ?? thread(page: page)?.context ?? .slide
        // Older chats may retain a neighbouring-slide scope; use the current slide instead.
        if context == .none || context == .lecture { return context }
        return page > 0 ? .slide : .none
    }

    func askFlashcardContext(for page: Int, cardID: UUID?) -> FlashcardContext {
        let context = askFlashcardContexts[page] ?? thread(page: page)?.flashcardContext
            ?? (cardID == nil ? FlashcardContext.none : .current)
        return context == .current && cardID == nil ? .none : context
    }

    func ask(page: Int, cardID: UUID? = nil) async {
        guard !readOnly else { return }
        let question = (askDrafts[page] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        let context = askContext(for: page)
        await run {
            _ = try await session.chat(anchorPage: page, context: context, question: question, cardID: cardID,
                                      backend: backend, model: model,
                                      flashcardContext: askFlashcardContext(for: page, cardID: cardID))
            askDrafts[page] = ""
            try await session.refresh()
        }
    }

    /// The running Ask/Distil job on a thread, if any, for streaming display.
    func runningConversationJob(page: Int) -> Job? {
        guard let thread = thread(page: page) else { return nil }
        return runningJobs.first { $0.threadID == thread.id && ($0.kind == .ask || $0.kind == .chat || $0.kind == .distil) }
    }

    func undoChatEdits(jobID: UUID) async {
        guard !readOnly else { return }
        await run {
            try await session.flushEdits()
            if lecture.jobs.contains(where: { $0.id == jobID && $0.studyEditTarget != nil }) {
                guard let message = chatMessages.first(where: { $0.role == .assistant && $0.editJobID == jobID })
                else { throw LectureError.staleSnapshot }
                let owner = try await session.resolveStudyEdit(jobID: jobID, messageID: message.id, undo: true)
                studyCardsChanged?(owner)
            } else {
                try await session.dispatch(.undoChatEdits(jobID: jobID))
            }
        }
        syncEditor()
        app.scheduleReload()
    }

    func updateLearningPoint(page: Int, pointID: UUID, text: String? = nil, included: Bool? = nil) async {
        guard !readOnly, let threadID = thread(page: page)?.id else { return }
        // Change only this point inside a store mutation, so an answer landing meanwhile survives.
        await run {
            _ = try await app.store.updateLecture(moduleID: ref.moduleID, lectureID: ref.lectureID) { lecture in
                guard let t = lecture.threads.firstIndex(where: { $0.id == threadID }),
                      let p = lecture.threads[t].learningPoints.firstIndex(where: { $0.id == pointID }) else { return }
                if let text { lecture.threads[t].learningPoints[p].text = text }
                if let included { lecture.threads[t].learningPoints[p].included = included }
            }
            try await session.refresh()
        }
    }

    func proposeUpdates(page: Int) async {
        guard !readOnly else { return }
        await run {
            try await flushAllThrowing()
            let result = try await app.runner.proposeUpdates(moduleID: ref.moduleID, lectureID: ref.lectureID, page: page, backend: backend, model: model)
            try await session.refresh()
            var parts: [String] = []
            if !result.jobIDs.isEmpty { parts.append("Revising \(Format.count(result.jobIDs.count, "card")).") }
            if !result.skippedCardIDs.isEmpty { parts.append("\(Format.count(result.skippedCardIDs.count, "card")) skipped: a proposal or revision is already pending.") }
            if !result.failures.isEmpty { parts.append("\(result.failures.count) could not start: \(result.failures.values.first ?? "")") }
            proposeResult = parts.isEmpty ? "No cards on this slide to update." : parts.joined(separator: " ")
        }
        app.scheduleReload()
    }

    func cancel(_ jobID: UUID) async {
        await run {
            if let chat = runningChat, chat.id == jobID, chat.isLectureChat == true { try await session.stopChat() }
            else { try await app.runner.cancel(moduleID: ref.moduleID, lectureID: ref.lectureID, jobID: jobID) }
            try await session.refresh()
        }
        app.scheduleReload()
    }

    func retry(_ jobID: UUID) async {
        guard !readOnly, !isShowingAskActivity || lecture.jobs.first(where: { $0.id == jobID })?.kind != .chat else { return }
        if askFlashcardJobID == jobID { askFlashcard = nil }
        await run {
            try await app.runner.retry(moduleID: ref.moduleID, lectureID: ref.lectureID, jobID: jobID)
            try await session.refresh()
            revealGenerated(jobID)
        }
        app.scheduleReload()
    }

    // MARK: Lifecycle

    func reloadAfterExternalChange() async {
        let previousLayout = lecture.pdfLayoutRevision
        await run { try await session.refresh() }
        if lecture.pdfLayoutRevision != previousLayout {
            focusedPageIndex = lecture.pageCount > 0 ? (lecture.viewPreferences.focusedPageIndex ?? 0) : nil
            if lecture.pageCount == 0 {
                mode = .review
                showsGeneratePane = false
            }
            coverageEntryPage = nil
            enlargedPage = nil
            sourceIndex = 0
            chatContext.pins.removeAll { if case .slide = $0 { return true }; return false }
        }
        syncEditor()
    }

    var currentPreferences: ViewPreferences {
        var prefs = lecture.viewPreferences
        prefs.mode = lecture.pageCount == 0 ? .review : mode
        prefs.focusedPageIndex = focusedPageIndex.flatMap { lecture.slides.indices.contains($0) ? $0 : nil }
        prefs.filter = prepareFilter == .selected ? .selected : .all
        prefs.reviewFilter = reviewFilter
        prefs.reviewCardScope = reviewCardScope == .all ? nil : reviewCardScope
        prefs.selectedCardID = selectedCardID.flatMap { id in lecture.cards.contains { $0.id == id } ? id : nil }
        prefs.thumbnailSize = thumbnailSize
        prefs.sidebarVisible = thumbnailsVisible
        prefs.coverageShowsBacks = coverageShowsBacks
        return prefs
    }

    /// Saves notes, card edits and view state. Throws so the window can stay open on failure.
    func closeAndFlush() async throws {
        await reviewScopeSaveTask?.value
        try await session.flushEdits()
        if let failure = reviewFailure { throw LibraryError.invalid(failure.message) }
        try await flushChatDraft()
        try await commitTitle()
        try await flushNoteNow()
        if !app.isArchived(ref.moduleID) && currentPreferences != lecture.viewPreferences {
            try await session.dispatch(.setViewPreferences(currentPreferences))
        }
        isClosing = true
        do { try await session.closeAndFlush() }
        catch { isClosing = false; throw error }
        app.unregister(self)
        app.scheduleReload()
    }
}
