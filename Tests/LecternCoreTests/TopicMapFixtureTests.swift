import Foundation
import PDFKit
import Testing
@testable import LecternCore

/// Sol can opt into a fresh slot. Normal test runs only create temporary libraries.
struct TopicMapFixtureTests {
    private func lecturePDF(_ url: URL, number: Int) throws {
        let pdf = PDFDocument()
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 640 + number, height: 480), for: .mediaBox)
        let note = PDFAnnotation(bounds: CGRect(x: 40, y: 220, width: 560, height: 180), forType: .freeText, withProperties: nil)
        note.contents = "FS \(number) · Accounting\nRecognise revenue. Split the price of a bundle.\nCalculate depreciation and compare methods.\nExample: a €120 asset is written off over three years."
        page.addAnnotation(note)
        pdf.insert(page, at: 0)
        try #require(pdf.write(to: url))
    }

    private func seed(_ root: URL) async throws {
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let exam = try ExamDate(date: Date().addingTimeInterval(35 * 86400), timeZone: .current)
        _ = try await store.createModule(Module(name: "Psychology & Organizational Behavior", plannedLectureCount: 12))
        let ready = try await store.createModule(Module(name: "Financial Accounting & Financial Statements", plannedLectureCount: 12, examDate: exam))
        let pending = try await store.createModule(name: "Business Law")
        let topics = ["Recognise revenue", "Write an asset down", "Read an income statement",
                      "Recognise liabilities and provisions", "Finance the operations", "Read a cash flow statement"]
        let titles = ["Set cost, life and residual value", "Compare depreciation methods", "Test an asset for impairment"]
        let responses = try topics.map { title in
            let skills = titles.map { TopicMap.Skill(topic: title, part: $0, pages: [1]) }
            return AIResponse(content: try PromptBuilder.json(["skills": skills]))
        }
        let provider = FakeAIProvider(responses: responses)
        let runner = JobRunner(store: store, providers: [provider])
        for number in 1...6 {
            let url = folder.appendingPathComponent("FS \(number).pdf")
            try lecturePDF(url, number: number)
            _ = try await store.importPDF(from: url, moduleID: ready.id)
            _ = try await store.importPDF(from: url, moduleID: pending.id)
            _ = try await runner.generateMap(ready.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
        }
        let batchRunner = JobRunner(store: store, providers: [FakeAIProvider(responses: responses)])
        let batch = try await batchRunner.generateMap(pending.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
        let current = try await store.workspace(ready.id)
        #expect(current.map?.topics.map(\.title) == topics)
        #expect(batch.map?.topics.map(\.title) == topics)
        #expect(await provider.requests.count == 6)
        _ = try await store.changeWorkspace(pending.id) { workspace, _ in workspace = ModuleWorkspace() }
        var map = try #require(current.map)
        let first = map.topics[1].parts[1].id
        let question = PracticeFile.Question(page: 1, text: "Compare depreciation methods for 8 marks", type: "Calculation", marks: 8)
        let extra = PracticeFile.Question(page: 1, text: "Explain hedge accounting", type: "Explanation")
        let url = folder.appendingPathComponent("Old exam 2024.pdf")
        try lecturePDF(url, number: 7)
        let data = try Data(contentsOf: url)
        let file = PracticeFile(name: "Old exam 2024", kind: .exam, questions: [question, extra], pageCount: 1, digest: PromptBuilder.hash(data))
        let saved = try await store.addPractice([(file, data)], moduleID: ready.id)
        let match = FakeAIProvider(responses: [.init(content: #"{"matches":[{"question":1,"part":"\#(first)"},{"question":2,"part":""}]}"#)])
        let matching = JobRunner(store: store, providers: [match])
        let updated = try await matching.generateMap(ready.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
        map = try #require(updated.map)
        #expect(map.focus(files: saved.files).first?.title == topics[1])
        #expect(map.evidence.filter { $0.partID == nil }.count == 1)
        #expect(map.topics.count == 6)
        _ = try await store.setPracticeKind(.exercises, moduleID: ready.id, fileID: file.id)
        let corrected = try await matching.generateMap(ready.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
        #expect(corrected.map?.focus(files: corrected.files).isEmpty == true)
        _ = try await store.setPracticeKind(.exam, moduleID: ready.id, fileID: file.id)
        let final = try await matching.generateMap(ready.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
        #expect(await match.requests.count == 1)
        for i in map.topics.indices {
            for j in map.topics[i].parts.indices {
                map.contents.topics[i].parts[j].detail = .init(explanation: "All methods write off the same total. They differ in when.",
                    question: "What is the annual charge on a €120 asset used for three years?",
                    answer: "With straight-line depreciation and no residual value, €120 divided by 3 gives €40.")
            }
        }
        map.messages = ["What does the exam ask?", "Compare depreciation methods for 8 marks."]
        _ = try await store.publish(map, moduleID: ready.id, revision: final.revision)
        try await seedLargeMap(store, pdf: folder.appendingPathComponent("FS 1.pdf"))
    }

    /// As big as a real two-course map, with nothing explained yet.
    private func seedLargeMap(_ store: LibraryStore, pdf: URL) async throws {
        let module = try await store.createModule(name: "Large topic map")
        _ = try await store.importPDF(from: pdf, moduleID: module.id)
        let skills = (1...110).flatMap { topic in
            (1...5).map { TopicMap.Skill(topic: "Topic \(topic)", part: "Part \($0) of topic \(topic)", pages: [1]) }
        }
        let provider = FakeAIProvider(responses: [.init(content: try PromptBuilder.json(["skills": skills]))])
        let result = try await JobRunner(store: store, providers: [provider])
            .generateMap(module.id, backend: .claudeCLI, model: "opus") { _, _, _ in }
        #expect(result.map?.topics.count == 110)
    }

    @Test func incrementalAndBatchAgreeOnSixLectures() async throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        if let location = ProcessInfo.processInfo.environment["LECTERN_TOPIC_QA_FIXTURE"] {
            let fixture = URL(fileURLWithPath: location).resolvingSymlinksInPath()
            let root = fixture.appendingPathComponent("Library")
            try #require(fixture.deletingLastPathComponent().lastPathComponent == "fixtures")
            try #require(fixture.lastPathComponent.count == 64)
            try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
            try await seed(root)
            try Data().write(to: root.appendingPathComponent("lectern-ask-fixture"), options: .withoutOverwriting)
        } else {
            try await seed(temporary)
        }
    }
}
