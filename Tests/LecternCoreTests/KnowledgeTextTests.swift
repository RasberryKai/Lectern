import Foundation
import Testing
@testable import LecternCore

struct KnowledgeTextTests {
    private func answer(_ phrase: String, _ ids: [Int]) throws -> AIResponse {
        let row: [String: Any] = ["paragraph": 0, "before": "", "highlight": phrase, "after": ".", "noteIDs": ids]
        let data = try JSONSerialization.data(withJSONObject: ["sentences": [row]])
        return AIResponse(content: String(decoding: data, as: UTF8.self))
    }

    @Test func longListCoversEveryCurrentIDOnceAndRejectsBadGroups() throws {
        var module = Module(name: "Cases")
        module.knowledge.notes = (1...120).map { ModuleNote(text: "Case \($0) on revenue", source: "Slide \($0)", evidence: []) }
        let ids = module.activeNotes.map(\.id)
        func result(_ ids: [Int], phrase: String = "Revenue") throws -> [KnowledgeSentence] {
            try KnowledgeTextAnswer(sentences: [.init(paragraph: 0, before: "", highlight: phrase,
                                                      after: ".", noteIDs: ids)]).merged(into: module)
        }
        let references = Array(1...120)
        let valid = try result(references)
        #expect(valid.count == 1 && valid[0].noteIDs == ids)
        let tail = Array(references.dropFirst())
        for group in [tail, references + [1], tail + [2], [], tail + [-1], tail + [0], tail + [121], tail + [Int.max]] {
            #expect(throws: AIError.self) { try result(group) }
        }
        for phrase in [" ", "Revenue is 9000", "Free calculators", "No revenue"] {
            #expect(throws: AIError.self) { try result(references, phrase: phrase) }
        }
        module.knowledge.text = valid + valid
        #expect(module.knowledgeText.pending == Set(ids))
        #expect(module.knowledgeText.sentences.map(\.noteIDs) == ids.map { [$0] })
    }

    @Test func examSummaryRepairsOnlyRejectedGroupsAndRestoresCanonicalIDs() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let notes = [
            "Understand the ideas, not paragraph numbers.", "Understand the law first for flashcards.",
            "Closed-book exam.", "You can’t take aids into the exam.",
            "40 multiple-choice questions and 2 cases.", "Aim for 10–15 minutes per case.",
            "Prioritize applying the law.", "Do not cite statute numbers.",
            "Sessions 1–3 cover cases.", "Sessions 4–5 are multiple choice only.",
            "Do not generate cases for these topics.", "Recap cases from Sessions 1–3 are valid.",
            "Session 6 materials are examples of case style, not a separate topic."
        ]
        let id = f.module.id
        try await f.store.changeNotes(moduleID: id, edits: notes.map { .init(text: $0) },
                                      source: "Module instructions", evidence: [], manual: true)
        let before = try await f.store.loadModule(moduleID: id)
        let first = AIResponse(content: """
        {"sentences":[
            {"paragraph":0,"before":"For flashcards, ","highlight":"understand the law","after":" and the ideas, not paragraph numbers.","noteIDs":[1,2]},
            {"paragraph":0,"before":"For your closed-book exam, ","highlight":"prioritize applying the law","after":" but you cannot take aids or cite statute numbers.","noteIDs":[3,4,7,8]},
            {"paragraph":1,"before":"","highlight":"400 multiple-choice questions and 2 cases","after":" with 10–15 minutes per case.","noteIDs":[5,6]},
            {"paragraph":2,"before":"For Sessions 1–3, ","highlight":"recap cases","after":" are valid.","noteIDs":[9,12]},
            {"paragraph":2,"before":"Sessions 4–5 are ","highlight":"multiple choice only","after":". Do not generate cases.","noteIDs":[10,11]},
            {"paragraph":2,"before":"Session 6 materials are ","highlight":"examples of case style","after":", not a separate topic.","noteIDs":[13]}
        ]}
        """)
        let provider = FakeAIProvider(responses: [first, try answer("40 multiple-choice questions and 2 cases with 10–15 minutes per case", [5, 6])])
        let runner = JobRunner(store: f.store, providers: [provider])
        try await runner.writeKnowledgeText(moduleID: id, backend: .claudeCLI, model: "opus")
        let requests = await provider.requests
        try #require(requests.count == 2)
        struct Reference: Decodable { let id: Int; let write: Bool }
        let payload = try #require(requests[1].prompt.components(separatedBy: "\nNotes: ").last?.split(separator: "\n").first)
        let refs = try JSONDecoder().decode([Reference].self, from: Data(payload.utf8))
        #expect(refs.filter(\.write).map(\.id) == [5, 6])
        let reopened = try await LibraryStore(rootURL: f.store.rootURL).loadModule(moduleID: id)
        let groups = reopened.knowledgeText.sentences
        #expect(reopened.activeNotes == before.activeNotes)
        #expect(reopened.knowledgeText.pending.isEmpty)
        #expect(groups.map(\.noteIDs) == [[1, 2], [3, 4, 7, 8], [5, 6], [9, 12], [10, 11], [13]].map { group in
            group.map { before.activeNotes[$0 - 1].id }
        })
        #expect(groups.contains { $0.highlight.hasPrefix("40 multiple-choice") })
    }

    @Test func rejectsLostNegationAndGroupsSupportedByConnectorsAlone() throws {
        var module = Module(name: "Exam")
        module.knowledge.notes = [ModuleNote(text: "You can’t take aids.", source: "Exam", evidence: []),
                                  ModuleNote(text: "You have 15 minutes.", source: "Timing", evidence: [])]
        for phrase in ["You can take aids and have 15 minutes", "You cannot take aids", "You cannot take aids and have 30 minutes"] {
            let answer = KnowledgeTextAnswer(sentences: [.init(paragraph: 0, before: "", highlight: phrase, after: ".", noteIDs: [1, 2])])
            #expect(throws: AIError.self) { try answer.merged(into: module) }
        }
    }

    @Test func retryThenReopenUsesTheCanonicalAIContextAndToolScope() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        try await f.store.changeNotes(moduleID: f.module.id, edits: [.init(text: "Use short answers."),
            .init(text: "Keep answers short.")], source: "Exam", evidence: ["Slide 2"])
        let before = try await f.store.loadModule(moduleID: f.module.id)
        let ids = before.activeNotes.map(\.id)
        let provider = FakeAIProvider(responses: [try answer("Short answers", [1]), try answer("Short answers", [1, 2])])
        let runner = JobRunner(store: f.store, providers: [provider])
        try await runner.writeKnowledgeText(moduleID: f.module.id, backend: .claudeCLI, model: "opus")
        let current = try await LibraryStore(rootURL: f.store.rootURL).loadModule(moduleID: f.module.id)
        #expect(await provider.requests.count == 2)
        #expect(current.knowledgeText.pending.isEmpty)
        #expect(current.knowledgeText.sentences.first?.highlight == "Short answers")
        #expect(current.aiNotes == before.aiNotes)
        #expect(current.activeNotes == before.activeNotes)
        #expect(try ModuleNotesTool.context(current, rules: "") == ModuleNotesTool.context(before, rules: ""))
        try ModuleNotesTool.prepare(current, in: f.root)
        #expect(try ModuleNotesTool.expected(in: f.root) == before.activeNotes)
        _ = try ModuleNotesTool.call(["edits": [["id": ids[0].uuidString, "text": "Cards use euros."]]], in: f.root)
        let changes = try ModuleNotesTool.edits(in: f.root, moduleID: current.id)
        try await f.store.changeNotes(moduleID: current.id, edits: changes, source: "You", evidence: [],
                                     expected: ModuleNotesTool.expected(in: f.root))
        let edited = try await f.store.loadModule(moduleID: current.id)
        #expect(edited.activeNotes[1] == before.activeNotes[1])
        #expect(edited.activeNotes[0].text == "Cards use euros.")
        #expect(edited.knowledgeText.sentences.map(\.highlight) == edited.activeNotes.map(\.text))
        #expect(try await f.store.loadModule(moduleID: f.other.id).knowledgeText.sentences.isEmpty)
    }

    @Test func rewritesOnlyAffectedGroupAndRestoresTextWithoutCallingAI() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id
        try await f.store.changeNotes(moduleID: id, edits: [.init(text: "Exam is closed book."),
            .init(text: "Closed book exam."), .init(text: "Use euros.")], source: "Exam", evidence: [], manual: true)
        let module = try await f.store.loadModule(moduleID: id)
        let notes = module.activeNotes
        let group = KnowledgeSentence(paragraph: 0, before: "Your exam is ", highlight: "closed book",
                                      after: ".", notes: Array(notes.prefix(2)))
        let other = KnowledgeSentence(paragraph: 1, highlight: "Use euros", after: ".", notes: [notes[2]])
        try await f.store.saveKnowledgeText([group, other], for: module)
        let receipt = try #require(try await f.store.changeNotes(moduleID: id, edits: [.init(id: notes[0].id, text: nil)],
            source: "You", evidence: [], expected: [notes[0]], manual: true))
        let changed = try await f.store.loadModule(moduleID: id)
        #expect(changed.knowledgeText.pending == [notes[1].id])
        #expect(changed.knowledgeText.sentences.flatMap(\.noteIDs) == [notes[1].id, notes[2].id])
        let provider = FakeAIProvider(responses: [try answer("Closed book exam", [1])])
        let runner = JobRunner(store: f.store, providers: [provider])
        try await runner.writeKnowledgeText(moduleID: id, backend: .claudeCLI, model: "opus")
        let rewritten = try await f.store.loadModule(moduleID: id)
        #expect(rewritten.knowledgeText.sentences.last == other)
        #expect(rewritten.knowledgeText.sentences.first?.noteIDs == [notes[1].id])
        try await f.store.undoNotes(moduleID: id, receipt: receipt)
        try await runner.writeKnowledgeText(moduleID: id, backend: .claudeCLI, model: "opus")
        let restored = try await f.store.loadModule(moduleID: id)
        #expect(restored.activeNotes == notes)
        #expect(restored.knowledgeText.sentences == [group, other])
        let remove = try #require(try await f.store.changeNotes(moduleID: id,
            edits: [.init(id: notes[2].id, text: nil)], source: "You", evidence: []))
        try await runner.writeKnowledgeText(moduleID: id, backend: .claudeCLI, model: "opus")
        #expect(try await f.store.loadModule(moduleID: id).knowledgeText.sentences == [group])
        try await f.store.undoNotes(moduleID: id, receipt: remove)
        #expect(try await f.store.loadModule(moduleID: id).knowledgeText.sentences == [group, other])
        #expect(await provider.requests.count == 1)
    }

    @Test func staleAnswerIsDiscardedAndRetriedFromCurrentNotes() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let receipt = try #require(try await f.store.changeNotes(moduleID: f.module.id, edits: [.init(text: "Use euros.")],
                                                                 source: "Exam", evidence: []))
        let id = receipt.notes[0].id
        let provider = ChangingProvider(fixture: f, id: id, first: try answer("Use euros", [1]),
                                        second: try answer("Use dollars", [1]))
        let runner = JobRunner(store: f.store, providers: [provider])
        try await runner.writeKnowledgeText(moduleID: f.module.id, backend: .claudeCLI, model: "opus")
        let module = try await f.store.loadModule(moduleID: f.module.id)
        #expect(module.knowledgeText.sentences.map(\.highlight) == ["Use dollars"])
        #expect(module.aiNotes == "Use dollars.")
        #expect(await provider.calls == 2)
    }

    @Test func failedUpdateRetainsOnlyCurrentClaimsAndCanRecover() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let id = f.module.id
        try await f.store.changeNotes(moduleID: id, edits: [.init(text: "First."), .init(text: "Second.")],
                                      source: "You", evidence: [], manual: true)
        let original = try await f.store.loadModule(moduleID: id)
        let saved = original.activeNotes.map { KnowledgeSentence(paragraph: 0, highlight: $0.text, notes: [$0]) }
        try await f.store.saveKnowledgeText(saved, for: original)
        let first = original.activeNotes[0]
        let receipt = try #require(try await f.store.changeNotes(moduleID: id,
            edits: [.init(id: first.id, text: "Revised wording."), .init(text: "Additional note.")],
            source: "You", evidence: [], manual: true))
        let provider = FakeAIProvider(responses: [try answer("First", [1]), try answer("First", [1])])
        let runner = JobRunner(store: f.store, providers: [provider])
        await #expect(throws: AIError.self) { try await runner.writeKnowledgeText(moduleID: id, backend: .claudeCLI, model: "opus") }
        let partial = try await f.store.loadModule(moduleID: id)
        #expect(partial.knowledgeText.sentences.map(\.highlight) == ["Revised wording.", "Second.", "Additional note."])
        #expect(partial.knowledgeText.pending == Set(receipt.notes.map(\.id)))
        #expect(await provider.requests.count == 2)
        try await f.store.undoNotes(moduleID: id, receipt: receipt)
        #expect(try await f.store.loadModule(moduleID: id).knowledgeText.sentences == saved)
    }
}

private actor ChangingProvider: AIProvider {
    nonisolated let backend = AIBackend.claudeCLI
    let fixture: ModuleAskFixture
    let id: UUID
    let first, second: AIResponse
    var calls = 0
    init(fixture: ModuleAskFixture, id: UUID, first: AIResponse, second: AIResponse) {
        self.fixture = fixture
        self.id = id
        self.first = first
        self.second = second
    }
    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        calls += 1
        if calls == 1 {
            try await fixture.store.changeNotes(moduleID: fixture.module.id, edits: [.init(id: id, text: "Use dollars.")],
                                                source: "You", evidence: [])
            return first
        }
        return second
    }
}
