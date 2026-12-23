import Foundation
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor
struct ModuleArchiveTests {
    @Test func moduleSettingsRestoresPastExamToSidebar() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let exam = try ExamDate(year: 2020, month: 1, day: 1)
        let module = try await store.createModule(Module(name: "Accounting", instructions: "Use euros", examDate: exam))
        _ = try await store.createModule(name: "Law")
        let app = AppModel(store: store)
        try await app.reloadNow()
        let order = app.dashboard?.modules.map(\.module.id)
        app.selection = .module(module.id)
        try await app.archive(moduleID: module.id, cancellingJobs: false)
        #expect(app.archivedModules.map(\.id) == [module.id])
        #expect(app.progress(module.id) == nil)

        try await app.unarchive(moduleID: module.id)
        #expect(app.selection == .module(module.id))
        for model in [app, AppModel(store: LibraryStore(rootURL: root))] {
            if model !== app { try await model.reloadNow() }
            #expect(model.dashboard?.modules.map(\.module.id) == order)
            #expect(model.progress(module.id)?.module == module)
            #expect(model.archivedModules.isEmpty)
        }
    }
}
