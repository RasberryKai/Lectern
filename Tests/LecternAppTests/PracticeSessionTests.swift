import SwiftUI
import WebKit
import Testing
@testable import LecternApp
@testable import LecternCore

extension PracticeSession {
    func skipEmptyQuestion() async {
        await leaveQuestion(ending: false) { _ in Issue.record("Unexpected save without confirmed parts") }
    }
}

@MainActor
struct PracticeSessionTests {
    @Test func delayedLocalResultStaysWithItsExerciseAndPart() async throws {
        let part = PracticeTask.Part(skillID: UUID(), name: "One", prompt: "Prompt", hint: "",
                                     solution: "Solution", field: .written)
        let tasks = ["One", "Two"].map { PracticeTask(source: "Test", title: $0, facts: "", parts: [part, part]) }
        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let session = try #require(PracticeSession(scope: .topic(UUID()), name: "Test", topics: [], tasks: tasks,
                                                   before: PracticeProgress(workspace: .init())) { _, _ in
            started.continuation.finish()
            for await _ in resume.stream {}
            return .init(marks: [true])
        })
        session.answers = [.text("a")]
        let pending = Task { await session.submit() }
        for await _ in started.stream {}
        session.selectPart(1)
        session.answers = [.text("b")]
        resume.continuation.finish()
        await pending.value
        #expect(session.feedback == nil && session.answers == [.text("b")])
        session.selectPart(0)
        #expect(session.result == .correct && session.answers == [.text("a")])
        await session.skipEmptyQuestion()
        #expect(session.position == 1 && session.feedback == nil && !session.hasAnswer)
    }

    @Test func interruptedLocalCheckCannotReplaceANewerVisit() async throws {
        let part = PracticeTask.Part(skillID: UUID(), name: "One", prompt: "Prompt", hint: "Hint",
                                     solution: "Solution", field: .written)
        let task = PracticeTask(source: "Test", title: "Test", facts: "", parts: [part, part])
        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let session = try #require(PracticeSession(scope: .topic(UUID()), name: "Test", topics: [], tasks: [task],
                                                   before: PracticeProgress(workspace: .init())) { _, answers in
            if answers == [.text("old")] {
                started.continuation.finish()
                for await _ in resume.stream {}
                return .init(marks: [false])
            }
            return .init(marks: [true])
        })
        session.answers = [.text("old")]
        let pending = Task { await session.submit() }
        for await _ in started.stream {}
        #expect(session.checking)
        session.selectPart(1)
        #expect(!session.checking && session.feedback == nil)
        session.selectPart(0)
        #expect(session.answers == [.text("old")])
        session.answers = [.text("new")]
        await session.submit()
        resume.continuation.finish()
        await pending.value
        #expect(session.feedback?.suggestion == .gotIt && session.answers == [.text("new")])
        #expect(!session.loading && !session.checking)
    }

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
        #expect(session.feedback?.suggestion == .gotIt)
        #expect(session.verdict == nil)
        session.verdict = .gotIt
        await session.advance { _ in Issue.record("Incomplete task") }
        #expect(session.finished.isEmpty && session.responses.count == 1 && !session.helped)
        session.answers = [.text("answer")]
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

extension PracticeSessionTests {
    private func fixture(_ fields: [PracticeTask.Field], hideB: Bool = false) throws -> PracticeSession {
        let skill = TopicMap.Part(title: "Skill", sources: [])
        let topic = TopicMap.Topic(title: "Topic", parts: [skill])
        var map = TopicMap()
        map.contents.topics = [topic]
        var workspace = ModuleWorkspace()
        workspace.map = map
        let parts = fields.map {
            PracticeTask.Part(skillID: skill.id, name: "Part", prompt: "Prompt", hint: "Hint",
                              solution: "Solution", field: $0)
        }
        var record = PracticeRecord()
        record.tasks = [.init(source: "Test", title: "Test", facts: "", parts: parts)]
        if hideB {
            let hide = try PartProposal(command: "hide part b", task: record.tasks[0], revision: 0)
            record.tasks[0].overlay = hide.next
        }
        workspace.practice = record
        let scope = PracticeScope.topic(topic.id)
        #expect(PracticeSession.fixture(scope: scope, workspace: workspace) == nil)
        return try #require(PracticeSession.fixtureSession(scope: scope, workspace: workspace))
    }

    private func solve(_ fields: SolveField...) -> PracticeTask.Field {
        .solve(.init(prompt: "Prompt", fields: fields, explanation: "Explanation"))
    }

    @Test func formulaLabelsRenderWithoutRewritingTheDraft() async throws {
        _ = NSApplication.shared
        let first = PracticeTask.Formula(label: #"\(f'(x)=\)"#, denominator: #"\((x^2+3)^2\)"#,
                                         numeratorExamples: ["4x^2 - 12"])
        let second = PracticeTask.Formula(label: #"\(f''(x)=\)"#, denominator: #"\((x^2+3)^3\)"#,
                                          numeratorExamples: ["8x(9-x^2)"])
        var long = second
        long.label = #"Use the second derivative \(f''(x)\) for this expression."#
        let session = try fixture([.formula([first, second, long])])
        let draft = [SolveAnswer.text(#"\(4x^2-12\)"#), .text("8x(9-x^2)"), .text("")]
        session.answers = draft
        func previews(_ view: NSView) -> [WKWebView] {
            if let web = view as? WKWebView { return [web] }
            return view.subviews.flatMap { previews($0) }
        }
        // Give the hosted previews read access only to the disposable MathJax copy.
        let resources = try #require(Bundle.appResources.resourceURL).appendingPathComponent("MathJax")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: resources, to: root)
        defer { try? FileManager.default.removeItem(at: root) }
        for scheme in [ColorScheme.light, .dark] {
            let item = try #require(session.current)
            let host = NSHostingView(rootView: PracticeFields(session: session, item: item)
                .frame(width: 380).environment(\.colorScheme, scheme))
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            let views = previews(host)
            try #require(views.count == 6)
            let labels = views.filter { $0.frame.width < 200 }
            try #require(labels.count == 3)
            var wrapped = 0
            for web in labels {
                let coordinator = try #require(web.navigationDelegate as? MathPreviewWebView.Coordinator)
                let html = try #require(coordinator.documentHTML)
                let file = root.appendingPathComponent(UUID().uuidString + ".html")
                try html.write(to: file, atomically: true, encoding: .utf8)
                web.loadFileURL(file, allowingReadAccessTo: root)
                let deadline = ContinuousClock.now.advanced(by: .seconds(10))
                while ContinuousClock.now < deadline {
                    host.frame.size = host.fittingSize
                    host.layoutSubtreeIfNeeded()
                    if !web.isLoading,
                       (try? await web.evaluateJavaScript("!!document.querySelector('mjx-container > svg')") as? Bool) == true { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                // A wrapped equals sign adds another line at the label's 26 pt line height.
                let metrics = try await web.evaluateJavaScript("""
                    [innerWidth, document.getElementById('content').offsetHeight,
                     document.getElementById('content').scrollWidth, Number(document.getElementById('content').textContent.includes('Use the second derivative'))]
                    """)
                let values = try #require(metrics as? [Int])
                #expect(values[0] > 0 && values[2] <= values[0])
                #expect(values[0] <= 108)
                if values[3] == 0 {
                    #expect(values[1] > 0 && values[1] < 40)
                } else {
                    #expect(values[1] >= 40)
                    wrapped += 1
                }
            }
            #expect(wrapped == 1)
        }
        await session.submit()
        #expect(session.feedback?.marks == [])
        session.revise()
        #expect(session.answers == draft)
    }

    @Test func checkRequiresASeparateVerdictAndFinalContinue() async throws {
        let number = SolveInput(kind: .number, answers: ["2.1"], tolerance: 0.01)
        let session = try fixture([
            solve(.init(prompt: "Value", input: number)),
            .matching(rows: ["Mia", "Jon"], columns: ["A", "B"], key: [1, 0])
        ])
        session.answers = [.text("2.12")]
        await session.submit()
        #expect(session.feedback?.suggestion == .missed)
        #expect(session.verdict == nil)
        await session.advance { _ in Issue.record("No verdict") }
        #expect(session.responses.isEmpty && session.finished.isEmpty)
        session.revise()
        #expect(session.answers == [.text("2.12")] && session.feedback == nil)
        session.answers = [.text("2.11")]
        await session.submit()
        #expect(session.feedback?.suggestion == .gotIt)
        #expect(session.verdict == nil)
        session.verdict = .missed
        await session.advance { _ in Issue.record("Draft only") }
        #expect(session.responses.count == 1 && session.finished.isEmpty)
        let taskID = try #require(session.current?.task.id)
        #expect(session.assessment(for: taskID, part: 0)?.rating == .correct)
        session.answers = [.text("1"), .text("1")]
        await session.submit()
        #expect(session.feedback?.marks == [true, false])
        #expect(session.verdict == nil)
        session.verdict = .gotIt
        var saved = [PracticeAttempt]()
        await session.advance { saved.append($0) }
        #expect(saved.count == 1 && saved == session.finished)
        #expect(saved.first?.responses.map(\.verdict) == [.missed, .gotIt])
        #expect(saved.first?.responses.map(\.helped) == [true, false])
    }

    @Test func structuredSolveAndManualComparison() async throws {
        let choice = SolveChoice(options: ["A", "B"].map { .init(label: $0, reason: "Reason") },
                                 correct: ["A"], multiple: false, shuffle: false)
        let order = SolveOrder(items: ["A", "B"], sequences: [["B", "A"]])
        let grid = SolveGrid(columns: ["Value"], rows: [[.init(kind: .number, answers: ["7"])]],
                             options: [], rowOrderMatters: true, shuffle: false)
        let structured = solve(.init(prompt: "Choose", choice: choice), .init(prompt: "Arrange", order: order),
                               .init(prompt: "Fill", grid: grid))
        let session = try fixture([structured])
        session.answers = [.choice(["A"], none: false), .order(["B", "A"]), .grid([["7"]])]
        await session.submit()
        #expect(session.feedback?.marks == [true, true, true])
        session.revise()
        session.answers = [.choice(["B"], none: false), .order(["A", "B"]), .grid([["8"]])]
        await session.submit()
        #expect(session.feedback?.marks == [false, false, false])
        let manual: [(PracticeTask.Field, [SolveAnswer])] = [
            (structured, [.choice(["A"], none: false), .order(["B", "A"]), .grid([[" "]])]),
            (structured, [.choice([], none: false), .order(["B", "A"]), .grid([["7"]])]),
            (solve(.init(prompt: "Value", input: .init(kind: .number, answers: []))), [.text("2")]),
            (solve(.init(prompt: "Value", input: .init(kind: .number, answers: ["2"]))), [.text("2x")]),
            (solve(.init(prompt: "Term", input: .init(kind: .term, answers: ["word"]))), [.text("synonym")]),
            (.matching(rows: ["Mia"], columns: ["A", "B"], key: []), [.text("0")]),
            (.matching(rows: ["Mia"], columns: ["A", "B"], key: [2]), [.text("0")]),
            (.matching(rows: ["Mia"], columns: ["A", "A"], key: [1]), [.text("0")]),
            (.matching(rows: ["Mia"], columns: ["A", "B"], key: [1]), [.text("")]),
            (.formula([.init(label: "f", denominator: "1", numeratorExamples: ["2x"])]), [.text("x+x")]),
            (.written, [.text("My explanation")])
        ]
        for (field, answers) in manual {
            let comparison = try fixture([field])
            comparison.answers = answers
            await comparison.submit()
            #expect(comparison.feedback?.marks == [])
            #expect(comparison.verdict == nil)
            await comparison.advance { _ in Issue.record("No verdict") }
            #expect(comparison.finished.isEmpty)
            comparison.verdict = .gotIt
            await comparison.advance { #expect($0.verdict == .gotIt) }
            #expect(comparison.ended)
        }
    }
}

extension PracticeSessionTests {
    @Test func contextIsDisplayOnly() throws {
        let session = try fixture([.written, .written])
        var task = session.tasks[0]
        let cite = "7. Chapter 4.2, Problem 6, p. 122"
        let stem = #"Evaluate \(r^2\) below."#
        task.facts = "Page 2\n\n" + cite + "\n" + stem
        #expect(PracticePresentation.context(task) == stem)
        #expect(task.facts.contains(cite))
        task.parts.removeLast()
        #expect(PracticePresentation.context(task).isEmpty)
        #expect(PracticePresentation.prompt(cite + "\n" + stem) == stem)
        for literal in [cite, "2. Compare Chapter 4.\nExplain.", cite + " when x = 2.\nExplain.", "See page 2.\nExplain."] {
            #expect(PracticePresentation.prompt(literal) == literal)
        }
        let item = try #require(session.current)
        #expect(!PracticePresentation.needsPage(item, comparison: .ready))
        #expect(PracticePresentation.needsPage(item, comparison: .missingContext))
    }

    @Test func exerciseKeyboardScopeAndBoundaries() async throws {
        let session = try fixture([.written, .written, .written], hideB: true)
        var commands = 0
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], editing: Bool = false, held: Bool = false) throws -> Bool {
            let text = code == Key.tab ? "\t" : "\r"
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: held, keyCode: code))
            return PracticePresentation.handleExerciseKey(key, editing: editing, session: session, select: { index, item in
                #expect(session.isCurrent(item))
                session.selectPart(index)
            }, perform: { _, _ in commands += 1 })
        }
        session.answers = [.text("First draft")]
        #expect(try !press(Key.returnKey, editing: true))
        #expect(try !press(Key.returnKey))
        #expect(try !press(Key.tab, .shift))
        #expect(try !press(Key.tab, .control))
        #expect(try press(Key.tab, held: true))
        #expect(session.current?.index == 0)
        #expect(try press(Key.tab, editing: true))
        #expect(session.current?.index == 2)
        #expect(try !press(Key.tab))
        session.answers = [.text("Last draft")]
        session.feedback = .init(marks: [true])
        #expect(try !press(Key.returnKey, .command))
        #expect(try !press(Key.returnKey, .shift))
        #expect(try !press(Key.returnKey, editing: true))
        #expect(try press(Key.returnKey, held: true))
        #expect(commands == 0)
        #expect(try press(Key.returnKey))
        #expect(try press(Key.enter))
        #expect(commands == 2)
        #expect(try press(Key.tab, .shift))
        #expect(session.current?.index == 0 && session.answers == [.text("First draft")])
        #expect(try press(Key.tab))
        #expect(session.result == .correct && session.answers == [.text("Last draft")])
        session.feedback = .init(marks: [true, false])
        #expect(try !press(Key.returnKey))
        session.saving = true
        #expect(try !press(Key.tab, .shift))
        #expect(session.current?.index == 2 && session.position == 0)
    }

    @Test func singlePartTabUsesStandardFocusTraversal() throws {
        let session = try fixture([.written])
        for flags: NSEvent.ModifierFlags in [[], .shift] {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: Key.tab))
            let handled = PracticePresentation.handleExerciseKey(key, editing: true, session: session,
                select: { _, _ in Issue.record("No adjacent part") }, perform: { _, _ in Issue.record("No grade") })
            #expect(!handled && session.position == 0)
        }
    }

    @Test func escapeClearsEditorWithoutChangingPractice() async throws {
        let app = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 640, height: 440), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        let session = try fixture([.written])
        session.answers = [.text("draft")]
        let host = NSHostingView(rootView: KeyMonitor(handler: PracticePresentation.handleEscape))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }
        let editor = NSTextView(frame: .init(x: 0, y: 0, width: 240, height: 180))
        host.addSubview(editor)
        editor.string = "draft"
        func escape() throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: Key.escape))
            try #require(event.window === window)
            app.sendEvent(event)
        }
        for _ in 0..<2 {
            try #require(window.makeFirstResponder(editor))
            try escape()
            #expect(window.firstResponder !== editor && editor.string == "draft")
            try escape()
            #expect(!session.ended && session.finished.isEmpty && session.answers == [.text("draft")])
            await session.submit()
            session.revise()
        }
    }
}
