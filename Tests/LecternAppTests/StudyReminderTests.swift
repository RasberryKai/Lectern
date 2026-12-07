import Foundation
import Testing
@testable import LecternApp

@MainActor
struct StudyReminderTests {
    @Test func requiresCalibrationAndEscalatesAfterThreeContinuousSeconds() {
        var policy = StudyFacingPolicy()
        for index in 0..<18 {
            #expect(policy.receive(.pose(yaw: 43, pitch: 0), at: Double(index) / 5) == .hidden)
        }

        calibrate(&policy, yaw: 10, pitch: 3, at: 4)
        #expect(policy.receive(.pose(yaw: 34, pitch: 3), at: 5.2) == .hidden)
        #expect(policy.receive(.pose(yaw: 43, pitch: 3), at: 6) == .hidden)
        #expect(policy.receive(.pose(yaw: 43, pitch: 3), at: 6.25) == .hidden)
        for time in stride(from: 6.5, to: 9, by: 0.25) {
            #expect(policy.receive(.pose(yaw: 43, pitch: 3), at: time) == .gentle)
        }
        #expect(policy.receive(.pose(yaw: 43, pitch: 3), at: 9) == .prominent)
        #expect(policy.receive(.pose(yaw: 10, pitch: 3), at: 9.2) == .hidden)
        #expect(policy.receive(.pose(yaw: 10, pitch: -26), at: 9.4) == .hidden)
        #expect(policy.receive(.pose(yaw: 10, pitch: -26), at: 9.9) == .gentle)
    }

    @Test func unknownAndStaleSamplesClearAndResetTheEscalation() {
        var policy = StudyFacingPolicy()
        calibrate(&policy, at: 0)
        let away = StudyFacingSample.pose(yaw: -40, pitch: 0)
        #expect(policy.receive(away, at: 1.25) == .hidden)
        #expect(policy.receive(away, at: 1.75) == .gentle)
        #expect(policy.receive(.unknown, at: 2) == .hidden)
        #expect(policy.receive(away, at: 2.25) == .hidden)
        #expect(policy.receive(away, at: 2.75) == .gentle)
        #expect(policy.receive(away, at: 3.5) == .hidden)
        #expect(policy.receive(away, at: 4) == .gentle)
        #expect(policy.receive(.pose(yaw: .infinity, pitch: 0), at: 4.2) == .hidden)
    }

    @Test func alternatingTurnsDoNotCountAsOneConfidentTurn() {
        var policy = StudyFacingPolicy()
        calibrate(&policy, at: 0)
        for index in 0..<20 {
            let yaw = index.isMultiple(of: 2) ? 40.0 : -40.0
            let time = 1.25 + Double(index) / 5
            #expect(policy.receive(.pose(yaw: yaw, pitch: 0), at: time) == .hidden)
        }
    }

    @Test func eligibilityAndPermissionOwnCaptureLifetime() {
        let input = Input()
        var permission = StudyCameraPermission.unavailable
        let reminder = StudyReminder(input: input, permission: { permission })
        reminder.update(eligible: true)
        #expect(input.deliveries.isEmpty)
        permission = .authorized
        reminder.update(eligible: false)
        #expect(input.deliveries.isEmpty)

        reminder.update(eligible: true)
        reminder.update(eligible: true)
        #expect(input.deliveries.count == 1)
        reminder.update(eligible: false)
        reminder.update(eligible: false)
        #expect(input.stops == 1)
        #expect(reminder.cue == .hidden)

        reminder.update(eligible: true)
        #expect(input.deliveries.count == 2)
        input.deliveries.first?(.pose(yaw: 0, pitch: 0))
        permission = .unavailable
        reminder.update(eligible: true)
        #expect(input.stops == 2)
        #expect(reminder.cue == .hidden)
    }

    private func calibrate(_ policy: inout StudyFacingPolicy, yaw: Double = 0, pitch: Double = 0, at start: Double) {
        for index in 0..<6 {
            #expect(policy.receive(.pose(yaw: yaw, pitch: pitch), at: start + Double(index) / 5) == .hidden)
        }
    }

    private final class Input: StudyFacingInput {
        var deliveries: [@MainActor @Sendable (StudyFacingSample) -> Void] = []
        var stops = 0

        func start(deliver: @escaping @MainActor @Sendable (StudyFacingSample) -> Void) {
            deliveries.append(deliver)
        }

        func stop() { stops += 1 }
    }
}
