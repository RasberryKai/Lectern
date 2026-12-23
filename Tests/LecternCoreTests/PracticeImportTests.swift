import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct PracticeImportTests {
    private let good = AIResponse(content: #"{"kind":"Exercises","questions":[{"page":1,"text":"Find x","type":"Calculation","marks":null}]}"#)

    private func fixture(_ root: URL) async throws -> (LibraryStore, UUID, [URL]) {
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let id = try await store.createModule(name: "Synthetic practice").id
        let urls = try (1...11).map { i in
            let url = root.appendingPathComponent("assignments \(i) english.pdf")
            let pdf = PDFDocument(), page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: 400 + i, height: 600), for: .mediaBox)
            pdf.insert(page, at: 0)
            try #require(pdf.write(to: url))
            return url
        }
        return (store, id, urls)
    }

    @Test func elevenFilesKeepSuccessfulReadsAndRetryOnlyFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, urls) = try await fixture(root)
        var replies = Array(repeating: good, count: 12)
        replies[5] = AIResponse(content: "{}")
        let provider = FakeAIProvider(responses: replies)
        let runner = JobRunner(store: store, providers: [provider])
        await #expect(throws: (any Error).self) {
            _ = try await runner.importPractice(urls, moduleID: id, backend: .claudeCLI, model: "test")
        }
        let saved = try await LibraryStore(rootURL: root).workspace(id)
        #expect(saved.files.count == 10)
        #expect(await provider.requests.count == 11)
        for file in saved.files {
            #expect(file.name != "assignments 6 english")
            _ = try await store.practicePDF(moduleID: id, file: file)
        }
        let retried = try await runner.importPractice(urls, moduleID: id, backend: .claudeCLI, model: "test")
        #expect(retried.files.map(\.name) == urls.map { $0.deletingPathExtension().lastPathComponent })
        #expect(try await LibraryStore(rootURL: root).workspace(id).files == retried.files)
        #expect(await provider.requests.count == 12)
    }

    @Test func selectedDuplicatesKeepFirstOccurrenceAndUnrelatedFilesKeepRelativeOrder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, urls) = try await fixture(root)
        let provider = FakeAIProvider(responses: Array(repeating: good, count: 5))
        let runner = JobRunner(store: store, providers: [provider])
        let original = try await runner.importPractice(Array(urls.prefix(4)), moduleID: id, backend: .claudeCLI, model: "test")
        let selection = [urls[3], urls[1], urls[3], urls[4]]
        let result = try await runner.importPractice(selection, moduleID: id, backend: .claudeCLI, model: "test")
        try #require(result.files.count == 5)
        #expect(result.files == [original.files[3], original.files[1], result.files[2], original.files[0], original.files[2]])
        #expect(result.files[2].name == "assignments 5 english")
        #expect(try await LibraryStore(rootURL: root).workspace(id).files == result.files)
        #expect(await provider.requests.count == 5)
    }

    private actor LimitProvider: AIProvider {
        nonisolated let backend = AIBackend.claudeCLI
        private(set) var count = 0
        let reason: String
        init(_ reason: String) { self.reason = reason }

        func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
            count += 1
            if count == 2 { throw AIError.limit(reason) }
            return AIResponse(content: #"{"kind":"Exercises","questions":[]}"#)
        }
    }

    @Test(arguments: ["Rate limit exceeded", "Codex exceeded the 1200 second time limit."])
    func providerLimitStopsBatchWithoutLosingSavedFiles(_ reason: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, urls) = try await fixture(root)
        let provider = LimitProvider(reason)
        let runner = JobRunner(store: store, providers: [provider])
        do {
            _ = try await runner.importPractice(urls, moduleID: id, backend: .claudeCLI, model: "test")
            Issue.record("Expected a provider limit")
        } catch let failure as PracticeImportFailure {
            #expect(failure.stopped && failure.unattempted == 9)
            #expect(failure.failures == ["assignments 2 english.pdf: \(reason)"])
        }
        #expect(await provider.count == 2)
        #expect(try await store.workspace(id).files.count == 1)
        let result = try await runner.importPractice(urls, moduleID: id, backend: .claudeCLI, model: "test")
        #expect(result.files.count == 11)
        #expect(await provider.count == 12)
    }
}

extension PracticeImportTests {
    @Test func indexAndRetryOnlyUnverifiedQuestions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, urls) = try await fixture(root)
        let reading = #"{"kind":"Exercises","questions":[{"page":1,"text":"A pool has 3 disks. (a) Draw two. (b) Refer to (a) and comment.","type":"Task","marks":3,"partStarts":["(a) Draw","(b) Refer"],"mathSpans":[]},{"page":1,"text":"Report 9.","type":"Task","marks":null,"partStarts":false}]}"#
        let provider = FakeAIProvider(responses: [.init(content: reading), .init(content: #"{"formats":[{"number":2,"partStarts":[],"mathSpans":[]}]}"#)])
        let runner = JobRunner(store: store, providers: [provider])
        let saved = try await runner.importPractice([urls[0]], moduleID: id, backend: .claudeCLI, model: "test")
        let file = try #require(saved.files.first)
        #expect(file.formattedCount == 1)
        #expect(file.questions.first?.marks == 3)
        let skill = TopicMap.Part(title: "Draw", sources: [])
        let topic = TopicMap.Topic(title: "Sampling", parts: [skill])
        let linked = try await store.changeWorkspace(id) { value, _ in
            var map = TopicMap()
            map.contents.topics = [topic]
            map.contents.evidence = [1,2].map { .init(fileID: file.id, question: $0, partID: skill.id) }
            value.map = map
        }
        var pilot = try #require(PracticePilot.template(topicID: topic.id, file: file, workspace: linked))
        let before = try pilot.material(in: linked)
        #expect(before[0].parts.map(\.prompt) == ["Draw two.", "Refer to (a) and comment."])
        let after = try await runner.formatExercises(file, moduleID: id, backend: .claudeCLI, model: "test")
        #expect(after.map == linked.map && after.practice == linked.practice)
        #expect(after.files[0].questions == file.questions && after.files[0].formattedCount == 2)
        #expect(try pilot.material(in: after).map(\.id) == before.map(\.id))
        pilot.entries[0].verified = true
        pilot.entries[0].solution = "Supplied"
        #expect(try pilot.material(in: after)[0].parts.count == 1)
        let requests = await provider.requests
        #expect(requests.count == 2)
        #expect(requests[0].outputSchemaOverride?.contains("partStarts") == true)
        #expect(requests[1].pdf == nil && requests[1].prompt.contains("Report 9.") && !requests[1].prompt.contains("3 disks"))
        #expect(try await LibraryStore(rootURL: root).workspace(id) == after)
    }

    @Test func cancelledBatchResumesWithoutReformattingSavedItems() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, urls) = try await fixture(root)
        let questions = (1...13).map { #"{"page":1,"text":"Count \#($0) tiles.","type":"Task"}"# }.joined(separator: ",")
        let layouts = (1...13).map { #"{"number":\#($0),"partStarts":[],"mathSpans":[]}"# }
        let provider = FakeAIProvider(responses: [
            .init(content: #"{"kind":"Exercises","questions":[\#(questions)]}"#),
            .init(content: #"{"formats":[\#(layouts.prefix(12).joined(separator: ","))]}"#),
            .init(content: #"{"formats":[\#(layouts[12])]}"#)
        ])
        let runner = JobRunner(store: store, providers: [provider])
        let saved = try await runner.importPractice([urls[0]], moduleID: id, backend: .claudeCLI, model: "test")
        let task = Task {
            try await runner.formatExercises(saved.files[0], moduleID: id, backend: .claudeCLI, model: "test") { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        let partial = try await store.workspace(id)
        #expect(partial.files[0].formattedCount == 12)
        let complete = try await runner.formatExercises(partial.files[0], moduleID: id, backend: .claudeCLI, model: "test")
        #expect(complete.files[0].formattedCount == 13)
        #expect(await provider.requests.count == 3)
    }
}
