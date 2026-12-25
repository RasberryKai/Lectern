import PDFKit
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor struct PracticePartEditTests {
    @Test func liveProjection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Synthetic")
        let doc = PDFDocument()
        doc.insert(PDFPage(), at: 0)
        let data = try #require(doc.dataRepresentation())
        var sheet = PracticeFile(name: "Graphs", kind: .exercises, questions: [
            .init(page: 1, text: "Read the graphs. (a) Count trees. (b) Count cars. (c) Count buses.", type: "Exercise")
        ], pageCount: 1, digest: PromptBuilder.hash(data))
        var layout = ExerciseLayout(partStarts: ["(a) Count trees", "(b) Count cars", "(c) Count buses"], mathSpans: [])
        let boxes = (0...3).map { FigureBox(page: 1, part: $0, x: 0.1, y: 0.05 + Double($0) * 0.2, width: 0.3, height: 0.15) }
        layout.figures = boxes
        sheet.layouts = [0: layout]
        sheet.review = .init(finished: true)
        let refs = boxes.map { PracticeFigure(file: sheet, index: 0, box: $0, adjusted: false) }
        sheet.review?.figures = [0: refs]
        let file = sheet
        let skill = TopicMap.Part(title: "Count", sources: [])
        let topic = TopicMap.Topic(title: "Counts", parts: [skill])
        _ = try await store.addPractice([(file, data)], moduleID: module.id)
        let start = try await store.changeWorkspace(module.id) { @Sendable value, _ in
            var map = TopicMap()
            map.contents.topics = [topic]
            map.contents.evidence = [.init(fileID: file.id, question: 1, partID: skill.id)]
            value.map = map
        }
        let pilot = try #require(PracticePilot.template(topicID: topic.id, file: file, workspace: start))
        let source = try #require(try pilot.material(in: start).first)
        try #require(source.parts.count == 3)
        let response = PracticeAttempt.Response(answers: [.text("old")], verdict: .missed, helped: false)
        let old = PracticeAttempt(sessionID: UUID(), scope: .topic(topic.id), task: source,
                                  responses: Array(repeating: response, count: 3))
        let controller = TopicController(moduleID: module.id)
        controller.workspace = try await store.savePracticeAttempt(old, moduleID: module.id, revision: start.revision, pilot: pilot)
        let prior = controller.workspace
        let opened = try await PracticeSession.openTopic(topic.id, store: store, controller: controller)
        #expect(opened == nil)
        let session = try PracticeSession.sheet(pilot, topicID: topic.id, workspace: controller.workspace)
        func propose(_ command: String) throws -> PartProposal {
            try PartProposal(command: command, task: #require(session.current).task, revision: controller.workspace.revision)
        }
        func edit(_ command: String) async throws {
            try await session.apply(propose(command), controller: controller, store: store)
        }
        session.answers = [.text("a")]
        await session.submit()
        session.verdict = .gotIt
        await session.advance { _ in Issue.record("Premature save") }
        session.selectPart(2)
        session.answers = [.text("draft C")]
        let stale = try propose("hide part a")
        try await edit("I don’t like part B. Throw that out.")
        var item = try #require(session.current)
        #expect(item.index == 2 && item.task.visibleParts == [0,2])
        #expect(session.visuals(item, file: file).images == [refs[0], refs[3]])
        #expect(session.answers == [.text("draft C")])
        do { try await session.apply(stale, controller: controller, store: store); Issue.record("Accepted stale edit") }
        catch LectureError.staleSnapshot {}
        try await edit("undo")
        #expect(session.current?.task.visibleParts == [0,1,2])
        #expect(session.answers == [.text("draft C")])
        try await edit("hide B")
        try await edit("hide A")
        item = try #require(session.current)
        #expect(item.task.visibleParts == [2] && PracticePresentation.context(item.task) == "Read the graphs.")
        #expect(session.visuals(item, file: file).images == [refs[0], refs[3]])
        #expect(throws: (any Error).self) { try propose("remove C") }
        try await edit("restore part a")
        #expect(controller.workspace.practice == prior.practice && controller.workspace.files == prior.files)
        #expect(try await store.practicePDF(moduleID: module.id, file: file) == data)
        let staleAttempt = PracticeAttempt(sessionID: UUID(), scope: .topic(topic.id), task: source,
                                           responses: Array(repeating: response, count: 3))
        do {
            _ = try await store.savePracticeAttempt(staleAttempt, moduleID: module.id, revision: controller.workspace.revision, pilot: pilot)
            Issue.record("Accepted unprojected attempt")
        } catch LectureError.staleSnapshot {}
        await session.submit()
        session.verdict = .gotIt
        await session.advance { attempt in
            controller.workspace = try await store.savePracticeAttempt(attempt, moduleID: module.id,
                                                                        revision: controller.workspace.revision, pilot: pilot)
        }
        let history = try #require(controller.workspace.practice?.attempts)
        #expect(history.count == 2 && history.first == old)
        #expect(history.last?.sourceParts == [0,2] && history.last?.responses.last?.answers == [.text("draft C")])
        let reopened = try await PracticeSession.openTopic(topic.id, store: store, controller: controller)
        #expect(reopened == nil)
        let fresh = try PracticeSession.sheet(pilot, topicID: topic.id, workspace: controller.workspace)
        #expect(fresh.current?.task.visibleParts == [0,2])
        let restore = try PartProposal(command: "restore b", task: #require(fresh.current).task, revision: controller.workspace.revision)
        try await fresh.apply(restore, controller: controller, store: store)
        #expect(fresh.current?.task.visibleParts == [0,1,2])
        #expect(controller.workspace.practice?.attempts == history)
        var single = source
        single.parts = [source.parts[0]]
        #expect(throws: (any Error).self) { try PartProposal(command: "remove A", task: single, revision: 0) }
        #expect(throws: (any Error).self) { try PartProposal(command: "remove B and C", task: source, revision: 0) }
        var dependent = source
        dependent.parts[2].prompt = "Use the result from (b)."
        #expect(throws: (any Error).self) { try PartProposal(command: "remove B", task: dependent, revision: 0) }
    }
}
