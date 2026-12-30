import Foundation
import Testing
@testable import LecternCore
@testable import LecternApp

@MainActor
struct KnowledgeProseTests {
    @Test func wrappedHighlightsKeepOneButtonAndRealNoteIdentities() throws {
        let first = ModuleNote(text: "Full wording", source: "Slide 3", evidence: ["Slide 3"])
        let second = ModuleNote(text: "More wording", source: "Slide 4", evidence: [])
        let sentence = KnowledgeSentence(paragraph: 0, before: "Your exam includes ",
            highlight: "commercial law and corporate law in the same paper", after: ".", notes: [first, second])
        let last = KnowledgeSentence(paragraph: 1, highlight: "📚 Bücher", after: ".", notes: [first])
        for (many, narrow, size, line) in [(false, false, 23, 37), (true, false, 18, 30), (true, true, 20, 34)] {
            let metrics = KnowledgeMetrics(many: many, narrow: narrow)
            #expect(metrics.size == CGFloat(size))
            #expect(metrics.line == CGFloat(line))
            let layout = KnowledgeTypeset([sentence, last], width: 230, metrics: metrics)
            let group = try #require(layout.clauses.first)
            #expect(group.sentence.noteIDs == [first.id, second.id])
            #expect(group.lines.count >= 2)
            #expect(group.words.filter(\.emphasized).map(\.text).joined(separator: " ") == sentence.highlight)
            #expect(layout.clauses[1].words.map(\.text) == ["📚", "Bücher", "."])
            #expect(layout.clauses[1].bounds.minY > group.bounds.maxY)
            #expect(group.lines.allSatisfy { $0.minX >= -4 && $0.maxX <= 234 })
        }
    }
}

extension KnowledgeProseTests {
    @Test func switchingModulesDuringDebounceKeepsFailuresAndTextSeparate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let a = try await store.createModule(name: "Cases")
        let b = try await store.createModule(name: "Accounting")
        let empty = try await store.createModule(name: "Empty")
        let edit = try #require(try await store.changeNotes(moduleID: a.id, edits: [.init(text: "Short cases.")],
                                                           source: "Exam", evidence: []))
        try await store.changeNotes(moduleID: b.id, edits: [.init(text: "Use euros.")], source: "Exam", evidence: [])
        let provider = FakeAIProvider(responses: [.init(content: """
            {"sentences":[{"before":"","highlight":"Short cases","after":".","paragraph":0,
            "noteIDs":["\(edit.notes[0].id)"]}]}
            """)])
        let app = AppModel(store: store, fixtureProviders: [provider])
        try await app.reloadNow()
        let cases = try #require(app.module(a.id))
        app.notesModuleID = a.id
        app.knowledgeWriter.update(cases, app: app)
        app.knowledgeWriter.update(cases, app: app)
        app.notesModuleID = empty.id
        app.knowledgeWriter.open(empty, app: app)
        for _ in 0..<100 {
            if app.module(a.id)?.knowledgeText.hasPreviousText == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(app.module(a.id)?.knowledgeText.sentences.first?.highlight == "Short cases")
        #expect(app.module(empty.id)?.knowledgeText.sentences.isEmpty == true)
        #expect(await provider.requests.count == 1)
        app.notesModuleID = b.id
        app.knowledgeWriter.open(try #require(app.module(b.id)), app: app)
        for _ in 0..<100 {
            if app.knowledgeWriter.failed.contains(b.id) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(app.knowledgeWriter.failed == [b.id])
        #expect(app.module(b.id)?.knowledgeText.sentences.first?.highlight == "Use euros.")
        #expect(app.module(a.id)?.knowledgeText.pending.isEmpty == true)
        #expect(await provider.requests.count == 2)
    }
}

extension KnowledgeProseTests {
    @Test func receiptOnlyReplacesTheRedundantAcknowledgement() {
        #expect(TopicAskPanel.isNoteAcknowledgement(" Noted.\n"))
        #expect(!TopicAskPanel.isNoteAcknowledgement("Noted. The exam is in June."))
        #expect(!TopicAskPanel.isNoteAcknowledgement("Please review the new timing."))
    }
}
