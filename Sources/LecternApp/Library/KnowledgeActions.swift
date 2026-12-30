import LecternCore
import SwiftUI

extension AppModel {
    func editNote(moduleID: UUID, note: ModuleNote, text: String?) async throws -> ModuleNoteReceipt? {
        let receipt = try await store.changeNotes(moduleID: moduleID, edits: [.init(id: note.id, text: text)],
                                    source: "You", evidence: [], expected: [note], manual: true)
        try await reloadNow()
        return receipt
    }

    func moveInstructions(moduleID: UUID, asOne: Bool) async throws {
        let module = try await store.loadModule(moduleID: moduleID)
        if asOne {
            try await store.moveInstructions(moduleID: moduleID, original: module.instructions, notes: [module.instructions])
        } else {
            try await runner.splitInstructions(module: module, backend: settings.backend, model: settings.selectedModel)
        }
        try await reloadNow()
    }

    func undoNotes(moduleID: UUID, receipt: ModuleNoteReceipt) async throws {
        try await store.undoNotes(moduleID: moduleID, receipt: receipt)
        try await reloadNow()
    }
}

struct KnowledgeReceipt: View {
    let app: AppModel
    let moduleID: UUID
    let receipt: ModuleNoteReceipt
    var open: (() -> Void)?
    var body: some View {
        ModuleNotesReceipt(receipt: receipt, onOpenNotes: open, onUndo: {
            Task {
                do { try await app.undoNotes(moduleID: moduleID, receipt: receipt) }
                catch { app.errorMessage = error.localizedDescription }
            }
        }, undone: app.module(moduleID)?.didUndo(receipt) == true)
        .task(id: receipt.id) { try? await app.reloadNow() }
    }
}

struct NotingBlock: View {
    var body: some View {
        ModuleWorkingBlock(kind: .pages, title: "Noting this down", detail: "Reading your message", steps: [])
    }
}
