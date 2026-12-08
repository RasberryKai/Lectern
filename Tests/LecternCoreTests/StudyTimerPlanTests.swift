import Foundation
import Testing
@testable import LecternCore

struct StudyTimerPlanTests {
    @Test func locksTheExampleBudgetAndIncludesRoundingInTheBuffer() {
        let moduleID = UUID()
        let lectureID = UUID()
        let memory = StudyMemoryState(stability: 1, difficulty: 5, due: .distantPast,
                                      lastReview: .distantPast, reps: 1, lapses: 0, phase: .review)
        let cards = (0..<101).map { index in
            StudyCard(moduleID: moduleID, lectureID: lectureID, lectureName: "Lecture", moduleName: "Module",
                      card: Card(front: "Question", back: "Answer", verdict: .good), memory: index < 25 ? nil : memory)
        }
        let plan = StudyPlan(cards: cards, dueCount: 76, startingCount: 101, nextDue: nil, approvedCount: 101,
                             totalUnseen: 25, dueRemaining: 0, deferredSolveCount: 0)
        let settings = StudyTimerSettings()
        let timer = StudyTimerPlan(plan: plan, catalog: StudyCatalog(), settings: settings)

        #expect(timer.newCount == 25)
        #expect(timer.reviewCount == 76)
        #expect(timer.repeatCount == 25)
        #expect(timer.workSeconds == 1_460)
        #expect(timer.totalSeconds == 1_620)
        #expect(timer.bufferSeconds == 160)
        #expect(settings.marginSeconds(totalSeconds: timer.totalSeconds) == 49)
        #expect(settings.marginSeconds(totalSeconds: 60) == 20)
        #expect(settings.marginSeconds(totalSeconds: 12_000) == 120)
    }

    @Test func oldPreferencesUseTimerDefaultsAndKeepTheSavedStopLimit() throws {
        var saved = StudyPreferences()
        saved.defaults.session.stop = .minutes(15)
        let encoded = try JSONEncoder().encode(saved)
        var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json.removeValue(forKey: "sessionTimer")
        var restored = try JSONDecoder().decode(StudyPreferences.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(restored.defaults.session.stop == .minutes(15))
        #expect(restored.sessionTimer == StudyTimerSettings())
        restored.sessionTimer.enabled = false
        restored.sessionTimer.newSeconds = 25
        #expect(try JSONDecoder().decode(StudyPreferences.self, from: JSONEncoder().encode(restored)) == restored)
    }
}
