import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct TopicSourceFixtureTests {
    /// A disposable, labelled PDF for verifying physical page numbers in both viewers.
    private func pdf(_ name: String, count: Int) throws -> Data {
        let document = PDFDocument()
        for number in 1...count {
            let page = PDFPage()
            let size = count > 3 ? CGSize(width: 720, height: 405) : CGSize(width: 540, height: 720)
            page.setBounds(CGRect(origin: .zero, size: size), for: .mediaBox)
            let label = PDFAnnotation(bounds: CGRect(x: 32, y: 120, width: 470, height: 240),
                                      forType: .freeText, withProperties: nil)
            label.contents = "\(name) · Page \(number)\n\nHow does a reward affect effort?\nCompare expectations, outcomes and incentives."
            label.font = .systemFont(ofSize: 22)
            page.addAnnotation(label)
            document.insert(page, at: number - 1)
        }
        return try #require(document.dataRepresentation())
    }

    @Test func mixedTopicSources() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        var root = temp.appendingPathComponent("Library")
        if let location = ProcessInfo.processInfo.environment["LECTERN_SOURCE_QA_FIXTURE"] {
            let fixture = URL(fileURLWithPath: location).resolvingSymlinksInPath()
            root = fixture.appendingPathComponent("Library")
            try #require(fixture.deletingLastPathComponent().lastPathComponent == "fixtures")
            try #require(fixture.lastPathComponent.count == 64)
            try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Organizational Behavior")
        var map = TopicMap()
        var pages: [TopicMap.Page] = []
        for (name, count) in [("OB 2", 16), ("OB 3", 4)] {
            let url = temp.appendingPathComponent(name + ".pdf")
            try pdf(name, count: count).write(to: url)
            let row = try await store.importPDF(from: url, moduleID: module.id)
            map.readings[row.id] = .init(digest: try LibraryLayout.assetHash(url), skills: [])
            pages += (2...count).map { TopicMap.Page(lectureID: row.id, page: $0) }
        }
        let examData = try pdf("Old exam", count: 3)
        let exam = PracticeFile(name: "Old exam", kind: .exam, questions: [
            .init(page: 2, text: "Compare expectations.", type: "Case", marks: 10),
            .init(page: 2, text: "Identify the incentive.", type: "Multiple choice", marks: 1),
            .init(page: 3, text: "Define personality.", type: "Definition")
        ], pageCount: 3, digest: PromptBuilder.hash(examData))
        let notesData = try pdf("Notes", count: 3)
        let notes = PracticeFile(name: "Notes", kind: .other, questions: [], pageCount: 3,
                                 digest: PromptBuilder.hash(notesData), notes: [.init(page: 3, text: "Rewards")])
        let exerciseData = try pdf("Tutorial", count: 2)
        let exercise = PracticeFile(name: "Tutorial", kind: .exercises, questions: [
            .init(page: 1, text: "Compare outcomes.", type: "Exercise")
        ], pageCount: 2, digest: PromptBuilder.hash(exerciseData))
        let saved = try await store.addPractice([(exam, examData), (notes, notesData), (exercise, exerciseData)], moduleID: module.id)
        map.material = Dictionary(uniqueKeysWithValues: saved.files.map { ($0.id, $0.kind) })
        var skill = TopicMap.Part(title: "Explain the relationship between effort and reward", sources: pages)
        skill.attach([.init(fileID: notes.id, page: 3)])
        let second = TopicMap.Part(title: "Compare incentives", sources: [pages[0]])
        map.contents.evidence = [
            .init(fileID: exam.id, question: 1, partID: skill.id),
            .init(fileID: exam.id, question: 2, partID: second.id),
            .init(fileID: exam.id, question: 3, partID: nil),
            .init(fileID: exercise.id, question: 1, partID: skill.id)
        ]
        let topic = TopicMap.Topic(title: "Motivation", parts: [skill, second])
        let old = TopicMap.Topic(title: "Legacy example", parts: [.init(title: "Explain outcomes", sources: [pages[1]])],
                                 detail: .init(explanation: "Outcome.", question: "Why?", answer: "Reward."))
        map.contents.topics = [topic, old]
        _ = try await store.publish(map, moduleID: module.id, revision: saved.revision)
        // The exercise is prepended, the shared exam page counted once, and notes appended.
        let provider = FakeAIProvider(responses: [.init(content: """
        {"explanation":"Rewards can change effort.","question":"When?","answer":"When the link is credible.",
         "sentences":[{"page":1,"text":"Skip practice."},{"page":2,"text":"The first slide links effort to reward."},
                      {"page":17,"text":"The second lecture compares outcomes."},{"page":21,"text":"Notes clarify the reward."}]}
        """)])
        let runner = JobRunner(store: store, providers: [provider])
        _ = try await runner.explainTopic(topic.id, in: module.id, backend: .claudeCLI, model: "opus")
        let reopened = try await store.workspace(module.id)
        let sentences = try #require(reopened.map?.topics.first?.detail?.sentences)
        #expect(sentences.map(\.source) == [pages[0], pages[15], .init(lectureID: notes.id, page: 3)])
        #expect(await provider.requests.count == 1)
    }
}
