import Foundation
import Testing
@testable import LecternCore

struct RemoveLectureTests {
    private func fixtureRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("remove-lecture-\(UUID())", isDirectory: true)
    }

    @Test(arguments: [true, false])
    func removalFreesOnlyTheSelectedSlotAndSurvivesReopening(sqlite: Bool) async throws {
        let root = fixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        if sqlite { try await store.initializeEmptyLibrary() }
        let module = try await store.createModule(Module(name: "Example", plannedLectureCount: 6))
        let first = try await store.createLecture(Lecture(moduleID: module.id, name: "First"), slot: 1)
        let removed = try await store.createLecture(Lecture(moduleID: module.id, name: "Remove", cards: [
            Card(front: "Unique lecture answer", back: "Example", verdict: .good)
        ]), slot: 3)
        let sixth = try await store.createLecture(Lecture(moduleID: module.id, name: "Sixth"), slot: 6)
        try await store.setEmptySlotStatus(.done, slotID: .init(moduleID: module.id, index: 4))
        let directory = store.sourceURL(moduleID: module.id, lectureID: removed.id).deletingLastPathComponent()
        let marker = directory.appendingPathComponent("disposable-fixture.txt")
        try Data("fixture".utf8).write(to: marker)
        let search = SourceSearchIndex(rootURL: root)
        _ = try search.replaceLecture(moduleName: module.name, lectureNumber: 3, lecture: removed, slideTexts: [:])
        #expect(try search.metadata(for: removed.id, moduleID: module.id) != nil)

        try await store.removeLecture(moduleID: module.id, lectureID: removed.id)

        let reopened = LibraryStore(rootURL: root)
        let saved = try await reopened.loadModule(moduleID: module.id)
        #expect(saved.lectureIDs == [first.id, sixth.id])
        #expect(saved.lectureSlots == [first.id: 1, sixth.id: 6])
        #expect(saved.plannedLectureCount == 6)
        #expect(saved.slotStatusOverrides[4] == .done)
        #expect(try await reopened.lectures(in: module.id, includingArchived: true).map(\.id) == [first.id, sixth.id])
        await #expect(throws: (any Error).self) {
            _ = try await reopened.loadLecture(moduleID: module.id, lectureID: removed.id)
        }
        #expect(try search.metadata(for: removed.id, moduleID: module.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        _ = try await reopened.createLecture(Lecture(moduleID: module.id, name: "Replacement"), slot: 3)
    }

    @Test
    func readonlyModulesAndRunningJobsDoNotRemoveLectures() async throws {
        let root = fixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Example")
        let idle = try await store.createLecture(Lecture(moduleID: module.id, name: "Idle"))
        try await store.setModuleArchived(moduleID: module.id, archived: true)
        await #expect(throws: LibraryError.self) {
            try await store.removeLecture(moduleID: module.id, lectureID: idle.id)
        }
        try await store.setModuleArchived(moduleID: module.id, archived: false)
        let running = try await store.createLecture(Lecture(moduleID: module.id, name: "Running",
                                                          jobs: [.init(kind: .chat, pages: [])]))
        await #expect(throws: LibraryError.self) {
            try await store.removeLecture(moduleID: module.id, lectureID: running.id)
        }
        let rows = try await store.lectures(in: module.id)
        #expect(rows.map(\.id) == [idle.id, running.id])
    }

    @Test(arguments: [true, false])
    func interruptedRemovalRestoresAssetsWhenMetadataStillExists(sqlite: Bool) async throws {
        let root = fixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        if sqlite { try await store.initializeEmptyLibrary() }
        let module = try await store.createModule(name: "Example")
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Preserved"))
        let dir = store.sourceURL(moduleID: module.id, lectureID: lecture.id).deletingLastPathComponent()
        let pending = dir.deletingLastPathComponent().appendingPathComponent(".remove-\(lecture.id.uuidString)")
        try FileManager.default.moveItem(at: dir, to: pending)

        let reopened = LibraryStore(rootURL: root)
        #expect(try await reopened.loadLecture(moduleID: module.id, lectureID: lecture.id).name == "Preserved")
        #expect(FileManager.default.fileExists(atPath: dir.path))
        #expect(!FileManager.default.fileExists(atPath: pending.path))
    }

    @Test
    func failedDatabaseDeleteRollsBackModuleOrderAndRestoresAssets() async throws {
        let root = fixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Example")
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Preserved"), slot: 2)
        let dir = store.sourceURL(moduleID: module.id, lectureID: lecture.id).deletingLastPathComponent()
        let marker = dir.appendingPathComponent("disposable-fixture.txt")
        try Data("fixture".utf8).write(to: marker)
        do {
            let db = try LibrarySQLite(url: LibraryLayout.database(in: root), access: .readWrite)
            try db.execute("CREATE TRIGGER reject_delete BEFORE DELETE ON lectures BEGIN SELECT RAISE(ABORT, 'fixture failure'); END")
        }

        await #expect(throws: (any Error).self) {
            try await store.removeLecture(moduleID: module.id, lectureID: lecture.id)
        }

        #expect(try await store.loadModule(moduleID: module.id).lectureSlots[lecture.id] == 2)
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }

    @Test
    func removalDropsTopicSourcesInCurrentAndRestorableMap() async throws {
        let root = fixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Example")
        let removed = try await store.createLecture(Lecture(moduleID: module.id, name: "Remove"))
        let retained = try await store.createLecture(Lecture(moduleID: module.id, name: "Keep"))
        _ = try await store.changeWorkspace(module.id) { value, _ in
            var map = TopicMap()
            map.contents.topics = [.init(title: "Topic", parts: [
                .init(title: "Shared part", sources: [.init(lectureID: removed.id, page: 1), .init(lectureID: retained.id, page: 1)]),
                .init(title: "Removed-only part", sources: [.init(lectureID: removed.id, page: 1)])
            ])]
            map.previous = map.contents
            map.readings[removed.id] = .init(digest: "old", skills: [])
            value.cache["old"] = []
            value.map = map
            value.deleted = .init(map: map, cache: value.cache, excluded: [removed.id])
            value.excludedLectures = [removed.id]
        }

        try await store.removeLecture(moduleID: module.id, lectureID: removed.id)

        let workspace = try await store.workspace(module.id)
        let map = try #require(workspace.map)
        let deleted = try #require(workspace.deleted)
        for snapshot in [map, deleted.map] {
            #expect(snapshot.readings[removed.id] == nil)
            #expect(snapshot.topics.flatMap(\.parts).flatMap(\.sources).map(\.lectureID) == [retained.id])
            #expect(snapshot.previous?.topics.flatMap(\.parts).flatMap(\.sources).map(\.lectureID) == [retained.id])
        }
        #expect(!workspace.excluded.contains(removed.id))
        #expect(!deleted.excluded.contains(removed.id))
        #expect(workspace.cache["old"] == nil)
        #expect(deleted.cache["old"] == nil)
    }
}
