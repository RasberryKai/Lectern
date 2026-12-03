import Foundation

public enum LectureProgressStatus: String, Codable, CaseIterable, Equatable, Sendable {
    case notImported, preparing, toReview, toExport, done

    /// Export is a separate action after card making has been completed.
    public var cardMakingStatus: Self { self == .toExport ? .done : self }
}

public enum PreparationReason: Equatable, Sendable {
    case selectSlides
    /// Source pages are one based, matching Lecture.coverage(page:).
    case generateMissingCoverage(pages: [Int])
    case generateMoreCards
    case waitingForJobs(jobIDs: [UUID])
    case addCards
}

public struct LectureProgress: Equatable, Identifiable, Sendable {
    public let lectureID: UUID
    public let name: String
    public let automaticStatus: LectureProgressStatus
    public let statusOverride: LectureProgressStatus?
    public var status: LectureProgressStatus { statusOverride ?? automaticStatus }
    public let cardMakingCompletedAt: Date?
    public let reviewCardCount: Int
    public let proposalCount: Int
    public let readyExportCount: Int
    public let changedExportCount: Int
    public let selectedPageCount: Int
    public let coveredSelectedPageCount: Int
    public let preparationReasons: [PreparationReason]
    public var id: UUID { lectureID }
}

public struct LectureSlot: Equatable, Identifiable, Sendable {
    public struct ID: Equatable, Hashable, Sendable {
        public let moduleID: UUID
        /// One based; importing a lecture fills a slot without changing its identity.
        public let index: Int
        public init(moduleID: UUID, index: Int) { self.moduleID = moduleID; self.index = index }
    }
    public let id: ID
    public let lectureID: UUID?
    public let status: LectureProgressStatus
    public let statusOverride: LectureProgressStatus?

    public init(id: ID, lectureID: UUID?, status: LectureProgressStatus, statusOverride: LectureProgressStatus?) {
        self.id = id; self.lectureID = lectureID; self.status = status; self.statusOverride = statusOverride
    }
}

public enum NextUpAction: Equatable, Sendable {
    case review(lectureID: UUID, cardCount: Int)
    case export(moduleID: UUID, lectureIDs: [UUID], cardCount: Int, changedCardCount: Int)
    case prepare(lectureID: UUID, reasons: [PreparationReason])
    case importLecture(moduleID: UUID, slotID: LectureSlot.ID)
}

/// Calendar states deliberately carry no formatted date, rounded week, or navigation text.
public enum ModulePace: Equatable, Sendable {
    case noExam
    case future(daysRemaining: Int, lecturesPerWeek: Double)
    case dueToday
    case overdue(daysOverdue: Int)
    case complete
}

public struct ProgressTotals: Equatable, Sendable {
    public var doneLectureCount = 0
    public var plannedLectureCount = 0
    public var reviewCardCount = 0
    public var reviewLectureCount = 0
    public var proposalCount = 0
    public var readyExportCount = 0
    public var changedExportCount = 0
    public var notImportedCount = 0
    public var remainingLectureCount: Int { plannedLectureCount - doneLectureCount }
}

public struct ModuleProgress: Equatable, Identifiable, Sendable {
    public let module: Module
    public let lectures: [LectureProgress]
    public let slots: [LectureSlot]
    public let statusCounts: [LectureProgressStatus: Int]
    public let totals: ProgressTotals
    public let nextUp: [NextUpAction]
    public let pace: ModulePace
    /// Completed imported lectures and manually completed empty slots, using the same slot semantics as the Overview.
    public var cardMakingDoneCount: Int { slots.count { $0.status.cardMakingStatus == .done } }
    public var id: UUID { module.id }
}

public struct DashboardSnapshot: Equatable, Sendable {
    public let modules: [ModuleProgress]
    public let archivedModules: [Module]
    public let totals: ProgressTotals
    public var archivedModuleCount: Int { archivedModules.count }
}

extension Lecture {
    /// A successful job prepares its entire scope, including slides that yielded no cards.
    var successfullyGeneratedPages: Set<Int> {
        jobs.reduce(into: []) { pages, job in
            if job.kind == .generate && job.state == .succeeded { pages.formUnion(job.pages) }
        }
    }
}

public enum DashboardBuilder {
    /// The store validates identities before taking the atomic snapshot supplied here.
    /// No files, wall clock, mutable global state, or AI calls are consulted.
    public static func build(modules: [Module], lectures: [Lecture], now: Date, timeZone: TimeZone) -> DashboardSnapshot {
        let byModule = lectures.reduce(into: [UUID: [UUID: Lecture]]()) { result, lecture in
            result[lecture.moduleID, default: [:]][lecture.id] = lecture
        }
        let progress = byModule.mapValues { lectures in
            lectures.values.filter { !$0.isArchived }.map(lectureProgress)
        }
        return build(modules: modules, activeProgressByModule: progress, now: now, timeZone: timeZone)
    }

    static func build(modules: [Module], activeProgressByModule: [UUID: [LectureProgress]],
                      now: Date, timeZone: TimeZone) -> DashboardSnapshot {
        let active = modules.filter { !$0.isArchived }.map { module in
            let byID = Dictionary(uniqueKeysWithValues: (activeProgressByModule[module.id] ?? []).map { ($0.id, $0) })
            let progress = module.lectureIDs.compactMap { byID[$0] }
            return moduleProgress(module, progress: progress, now: now, timeZone: timeZone)
        }
        let totals = active.reduce(into: ProgressTotals()) { sum, module in
            sum.doneLectureCount += module.totals.doneLectureCount
            sum.plannedLectureCount += module.totals.plannedLectureCount
            sum.reviewCardCount += module.totals.reviewCardCount
            sum.reviewLectureCount += module.totals.reviewLectureCount
            sum.proposalCount += module.totals.proposalCount
            sum.readyExportCount += module.totals.readyExportCount
            sum.changedExportCount += module.totals.changedExportCount
            sum.notImportedCount += module.totals.notImportedCount
        }
        return DashboardSnapshot(modules: active, archivedModules: modules.filter(\.isArchived), totals: totals)
    }

    static func lectureProgress(_ lecture: Lecture) -> LectureProgress {
        let scope = lecture.selectedReviewCardScope
        let cards = lecture.cards(in: scope)
        let cardIDs = Set(cards.map(\.id))
        let review = cards.count(where: lecture.needsReview)
        let proposals = cards.count { $0.proposal != nil }
        var ready = 0, changed = 0, hasExportableCardInScope = false
        // Export actions still operate on the entire lecture.
        for card in lecture.cards where !card.isSuperseded && card.verdict == .good
            && (card.solve == nil || card.verifiedSolveExample != nil) && card.currentRevisionID != nil
            && (card.exported == nil || card.changedSinceExport) && lecture.issues(for: card).isEmpty {
            ready += 1
            if card.exported != nil { changed += 1 }
            if cardIDs.contains(card.id) { hasExportableCardInScope = true }
        }
        let selected = lecture.slides.filter(\.isSelected).map { $0.pageIndex + 1 }
        let meetsReviewMinimum = Double(cards.count) >= 0.3 * Double(selected.count)
        let finishedReviewBelowMinimum = !meetsReviewMinimum && !cards.isEmpty && review == 0
        let covered = Set(cards.lazy.filter { $0.verdict != .bad }.flatMap(\.sourcePages))
        let uncovered = selected.filter { !covered.contains($0) }
        let generated = lecture.successfullyGeneratedPages
        let needingGeneration = uncovered.filter { !generated.contains($0) }
        var reasons: [PreparationReason] = []
        // A selected set can be reviewed independently of the lecture's preparation.
        if scope == .all {
            if lecture.pageCount > 0 {
                if selected.isEmpty { reasons.append(.selectSlides) }
                if !needingGeneration.isEmpty && !finishedReviewBelowMinimum {
                    let running = lecture.jobs.filter { $0.kind == .generate && $0.state == .running }.map(\.id)
                    if !running.isEmpty { reasons.append(.waitingForJobs(jobIDs: running)) }
                    reasons.append(.generateMissingCoverage(pages: needingGeneration))
                }
            } else if cards.isEmpty {
                reasons.append(.addCards)
            }
            if review > 0 && !meetsReviewMinimum && reasons.isEmpty {
                reasons.append(.generateMoreCards)
            }
        }
        let status: LectureProgressStatus
        if review > 0 && (scope != .all || meetsReviewMinimum) {
            status = .toReview
        } else if !reasons.isEmpty {
            status = .preparing
        } else {
            status = hasExportableCardInScope ? .toExport : .done
        }
        return LectureProgress(lectureID: lecture.id, name: lecture.name, automaticStatus: status,
                               statusOverride: lecture.progressOverride, cardMakingCompletedAt: lecture.cardMakingCompletedAt,
                               reviewCardCount: review,
                               proposalCount: proposals, readyExportCount: ready, changedExportCount: changed,
                               selectedPageCount: selected.count, coveredSelectedPageCount: selected.count - uncovered.count,
                               preparationReasons: reasons)
    }

    private static func moduleProgress(_ module: Module, progress: [LectureProgress], now: Date, timeZone: TimeZone) -> ModuleProgress {
        let positions = module.resolvedLectureSlots(for: progress.map(\.lectureID))
        let bySlot = Dictionary(uniqueKeysWithValues: progress.map { (positions[$0.lectureID]!, $0) })
        // Persisted plans are validated by the store. Keep standalone invalid inputs from
        // allocating unbounded empty slots, while never dropping an imported lecture.
        let planned = max(min(module.plannedLectureCount, Module.maximumPlannedLectureCount), positions.values.max() ?? 0)
        let slots = (0..<planned).map { index in
            LectureSlot(id: .init(moduleID: module.id, index: index + 1),
                        lectureID: bySlot[index + 1]?.lectureID,
                        status: bySlot[index + 1]?.status ?? module.slotStatusOverrides[index + 1] ?? .notImported,
                        statusOverride: bySlot[index + 1]?.statusOverride ?? module.slotStatusOverrides[index + 1])
        }
        var counts = Dictionary(uniqueKeysWithValues: LectureProgressStatus.allCases.map { ($0, 0) })
        for slot in slots { counts[slot.status, default: 0] += 1 }
        var totals = ProgressTotals()
        totals.plannedLectureCount = planned
        totals.doneLectureCount = counts[.done, default: 0]
        totals.notImportedCount = counts[.notImported, default: 0]
        for lecture in progress {
            totals.reviewCardCount += lecture.reviewCardCount
            if lecture.reviewCardCount > 0 { totals.reviewLectureCount += 1 }
            totals.proposalCount += lecture.proposalCount
            totals.readyExportCount += lecture.readyExportCount
            totals.changedExportCount += lecture.changedExportCount
        }
        let pending = progress.filter { $0.statusOverride != .done }
        var actions: [NextUpAction] = []
        if let first = pending.first(where: { $0.automaticStatus == .toReview }) {
            actions.append(.review(lectureID: first.lectureID, cardCount: first.reviewCardCount))
        }
        let exportable = progress.filter { $0.readyExportCount > 0 }
        if !exportable.isEmpty {
            actions.append(.export(moduleID: module.id, lectureIDs: exportable.map(\.lectureID),
                                   cardCount: totals.readyExportCount, changedCardCount: totals.changedExportCount))
        }
        if let first = pending.first(where: { $0.automaticStatus == .preparing }) {
            actions.append(.prepare(lectureID: first.lectureID, reasons: first.preparationReasons))
        }
        if let first = slots.first(where: { $0.lectureID == nil && $0.status != .done }) {
            actions.append(.importLecture(moduleID: module.id, slotID: first.id))
        }
        return ModuleProgress(module: module, lectures: progress, slots: slots, statusCounts: counts, totals: totals,
                              nextUp: Array(actions.prefix(3)), pace: pace(module, remaining: totals.remainingLectureCount, now: now, timeZone: timeZone))
    }

    private static func pace(_ module: Module, remaining: Int, now: Date, timeZone: TimeZone) -> ModulePace {
        guard remaining > 0 else { return .complete }
        guard let exam = module.examDate else { return .noExam }
        let days = exam.daysRemaining(from: now, timeZone: timeZone)
        if days > 0 { return .future(daysRemaining: days, lecturesPerWeek: Double(remaining) * 7 / Double(days)) }
        return days == 0 ? .dueToday : .overdue(daysOverdue: -days)
    }
}
