import Foundation
import Testing
@testable import LecternCore

struct ModuleKnowledgeTests {
    @Test func upgradeAndMoveAreLosslessAndIndependentAcrossRestarts() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Library")
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let original = "  Preserve punctuation?!\n\nKeep this.\tKeep this.\n"
        let a = try await store.createModule(name: "A", instructions: original)
        let b = try await store.createModule(name: "B", instructions: "ambiguous\n - ⚗️ in Q3")
        let c = try await store.createModule(name: "C")
        let d = try await store.createModule(name: "D", instructions: "Archived")
        _ = try await store.setModuleArchived(moduleID: d.id, archived: true)
        let dbURL = LibraryLayout.database(in: root)
        do {
            let db = try LibrarySQLite(url: dbURL, access: .readWrite)
            try db.execute("DROP TABLE module_knowledge; PRAGMA user_version=5")
        }
        let before = try Data(contentsOf: dbURL)
        let upgraded = try await store.modules()
        #expect(upgraded.filter(\.needsInstructionMove).map(\.id) == [a.id, b.id])
        #expect(upgraded.first(where: { $0.id == c.id })?.activeNotes == [])
        let backup = try #require(FileManager.default.contentsOfDirectory(at: LibraryUpgradeBackup.directory(for: root), includingPropertiesForKeys: nil).first)
        #expect(try Data(contentsOf: backup) == before)
        let answer = AIResponse(content: #"{"message":"OK","edits":[],"proposalID":null}"#)
        let provider = FakeAIProvider(responses: [answer, .init(content: #"{"notes":["lost text"]}"#),
            .init(content: #"{"notes":["Preserve punctuation?!","Keep this.","Keep this."]}"#)])
        let runner = JobRunner(store: store, providers: [provider])
        _ = try await runner.askMap("Before", in: a.id, backend: .claudeCLI, model: "opus", revision: 0, topicID: nil, overviewSources: .init())
        #expect(await provider.requests.first?.prompt.contains(original) == true)
        await #expect(throws: AIError.self) { try await runner.splitInstructions(module: a, backend: .claudeCLI, model: "opus") }
        #expect(try await store.loadModule(moduleID: a.id).needsInstructionMove)
        try await runner.splitInstructions(module: a, backend: .claudeCLI, model: "opus")
        try await store.moveInstructions(moduleID: b.id, original: b.instructions, notes: [b.instructions])
        let next = LibraryStore(rootURL: root)
        let moved = try await next.loadModule(moduleID: a.id)
        #expect(moved.instructions == original && !moved.needsInstructionMove)
        #expect(moved.activeNotes.map(\.text) == ["Preserve punctuation?!", "Keep this.", "Keep this."])
        #expect(moved.activeNotes.allSatisfy { $0.source == "Module instructions" })
        #expect(try await next.loadModule(moduleID: b.id).activeNotes.map(\.text) == [b.instructions])
        try await next.changeNotes(moduleID: a.id, edits: [.init(id: moved.activeNotes[0].id, text: "Edited by hand"),
            .init(id: moved.activeNotes[1].id, text: nil)], source: "You", evidence: [], manual: true)
        await #expect(throws: LectureError.self) { try await next.moveInstructions(moduleID: a.id, original: original, notes: [original]) }
        let reopened = LibraryStore(rootURL: root)
        let edited = try await reopened.loadModule(moduleID: a.id)
        #expect(edited.activeNotes.map(\.text) == ["Edited by hand", "Keep this."])
        #expect(edited.instructions == original && !edited.needsInstructionMove)
        let after = FakeAIProvider(responses: [answer])
        let current = JobRunner(store: reopened, providers: [after])
        let revision = try await reopened.workspace(a.id).revision
        _ = try await current.askMap("After", in: a.id, backend: .claudeCLI, model: "opus", revision: revision, topicID: nil, overviewSources: .init())
        let prompt = try #require(await after.requests.first?.prompt)
        #expect(prompt.contains("Edited by hand") && prompt.contains("Keep this.") && !prompt.contains(original))
    }

    @Test func staleSplitPreservesInterveningInstructionsAndNotes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let original = try await store.createModule(name: "A", instructions: "First line")
        let second = LibraryStore(rootURL: root)
        try await second.appendModuleInstruction(moduleID: original.id, text: "Second line")
        try await second.changeNotes(moduleID: original.id, edits: [.init(text: "Keep my note")],
                                     source: "You", evidence: [], manual: true)

        await #expect(throws: LectureError.self) {
            try await store.moveInstructions(moduleID: original.id, original: original.instructions, notes: [original.instructions])
        }
        let latest = try await store.loadModule(moduleID: original.id)
        #expect(latest.needsInstructionMove && latest.instructions == "First line\nSecond line")
        #expect(latest.activeNotes.map(\.text) == ["Keep my note"])
        try await store.moveInstructions(moduleID: latest.id, original: latest.instructions, notes: [latest.instructions])
        let moved = try await LibraryStore(rootURL: root).loadModule(moduleID: original.id)
        #expect(!moved.needsInstructionMove && moved.instructions == latest.instructions)
        #expect(moved.activeNotes.map(\.text) == [latest.instructions, "Keep my note"])
        #expect(moved.activeNotes.map(\.source) == ["Module instructions", "You"])
    }

    @Test func undoIsAtomicAndSuppressesRelearning() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let edits: [ModuleNoteEdit] = [.init(text: "Short answers."), .init(text: "Include examples.")]
        let receipt = try #require(try await f.store.changeNotes(moduleID: f.module.id, edits: edits, source: "Exam", evidence: []))
        try await f.store.undoNotes(moduleID: f.module.id, receipt: receipt)
        #expect(try await f.store.changeNotes(moduleID: f.module.id, edits: edits, source: "Exam", evidence: []) == nil)
        #expect(try await f.store.loadModule(moduleID: f.module.id).activeNotes.isEmpty)
    }
}
