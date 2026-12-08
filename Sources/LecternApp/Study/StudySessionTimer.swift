import Foundation
import LecternCore
import Observation

@Observable
final class StudySessionTimer {
    enum Completion: Equatable { case grade, disable, skip }

    struct Snapshot {
        let plan: StudyTimerPlan
        let settings: StudyTimerSettings
        let isEnabled: Bool
        let isManuallyPaused: Bool
        let isPopoverPresented: Bool
        let isPaused: Bool
        let isSolve: Bool
        let isFuseVisible: Bool
        let totalSeconds: Int
        let bufferSeconds: Int
        let elapsedSeconds: Double
        let remainingSeconds: Double
        let paceSeconds: Double
        let paceBandSeconds: Double
        let currentFuseSeconds: Double
        let currentFuseProgress: Double
        let isOverFuse: Bool
        let completedPlannedCount: Int
        let remainingPlannedCount: Int
    }

    let plan: StudyTimerPlan
    let settings: StudyTimerSettings

    private let clock = ContinuousClock()
    private let plannedKinds: [CardKey: Kind]
    private let reservedRepeatIDs: Set<CardKey>
    private var completedPlannedIDs = Set<CardKey>()
    private var completedPlannedRepeatIDs = Set<CardKey>()
    private var currentID: CardKey?
    private var currentKind: Kind?
    private var currentIsPlannedRepeat = false
    private var currentStart: ContinuousClock.Instant
    private var accumulatedCardSeconds = 0.0
    private var accumulatedSessionSeconds = 0.0
    private var lastAction: ActionState?
    private var pauseReasons = Set<PauseReason>()
    private var totalOverride: Int?
    private var queuedRepeatCount = 0

    private(set) var isEnabled: Bool
    private(set) var isManuallyPaused = false
    private(set) var isPopoverPresented = false

    private enum Kind: Equatable { case new, review, repeatCard, solve }
    private enum PauseReason: Hashable { case manual, popover, workspace, sidebar, edit, solve, disabled, grade }
    private struct CardKey: Hashable {
        let moduleID: UUID
        let lectureID: UUID
        let cardID: UUID
        init(_ entry: StudyCard) {
            moduleID = entry.moduleID
            lectureID = entry.lectureID
            cardID = entry.id
        }
    }
    private struct ActionState {
        let completedIDs: Set<CardKey>
        let completedRepeatIDs: Set<CardKey>
        let accumulatedSessionSeconds: Double
        let currentID: CardKey?
        let currentKind: Kind?
        let currentIsPlannedRepeat: Bool
        let accumulatedCardSeconds: Double
    }

    init(plan: StudyTimerPlan, settings: StudyTimerSettings, entries: [StudyCard], reservedRepeatEntries: [StudyCard]) {
        self.plan = plan
        self.settings = settings
        reservedRepeatIDs = Set(reservedRepeatEntries.map(CardKey.init))
        isEnabled = settings.enabled
        currentStart = clock.now
        plannedKinds = Dictionary(uniqueKeysWithValues: entries.map { entry in
            (CardKey(entry), entry.card.solve == nil ? (entry.memory == nil ? .new : .review) : .solve)
        })
        if !settings.enabled { pauseReasons.insert(.disabled) }
    }

    var totalSeconds: Int { max(60, totalOverride ?? plan.totalSeconds) }
    var isTimerAvailable: Bool { plan.workSeconds > 0 }

    var snapshot: Snapshot {
        let state = settledState(at: clock.now)
        let onSolve = currentKind == .solve
        let work = plan.workSeconds
        let fit = work > 0 && totalSeconds < work ? Double(totalSeconds) / Double(work) : 1
        let currentLimit = currentFuseSeconds
        let effectiveFuse = currentLimit * fit
        let currentProgress = effectiveFuse <= 0 ? 0 : max(0, 1 - min(state.cardSeconds, effectiveFuse) / effectiveFuse)
        let left = Double(totalSeconds) - state.sessionSeconds
        let remainingWork = remainingWorkSeconds(cardSeconds: state.cardSeconds, effectiveFuse: effectiveFuse, fit: fit)
        let unfinishedShare = work == 0 ? 0 : max(0, 1 - Double(completedPlannedWorkSeconds) / Double(work))
        let pace = left - remainingWork - Double(max(0, totalSeconds - work)) * unfinishedShare
        return Snapshot(
            plan: plan,
            settings: settings,
            isEnabled: isEnabled,
            isManuallyPaused: isManuallyPaused,
            isPopoverPresented: isPopoverPresented,
            isPaused: !pauseReasons.isEmpty,
            isSolve: onSolve,
            isFuseVisible: isEnabled && settings.fuseEnabled && !onSolve && !isManuallyPaused,
            totalSeconds: totalSeconds,
            bufferSeconds: max(0, totalSeconds - work),
            elapsedSeconds: state.sessionSeconds,
            remainingSeconds: left,
            paceSeconds: pace,
            paceBandSeconds: settings.marginSeconds(totalSeconds: totalSeconds),
            currentFuseSeconds: effectiveFuse,
            currentFuseProgress: currentProgress,
            isOverFuse: effectiveFuse > 0 && state.cardSeconds >= effectiveFuse,
            completedPlannedCount: completedPlannedIDs.count,
            remainingPlannedCount: max(0, plan.newCount + plan.reviewCount - completedPlannedIDs.count)
        )
    }

    func setPopoverPresented(_ presented: Bool) {
        isPopoverPresented = presented
        setPaused(presented, for: .popover)
    }

    func setWorkspaceObscured(_ obscured: Bool) { setPaused(obscured, for: .workspace) }
    func setSidebarOpen(_ open: Bool) { setPaused(open, for: .sidebar) }
    func setEditing(_ editing: Bool) { setPaused(editing, for: .edit) }

    func pause() {
        isPopoverPresented = false
        setPaused(false, for: .popover)
        isManuallyPaused = true
        setPaused(true, for: .manual)
    }

    func resume() {
        isManuallyPaused = false
        setPaused(false, for: .manual)
    }

    func setEnabledForSession(_ enabled: Bool) {
        isEnabled = enabled && isTimerAvailable
        if !isEnabled {
            isManuallyPaused = false
            setPaused(false, for: .manual)
        }
        setPaused(!isEnabled, for: .disabled)
    }

    func setGradePending(_ pending: Bool) { setPaused(pending, for: .grade) }
    func isReservedRepeat(_ entry: StudyCard) -> Bool {
        reservedRepeatIDs.contains(CardKey(entry)) && entry.memory?.awaitingLearningRepeat == true
    }

    func setQueuedRepeatCount(_ count: Int) {
        let value = max(0, count)
        guard queuedRepeatCount != value else { return }
        queuedRepeatCount = value
    }

    func adjustTotal(by seconds: Int) {
        totalOverride = max(60, totalSeconds + seconds)
    }

    func resetTotal() { totalOverride = nil }

    func beginAttempt(_ entry: StudyCard, isRetry: Bool, isTimerRepeat: Bool = false, isPlannedRepeat: Bool = false) {
        let key = CardKey(entry)
        let nextKind: Kind = entry.card.solve != nil ? .solve : (isRetry || isTimerRepeat ? .repeatCard : (entry.memory == nil ? .new : .review))
        if currentID == key, currentKind == nextKind, currentIsPlannedRepeat == isPlannedRepeat { return }
        currentID = key
        currentKind = nextKind
        currentIsPlannedRepeat = isPlannedRepeat
        accumulatedCardSeconds = 0
        currentStart = clock.now
        setPaused(currentKind == .solve, for: .solve)
    }

    func completeCurrent(_ completion: Completion) {
        guard let id = currentID else { return }
        let elapsed = settledState(at: clock.now)
        lastAction = ActionState(completedIDs: completedPlannedIDs,
                                 completedRepeatIDs: completedPlannedRepeatIDs,
                                 accumulatedSessionSeconds: elapsed.sessionSeconds,
                                 currentID: currentID, currentKind: currentKind,
                                 currentIsPlannedRepeat: currentIsPlannedRepeat,
                                 accumulatedCardSeconds: elapsed.cardSeconds)
        if completion == .grade {
            accumulatedSessionSeconds = elapsed.sessionSeconds
            if plannedKinds[id] != nil { completedPlannedIDs.insert(id) }
            if currentIsPlannedRepeat { completedPlannedRepeatIDs.insert(id) }
        } else if completion == .disable {
            accumulatedSessionSeconds = max(0, elapsed.sessionSeconds - elapsed.cardSeconds)
            if plannedKinds[id] != nil { completedPlannedIDs.insert(id) }
            if currentIsPlannedRepeat || reservedRepeatIDs.contains(id) { completedPlannedRepeatIDs.insert(id) }
        } else if completion == .skip {
            accumulatedSessionSeconds = max(0, elapsed.sessionSeconds - elapsed.cardSeconds)
        }
        currentID = nil
        currentKind = nil
        currentIsPlannedRepeat = false
        accumulatedCardSeconds = 0
        currentStart = clock.now
        setPaused(false, for: .solve)
    }

    func undoLastAction() {
        guard let state = lastAction else { return }
        completedPlannedIDs = state.completedIDs
        completedPlannedRepeatIDs = state.completedRepeatIDs
        accumulatedSessionSeconds = state.accumulatedSessionSeconds
        currentID = state.currentID
        currentKind = state.currentKind
        currentIsPlannedRepeat = state.currentIsPlannedRepeat
        accumulatedCardSeconds = state.accumulatedCardSeconds
        currentStart = clock.now
        lastAction = nil
        setPaused(currentKind == .solve, for: .solve)
    }

    func stop() {
        let state = settledState(at: clock.now)
        accumulatedCardSeconds = state.cardSeconds
        accumulatedSessionSeconds = state.sessionSeconds
        currentID = nil
        currentKind = nil
        currentIsPlannedRepeat = false
        setPaused(false, for: .solve)
    }

    private var currentFuseSeconds: Double {
        guard let currentKind else { return 0 }
        return switch currentKind {
        case .new: Double(settings.newSeconds)
        case .review: Double(settings.reviewSeconds)
        case .repeatCard: Double(settings.repeatSeconds)
        case .solve: 0
        }
    }

    private var completedPlannedWorkSeconds: Int {
        let cardWork = completedPlannedIDs.reduce(0) { partial, id in
            partial + (plannedKinds[id] == .new ? settings.newSeconds : plannedKinds[id] == .review ? settings.reviewSeconds : 0)
        }
        return cardWork + completedPlannedRepeatIDs.count * settings.repeatSeconds
    }

    private func remainingWorkSeconds(cardSeconds: Double, effectiveFuse: Double, fit: Double) -> Double {
        var remaining = max(0, Double(plan.workSeconds - completedPlannedWorkSeconds)) * fit
        remaining += Double(queuedRepeatCount) * Double(settings.repeatSeconds) * fit
        let currentIsAccounted = currentID.map { id in
            (plannedKinds[id] == .new || plannedKinds[id] == .review) && !completedPlannedIDs.contains(id) ||
                currentIsPlannedRepeat && !completedPlannedRepeatIDs.contains(id) ||
                currentKind == .repeatCard && !currentIsPlannedRepeat
        } ?? false
        if currentIsAccounted { remaining -= min(cardSeconds, effectiveFuse) }
        return max(0, remaining)
    }

    private func setPaused(_ paused: Bool, for reason: PauseReason) {
        guard pauseReasons.contains(reason) != paused else { return }
        let wasPaused = !pauseReasons.isEmpty
        if paused { pauseReasons.insert(reason) } else { pauseReasons.remove(reason) }
        let isPaused = !pauseReasons.isEmpty
        guard wasPaused != isPaused else { return }
        let now = clock.now
        if isPaused {
            let capped = min(180, accumulatedCardSeconds + seconds(from: currentStart, to: now))
            accumulatedSessionSeconds += capped - accumulatedCardSeconds
            accumulatedCardSeconds = capped
        } else {
            currentStart = now
        }
    }

    private func settledState(at now: ContinuousClock.Instant) -> (cardSeconds: Double, sessionSeconds: Double) {
        guard isEnabled, pauseReasons.isEmpty, currentID != nil else {
            return (accumulatedCardSeconds, accumulatedSessionSeconds)
        }
        let delta = seconds(from: currentStart, to: now)
        let cappedDelta = min(delta, max(0, 180 - accumulatedCardSeconds))
        return (accumulatedCardSeconds + cappedDelta, accumulatedSessionSeconds + cappedDelta)
    }

    private func seconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let value = start.duration(to: end).components
        return Double(value.seconds) + Double(value.attoseconds) / 1e18
    }
}
