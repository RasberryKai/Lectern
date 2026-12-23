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
