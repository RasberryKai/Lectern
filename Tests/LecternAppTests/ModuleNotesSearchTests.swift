import Foundation
import LecternCore
import Testing
@testable import LecternApp

@MainActor
struct ModuleNotesSearchTests {
    @Test func filteringByTextOrSourceKeepsOrderAndEditIdentity() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Accounting")
        try await store.changeNotes(moduleID: module.id,
                                    edits: [.init(text: "Check the final balance."), .init(text: "Use euros.")],
                                    source: "Exam guide", evidence: [], manual: true)
        let notes = try await store.loadModule(moduleID: module.id).activeNotes
        #expect(ModuleNotesView.matchingNotes(notes, query: "  GUIDE ") == notes)
        #expect(ModuleNotesView.matchingNotes(notes, query: "   ") == notes)
        #expect(ModuleNotesView.matchingNotes(notes, query: "unrelated").isEmpty)
        let result = ModuleNotesView.matchingNotes(notes, query: "EUROS")
        #expect(result.count == 1)
        let target = try #require(result.first)
        try await store.changeNotes(moduleID: module.id, edits: [.init(id: target.id, text: "Use dollars.")],
                                    source: "You", evidence: [], manual: true)
        let updated = try await store.loadModule(moduleID: module.id).activeNotes
        #expect(ModuleNotesView.matchingNotes(updated, query: "euros").isEmpty)
        #expect(ModuleNotesView.matchingNotes(updated, query: "dollars").first?.id == target.id)
        #expect(ModuleNotesView.matchingNotes(updated, query: "") == updated)
        #expect(updated.first == notes.first)
    }
}
