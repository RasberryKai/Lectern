import Foundation
import LecternCore
import Observation

@Observable
final class StudySessionModel {
    enum Status { case studying, empty, done, limited }
    typealias Pane = CardSidebarTab

    struct EditDraft {
        var base: StudyCard
        var front: String
        var back: String
        var conflictingFront: String?
        var conflictingBack: String?

        var canSave: Bool {
            !front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !back.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        var hasConflict: Bool { conflictingFront != nil || conflictingBack != nil }

        mutating func rebase(on latest: Card) {
            if front == base.card.front {
                front = latest.front
                conflictingFront = nil
            } else if base.card.front != latest.front {
                conflictingFront = front == latest.front ? nil : latest.front
            }
            if back == base.card.back {
                back = latest.back
                conflictingBack = nil
            } else if base.card.back != latest.back {
                conflictingBack = back == latest.back ? nil : latest.back
            }
            base.card = latest
        }
    }

    private struct Attempt {
        let queueID = UUID()
        var entry: StudyCard
        var isRetry = false
        var isLiveDue = false
        var solvePresentationID: UUID?
    }

    private nonisolated struct CardKey: Hashable {
        let moduleID: UUID
        let lectureID: UUID
        let cardID: UUID

        init(_ entry: StudyCard) {
            moduleID = entry.moduleID
            lectureID = entry.lectureID
            cardID = entry.id
        }
    }

    private struct PendingGrade {
        let rating: StudyRating
        let answeredAt: Date
        let answeringTime: TimeInterval
        let retryAfterMiss: Bool
    }

    /// What `progress` counts: the card limit or the whole queue.
    private struct ProgressBasis {
        var isLimit = false
        /// Added to both numbers, so the done count stays when the basis changes.
        var offset = 0
        var shownCompleted = 0
    }

    private struct Undo {
        enum Action {
            case grade(id: UUID, rating: StudyRating, state: StudyMemoryState)
            case disable(updated: StudyCard)
            case skip(queuedID: UUID, wasRevealed: Bool)
        }
        let position: Int
        let progressBasis: ProgressBasis
        let action: Action
        var solveCase: SolveCase? = nil
        var solveResponse: StudySolveResponse? = nil
    }

    let app: AppModel
    let scope: StudyScope
    let options: StudySessionOptions
    /// The custom study settings this session started with. Later changes apply from the next session.
    let custom: StudyCustomOptions
    let includeFuture: Bool
    let extraNewPerModule: Int
    let scopeLabel: String
    private let plan: StudyPlan
    private let planDate: Date
    private let clock = ContinuousClock()
    private let startedAt: ContinuousClock.Instant
    private var cardStartedAt: ContinuousClock.Instant
    private var finishedAt: ContinuousClock.Instant?
    private var chatReviewStartedAt: ContinuousClock.Instant?
    private var pausedSeconds = 0.0
    private var queue: [Attempt]
    private var position = 0
    private let maxCardsBeforeRetry = 15
    private var undo: Undo?
    private var limitLifted = false
    private var progressBasis = ProgressBasis()
    private var gradedIDs: [CardKey: Int] = [:]
    private var attemptID = UUID()
    private var solvePresentationID = UUID()
    private var pendingGrade: PendingGrade?
    @ObservationIgnored private var needsChatRefresh = false

    private(set) var gradeCount = 0
    private(set) var missCount = 0
    private(set) var status: Status
    private(set) var isBusy = false
    private(set) var revealed = false
    private(set) var currentSolveCase: SolveCase?
    private(set) var currentSolveAnswers: [SolveAnswer]?
    private(set) var sourceIndex = 0
    private(set) var pane: Pane?
    private(set) var chatModel: LectureWindowModel?
    private var studyJobs = Set<UUID>()
    var hiddenChats: [BackgroundChats.Run] { app.backgroundChats.hidden(inStudy: studyJobs) }
    private(set) var chatError: String?
    private(set) var toast: String?
    private(set) var canSkipCurrent = false
    var error: String?
    var editDraft: EditDraft?

    init(app: AppModel, scope: StudyScope, options: StudySessionOptions, includeFuture: Bool,
         extraNewPerModule: Int, plan: StudyPlan, custom: StudyCustomOptions = StudyCustomOptions()) {
        self.app = app
        self.scope = scope
        self.options = options
        self.custom = custom
        self.includeFuture = includeFuture
        self.extraNewPerModule = extraNewPerModule
        self.plan = plan
        planDate = app.studyNow
        scopeLabel = Self.scopeLabel(for: scope, in: app)
        let now = ContinuousClock().now
        startedAt = now
        cardStartedAt = now
        queue = plan.cards.map { Attempt(entry: $0) }
        status = plan.cards.isEmpty ? .empty : .studying
        if status == .empty { finishedAt = now }
        progressBasis.isLimit = reachableLimit != nil
    }

    var current: StudyCard? { status == .studying && queue.indices.contains(position) ? queue[position].entry : nil }
    var turnID: UUID { attemptID }
    var isRetry: Bool { current != nil && queue[position].isRetry }
    var sourcePage: Int? {
        guard let pages = current?.card.sourcePages, pages.indices.contains(sourceIndex) else { return nil }
        return pages[sourceIndex]
    }
    var hasPendingGrade: Bool { pendingGrade != nil }
    var canSkip: Bool {
        current != nil && position + 1 < queue.count && !isBusy && editDraft == nil && !hasPendingGrade
    }
    var canSyncChatCards: Bool { !isBusy && !hasPendingGrade && editDraft == nil }
    var canUndo: Bool { undo != nil && !isBusy && editDraft == nil && !hasPendingGrade }
    var canUndoDisable: Bool {
        if case .disable? = undo?.action { return canUndo }
        return false
    }
    var canUndoSkip: Bool {
        if case .skip? = undo?.action { return canUndo }
        return false
    }
    var againCount: Int { queue.dropFirst(position).count(where: \.isRetry) }
    var distinctGradeCount: Int { gradedIDs.count }
    var queueProgress: (completed: Int, total: Int) {
        // Clearing a card finishes one piece of work for good. If it becomes due again, that is new
        // work, so only the total grows. A retry after a miss continues the piece it came from.
        var completed = 0
        var continued: Set<CardKey> = []
        for index in queue.indices.reversed() {
            let key = CardKey(queue[index].entry)
            if index < position, !continued.contains(key) { completed += 1 }
            if queue[index].isRetry { continued.insert(key) } else { continued.remove(key) }
        }
        let pending = Set(queue[position...].lazy.map { CardKey($0.entry) }).count
        return (completed, completed + pending)
    }

    /// Progress towards the card limit, or through the whole queue. Only Undo lowers the done count.
    var progress: (completed: Int, total: Int) {
        let counts = progressBasis.isLimit ? limitProgress : queueProgress
        return (counts.completed + progressBasis.offset, counts.total + progressBasis.offset)
    }

    private var limitProgress: (completed: Int, total: Int) {
        guard case .cards(let limit) = options.stop else { return queueProgress }
        return (min(distinctGradeCount, limit), limit)
    }

    /// The card limit while it applies and enough different cards are left to reach it.
    private var reachableLimit: Int? {
        guard case .cards(let limit) = options.stop, !limitLifted else { return nil }
        let reachable = Set(gradedIDs.keys).union(queue[position...].lazy.map { CardKey($0.entry) }).count
        return limit <= reachable ? limit : nil
    }

    /// Call after every change to the queue. The limit counts a missed card as done and the queue doesn't, so
    /// switching between them would take progress back. The done count stays and the retry adds to the total.
    private func updateProgressBasis() {
        let isLimit = reachableLimit != nil
        if isLimit != progressBasis.isLimit {
            progressBasis.isLimit = isLimit
            progressBasis.offset = 0
            let difference = progressBasis.shownCompleted - progress.completed
            // Keep going shows exactly the same count. Otherwise the change itself may have finished a card.
            progressBasis.offset = limitLifted ? difference : max(0, difference)
        }
        progressBasis.shownCompleted = progress.completed
    }

    private static func scopeLabel(for scope: StudyScope, in app: AppModel) -> String {
        switch scope {
        case .all: return "All modules"
        case .module(let id): return app.module(id)?.name ?? "Module"
        case .lectures(_, let ids): return Format.count(ids.count, "lecture")
        }
    }

    var backLabel: String {
        return app.selection == .overview ? "Overview" : "Flashcards"
    }
    var elapsedSeconds: Int { Int(activeSeconds.rounded()) }
    var unseenCount: Int { refreshedPlan.totalUnseen }
    var dueRemaining: Int { refreshedPlan.dueCount }
    var deferredSolveCount: Int { refreshedPlan.deferredSolveCount }
    /// Continuing from the end screen starts another session, so it uses the settings saved by then.
    var nextOptions: StudySessionOptions {
        var next = app.studyCatalog.configuration(moduleID: scope.moduleID).session
        next.cardTypes = options.cardTypes
        return next
    }
    var solveContinuationOptions: StudySessionOptions {
        var solveOptions = nextOptions
        solveOptions.cardTypes = .solve
        return solveOptions
    }
    var readySolveCount: Int {
        guard options.cardTypes != .flip else { return 0 }
        return app.studyCatalog.plan(scope: scope, options: solveContinuationOptions, includeFuture: includeFuture,
                                     extraNewPerModule: extraNewPerModule, now: app.studyNow).cards.count
    }
    var approvedCount: Int { status == .empty ? plan.approvedCount : refreshedPlan.approvedCount }
    var nextDue: Date? { refreshedPlan.nextDue ?? (status == .empty ? plan.nextDue : nil) }
    var canKeepGoing: Bool { position < queue.count }
    var continuationDueCount: Int {
        app.studyCatalog.plan(scope: scope, options: options, limitNewInSession: 0, now: app.studyNow).cards.count
    }

    var cramCount: Int {
        guard unseenCount > 0 else { return 0 }
        let extended = app.studyCatalog.plan(scope: scope, options: options, includeFuture: false,
                                             extraNewPerModule: nextCramAllowance, limitNewInSession: 20, now: Date())
        return extended.cards.count(where: { $0.memory == nil })
    }

    var nextCramAllowance: Int {
        let catalog = app.studyCatalog
        let overallExcess = catalog.preferences.overallNewLimit.map { max(0, catalog.introducedToday - $0) } ?? 0
        let moduleID = scope.moduleID
        let moduleExcess = catalog.decks.lazy.filter { moduleID == nil || $0.id == moduleID }
            .map { max(0, $0.introducedToday - catalog.configuration(moduleID: $0.id).newCardLimit) }.max() ?? 0
        return min(Int.max - 20, max(extraNewPerModule, overallExcess, moduleExcess)) + 20
    }

    var nextModule: (module: Module, count: Int)? {
        guard case .module(let currentID) = scope else { return nil }
        let others = app.studyCatalog.decks.map(\.module).filter { $0.id != currentID }
        for module in others {
            let options = app.studyCatalog.configuration(moduleID: module.id).session
            let plan = app.studyCatalog.plan(scope: .module(module.id), options: options, now: Date())
            if plan.startingCount > 0 { return (module, plan.startingCount) }
        }
        return nil
    }

    private var refreshedPlan: StudyPlan {
        app.studyCatalog.plan(scope: scope, options: options, includeFuture: includeFuture,
                              extraNewPerModule: extraNewPerModule, now: Date())
    }

    @discardableResult
    func admitDueCards(from catalog: StudyCatalog, at now: Date) -> Date? {
        guard status == .studying else { return nil }
        let duePlan = catalog.plan(scope: scope, options: options, limitNewInSession: 0, now: now)
        let queued = Set(queue[position...].map { CardKey($0.entry) })
        let completed = Dictionary(queue[..<position].map { (CardKey($0.entry), $0.entry) },
                                   uniquingKeysWith: { _, last in last })
        let due = duePlan.cards.compactMap { entry -> Attempt? in
            let key = CardKey(entry)
            guard let memory = entry.memory, memory.due > planDate, !queued.contains(key) else { return nil }
            if let previous = completed[key], previous.card.studyScheduleID == entry.card.studyScheduleID,
               let reviewed = previous.memory, memory.lastReview <= reviewed.lastReview { return nil }
            return Attempt(entry: entry, isLiveDue: true)
        }
        if !due.isEmpty {
            let upcoming = queue.dropFirst(position + 1)
            let insertion = upcoming.firstIndex { !$0.isLiveDue } ?? queue.endIndex
            queue.insert(contentsOf: due, at: insertion)
            updateProgressBasis()
        }
        return duePlan.nextDue
    }

    func reveal() {
        guard let current, current.card.solve == nil, !isBusy, editDraft == nil, !revealed else { return }
        revealed = true
        toast = nil
    }

    func prepareCurrentSolveCase() async {
        guard let entry = current, entry.card.solve != nil, currentSolveCase == nil, !isBusy else { return }
        let turn = turnID
        var deferred = false
        await perform {
            do {
                let exercise = try await app.store.presentSolveCase(entry, presentationID: solvePresentationID)
                guard turnID == turn else { return }
                if let exercise {
                    currentSolveCase = exercise
                    cardStartedAt = clock.now
                } else {
                    deferred = true
                    toast = "No unseen cases are ready. This card keeps its schedule."
                    advance()
                }
                var refill = entry
                if let exercise { refill.seenSolveCaseIDs.insert(exercise.id) }
                app.prepareSolveCases(for: refill, checkLatest: exercise == nil)
            } catch {
                canSkipCurrent = true
                throw error
            }
        }
        if deferred { await app.refreshStudy() }
    }

    func checkSolve(answers: [SolveAnswer]) {
        guard !isBusy, !revealed, let content = currentSolveCase?.content,
              !SolveChecker.check(content, answers: answers).hasInvalidInput else { return }
        currentSolveAnswers = answers
        revealed = true
        toast = nil
        updateAskContext()
    }

    func retireSolveCase() async {
        guard let entry = current, let exercise = currentSolveCase, revealed, !hasPendingGrade else { return }
        await perform {
            try await flushChatDraft(beforeCardChange: true)
            let updated = try await app.store.retireSolveCase(entry, caseID: exercise.id)
            var refill = entry
            refill.card = updated
            app.prepareSolveCases(for: refill, checkLatest: true)
            advance()
            toast = "Case removed. This card keeps its schedule."
            app.scheduleReload()
        }
    }

    func showSlide(cycle: Bool = false) {
        guard current != nil, editDraft == nil else { return }
        if cycle, pane == .slide, revealed, let count = current?.card.sourcePages.count, count > 0 {
            sourceIndex = (sourceIndex + 1) % count
        }
        pane = .slide
    }

    func previousSource() {
        guard revealed, let count = current?.card.sourcePages.count, count > 0 else { return }
        sourceIndex = (sourceIndex + count - 1) % count
    }

    func showAsk() {
        guard canShowAsk, editDraft == nil, !isBusy, !hasPendingGrade else { return }
        pane = .ask
    }

    var canShowAsk: Bool {
        guard let current else { return false }
        return current.card.solve == nil || revealed || chatModel != nil
    }

    func showVariations() {
        guard current?.card.solve != nil, editDraft == nil else { return }
        pane = .variations
    }

    func closePane() { pane = nil }

    func loadAsk(for entry: StudyCard) async {
        guard !Task.isCancelled, pane == .ask, current.map(CardKey.init) == CardKey(entry),
              entry.card.solve == nil || revealed else { return }
        if chatModel != nil {
            updateAskContext()
            return
        }
        chatError = nil
        let ref = lectureRef(for: entry)
        let turn = turnID
        do {
            let lecture = try await app.store.loadLecture(moduleID: ref.moduleID, lectureID: ref.lectureID)
            guard !Task.isCancelled, pane == .ask, turnID == turn, chatModel == nil else { return }
            installChat(lecture, ref: ref)
        } catch {
            guard !Task.isCancelled, pane == .ask, turnID == turn else { return }
            chatError = error.localizedDescription
        }
    }

    private func installChat(_ lecture: Lecture, ref: LectureRef) {
        let session = LectureSession(lecture: lecture, store: app.store, runner: app.runner)
        session.startObserving()
        chatModel = LectureWindowModel(ref: ref, session: session, app: app, isStudyChat: true)
        chatModel?.chatContext.followsScreen = false
        chatModel?.studyCardsChanged = { [weak self] owner in self?.updateChatCards(owner) }
        chatModel?.currentStudyFocus = { [weak self] in self?.askFocus }
        updateAskContext()
        chatModel?.studyChatStarted = { [weak self] id in self?.studyJobs.insert(id) }
    }

    // Returning from Prepare may have dropped the pane. Reattach to the original
    // lecture and chat without changing the card or creating a second request.
    func openBackgroundChat(_ run: BackgroundChats.Run) async {
        guard current != nil, editDraft == nil, !hasPendingGrade, app.activeLecture == nil,
              hiddenChats.contains(where: { $0.id == run.id }) else { return }
        let turn = turnID
        await perform {
            if chatModel?.ref != run.owner {
                try await flushChatDraft()
                let lecture = try await app.store.loadLecture(moduleID: run.owner.moduleID, lectureID: run.owner.lectureID)
                guard !Task.isCancelled, turnID == turn, app.activeLecture == nil,
                      lecture.jobs.contains(where: { $0.id == run.id && $0.state == .running }) else { return }
                installChat(lecture, ref: run.owner)
            }
            guard let chatModel else { return }
            await chatModel.openBackgroundChat(run)
            if turnID == turn, chatModel.displayedChat.id == run.chat.id { pane = .ask }
        }
    }

    func lectureRef(for entry: StudyCard) -> LectureRef {
        LectureRef(moduleID: entry.moduleID, lectureID: entry.lectureID)
    }

    private func updateAskContext() {
        guard let chatModel else { return }
        chatModel.studySolveContext = nil
        guard let entry = current else { return }
        guard chatModel.ref == lectureRef(for: entry) else {
            // A local card pin cannot represent another lecture. Carry the default
            // automatic focus across the boundary without replacing a manual scope.
            if !chatModel.chatContext.followsScreen, let id = chatModel.studyAutomaticCardID,
               chatModel.chatContext.pins == [.card(id)] {
                chatModel.chatContext = ChatContext(followsScreen: true)
            }
            return
        }
        guard entry.card.solve == nil || revealed else { return }
        if chatModel.studyAutomaticCardID != entry.id {
            let previousCard = chatModel.studyAutomaticCardID.map(ContextRef.card)
            chatModel.showReviewCard(entry.id)
            chatModel.chatContext.pins.removeAll { $0 == previousCard }
            if !chatModel.chatContext.followsScreen && !chatModel.chatContext.pins.contains(.allCards) {
                chatModel.chatContext.pin(.card(entry.id))
            }
            chatModel.studyAutomaticCardID = entry.id
        }
        chatModel.sourceIndex = sourceIndex
        chatModel.studySolveContext = solveAskContext
    }

    func refreshCurrentCard() async {
        guard let entry = current, !isBusy else { return }
        let turn = turnID
        do {
            let lecture = try await app.store.loadLecture(moduleID: entry.moduleID, lectureID: entry.lectureID)
            guard !Task.isCancelled, turnID == turn else { return }
            updateChatCards(lecture)
        } catch {
            guard !Task.isCancelled, turnID == turn else { return }
            self.error = error.localizedDescription
            canSkipCurrent = !hasPendingGrade
        }
    }

    func updateChatCards(_ lecture: Lecture) {
        guard let entry = current else { return }
        let cards = Dictionary(uniqueKeysWithValues: lecture.cards.map { ($0.id, $0) })
        for index in queue.indices where index != position {
            let queued = queue[index].entry
            guard queued.moduleID == lecture.moduleID, queued.lectureID == lecture.id,
                  let updated = cards[queued.id], updated.verdict == .good, !updated.isSuperseded,
                  updated.studyScheduleID == queued.card.studyScheduleID, updated != queued.card else { continue }
            queue[index].entry.card = updated
        }
        guard lecture.moduleID == entry.moduleID, lecture.id == entry.lectureID else { return }
        guard canSyncChatCards else { needsChatRefresh = true; return }
        guard let updated = cards[entry.id],
              updated.verdict == .good, !updated.isSuperseded, !lecture.isArchived else {
            undo = nil
            toast = "This card has changed in Review. Its study schedule is saved."
            advance()
            Task { await app.refreshStudy() }
            return
        }
        guard updated != entry.card else { return }
        if updated.studyScheduleID != entry.card.studyScheduleID {
            let key = CardKey(entry)
            let remaining = queue.dropFirst(position + 1).filter { CardKey($0.entry) != key }
            queue.replaceSubrange((position + 1)..<queue.endIndex, with: remaining)
            undo = nil
            toast = "This card’s study schedule changed. It will be queued in a future session."
            advance()
            Task { await app.refreshStudy() }
            return
        }
        queue[position].entry.card = updated
        if let exercise = currentSolveCase {
            let revised = updated.solve?.activeCases.first { $0.id == exercise.id }
            // A checked attempt can still be rated if an edit retired the version it used.
            let canFinishCheckedCase = revealed && updated.solve?.cases.contains {
                $0.retired && $0.id == exercise.id && $0.content == exercise.content
            } == true
            if revised != exercise && !canFinishCheckedCase { refreshPresentedCase(revised) }
        }
        if !updated.sourcePages.indices.contains(sourceIndex) { sourceIndex = 0 }
    }

    func syncDeferredChatCards() async {
        guard needsChatRefresh, canSyncChatCards else { return }
        needsChatRefresh = false
        await refreshCurrentCard()
    }

    private func refreshPresentedCase(_ exercise: SolveCase?) {
        currentSolveCase = exercise
        attemptID = UUID()
        if let exercise {
            if let answers = currentSolveAnswers, SolveChecker.check(exercise.content, answers: answers).hasInvalidInput {
                currentSolveAnswers = nil
                revealed = false
            }
        } else {
            solvePresentationID = UUID()
            currentSolveAnswers = nil
            revealed = false
        }
        updateAskContext()
    }

    func intervalLabel(_ rating: StudyRating) -> String {
        guard let entry = current else { return "" }
        let configuration = app.studyCatalog.configuration(moduleID: entry.moduleID)
        if rating == .again, configuration.retryAfterMiss {
            let cardsBeforeRetry = retryIndex - position - 1
            return cardsBeforeRetry == 0 ? "next" : "after \(Format.count(cardsBeforeRetry, "card"))"
        }
        let now = max(Date(), entry.memory?.lastReview ?? .distantPast)
        guard let state = try? StudyScheduler.review(entry.memory, rating: rating, at: now,
                                                      configuration: configuration, cardID: entry.id,
                                                      isSolve: entry.card.solve != nil) else { return "" }
        let delay = max(60, Int(state.due.timeIntervalSince(now).rounded()))
        if delay < 86_400 { return "in \(Format.count(delay / 60, "min", "min"))" }
        return "in \(Format.count(delay / 86_400, "day"))"
    }

    private var solveResponse: StudySolveResponse? {
        guard let exercise = currentSolveCase, let answers = currentSolveAnswers else { return nil }
        return StudySolveResponse(presentationID: solvePresentationID, caseID: exercise.id, answers: answers)
    }

    func grade(_ rating: StudyRating) async {
        guard let entry = current, revealed, editDraft == nil, !isBusy,
              pendingGrade == nil || pendingGrade?.rating == rating else { return }
        let solveCase = currentSolveCase
        let response = solveResponse
        guard entry.card.solve == nil || response != nil else { return }
        let eventID = attemptID
        let configuration = app.studyCatalog.configuration(moduleID: entry.moduleID)
        let request = pendingGrade ?? PendingGrade(rating: rating, answeredAt: Date(),
                                                  answeringTime: seconds(from: cardStartedAt, to: clock.now),
                                                  retryAfterMiss: configuration.retryAfterMiss)
        await perform {
            try await flushChatDraft(beforeCardChange: true)
            pendingGrade = request
            let state: StudyMemoryState
            do {
                state = try await app.store.gradeStudyCard(entry, rating: rating, eventID: eventID, now: request.answeredAt,
                                                           answeringTime: request.answeringTime, permitEarly: isRetry || includeFuture,
                                                           extraNewPerModule: extraNewPerModule, solveResponse: response)
            } catch {
                // A complete event can reach the journal before a sync error. Retry that event ID
                // with the same rating and time instead of turning it into a second grade.
                if error is LibraryError || error is StudyScheduleError {
                    pendingGrade = nil
                    canSkipCurrent = true
                }
                throw error
            }
            pendingGrade = nil
            if rating == .again && request.retryAfterMiss {
                var next = entry
                next.memory = state
                let retry = Attempt(entry: next, isRetry: true)
                queue.insert(retry, at: retryIndex)
            }
            undo = Undo(position: position, progressBasis: progressBasis, action: .grade(id: eventID, rating: rating, state: state),
                        solveCase: solveCase, solveResponse: response)
            gradeCount += 1
            gradedIDs[CardKey(entry), default: 0] += 1
            if rating == .again { missCount += 1 }
            toast = nil
            app.studyGradeSaved(due: state.due)
            // Give reviews that became due on the final card a chance to join before finishing.
            if position + 1 == queue.count { await app.refreshStudy() }
            advance()
            if status == .limited { await app.refreshStudy() }
        }
    }

    func retrySavingGrade() async {
        guard let pendingGrade else { return }
        await grade(pendingGrade.rating)
    }

    func disable() async {
        guard let entry = current, editDraft == nil, !hasPendingGrade else { return }
        await perform {
            try await flushChatDraft(beforeCardChange: true)
            let updated = try await app.store.setStudyCardDisabled(entry, disabled: true)
            var disabledEntry = entry
            disabledEntry.card = updated
            undo = Undo(position: position, progressBasis: progressBasis, action: .disable(updated: disabledEntry))
            toast = nil
            advance()
            app.scheduleReload()
        }
        await app.refreshStudy()
    }

    func undoLast() async {
        guard canUndo, let undo else { return }
        await perform {
            try await flushChatDraft(beforeCardChange: true)
            var revealFlip = true
            switch undo.action {
            case .grade(let eventID, let rating, let state):
                let original = queue[undo.position].entry
                try await app.store.undoStudyGrade(moduleID: original.moduleID, eventID: eventID)
                let key = CardKey(original)
                if let index = queue.dropFirst(undo.position + 1).firstIndex(where: {
                    CardKey($0.entry) == key && $0.entry.memory == state
                }) {
                    queue.remove(at: index)
                }
                gradeCount -= 1
                if rating == .again { missCount -= 1 }
                if let count = gradedIDs[key], count > 1 { gradedIDs[key] = count - 1 }
                else { gradedIDs.removeValue(forKey: key) }
            case .disable(let updated):
                queue[undo.position].entry.card = try await app.store.setStudyCardDisabled(updated, disabled: false)
                app.scheduleReload()
            case .skip(let queuedID, let wasRevealed):
                guard let index = queue.firstIndex(where: { $0.queueID == queuedID }) else { return }
                let skipped = queue.remove(at: index)
                queue.insert(skipped, at: undo.position)
                revealFlip = wasRevealed
            }
            position = undo.position
            progressBasis = undo.progressBasis
            updateProgressBasis()
            self.undo = nil
            status = .studying
            resetCard()
            if let previousCase = undo.solveCase, let response = undo.solveResponse {
                currentSolveCase = previousCase
                currentSolveAnswers = response.answers
                solvePresentationID = response.presentationID
                revealed = true
            } else {
                revealed = revealFlip && queue[position].entry.card.solve == nil
            }
            toast = nil
            updateAskContext()
            resumeClock()
        }
        if case .skip = undo.action { return }
        await app.refreshStudy()
    }

    func beginEdit() {
        guard !isBusy, editDraft == nil, !hasPendingGrade, let entry = current, entry.card.solve == nil else { return }
        editDraft = EditDraft(base: entry, front: entry.card.front, back: entry.card.back)
    }

    func saveEdit() async {
        guard let editDraft, editDraft.canSave, current.map(CardKey.init) == CardKey(editDraft.base) else { return }
        await perform {
            let updated: Card
            do {
                updated = try await app.store.editStudyCard(editDraft.base, front: editDraft.front, back: editDraft.back)
            } catch LibraryError.studyEditConflict(let latest) {
                self.editDraft?.rebase(on: latest)
                needsChatRefresh = true
                return
            }
            let key = CardKey(editDraft.base)
            for index in queue.indices where CardKey(queue[index].entry) == key {
                queue[index].entry.card = updated
            }
            self.editDraft = nil
            if let chatModel, chatModel.ref == lectureRef(for: editDraft.base) {
                await chatModel.reloadAfterExternalChange()
            }
            app.scheduleReload()
        }
    }

    func openPrepare(page: Int, source: LectureRef? = nil) async {
        guard let entry = current, (source != nil || revealed), editDraft == nil, !hasPendingGrade else { return }
        await perform {
            try await flushChatDraft()
            chatModel = nil
            if pane == .ask { pane = .slide }
            app.openStudySource(source ?? lectureRef(for: entry), page: page)
        }
    }

    func openChatCard(_ id: UUID, from model: LectureWindowModel) async {
        guard chatModel === model, pane == .ask, app.activeLecture == nil,
              editDraft == nil, !hasPendingGrade else { return }
        await perform {
            try await flushChatDraft()
            await app.openLectureSource(model.ref, page: nil, cardID: id)
            if app.activeLecture == model.ref { chatReviewStartedAt = clock.now }
        }
    }

    func resumeAfterChatReview() async {
        guard let started = chatReviewStartedAt else { return }
        // Review can update the same chat and its draft while the Study pane is out of view.
        if let model = chatModel {
            do {
                try await model.session.refresh()
                model.chatDraft = model.lecture.currentChat.draft
                model.chatDraftAttachments = model.lecture.currentChat.draftAttachments
            } catch {
                chatModel = nil // Let the Study pane reload from disk instead of keeping a stale draft.
            }
        }
        let now = clock.now
        pausedSeconds += seconds(from: started, to: now)
        cardStartedAt = cardStartedAt.advanced(by: started.duration(to: now))
        chatReviewStartedAt = nil
    }

    func keepGoing() {
        guard !isBusy, canKeepGoing else { return }
        limitLifted = true
        toast = nil
        status = .studying
        resumeClock()
        resetCard()
        if let due = admitDueCards(from: app.studyCatalog, at: app.studyNow) { app.watchStudyDue(due) }
        updateProgressBasis()
    }

    func back() async {
        await perform {
            try await flushChatDraft()
            app.endStudy()
        }
    }

    func prepareForWindowClose() async -> Bool {
        guard !isBusy else { return false }
        guard editDraft == nil else {
            error = "Save or cancel your edit before closing Study."
            return false
        }
        do {
            try await flushChatDraft()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func skipUnavailableCard() async {
        guard canSkipCurrent, current != nil, editDraft == nil, !hasPendingGrade else { return }
        await perform {
            try await flushChatDraft(beforeCardChange: true)
            // No grade was applied. Keep the durable due date and back out only of this attempt.
            undo = nil
            toast = nil
            advance()
        }
        await app.refreshStudy()
    }

    func skip() async {
        guard canSkip else { return }
        await perform {
            try await flushChatDraft(beforeCardChange: true)
            let destination = retryIndex - 1
            var attempt = queue.remove(at: position)
            if currentSolveCase != nil { attempt.solvePresentationID = solvePresentationID }
            queue.insert(attempt, at: destination)
            undo = Undo(position: position, progressBasis: progressBasis, action: .skip(queuedID: attempt.queueID, wasRevealed: revealed),
                        solveCase: currentSolveCase, solveResponse: solveResponse)
            toast = nil
            transition()
        }
    }

    private var retryIndex: Int { min(queue.count, position + 1 + maxCardsBeforeRetry) }

    private func advance() {
        position += 1
        transition()
    }

    private func transition() {
        updateProgressBasis()
        resetCard()
        if !queue.indices.contains(position) {
            finish(.done)
        } else if !limitLifted, reachedLimit {
            finish(.limited)
        }
    }

    private var reachedLimit: Bool {
        switch options.stop {
        case .complete: false
        case .cards(let count): distinctGradeCount >= count
        case .minutes(let minutes): activeSeconds >= Double(minutes) * 60
        }
    }

    private var activeSeconds: Double {
        max(0, seconds(from: startedAt, to: finishedAt ?? chatReviewStartedAt ?? clock.now) - pausedSeconds)
    }

    private func resumeClock() {
        if let finishedAt { pausedSeconds += seconds(from: finishedAt, to: clock.now) }
        finishedAt = nil
    }

    private func resetCard() {
        cardStartedAt = clock.now
        attemptID = UUID()
        solvePresentationID = current == nil ? UUID() : queue[position].solvePresentationID ?? UUID()
        currentSolveCase = nil
        currentSolveAnswers = nil
        revealed = false
        sourceIndex = 0
        editDraft = nil
        updateAskContext()
    }

    private func finish(_ status: Status) {
        self.status = status
        finishedAt = clock.now
        pane = nil
        chatModel = nil
    }

    private var askFocus: StudyChatFocus? {
        guard let current, current.card.solve == nil || revealed else { return nil }
        return StudyChatFocus(entry: current, page: sourcePage, checkedExerciseContext: solveAskContext)
    }

    private var solveAskContext: String? {
        guard revealed else { return nil }
        guard let exercise = currentSolveCase, let answers = currentSolveAnswers else { return nil }
        let answerData = try? JSONEncoder().encode(answers)
        let submission = answerData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return """
        The learner is asking about this specific checked solve-card case.
        Case ID: \(exercise.id.uuidString)
        Exercise:
        \(exercise.content.staticQuestion)
        Answer key and explanation:
        \(exercise.content.staticAnswer)
        Submitted answers in field order: \(submission)
        """
    }

    private func perform(_ body: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        error = nil
        canSkipCurrent = false
        do {
            try await body()
            isBusy = false
        } catch {
            let message = error.localizedDescription
            self.error = message
            isBusy = false
            if case LibraryError.studyCardChanged = error {
                let previous = current?.card
                await refreshCurrentCard()
                if current?.card != previous, self.error == message {
                    self.error = nil
                    canSkipCurrent = false
                    if current?.card.solve != nil, currentSolveCase == nil { attemptID = UUID() }
                }
            }
        }
    }

    private func flushChatDraft(beforeCardChange: Bool = false) async throws {
        // The submitted draft belongs to the preparation already in progress.
        if beforeCardChange, chatModel?.isStartingChat == true { return }
        try await chatModel?.flushChatDraft()
    }

    private func seconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let value = start.duration(to: end).components
        return Double(value.seconds) + Double(value.attoseconds) / 1e18
    }
}
