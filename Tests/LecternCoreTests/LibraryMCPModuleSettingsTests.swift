import Foundation
import Testing
@testable import LecternCore

struct LibraryMCPModuleSettingsTests {
    private struct Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-settings-mcp-\(UUID())")
        let store: LibraryStore
        let reader: LibraryMCPReader
        let id: UUID
        var consent = LibraryMCPSettings()

        init(legacy: Bool = false) async throws {
            let root = directory.appendingPathComponent("Library")
            store = LibraryStore(rootURL: root)
            reader = LibraryMCPReader(root: root)
            id = try await store.createModule(name: "Biology", instructions: "private text").id
            var overrides = StudyOverrides()
            overrides.desiredRetention = 91
            try await store.saveStudyOverrides(moduleID: id, overrides)
            if !legacy {
                _ = try await LibraryMigrationRehearsal.cutOver(from: root, retainingAt: directory.appendingPathComponent("old"))
            }
            consent.enabled = true
            consent.moduleIDs = [id]
            consent.moduleInstructionsAccess = true
            consent.moduleSettingsWrites = true
            try consent.save(root: root)
        }

        func read() throws -> [String: Any] { try reader.moduleSettings(moduleID: id) }
        func revision() throws -> String { try #require(try read()["revision"] as? String) }
        @discardableResult
        func patch(_ changes: [String: Any], revision: String) throws -> [String: Any] {
            try reader.patchModuleSettings(moduleID: id, expectedRevision: revision, patch: changes)
        }
    }

    @Test func legacyConsentAndIndependentPermissions() async throws {
        var f = try await Fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let root = f.store.rootURL
        let old: [String: Any] = ["enabled": true, "moduleIDs": [f.id.uuidString], "pdfAccess": true]
        try JSONSerialization.data(withJSONObject: old).write(to: root.appendingPathComponent(LibraryMCPSettings.filename))
        let settings = try LibraryMCPSettings.load(root: root)
        #expect(settings.enabled && settings.pdfAccess && !settings.moduleSettingsWrites && !settings.moduleInstructionsAccess)
        #expect(try f.read()["instructions"] == nil)
        let revision = try f.revision()
        let edit = ["studyOverrides": ["newCardLimit": 14]]
        #expect(throws: LibraryError.self) { try f.patch(edit, revision: revision) }
        f.consent.moduleInstructionsAccess = false
        try f.consent.save(root: root)
        #expect(throws: LibraryError.self) { try f.patch(["instructions": "replace"], revision: revision) }
        #expect(try f.patch(edit, revision: revision)["instructions"] == nil)
        #expect(try await f.store.loadModule(moduleID: f.id).instructions == "private text")
        let current = try f.revision()
        f.consent.enabled = false
        try f.consent.save(root: root)
        #expect(throws: LibraryError.self) { try f.read() }
        #expect(throws: LibraryError.self) { try f.patch(edit, revision: current) }
        f.consent.enabled = true
        f.consent.moduleIDs = []
        try f.consent.save(root: root)
        #expect(throws: LibraryError.self) { try f.read() }
        #expect(throws: LibraryError.self) { try f.patch(edit, revision: current) }
        f.consent.moduleIDs = [f.id]
        try f.consent.save(root: root)
        try await f.store.setModuleArchived(moduleID: f.id, archived: true)
        #expect(throws: LibraryError.self) { try f.read() }
        #expect(throws: LibraryError.self) { try f.patch(edit, revision: current) }
    }

    @Test func patchRoundTripAndConflicts() async throws {
        let f = try await Fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        #expect(JSONSerialization.isValidJSONObject(LibraryMCPReader.moduleSettingsPatchSchema))
        let revision = try f.revision()
        let values: [String: Any] = [
            "newCardLimit": 8, "flipFirstCorrect": "startSpacedReviews", "solveFirstCorrect": ["repeatAfter": 4],
            "retryAfterMiss": false, "newRetryMinutes": 2, "establishedRetryMinutes": 5, "maximumInterval": ["days": 120],
            "spreadReviewDates": true, "cardTypes": "solve", "queueOrder": "mixed", "newCardOrder": "shuffleWithinLecture",
            "spaceRelatedCards": false, "stop": ["minutes": 30]
        ]
        let response = try f.patch(["instructions": "new", "studyOverrides": values], revision: revision)
        #expect(response["instructionsContentType"] as? String == "user_data")
        #expect(response["instructions"] as? String == "new")
        #expect(try response["revision"] as? String == f.revision())
        let overrides = try #require(response["studyOverrides"] as? [String: Any])
        #expect(overrides.count == 14)
        #expect(overrides["desiredRetention"] as? Int == 91)
        #expect(NSDictionary(dictionary: overrides).isEqual(to: try #require(response["effectiveStudy"] as? [String: Any])))
        let module = try await f.store.loadModule(moduleID: f.id)
        #expect(module.name == "Biology" && module.instructions == "new")
        #expect(throws: LibraryError.self) { try f.patch(["instructions": "stale"], revision: revision) }
        let current = try f.revision()
        var preferences = StudyPreferences()
        preferences.defaults.newCardLimit = 77
        try await f.store.saveStudyPreferences(preferences)
        #expect(throws: LibraryError.self) { try f.patch(["instructions": "stale"], revision: current) }
        let reset = try f.patch(["studyOverrides": ["newCardLimit": NSNull()]], revision: f.revision())
        #expect((reset["effectiveStudy"] as? [String: Any])?["newCardLimit"] as? Int == 77)
        let stored = try await f.store.studyOverrides(moduleID: f.id)
        #expect(stored.newCardLimit == nil && stored.stop == .minutes(30) && stored.desiredRetention == 91)
    }

    @Test func concurrentWritersCannotBothCommitTheSameRevision() async throws {
        let f = try await Fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let root = f.store.rootURL
        let id = f.id
        let revision = try f.revision()
        let committed = try await withThrowingTaskGroup(of: String?.self) { group in
            for value in ["first", "second"] {
                group.addTask {
                    do {
                        _ = try LibraryMCPReader(root: root).patchModuleSettings(
                            moduleID: id, expectedRevision: revision, patch: ["instructions": value])
                        return value
                    } catch LibraryError.invalid(let message) where message.contains("settings changed") {
                        return nil
                    }
                }
            }
            var winners: [String] = []
            for try await winner in group {
                if let winner { winners.append(winner) }
            }
            return winners
        }
        #expect(committed.count == 1)
        #expect(try await f.store.loadModule(moduleID: id).instructions == committed.first)
    }

    @Test func rejectsInvalidPatchesAtomically() async throws {
        let f = try await Fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let revision = try f.revision()
        let invalid: [[String: Any]] = [
            [:], ["name": "rename"], ["instructions": NSNull()], ["studyOverrides": [:] as [String: Any]],
            ["studyOverrides": ["newCardLimit": true]], ["studyOverrides": ["newCardLimit": 1.2]],
            ["studyOverrides": ["retryAfterMiss": 1]], ["studyOverrides": ["desiredRetention": 98]],
            ["studyOverrides": ["cardTypes": "bad"]], ["studyOverrides": ["unknown": NSNull()]],
            ["studyOverrides": ["stop": ["cards": 1, "minutes": 2]]], ["studyOverrides": ["stop": ["cards": 0]]],
            ["instructions": "never saved", "studyOverrides": ["maximumInterval": ["days": 0]]]
        ]
        for patch in invalid {
            #expect(throws: LibraryError.self) { try f.patch(patch, revision: revision) }
        }
        #expect(try f.revision() == revision)
        let restore = f.directory.appendingPathComponent(".Library-backup-import")
        try FileManager.default.createDirectory(at: restore, withIntermediateDirectories: false)
        #expect(throws: LibraryError.self) { try f.patch(["instructions": "new"], revision: revision) }
    }

    @Test func legacyReadDoesNotRepairOrMigrate() async throws {
        let f = try await Fixture(legacy: true)
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let root = f.store.rootURL
        let revision = try f.revision()
        #expect(try f.read()["canWrite"] as? Bool == false)
        #expect(throws: LibraryError.self) { try f.patch(["instructions": "new"], revision: revision) }
        let file = root.appendingPathComponent("Modules/\(f.id)/study-overrides.json")
        try FileManager.default.moveItem(at: file, to: file.appendingPathExtension("bak"))
        #expect(throws: LibraryError.self) { try f.read() }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!LibraryLayout.usesSQLite(root))
    }
}
