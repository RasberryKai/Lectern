import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import LecternApp
@testable import LecternCore

@MainActor
struct StudySessionTests {
    @Test func studyUsesMathPreviewForSolveChoiceQuestionAndAnswers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Solve math fixture")
        let pdf = root.appendingPathComponent("Rates.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        let context = try #require(CGContext(pdf as CFURL, mediaBox: &bounds, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        let correct = #"\(F_1+F_2+F_3/(1-r)^2\)"#
        let distractor = #"\(F_1+F_2+F_3/(1-r)\)"#
        let choice = SolveChoice(options: [
            SolveOption(label: correct, reason: "Includes the squared denominator."),
            SolveOption(label: distractor, reason: "Missing the squared denominator."),
            SolveOption(label: "Zero", reason: "The derivative is nonzero.")
        ], correct: [correct], multiple: false, noneReason: nil, shuffle: false)
        let content = SolveCaseContent(prompt: #"Consider \(g(r)\)."#, fields: [
            SolveField(prompt: #"Which expression equals \(g'(r)\)?"#, choice: choice)
        ], explanation: "Differentiate the term with respect to the rate.")
        var card = Card(sourcePages: [1], front: content.prompt, back: content.explanation, verdict: .good)
        card.solve = SolveCard(draft: SolveDraft(skill: "Differentiate", reason: "Apply the chain rule",
                                                 variation: "Change the coefficients", sample: content))
        let lecture = Lecture(moduleID: module.id, name: "Lecture", sourceFilename: pdf.lastPathComponent,
                              pageCount: 1, cards: [card])
        _ = try await store.createLecture(lecture, sourceURL: pdf)
        let app = AppModel(store: store)
        var options = StudySessionOptions()
        options.stop = .complete
        await app.startStudy(scope: .module(module.id), options: options)
        let session = try #require(app.studySession)
        await session.prepareCurrentSolveCase()
        try #require(session.currentSolveCase != nil)

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: StudySessionView(session: session, isSettingsOpen: false))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()

        func mathViewCount(in view: NSView) -> Int {
            if view is WKWebView { return 1 }
            return view.subviews.reduce(0) { $0 + mathViewCount(in: $1) }
        }
        // The intro, field question, and two formula choices use WebKit. The plain choice stays native.
        #expect(mathViewCount(in: host) == 4)

        let answers: [SolveAnswer] = [.choice([correct], none: false)]
        #expect(SolveChecker.check(content, answers: answers).isCorrect)
        session.checkSolve(answers: answers)
        #expect(session.currentSolveAnswers == answers)
        #expect(session.revealed)
        await session.grade(.good)
        #expect(session.gradeCount == 1)
    }

    @Test func escapeLeavesActiveStudyOpenAndStillCancelsEditingAndOrdering() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Keyboard fixture")
        let card = Card(front: "Question", back: "Answer", verdict: .good)
        _ = try await store.createLecture(Lecture(moduleID: module.id, name: "Lecture", cards: [card]))
        let app = AppModel(store: store)
        var options = StudySessionOptions()
        options.stop = .complete
        await app.startStudy(scope: .module(module.id), options: options)
        let session = try #require(app.studySession)

        let application = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: StudySessionView(session: session, isSettingsOpen: false))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()

        func press(_ characters: String, keyCode: UInt16) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                     timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, characters: characters,
                                                     charactersIgnoringModifiers: characters,
                                                     isARepeat: false, keyCode: keyCode))
            try #require(event.window === window)
            application.sendEvent(event)
        }

        try press("\u{1B}", keyCode: Key.escape)
        try press(" ", keyCode: Key.space)
        try #require(session.revealed)
        #expect(app.studySession === session)
        #expect(session.status == .studying)
        #expect(session.current?.id == card.id)

        session.beginEdit()
        try #require(session.editDraft != nil)
        try press("\u{1B}", keyCode: Key.escape)
        #expect(session.editDraft == nil)

        let dragID = UUID()
        var canceledDrag = false
        SolveOrderingDragCancellation.begin(in: window, id: dragID) {
            canceledDrag = true
            SolveOrderingDragCancellation.end(id: dragID)
        }
        defer { SolveOrderingDragCancellation.end(id: dragID) }
        try press("\u{1B}", keyCode: Key.escape)
        #expect(canceledDrag)

        await session.grade(.good)
        #expect(session.status == .done)
        try press("\u{1B}", keyCode: Key.escape)
        await Task.yield()
        #expect(app.studySession == nil)
    }

    @Test func undoSkipRestoresQueueWithoutUndoingPreviousGrade() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Study fixture")
        let cards = (1...3).map { Card(front: "Question \($0)", back: "Answer \($0)", verdict: .good) }
        _ = try await store.createLecture(Lecture(moduleID: module.id, name: "First lecture", cards: cards))
        let journal = store.moduleDirectory(module.id).appendingPathComponent("reviews.jsonl")
        let app = AppModel(store: store)
        var options = StudySessionOptions()
        options.spaceRelatedCards = false
        await app.startStudy(scope: .module(module.id), options: options)
        let session = try #require(app.studySession)

        #expect(session.current?.id == cards[0].id)
        await session.skip()
        #expect(session.current?.id == cards[1].id)
        #expect(session.canUndo)
        await session.undoLast()
        #expect(session.current?.id == cards[0].id)
        #expect(!session.revealed)
        #expect(!FileManager.default.fileExists(atPath: journal.path))

        session.reveal()
        await session.grade(.good)
        #expect(session.current?.id == cards[1].id)
        let savedGrade = try Data(contentsOf: journal)

        session.reveal()
        await session.skip()
        #expect(session.current?.id == cards[2].id)
        await session.undoLast()
        #expect(session.current?.id == cards[1].id)
        #expect(session.revealed)
        #expect(session.gradeCount == 1)
        #expect(try Data(contentsOf: journal) == savedGrade)

        await session.grade(.good)
        #expect(session.current?.id == cards[2].id)
        #expect(!session.canSkip)
        await session.skip()
        #expect(session.current?.id == cards[2].id)
        #expect(!session.revealed)
        await session.undoLast()
        #expect(session.current?.id == cards[1].id)
        #expect(session.revealed)
        #expect(session.gradeCount == 1)
        #expect(try Data(contentsOf: journal).split(separator: 0x0a).count == 3)

        await session.grade(.good)
        #expect(session.current?.id == cards[2].id)
        session.reveal()
        await session.grade(.good)
        #expect(session.status == .done)
        await session.undoLast()
        #expect(session.status == .studying)
        #expect(session.current?.id == cards[2].id)
        #expect(!session.canSkip)
        #expect(session.gradeCount == 2)
    }
}
