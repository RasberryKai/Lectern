import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct SupplementTests {
    private let other = AIResponse(content: #"{"kind":"Other","questions":[],"notes":[{"page":2,"text":"Visual map of independent events"}]}"#)
    private let lecture = AIResponse(content: #"{"skills":[{"topic":"Probability","part":"Test independence","pages":[1]}]}"#)
    private let support = AIResponse(content: #"{"topics":[],"parts":[],"themes":[],"support":[{"note":1,"parts":[1,1,400]},{"note":9,"parts":[1]}]}"#)
    private let detail = AIResponse(content: #"{"explanation":"Compare joint and marginal probabilities.","question":"0.5 times 0.4?","answer":"0.2"}"#)

    private func setup(_ root: URL) async throws -> (LibraryStore, UUID, URL) {
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let id = try await store.createModule(name: "Methods").id
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        let source = root.appendingPathComponent("Lecture.pdf")
        try #require(pdf.write(to: source))
        _ = try await store.importPDF(from: source, moduleID: id)
        // No extractable text. A provider must receive the actual diagram page.
        let diagram = PDFPage()
        diagram.addAnnotation(PDFAnnotation(bounds: CGRect(x: 24, y: 120, width: 100, height: 100),
                                            forType: .circle, withProperties: nil))
        pdf.insert(diagram, at: 1)
        let url = root.appendingPathComponent("Map.pdf")
        try #require(pdf.write(to: url))
        return (store, id, url)
    }

    @Test func notesGuideGenerationWithSeparateProvenanceAndNoExamScore() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, url) = try await setup(root)
        let provider = FakeAIProvider(responses: [other, lecture, support, detail])
        let runner = JobRunner(store: store, providers: [provider])
        let imported = try await runner.importPractice([url], moduleID: id, backend: .claudeCLI, model: "test")
        let file = try #require(imported.files.first)
        #expect(file.kind == .other && file.questions.isEmpty)
        let result = try await runner.generateMap(id, backend: .claudeCLI, model: "test") { _,_,_ in }
        let map = try #require(result.map)
        let topic = try #require(map.topics.first)
        let skill = try #require(topic.parts.first)
        #expect(map.lectureCount == 1 && map.evidence.isEmpty && map.focus(files: result.files).isEmpty)
        #expect(skill.sources.count == 1 && skill.sources.first?.lectureID != file.id)
        #expect(skill.supportingPages == [.init(fileID: file.id, page: 2)])
        #expect(topic.lectures.count == 1 && topic.lectures.first?.pages == [1])
        _ = try await runner.explainTopic(topic.id, in: id, backend: .claudeCLI, model: "test")
        let cached = try await runner.generateMap(id, backend: .claudeCLI, model: "test", automatic: true) { _,_,_ in }
        #expect(cached.map?.topics.first?.detail?.answer == "0.2")
        #expect(try await LibraryStore(rootURL: root).workspace(id) == cached)
        let requests = await provider.requests
        try #require(requests.count == 4)
        #expect(requests[0].pdf == (try Data(contentsOf: url)))
        #expect(requests[0].prompt.contains("mind maps") && requests[0].prompt.contains("Other"))
        #expect(requests[1].prompt.contains("Visual map of independent events"))
        #expect(requests[2].pdf == nil && requests[2].prompt.contains("Visual map of independent events"))
        #expect(requests[3].prompt.contains("Lectures take precedence"))
        #expect(requests[3].pdf.flatMap(PDFDocument.init(data:))?.pageCount == 2)
        #expect(!requests.contains { $0.outputSchemaOverride == TopicMapPrompt.matches })
        let removed = try await store.setPracticeKind(nil, moduleID: id, fileID: file.id)
        #expect(removed.map?.topics[0].parts[0].supportingPages.isEmpty == true)
        #expect(removed.map?.topics[0].detail == nil)
        let refreshed = try await runner.generateMap(id, backend: .claudeCLI, model: "test") { _,_,_ in }
        let undone = try await store.acknowledgeMap(id, revision: refreshed.revision, undo: true)
        #expect(undone.map?.topics[0].parts[0].supportingPages.isEmpty == true)
        #expect(await provider.requests.count == 4)
    }

    @Test func addingAfterGenerationAndReclassifyingProtectsSkillsAndExamFocus() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, url) = try await setup(root)
        let seed = JobRunner(store: store, providers: [FakeAIProvider(responses: [lecture])])
        let first = try await seed.generateMap(id, backend: .claudeCLI, model: "test") { _,_,_ in }
        var map = try #require(first.map)
        map.contents.topics[0].pinned = true
        map.contents.topics[0].parts[0].edited = true
        map.contents.topics[0].detail = .init(explanation: "Old", question: "Q", answer: "A")
        let skill = map.topics[0].parts[0]
        _ = try await store.publish(map, moduleID: id, revision: first.revision)
        let exam = AIResponse(content: #"{"kind":"Exam","questions":[{"page":1,"text":"Evaluate independence","type":"Calculation","marks":2}],"notes":[]}"#)
        let match = AIResponse(content: #"{"matches":[{"question":1,"part":"\#(skill.id)"}]}"#)
        let provider = FakeAIProvider(responses: [other, support, exam, match, support, match, match])
        let runner = JobRunner(store: store, providers: [provider])
        func generate() async throws -> ModuleWorkspace {
            try await runner.generateMap(id, backend: .claudeCLI, model: "test", automatic: true) { _,_,_ in }
        }
        _ = try await runner.importPractice([url], moduleID: id, backend: .claudeCLI, model: "test")
        let updated = try await generate()
        let original = try #require(updated.files.first)
        let topic = try #require(updated.map?.topics.first)
        #expect(topic.id == map.topics[0].id && topic.pinned && topic.detail == nil)
        #expect(topic.parts[0].edited && topic.parts[0].id == skill.id && topic.parts[0].sources == skill.sources)
        #expect(topic.parts[0].supportingPages.first?.page == 2)
        _ = try await runner.reclassifyPractice(original, as: .exam, moduleID: id, backend: .claudeCLI, model: "test")
        let scored = try await generate()
        #expect(scored.map?.focus(files: scored.files).first?.id == topic.id)
        #expect(scored.map?.topics[0].parts[0].supportingPages.isEmpty == true)
        _ = try await runner.reclassifyPractice(scored.files[0], as: .other, moduleID: id, backend: .claudeCLI, model: "test")
        let notes = try await generate()
        #expect(notes.files[0].questions.isEmpty && notes.map?.evidence.isEmpty == true)
        #expect(notes.map?.focus(files: notes.files).isEmpty == true)
        #expect(notes.map?.topics[0].parts[0].supportingPages.first?.fileID == original.id)
        _ = try await runner.reclassifyPractice(notes.files[0], as: .exercises, moduleID: id, backend: .claudeCLI, model: "test")
        let exercises = try await generate()
        #expect(exercises.files[0].questions == scored.files[0].questions)
        #expect(exercises.map?.focus(files: exercises.files).isEmpty == true)
        let requests = await provider.requests
        #expect(requests.count == 6 && requests.compactMap(\.pdf).count == 2)
        #expect(requests.filter { $0.outputSchemaOverride == TopicMapPrompt.matches }.count == 2)
        let pending = try await runner.reclassifyPractice(exercises.files[0], as: .other, moduleID: id, backend: .claudeCLI, model: "test")
        _ = try await runner.reclassifyPractice(pending.files[0], as: .exercises, moduleID: id, backend: .claudeCLI, model: "test")
        let restored = try await generate()
        #expect(restored.map?.evidence.first?.partID == skill.id)
        #expect(await provider.requests.count == 7)
    }

    @Test func legacyFilesDecodeAndBadNotesNeverCommit() async throws {
        for kind in ["Exercises", "Exam"] {
            let json = #"{"id":"\#(UUID())","kind":"\#(kind)","name":"Sheet","questions":[],"pageCount":1,"digest":"legacy"}"#
            let file = try JSONDecoder().decode(PracticeFile.self, from: Data(json.utf8))
            #expect(file.kind.rawValue == kind && file.supplementalNotes.isEmpty)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, url) = try await setup(root)
        let provider = FakeAIProvider(responses: [
            .init(content: #"{"kind":"Other","questions":[],"notes":[{"page":3,"text":"Outside the PDF"}]}"#),
            .init(content: #"{"kind":"Other","questions":[],"notes":[]}"#)
        ])
        let runner = JobRunner(store: store, providers: [provider])
        for _ in 0..<2 {
            await #expect(throws: PracticeImportFailure.self) {
                _ = try await runner.importPractice([url], moduleID: id, backend: .claudeCLI, model: "test")
            }
        }
        #expect(try await store.workspace(id).files.isEmpty)
    }
}
