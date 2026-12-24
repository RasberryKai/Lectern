import Foundation
import CoreText
import PDFKit
import Testing
@testable import LecternCore

struct PracticeImportTests {
    private let good = AIResponse(content: #"{"kind":"Exam","questions":[{"page":1,"text":"Find x","type":"Calculation","marks":null}]}"#)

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
            return AIResponse(content: #"{"kind":"Exam","questions":[]}"#)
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
    private var reading: AIResponse {
        .init(content: #"{"kind":"Exercises","questions":[{"page":1,"text":"A pool has 3 disks. (a) Draw two. (b) Evaluate t² + 4 today. (c) Repeat t² + 4 twice. (d) Refer to (a) and comment.","type":"Task","marks":3,"partStarts":[],"mathSpans":[]},{"page":1,"text":"Report 9.","type":"Task","marks":null,"partStarts":[],"mathSpans":[]}]}"#)
    }
    private var correction: AIResponse {
        .init(content: #"{"missingQuestions":false,"missingPages":[],"checks":[{"number":1,"decision":"correct","needsPage":false,"partStarts":["(a) Draw","(b) Evaluate","(c) Repeat","(d) Refer"],"mathSpans":["t² + 4","t² + 4","bad span"]},{"number":2,"decision":"confirm","needsPage":true,"partStarts":[],"mathSpans":[]}]}"#)
    }

    @Test func checkedImportPersistsAndKeepsSourceIdentity() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, urls) = try await fixture(root)
        let provider = FakeAIProvider(responses: [reading, correction])
        let runner = JobRunner(store: store, providers: [provider])
        let saved = try await runner.importPractice([urls[0], urls[0]], moduleID: id, backend: .claudeCLI, model: "test")
        let file = try #require(saved.files.first)
        #expect(file.formattedCount == 2 && file.review?.finished == true && saved.files.count == 1)
        #expect(file.questions.first?.marks == 3)
        let skill = TopicMap.Part(title: "Draw", sources: [])
        let topic = TopicMap.Topic(title: "Sampling", parts: [skill])
        let linked = try await store.changeWorkspace(id) { value, _ in
            var map = TopicMap()
            map.contents.topics = [topic]
            map.contents.evidence = [1,2].map { .init(fileID: file.id, question: $0, partID: skill.id) }
            value.map = map
        }
        var original = linked
        original.files[0].layouts = nil
        original.files[0].review = nil
        var pilot = try #require(PracticePilot.template(topicID: topic.id, file: original.files[0], workspace: original))
        let before = try pilot.material(in: original)
        let tasks = try pilot.material(in: linked)
        #expect(tasks.map(\.id) == before.map(\.id))
        #expect(tasks[0].parts.count == 4 && tasks[0].parts.last?.prompt == "Refer to (a) and comment.")
        #expect(tasks[0].parts.filter { $0.prompt.contains(#"\(t^{2} + 4\)"#) }.count == 2)
        #expect(tasks[1].requiresOriginal == true)
        pilot.entries[0].verified = true
        pilot.entries[0].solution = "Supplied"
        #expect(try pilot.material(in: linked)[0].parts.count == 1)
        let reopened = try await LibraryStore(rootURL: root).workspace(id)
        #expect(reopened == linked)
        _ = try await runner.reviewExercises(reopened.files[0], moduleID: id, backend: .claudeCLI, model: "test")
        let requests = await provider.requests
        try #require(requests.count == 2)
        #expect(requests[0].pdf != nil && requests[0].pdf == requests[1].pdf)
        #expect(requests[1].prompt.contains("3 disks") && requests[1].prompt.contains("draft="))
    }

    @Test func cancelledBetweenPassesThenRetryWithoutDuplicate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, urls) = try await fixture(root)
        let provider = FakeAIProvider(responses: [reading, correction])
        let runner = JobRunner(store: store, providers: [provider])
        let task = Task {
            try await runner.importPractice([urls[0]], moduleID: id, backend: .claudeCLI, model: "test") { event in
                if case .saved = event { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        let partial = try await store.workspace(id)
        #expect(partial.files[0].interrupted && !partial.files[0].needsPreparation)
        #expect(await provider.requests.count == 1)
        let complete = try await runner.importPractice([urls[0]], moduleID: id, backend: .claudeCLI, model: "test")
        #expect(complete.files.count == 1 && complete.files[0].questions == partial.files[0].questions)
        #expect(complete.files[0].id == partial.files[0].id && complete.files[0].review?.finished == true)
        #expect(await provider.requests.count == 2)
    }

    @Test func reorderedCheckDoesNotOverwriteDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, urls) = try await fixture(root)
        let bad = #"{"missingQuestions":false,"checks":[{"number":2,"decision":"choices","needsPage":false},{"number":1,"decision":"extra","needsPage":true}]}"#
        let provider = FakeAIProvider(responses: [reading, .init(content: bad)])
        let runner = JobRunner(store: store, providers: [provider])
        await #expect(throws: PracticeImportFailure.self) {
            _ = try await runner.importPractice([urls[0]], moduleID: id, backend: .claudeCLI, model: "test")
        }
        let file = try #require(try await store.workspace(id).files.first)
        #expect(file.interrupted && file.review?.raw.isEmpty == true && file.questions.count == 2)
        #expect(await provider.requests.count == 2)
    }

    @Test(arguments: ["Q2. How many beads remain?", "Continuation without an identity."])
    func omittedPageUsesOnlyIndependentPDFText(_ second: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, urls) = try await fixture(root)
        var box = CGRect(x: 0, y: 0, width: 500, height: 500)
        let context = try #require(CGContext(urls[0] as CFURL, mediaBox: &box, nil))
        for line in ["Q1. Count beads?", second] {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 20, y: 320)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line)), context)
            context.endPDFPage()
        }
        context.closePDF()
        let draft = #"{"kind":"Exercises","questions":[{"page":1,"text":"Q1. Count beads?","type":"Task","partStarts":[],"mathSpans":[]}]}"#
        let report = #"{"missingQuestions":true,"missingPages":[2],"checks":[{"number":1,"decision":"confirm","needsPage":false,"partStarts":[],"mathSpans":[]}]}"#
        let provider = FakeAIProvider(responses: [.init(content: draft), .init(content: report)])
        let runner = JobRunner(store: store, providers: [provider])
        let saved = try await runner.importPractice([urls[0], urls[0]], moduleID: id, backend: .claudeCLI, model: "test")
        let requests = await provider.requests
        try #require(requests.count == 2)
        let source = try #require(requests[1].pdf)
        #expect(!requests[1].prompt.contains(second))
        #expect(PDFDocument(data: source)?.page(at: 1)?.string == second)
        let file = try #require(saved.files.first)
        #expect(saved.files.count == 1 && file.questions.first?.text == "Q1. Count beads?")
        if second.hasPrefix("Q2.") {
            #expect(file.questions.map(\.page) == [1,2] && file.questions.last?.text == second)
            #expect(file.review?.missing == false)
        } else {
            #expect(file.questions.count == 1 && file.review?.missing == true)
        }
        #expect(try await store.workspace(id) == saved)
    }

    @Test func longSheetReviewsEveryWindowAndResumes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, urls) = try await fixture(root)
        let pdf = PDFDocument()
        for n in 0..<18 { pdf.insert(PDFPage(), at: n) }
        try #require(pdf.write(to: urls[0]))
        let questions = (1...18).map { #"{"page":\#($0),"text":"Count \#($0) tiles.","type":"Task","partStarts":[],"mathSpans":[]}"# }
        var replies = [AIResponse(content: #"{"kind":"Exercises","questions":[\#(questions.joined(separator: ","))]}"#)]
        for range in [1...8, 9...16, 17...18] {
            let checks = range.map { #"{"number":\#($0),"decision":"confirm","needsPage":false,"partStarts":[],"mathSpans":[]}"# }
            replies.append(.init(content: #"{"missingQuestions":false,"missingPages":[],"checks":[\#(checks.joined(separator: ","))]}"#))
        }
        let provider = FakeAIProvider(responses: replies)
        let runner = JobRunner(store: store, providers: [provider])
        let task = Task {
            try await runner.importPractice([urls[0]], moduleID: id, backend: .claudeCLI, model: "test") { event in
                if case .checking(_, let value, _, _) = event, value.files.first?.review?.completed == 1 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        let saved = try await runner.importPractice([urls[0]], moduleID: id, backend: .claudeCLI, model: "test")
        #expect(saved.files.first?.review?.completed == 3)
        let requests = await provider.requests
        #expect(requests.compactMap { $0.pdf.flatMap { PDFDocument(data: $0)?.pageCount } } == [18,9,10,3])
    }
}

extension PracticeImportTests {
    @Test func reviewerRejectsChoiceSplittingAndKeepsValidDraftOnBadCorrection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, id, urls) = try await fixture(root)
        let draft = #"{"kind":"Exercises","questions":[{"page":1,"type":"Task","text":"Pick: (a) Low (b) High","partStarts":["(a) Low","(b) High"],"mathSpans":[]},{"page":1,"type":"Task","text":"Roll twice. (a) Count. (b) Repeat.","partStarts":["(a) Count","(b) Repeat"],"mathSpans":[]}]}"#
        let report = #"{"missingQuestions":false,"missingPages":[],"checks":[{"number":1,"decision":"choices","needsPage":false,"partStarts":[],"mathSpans":[]},{"number":2,"decision":"correct","needsPage":false,"partStarts":["(b) Repeat","(a) Count"],"mathSpans":[]}]}"#
        let provider = FakeAIProvider(responses: [.init(content: draft), .init(content: report)])
        let runner = JobRunner(store: store, providers: [provider])
        let result = try await runner.importPractice([urls[0]], moduleID: id, backend: .claudeCLI, model: "test")
        let file = try #require(result.files.first)
        #expect(file.review?.raw == [0] && file.review?.uncertain == [1])
        #expect(file.layouts?[1]?.project(file.questions[1])?.prompts == ["Count.", "Repeat."])
        #expect(await provider.requests.count == 2)
    }
}
