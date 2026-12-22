import Foundation
import LecternCore
import Testing
@testable import LecternApp

@MainActor
struct ModuleStudyAutosaveTests {
    @Test func autosaveAndQuitFlushKeepTheLatestOverridesInTheirOwnModules() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-module-autosave-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let first = try await store.createModule(name: "Statistics")
        let second = try await store.createModule(name: "Algebra")
        try await store.saveStudyOverrides(moduleID: first.id, overrides(newCardLimit: 18))
        let model = AppModel(store: store)
        let firstAutosave = model.moduleStudyAutosave(for: first.id)
        let secondAutosave = model.moduleStudyAutosave(for: second.id)
        #expect(!model.hasPendingSettings)

        firstAutosave.schedule(overrides(newCardLimit: 2))
        firstAutosave.schedule(overrides(newCardLimit: 24))
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while firstAutosave.hasPendingChanges && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(firstAutosave.error == nil)
        #expect(!model.hasPendingSettings)
        #expect(try await store.studyOverrides(moduleID: first.id).newCardLimit == 24)
        #expect(try await store.studyOverrides(moduleID: second.id).newCardLimit == nil)

        firstAutosave.schedule(StudyOverrides())
        secondAutosave.schedule(overrides(newCardLimit: 9))
        #expect(model.hasPendingSettings)
        try await model.flushSettings()
        let reopened = LibraryStore(rootURL: root)
        #expect(try await reopened.studyOverrides(moduleID: first.id) == StudyOverrides())
        #expect(try await reopened.studyOverrides(moduleID: second.id).newCardLimit == 9)
        #expect(!model.hasPendingSettings)
    }

    @Test func failedWriteKeepsTheSavedValueAndAllowsAFollowUpEdit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-module-autosave-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Statistics")
        let model = AppModel(store: store)
        let autosave = model.moduleStudyAutosave(for: module.id)

        autosave.schedule(overrides(newCardLimit: 12))
        try await model.flushModuleStudySettings(for: module.id)
        autosave.schedule(overrides(newCardLimit: -1))
        await #expect(throws: LibraryError.self) { try await model.flushSettings() }
        #expect(autosave.error != nil)
        #expect(model.hasPendingModuleStudySettings(for: module.id))
        #expect(autosave.savedValue?.newCardLimit == 12)
        #expect(try await store.studyOverrides(moduleID: module.id).newCardLimit == 12)

        autosave.schedule(overrides(newCardLimit: 14))
        try await model.flushModuleStudySettings(for: module.id)
        #expect(autosave.error == nil)
        #expect(!model.hasPendingSettings)
        #expect(try await store.studyOverrides(moduleID: module.id).newCardLimit == 14)
    }

    @Test func staleDraftMergesIndependentChangesAndRejectsSameFieldEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-module-merge-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Statistics")
        let model = AppModel(store: store)
        model.beginModuleStudyDraft(for: module.id, initial: StudyOverrides())
        let autosave = model.moduleStudyAutosave(for: module.id)
        var external = StudyOverrides()
        external.desiredRetention = 82
        try await store.saveStudyOverrides(moduleID: module.id, external)
        autosave.schedule(overrides(newCardLimit: 9))
        try await autosave.flush()
        external.newCardLimit = 9
        #expect(try await store.studyOverrides(moduleID: module.id) == external)
        let attempted = overrides(newCardLimit: 9)
        let merged = try #require(model.reconcileModuleStudyDraft(for: module.id, draft: attempted))
        #expect(merged == external)
        await #expect(throws: LibraryError.self) {
            _ = try await store.previewStudyReschedule(moduleID: module.id,
                expectedConfiguration: attempted.applying(to: StudyConfiguration()))
        }
        _ = try await store.previewStudyReschedule(moduleID: module.id,
            expectedConfiguration: merged.applying(to: StudyConfiguration()))

        external.newCardLimit = 19
        try await store.saveStudyOverrides(moduleID: module.id, external)
        var next = merged
        next.newCardLimit = 30
        autosave.schedule(next)
        await #expect(throws: LibraryError.self) { try await autosave.flush() }
        #expect(autosave.hasPendingChanges)
        autosave.discardFailedChanges()
        #expect(!autosave.hasPendingChanges)
        #expect(try await store.studyOverrides(moduleID: module.id) == external)
    }

    private func overrides(newCardLimit: Int) -> StudyOverrides {
        var overrides = StudyOverrides()
        overrides.newCardLimit = newCardLimit
        return overrides
    }
}
