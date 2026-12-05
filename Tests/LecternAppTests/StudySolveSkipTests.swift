import CoreGraphics
import Foundation
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor
@Test func undoSkipRestoresCheckedSolveAttempt() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = LibraryStore(rootURL: root)
    let module = try await store.createModule(name: "Solve fixture")
    let pdf = root.appendingPathComponent("Closing.pdf")
    var bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
    let context = try #require(CGContext(pdf as CFURL, mediaBox: &bounds, nil))
    context.beginPDFPage(nil)
    context.endPDFPage()
    context.closePDF()
    let steps = ["Adjust", "Close", "Verify"]
    let content = SolveCaseContent(prompt: "Put the closing stages in order.", fields: [
        SolveField(prompt: "Closing stages", order: SolveOrder(items: steps, sequences: [steps]))
    ], explanation: "Adjust the balances, close temporary accounts, then verify the balances.")
    let draft = SolveDraft(skill: "Closing sequence", reason: "Recall the steps", variation: "Shuffle the steps", sample: content)
    var solve = Card(sourcePages: [1], front: content.prompt, back: content.explanation, verdict: .good)
    solve.solve = SolveCard(draft: draft)
    let flip = Card(front: "What do you close?", back: "Temporary accounts.", verdict: .good)
    let lecture = Lecture(moduleID: module.id, name: "First lecture", sourceFilename: pdf.lastPathComponent,
                          pageCount: 1, cards: [solve, flip])
    _ = try await store.createLecture(lecture, sourceURL: pdf)
    let journal = store.moduleDirectory(module.id).appendingPathComponent("reviews.jsonl")
    let app = AppModel(store: store)
    await app.startStudy(scope: .module(module.id))
    let session = try #require(app.studySession)

    await session.prepareCurrentSolveCase()
    let presented = try #require(session.currentSolveCase)
    let answers: [SolveAnswer] = [.order(steps)]
    session.checkSolve(answers: answers)
    let presentation = try Data(contentsOf: journal)

    await session.skip()
    #expect(session.current?.id == flip.id)
    await session.undoLast()
    #expect(session.current?.id == solve.id)
    #expect(session.currentSolveCase == presented)
    #expect(session.currentSolveAnswers == answers)
    #expect(session.revealed)
    #expect(session.gradeCount == 0)
    #expect(try Data(contentsOf: journal) == presentation)

    await session.grade(.good)
    #expect(session.current?.id == flip.id)
    #expect(session.gradeCount == 1)
}
