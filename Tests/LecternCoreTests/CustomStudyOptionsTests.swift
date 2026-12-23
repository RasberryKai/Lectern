import Foundation
import Testing
@testable import LecternCore

struct CustomStudyOptionsTests {
    private func options(_ change: (inout StudySessionOptions) -> Void) -> StudySessionOptions {
        var options = StudySessionOptions()
        change(&options)
        return options
    }

    @Test func eachOptionIsCustomThenModuleThenDefault() {
        let module = Module(name: "Module")
        var overrides = StudyOverrides()
        overrides.queueOrder = .mixed
        overrides.stop = .minutes(10)
        var custom = StudyCustomOptions()
        custom.stop = .cards(25)
        var preferences = StudyPreferences()
        preferences.defaults.session.newCardOrder = .shuffleWithinLecture
        preferences.custom = custom
        let deck = StudyDeck(module: module, lectures: [], memory: [:], overrides: overrides, introducedToday: 0)
        let catalog = StudyCatalog(decks: [deck], preferences: preferences)

        let inModule = catalog.configuration(moduleID: module.id).session
        #expect(inModule.stop == .cards(25))
        #expect(inModule.queueOrder == .mixed)
        #expect(inModule.newCardOrder == .shuffleWithinLecture)
        let everywhere = catalog.configuration(moduleID: nil).session
        #expect(everywhere.stop == .cards(25))
        #expect(everywhere.queueOrder == .dueFirst)
    }

    @Test func countsUseTheCustomLimitInEveryScope() {
        let module = Module(name: "Module")
        let cards = (1...5).map { Card(front: "Q\($0)", back: "A", verdict: .good) }
        let lecture = Lecture(moduleID: module.id, name: "Lecture", cards: cards)
        var preferences = StudyPreferences()
        preferences.custom = StudyCustomOptions(options { $0.stop = .cards(2) })
        let deck = StudyDeck(module: module, lectures: [lecture], memory: [:], overrides: StudyOverrides(), introducedToday: 0)
        let catalog = StudyCatalog(decks: [deck], preferences: preferences)
        for scope in [StudyScope.all, .module(module.id), .lectures(moduleID: module.id, lectureIDs: [lecture.id])] {
            #expect(catalog.plan(scope: scope).startingCount == 2)
            #expect(catalog.plan(scope: scope).cards.count == 5)
        }
    }

    @Test func preferencesWithoutTheFieldHaveNothingCustom() throws {
        let saved = try JSONEncoder().encode(StudyPreferences())
        #expect(!String(decoding: saved, as: UTF8.self).contains("custom"))
        #expect(try JSONDecoder().decode(StudyPreferences.self, from: saved).activeCustom.isEmpty)
    }

    @Test(arguments: [false, true])
    func storesOnlyDifferencesAndSurvivesReopening(sqlite: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("custom-study-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Library")
        let store = LibraryStore(rootURL: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if sqlite { try await store.initializeEmptyLibrary() }
        #expect(LibraryLayout.usesSQLite(root) == sqlite)

        let defaults = StudySessionOptions()
        let mixed = options { $0.queueOrder = .mixed }
        let limited = options { $0.queueOrder = .mixed; $0.stop = .cards(25) }
        try await store.saveCustomStudyChanges(from: defaults, to: mixed)
        try await store.saveCustomStudyChanges(from: mixed, to: limited)
        let reopened = LibraryStore(rootURL: root)
        let custom = try #require(try await reopened.studyPreferences().custom)
        #expect(custom.queueOrder == .mixed && custom.stop == .cards(25))
        #expect(custom.newCardOrder == nil && custom.spaceRelatedCards == nil)

        // Back to the default removes that option only.
        try await reopened.saveCustomStudyChanges(from: limited, to: options { $0.stop = .cards(25) })
        #expect(try await store.studyPreferences().custom?.queueOrder == nil)
        #expect(try await store.studyPreferences().custom?.stop == .cards(25))
        try await store.resetCustomStudyOptions()
        #expect(try await reopened.studyPreferences().custom == nil)
    }

    @Test func aDefaultThatCatchesUpEndsTheCustomOption() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("custom-study-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.saveCustomStudyChanges(from: StudySessionOptions(), to: options { $0.queueOrder = .mixed })
        var preferences = try await store.studyPreferences()
        preferences.defaults.session.queueOrder = .mixed
        #expect(preferences.activeCustom.isEmpty)
        try await store.saveStudyPreferences(preferences)
        #expect(try await store.studyPreferences().custom == nil)
    }

    @Test func defaultsAndCustomSettingsDoNotOverwriteEachOther() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("custom-study-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        // The Settings tab holds this whole draft from before the custom change.
        var draft = try await store.studyPreferences()
        let mixed = options { $0.queueOrder = .mixed }
        try await store.saveCustomStudyChanges(from: StudySessionOptions(), to: mixed)
        draft.defaults.newCardLimit = 7
        try await store.saveStudyPreferences(draft)
        #expect(try await store.studyPreferences().activeCustom.queueOrder == .mixed)

        // Another process adds a limit. An edit based on older options keeps it.
        let other = LibraryStore(rootURL: root)
        try await other.saveCustomStudyChanges(from: mixed, to: options { $0.queueOrder = .mixed; $0.stop = .cards(5) })
        try await store.saveCustomStudyChanges(from: mixed, to: options { $0.queueOrder = .mixed; $0.spaceRelatedCards = false })
        let final = try await store.studyPreferences()
        #expect(final.defaults.newCardLimit == 7)
        #expect(final.activeCustom.stop == .cards(5) && final.activeCustom.spaceRelatedCards == false)

        // A stale draft must not bring reset options back either.
        draft = final
        try await other.resetCustomStudyOptions()
        try await store.saveStudyPreferences(draft)
        #expect(try await store.studyPreferences().activeCustom.isEmpty)
    }

    @Test func anInvalidLimitIsNotSaved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("custom-study-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        await #expect(throws: LibraryError.self) {
            try await store.saveCustomStudyChanges(from: StudySessionOptions(), to: options { $0.stop = .cards(0) })
        }
        #expect(try await store.studyPreferences().activeCustom.isEmpty)
    }
}
