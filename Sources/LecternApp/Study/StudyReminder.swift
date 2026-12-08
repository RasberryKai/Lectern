import Foundation
import LecternCore
import Observation

enum StudyReminderCue: Equatable {
    case hidden, gentle, prominent
}

enum StudyReminderStatus: Equatable {
    case paused, multipleDisplays, permissionRequired, permissionUnavailable
    case starting, noBuiltInCamera, interrupted, noFrames, staleFrame
    case unknownPose, calibrating, facing, turnedAway
}

struct StudyReminderPulse {
    static let enabledKey = "v2.study.reminderTintEnabled"
    static let intervalKey = "v2.study.reminderPulseMilliseconds"
    static let intervalRange = 2_000...4_000
    static let defaultInterval = 4_000
    static let maximumOpacity = 0.06

    let milliseconds: Int

    init(milliseconds: Int) {
        self.milliseconds = min(max(milliseconds, Self.intervalRange.lowerBound), Self.intervalRange.upperBound)
    }

    func isActive(cue: StudyReminderCue, enabled: Bool, reduceMotion: Bool) -> Bool {
        cue == .prominent && enabled && !reduceMotion
    }

    func opacity(elapsed: TimeInterval) -> Double {
        let period = Double(milliseconds) / 1_000
        let phase = elapsed.truncatingRemainder(dividingBy: period) / period
        return Self.maximumOpacity * (1 - cos(2 * .pi * phase)) / 2
    }
}

struct StudyFacingPolicy {
    static let maximumSampleGap = 0.75
    private var calibration: [(yaw: Double, pitch: Double)] = []
    private var neutral: (yaw: Double, pitch: Double)?
    private var previousSample: TimeInterval?
    private var awaySince: TimeInterval?
    private var smoothedAwayPose: (yaw: Double, pitch: Double)?
    private(set) var status = StudyReminderStatus.calibrating

    mutating func receive(_ sample: StudyFacingSample, at time: TimeInterval) -> StudyReminderCue {
        if let previousSample, time - previousSample >= Self.maximumSampleGap {
            clearSignal()
        }

        guard case let .pose(yaw, pitch) = sample, yaw.isFinite, pitch.isFinite else {
            clearSignal()
            status = .unknownPose
            return .hidden
        }
        previousSample = time

        // Learn a small offset only from several near-frontal observations.
        guard let neutral else {
            status = .calibrating
            if abs(yaw) <= 15, abs(pitch) <= 15 {
                calibration.append((yaw, pitch))
                if calibration.count == 6 {
                    self.neutral = (
                        calibration.map(\.yaw).sorted()[3],
                        calibration.map(\.pitch).sorted()[3]
                    )
                    calibration.removeAll()
                    status = .facing
                }
            } else {
                calibration.removeAll()
            }
            return .hidden
        }

        let offset = (yaw: yaw - neutral.yaw, pitch: pitch - neutral.pitch)
        guard isAway(offset) else {
            status = .facing
            awaySince = nil
            smoothedAwayPose = nil
            return .hidden
        }

        // Smooth a prospective turn without carrying old away samples into a return.
        let prior = smoothedAwayPose ?? offset
        let smooth = (yaw: (prior.yaw + offset.yaw) / 2, pitch: (prior.pitch + offset.pitch) / 2)
        smoothedAwayPose = smooth
        guard isAway(smooth) else {
            status = .facing
            awaySince = nil
            return .hidden
        }
        status = .turnedAway
        let start = awaySince ?? time
        awaySince = start
        let elapsed = time - start
        if elapsed >= 3 { return .prominent }
        return elapsed >= 0.45 ? .gentle : .hidden
    }

    mutating func clearSignal() {
        calibration.removeAll()
        previousSample = nil
        awaySince = nil
        smoothedAwayPose = nil
    }

    private func isAway(_ offset: (yaw: Double, pitch: Double)) -> Bool {
        abs(offset.yaw) >= 28 || abs(offset.pitch) >= 25
    }
}

@MainActor
@Observable
final class StudyReminder {
    static let preferenceKey = "v2.study.screenFacingReminder"
    static let statusPreferenceKey = "v2.study.showReminderStatus"
    private(set) var cue = StudyReminderCue.hidden
    private(set) var status = StudyReminderStatus.paused
    @ObservationIgnored private let input: any StudyFacingInput
    @ObservationIgnored private let permission: () -> StudyCameraPermission
    @ObservationIgnored private let uptime: () -> TimeInterval
    @ObservationIgnored private var runID: UUID?
    @ObservationIgnored private var lastSampleAt: TimeInterval?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var policy = StudyFacingPolicy()

    convenience init() {
        if let root = QAFixture.root {
            self.init(input: StudyReminderFixture(root: root), permission: { StudyReminderPermission.current })
        } else {
            self.init(input: StudyReminderCamera(), permission: { StudyReminderPermission.current })
        }
    }

    init(input: any StudyFacingInput, permission: @escaping () -> StudyCameraPermission,
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.input = input
        self.permission = permission
        self.uptime = uptime
    }

    func update(eligible: Bool, multipleDisplays: Bool = false) {
        guard eligible else {
            stop(status: multipleDisplays ? .multipleDisplays : .paused)
            return
        }
        let permission = permission()
        guard permission == .authorized else {
            stopForPermission(permission)
            return
        }
        guard runID == nil, !canRetry else { return }
        let id = UUID()
        runID = id
        lastSampleAt = uptime()
        showStatus(.starting)
        watchdog = Task { [weak self] in
            var nextPermissionCheck = (self?.uptime() ?? 0) + 1
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(150)) }
                catch { return }
                guard let self else { return }
                let now = self.uptime()
                if now >= nextPermissionCheck {
                    let permission = self.permission()
                    guard permission == .authorized else {
                        self.stopForPermission(permission)
                        return
                    }
                    nextPermissionCheck = now + 1
                }
                if let lastSampleAt = self.lastSampleAt,
                   now - lastSampleAt >= StudyFacingPolicy.maximumSampleGap {
                    self.lastSampleAt = nil
                    self.policy.clearSignal()
                    self.show(.hidden)
                    self.showStatus(.noFrames)
                }
            }
        }
        input.start { [weak self] sample in
            guard let self, self.runID == id else { return }
            switch sample {
            case .stopped:
                self.stop(status: .interrupted)
            case .noBuiltInCamera:
                self.stop(status: .noBuiltInCamera)
            case .pose, .unknown, .staleFrame:
                let now = self.uptime()
                self.lastSampleAt = now
                self.show(self.policy.receive(sample, at: now))
                if case .staleFrame = sample {
                    self.showStatus(.staleFrame)
                } else {
                    self.showStatus(self.policy.status)
                }
            }
        }
    }

    func stop() {
        stop(status: .paused)
    }

    private func stop(status: StudyReminderStatus) {
        showStatus(status)
        guard runID != nil else { return }
        runID = nil
        input.stop()
        watchdog?.cancel()
        watchdog = nil
        resetSignal()
    }

    var canRetry: Bool {
        status == .interrupted || status == .noFrames || status == .noBuiltInCamera
    }

    func retry() {
        guard canRetry else { return }
        stop()
        update(eligible: true)
    }

    private func stopForPermission(_ permission: StudyCameraPermission) {
        stop(status: permission == .notDetermined ? .permissionRequired : .permissionUnavailable)
    }

    private func resetSignal() {
        lastSampleAt = nil
        policy = StudyFacingPolicy()
        show(.hidden)
    }

    private func show(_ cue: StudyReminderCue) {
        if self.cue != cue { self.cue = cue }
    }

    private func showStatus(_ status: StudyReminderStatus) {
        if self.status != status { self.status = status }
    }
}

enum StudyReminderPermission {
    static var current: StudyCameraPermission {
        guard let root = QAFixture.root else { return StudyCameraPermission.current }
        return StudyReminderFixture.permission(at: root)
    }

    static func request() async -> StudyCameraPermission {
        guard !QAFixture.isQA else { return current }
        return await StudyCameraPermission.request()
    }
}

/// QA bundles use only synthetic poses from their disposable fixture directory.
@MainActor
private final class StudyReminderFixture: StudyFacingInput {
    private let root: URL
    private var task: Task<Void, Never>?

    init(root: URL) { self.root = root }

    static func permission(at root: URL) -> StudyCameraPermission {
        command("StudyReminderPermission", at: root) == "authorized" ? .authorized : .unavailable
    }

    func start(deliver: @escaping @MainActor @Sendable (StudyFacingSample) -> Void) {
        precondition(QAFixture.isQA)
        let root = root
        task = Task {
            while !Task.isCancelled {
                let sample: StudyFacingSample = switch Self.command("StudyReminderPose", at: root) {
                case "facing": .pose(yaw: 0, pitch: 0)
                case "away": .pose(yaw: 40, pitch: 0)
                    case "stale": .staleFrame
                    case "stopped": .stopped
                default: .unknown
                }
                deliver(sample)
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private static func command(_ name: String, at root: URL) -> String? {
        try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
