import Foundation
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor
struct PracticeSessionTests {
    @Test func feedbackRevisionAndSaveBoundary() async throws {
        let part = PracticeTask.Part(skillID: UUID(), name: "One", prompt: "Prompt", hint: "Hint",
                                     solution: "Solution", field: .written)
        let task = PracticeTask(source: "Test", title: "Test", facts: "", parts: [part, part])
        let session = try #require(PracticeSession(scope: .topic(UUID()), name: "Test", topics: [], tasks: [task],
                                                   before: PracticeProgress(workspace: .init())) { _, answers in
            .init(marks: answers == [.text("ok")] ? [true] : [])
        })
        await session.submit()
        #expect(session.verdict == nil)
        await session.advance { _ in Issue.record("No verdict") }
        session.revise()
        session.answers = [.text("ok")]
        await session.submit()
        #expect(session.verdict == .partly)
        session.verdict = .gotIt
        await session.advance { _ in Issue.record("Incomplete task") }
        #expect(session.finished.isEmpty && session.responses.count == 1 && !session.helped)
        await session.submit()
        session.verdict = .missed
        await session.advance { _ in throw LectureError.staleSnapshot }
        #expect(session.error != nil && session.finished.isEmpty && !session.ended)
        await session.advance { attempt in
            #expect(attempt.verdict == .partly)
            #expect(attempt.responses.map(\.helped) == [true, false])
        }
        #expect(session.ended && session.finished.count == 1)
    }
}
