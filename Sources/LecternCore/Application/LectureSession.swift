import Foundation
import Observation

/// Frontend adapter: views observe this object and dispatch actions, never save a whole stale lecture.
@MainActor @Observable
public final class LectureSession {
    public private(set) var lecture: Lecture
    public private(set) var canUndo = false
    public private(set) var jobs: [UUID: JobProgress] = [:]
    public private(set) var lastError: String?
    public private(set) var isClosed = false
    public let store: LibraryStore
    public let runner: JobRunner
    @ObservationIgnored private var controller: LectureController
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var editTask: Task<Void, Never>?
    @ObservationIgnored private var reservedReviewCards = Set<UUID>()
    @ObservationIgnored private var localAutosaves: [UUID: LocalAutosave] = [:]
    private struct LocalAutosave: Sendable {
        let previousRevisionID: UUID?
        let committedRevisionID: UUID?
    }
    @ObservationIgnored private var editingCards: [UUID: PendingEdit] = [:]
    @ObservationIgnored private let waitBeforeAutosave: @MainActor () async throws -> Void
    @ObservationIgnored private var isMutating = false
    @ObservationIgnored private var mutationWaiters: [CheckedContinuation<Void, Never>] = []
    fileprivate struct CardContent: Equatable, Sendable {
        let front: String
        let back: String
        let sourcePages: [Int]

        init(front: String, back: String, sourcePages: [Int]) {
            self.front = front
            self.back = back
            self.sourcePages = sourcePages
        }

        init(_ card: Card) {
            self.init(front: card.front, back: card.back, sourcePages: card.sourcePages)
        }
    }

    fileprivate struct PendingEdit: Equatable, Sendable {
        var content: CardContent
        var baseRevisionID: UUID?
        var baseContent: CardContent
    }

    public convenience init(lecture: Lecture, store: LibraryStore, runner: JobRunner) {
        self.init(lecture: lecture, store: store, runner: runner) { try await Task.sleep(for: .milliseconds(500)) }
    }

    init(lecture: Lecture, store: LibraryStore, runner: JobRunner,
         waitBeforeAutosave: @escaping @MainActor () async throws -> Void) {
        self.lecture = lecture; self.store = store; self.runner = runner; self.controller = LectureController(lecture: lecture)
        self.waitBeforeAutosave = waitBeforeAutosave
    }
    deinit { eventTask?.cancel(); editTask?.cancel() }
    /// Call once per open window; release the session when the window closes.
    public func startObserving() {
        guard eventTask == nil else { return }
        eventTask = Task { [weak self, runner] in
            let events = await runner.events()
            for await value in events {
                guard let self, !Task.isCancelled else { break }
                guard value.lectureID == self.lecture.id && value.moduleID == self.lecture.moduleID else { continue }
                self.jobs[value.jobID] = value
                if ["Succeeded", "Failed", "Cancelled", "Persistence failed"].contains(value.stage) {
                    do { try await self.refresh() } catch { self.lastError = error.localizedDescription }
                }
            }
        }
    }
    private func acquire() async {
        if !isMutating { isMutating = true; return }
        await withCheckedContinuation { mutationWaiters.append($0) }
    }
    private func release() {
        if mutationWaiters.isEmpty { isMutating = false }
        else { mutationWaiters.removeFirst().resume() }
    }
    public func refresh() async throws {
        await acquire(); defer { release() }
        let latest = try await store.loadLecture(moduleID: lecture.moduleID, lectureID: lecture.id)
        try controller.receiveValidated(latest); lecture = latest; canUndo = controller.canUndo
        let cardIDs = Set(latest.cards.map(\.id))
        editingCards = editingCards.filter { cardIDs.contains($0.key) }
        localAutosaves = localAutosaves.filter { cardIDs.contains($0.key) }
    }
    func commitChatChanges<Result: Sendable>(_ mutation: @Sendable (inout Lecture) throws -> Result) async throws -> Result {
        await acquire(); defer { release() }
        try Task.checkCancellation()
        let result = try await store.scopedLectureTransaction(moduleID: lecture.moduleID, lectureID: lecture.id, mutation)
        try controller.receiveValidated(result.lecture)
        lecture = result.lecture; canUndo = controller.canUndo
        return result.result
    }
    public func dispatch(_ action: LectureAction) async throws {
        // Serialized by the MainActor gate plus the store transaction, including async landings.
        await acquire(); defer { release() }
        try await dispatchLocked(action)
    }
    private func dispatchLocked(_ action: LectureAction) async throws {
        let previous = controller
        let result = try await store.transaction(moduleID: lecture.moduleID, lectureID: lecture.id) { latest in
            var next = previous; try next.receiveValidated(latest); try next.dispatch(action)
            latest = next.lecture; return next
        }
        controller = result.result; try controller.receiveValidated(result.lecture)
        lecture = result.lecture; canUndo = controller.canUndo; lastError = nil
    }
    public struct ReviewVerdictCommand: Sendable {
        public let id: UUID
        public let cardID: UUID
        fileprivate let verdict: CardVerdict
        fileprivate let base: Card
        fileprivate let layoutRevision: UUID?
        fileprivate let pendingEdit: PendingEdit?

        fileprivate var editAction: LectureAction? {
            pendingEdit.map { .commitEdit(cardID: cardID, front: $0.content.front, back: $0.content.back, sourcePages: $0.content.sourcePages) }
        }
    }

    public func prepareReviewVerdict(cardID: UUID, verdict: CardVerdict) throws -> ReviewVerdictCommand? {
        guard !isClosed, !reservedReviewCards.contains(cardID) else { return nil }
        guard let card = lecture.cards.first(where: { $0.id == cardID && !$0.isSuperseded }) else {
            throw LectureError.missingCard(cardID)
        }
        let command = ReviewVerdictCommand(id: UUID(), cardID: cardID, verdict: verdict, base: card,
                                           layoutRevision: lecture.pdfLayoutRevision, pendingEdit: editingCards[cardID])
        if let edit = command.pendingEdit,
           edit.baseRevisionID != card.currentRevisionID || edit.baseContent != CardContent(card) {
            throw LectureError.staleSnapshot
        }
        try LectureReducer.validateReviewVerdict(lecture, cardID: cardID, verdict: verdict, edit: command.editAction)
        reservedReviewCards.insert(cardID)
        return command
    }

    public func setReviewVerdict(cardID: UUID, verdict: CardVerdict) async throws {
        guard let command = try prepareReviewVerdict(cardID: cardID, verdict: verdict) else { return }
        try await commitReviewVerdict(command)
    }

    public func commitReviewVerdict(_ command: ReviewVerdictCommand) async throws {
        await acquire()
        defer { reservedReviewCards.remove(command.cardID); release() }
        let previous = controller
        let rebasedDraft = editingCards[command.cardID]
        let autosave = localAutosaves[command.cardID]
        let result = try await store.scopedLectureTransaction(moduleID: lecture.moduleID, lectureID: lecture.id) { latest in
            guard latest.pdfLayoutRevision == command.layoutRevision,
                  let current = latest.cards.first(where: { $0.id == command.cardID && !$0.isSuperseded }) else {
                throw LectureError.staleSnapshot
            }
            // A local autosave can finish while this command waits. Accept its exact
            // revision, including when it saved an earlier draft than the submitted text.
            let autosaved: Bool
            if command.pendingEdit != nil, let autosave,
               autosave.previousRevisionID == command.base.currentRevisionID,
               autosave.committedRevisionID == current.currentRevisionID {
                let content = CardContent(current)
                autosaved = rebasedDraft?.baseContent == content || command.pendingEdit?.content == content
            } else {
                autosaved = false
            }
            let unchanged = current.currentRevisionID == command.base.currentRevisionID
                && CardContent(current) == CardContent(command.base) && current.verdict == command.base.verdict
            guard unchanged || autosaved else { throw LectureError.staleSnapshot }
            var next = previous
            try next.receiveValidated(latest)
            try next.dispatchReview(cardID: command.cardID, verdict: command.verdict,
                                    edit: command.editAction, operationID: command.id)
            latest = next.lecture
            return next
        }
        controller = result.result
        try controller.receiveValidated(result.lecture)
        if let pending = command.pendingEdit {
            finishCardEdit(cardID: command.cardID, committed: pending, in: result.lecture)
        }
        lecture = result.lecture
        canUndo = controller.canUndo
        lastError = nil
    }

    public var nextReviewUndoID: UUID? { controller.nextReviewUndoID }

    public func undo(reviewOperationID: UUID? = nil) async throws {
        if reviewOperationID == nil { try await flushEdits() }
        await acquire(); defer { release() }
        let previous = controller
        let result = try await store.scopedLectureTransaction(moduleID: lecture.moduleID, lectureID: lecture.id) { latest in
            var next = previous
            try next.receiveValidated(latest)
            try next.undoChecked(reviewOperationID: reviewOperationID)
            latest = next.lecture
            return next
        }
        controller = result.result; try controller.receiveValidated(result.lecture)
        lecture = result.lecture; canUndo = controller.canUndo
    }

    /// Return the latest local text even while a save or refresh is in flight.
    public func pendingCardEdit(cardID: UUID) -> (front: String, back: String, sourcePages: [Int])? {
        editingCards[cardID].map { ($0.content.front, $0.content.back, $0.content.sourcePages) }
    }

    /// Coalesce typing until a 500 ms pause. UI keeps its editor buffer and calls
    /// flushEdits on focus loss, window close and before starting any job.
    public func stageCardEdit(cardID: UUID, front: String, back: String, sourcePages: [Int]) {
        guard !isClosed else { lastError = "This lecture window is closed."; return }
        guard let card = lecture.cards.first(where: { $0.id == cardID && !$0.isSuperseded }) else { return }
        let content = CardContent(front: front, back: back, sourcePages: sourcePages)
        if var pending = editingCards[cardID] {
            guard content != pending.content else { return }
            pending.content = content
            editingCards[cardID] = pending
        } else {
            guard content != CardContent(card) else { return }
            editingCards[cardID] = PendingEdit(content: content, baseRevisionID: card.currentRevisionID,
                                               baseContent: CardContent(card))
        }
        editTask?.cancel()
        // Retain this session until the scheduled save finishes, even if a window drops its reference.
        editTask = Task { [self] in
            do {
                try await waitBeforeAutosave()
                try Task.checkCancellation()
                editTask = nil
                try await flushEdits()
            }
            catch is CancellationError { }
            catch { lastError = error.localizedDescription }
        }
    }
    public func flushEdits() async throws {
        editTask?.cancel(); editTask = nil
        // Snapshot after entering the mutation gate so overlapping flushes cannot replay old drafts.
        await acquire(); defer { release() }
        let edits = editingCards
        for (id, value) in edits where !reservedReviewCards.contains(id) {
            let previous = controller
            let result = try await store.scopedLectureTransaction(moduleID: lecture.moduleID, lectureID: lecture.id) { latest in
                guard let card = latest.cards.first(where: { $0.id == id && !$0.isSuperseded }) else {
                    throw LectureError.missingCard(id)
                }
                guard card.currentRevisionID == value.baseRevisionID, CardContent(card) == value.baseContent else {
                    throw LectureError.staleSnapshot
                }
                var next = previous
                try next.receiveValidated(latest)
                if CardContent(card) == value.content { return next }
                try next.dispatch(.commitEdit(cardID: id, front: value.content.front,
                                              back: value.content.back, sourcePages: value.content.sourcePages))
                latest = next.lecture
                return next
            }
            controller = result.result
            try controller.receiveValidated(result.lecture)
            if let saved = result.lecture.cards.first(where: { $0.id == id }), saved.currentRevisionID != value.baseRevisionID {
                localAutosaves[id] = LocalAutosave(previousRevisionID: value.baseRevisionID,
                                                  committedRevisionID: saved.currentRevisionID)
            }
            finishCardEdit(cardID: id, committed: value, in: result.lecture)
            lecture = result.lecture
            canUndo = controller.canUndo
            lastError = nil
        }
    }

    private func finishCardEdit(cardID: UUID, committed: PendingEdit, in latest: Lecture) {
        guard var pending = editingCards[cardID] else { return }
        if pending == committed {
            editingCards.removeValue(forKey: cardID)
        } else if let saved = latest.cards.first(where: { $0.id == cardID }) {
            // Newer typing stays staged, now based on our own committed revision.
            pending.baseRevisionID = saved.currentRevisionID
            pending.baseContent = CardContent(saved)
            editingCards[cardID] = pending
        }
    }

    public func discardPendingCardEdit(cardID: UUID) {
        guard !reservedReviewCards.contains(cardID) else { return }
        editingCards.removeValue(forKey: cardID)
        lastError = nil
    }

    /// Window/app close must await this method and keep the window open if saving fails.
    public func closeAndFlush() async throws {
        isClosed = true
        do { try await flushEdits() }
        catch { isClosed = false; throw error }
        eventTask?.cancel(); eventTask = nil
    }
    public func generate(backend: AIBackend = .claudeCLI, model: String = "opus", regenerateAll: Bool = false,
                         additionalInstructions: String = "", includeReplacementDrafts: Bool = false,
                         supportingSources: ChatSources = .init(),
                         supportingFiles: [GenerationSupportingFile] = [],
                         expectedPrimaryPages: [Int]? = nil, turn: GenerationTurn? = nil) async throws -> UUID {
        try await flushEdits()
        return try await runner.generate(moduleID: lecture.moduleID, lectureID: lecture.id, backend: backend, model: model,
                                         regenerateAll: regenerateAll, additionalInstructions: additionalInstructions,
                                         includeReplacementDrafts: includeReplacementDrafts, supportingSources: supportingSources,
                                         supportingFiles: supportingFiles, expectedPrimaryPages: expectedPrimaryPages, turn: turn)
    }
    public func revise(cardID: UUID, feedback: String, backend: AIBackend = .claudeCLI, model: String = "opus") async throws -> UUID {
        try await flushEdits()
        try await dispatch(.setFeedback(cardID: cardID, feedback))
        return try await runner.revise(moduleID: lecture.moduleID, lectureID: lecture.id, cardID: cardID, feedback: feedback, backend: backend, model: model)
    }
    public func ask(anchorPage: Int, context: ThreadContext = .neighbours(1), question: String, cardID: UUID? = nil,
                    backend: AIBackend = .claudeCLI, model: String = "opus",
                    flashcardContext: FlashcardContext? = nil) async throws -> UUID {
        try await flushEdits()
        return try await runner.ask(moduleID: lecture.moduleID, lectureID: lecture.id, anchorPage: anchorPage, context: context, question: question, cardID: cardID, backend: backend, model: model, flashcardContext: flashcardContext)
    }
    public func chat(anchorPage: Int, context: ThreadContext, question: String, cardID: UUID? = nil,
                     backend: AIBackend = .claudeCLI, model: String = "opus", flashcardContext: FlashcardContext = .none) async throws -> UUID {
        try await flushEdits()
        return try await runner.chat(moduleID: lecture.moduleID, lectureID: lecture.id, anchorPage: anchorPage,
            context: context, question: question, cardID: cardID, backend: backend, model: model, flashcardContext: flashcardContext)
    }
}
