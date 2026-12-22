import Foundation
import Testing
@testable import LecternCore

struct LibraryStudyOverviewTests {
    private let start = Date(timeIntervalSince1970: 1_767_312_000.125)
    private let utc = TimeZone(secondsFromGMT: 0)!

    @Test(arguments: [false, true])
    func scopedPracticeAndPrepAreReadOnly(sqlite: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if sqlite {
            _ = try await LibraryMigrationRehearsal.cutOver(from: root, retainingAt: folder.appendingPathComponent("Original"))
        }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(Module(name: "Public", instructions: "SECRET instructions",
            plannedLectureCount: 3, examDate: ExamDate(year: 2027, month: 1, day: 2)))
        let other = try await store.createModule(name: "Second")
        let hidden = try await store.createModule(name: "SECRET hidden")
        let archived = try await store.createModule(name: "SECRET archived")
        func card(_ verdict: CardVerdict = .good) -> Card { Card(front: "SECRET", back: "SECRET", verdict: verdict) }
        _ = try await store.createLecture(Lecture(moduleID: module.id, name: "SECRET lecture",
            cards: [card(), card(), card(.unreviewed), card(.bad)]))
        for id in [other.id, hidden.id, archived.id] {
            _ = try await store.createLecture(Lecture(moduleID: id, name: "Lecture", cards: [card(), card()]))
        }
        let old = try await store.createLecture(Lecture(moduleID: module.id, name: "Old", cards: [card()]))
        try await store.setLectureArchived(moduleID: module.id, lectureID: old.id, archived: true)
        _ = try await store.setModuleArchived(moduleID: archived.id, archived: true)
        var preferences = StudyPreferences()
        preferences.overallNewLimit = 2
        try await store.saveStudyPreferences(preferences)
        try await store.setStudyNewCardLimit(moduleID: module.id, limit: 1)
        let catalog = try await store.studyCatalog(now: start, timeZone: utc)
        let first = try #require(catalog.decks.first { $0.id == module.id }?.approvedCards.first)
        let memory = try await store.gradeStudyCard(first, rating: .good, eventID: UUID(), now: start,
            answeringTime: 2, permitEarly: false, extraNewPerModule: 0, timeZone: utc)
        let reader = LibraryMCPReader(root: root)
        #expect(throws: LibraryError.self) { try reader.studyOverview() }
        var settings = LibraryMCPSettings()
        settings.enabled = true
        try settings.save(root: root)
        #expect(try reader.studyOverview().modules.isEmpty)
        settings.moduleIDs = [module.id, other.id, archived.id]
        try settings.save(root: root)
        if !sqlite {
            try FileManager.default.removeItem(at: store.moduleDirectory(module.id).appendingPathComponent("study.json"))
            try Data("invalid\n".utf8).write(to: store.moduleDirectory(hidden.id).appendingPathComponent("reviews.jsonl"))
        }
        let before = try files(root)
        for id in [hidden.id, archived.id, UUID()] {
            #expect(throws: LibraryError.self) { try reader.studyOverview(moduleID: id) }
        }
        let overview = try reader.studyOverview(now: memory.due, timeZone: utc)
        #expect(overview.modules.count == 2)
        #expect(overview.totals.activeFlashcards == 5)
        #expect(overview.totals.eligible == 4)
        #expect(overview.totals.dueNow == 1)
        #expect(overview.totals.overdueFromPriorDays == 0)
        #expect(overview.totals.newAvailable == 1)
        #expect(overview.totals.unseenBacklog == 3)
        let entry = try #require(overview.modules.first { $0.moduleID == module.id })
        #expect(entry.examDate == "2027-01-02")
        #expect(entry.counts.activeFlashcards == 3)
        #expect(entry.counts.newAvailable == 0)
        #expect(entry.counts.cardsAwaitingReview == 1)
        #expect(entry.counts.unfinishedPrepSlots == 3)
        #expect(entry.counts.notImportedSlots == 2)
        let early = try reader.studyOverview(moduleID: module.id, now: memory.due.addingTimeInterval(-0.01), timeZone: utc)
        #expect(early.modules.count == 1)
        #expect(early.totals.dueNow == 0)
        let tomorrow = try reader.studyOverview(moduleID: module.id, now: memory.due.addingTimeInterval(86400), timeZone: utc)
        #expect(tomorrow.totals.overdueFromPriorDays == 1)
        #expect(tomorrow.totals.newAvailable == 1)
        let west = try #require(TimeZone(secondsFromGMT: -3600))
        let local = try reader.studyOverview(moduleID: module.id, now: memory.due, timeZone: west)
        #expect(local.studyDay == "2026-01-01")
        #expect(local.modules.first?.examDate == "2027-01-02")
        #expect(local.totals.dueNow == 1)
        #expect(local.asOf.hasSuffix("Z"))
        let json = try overview.dictionary()
        #expect(json["study_day"] as? String == StudyCatalog.studyDay(at: memory.due, timeZone: utc))
        #expect(!String(describing: json).contains("SECRET"))
        #expect(try files(root) == before)

        let empty = try #require((try await store.dashboard()).modules.first { $0.id == module.id }?.slots.first { $0.lectureID == nil })
        try await store.setEmptySlotStatus(.done, slotID: empty.id)
        let marked = try reader.studyOverview(moduleID: module.id, now: memory.due, timeZone: utc)
        #expect(marked.totals.notImportedSlots == 2)
        #expect(marked.totals.unfinishedPrepSlots == 2)

        var overrides = StudyOverrides()
        overrides.cardTypes = .solve
        try await store.saveStudyOverrides(moduleID: module.id, overrides)
        let filtered = try reader.studyOverview(moduleID: module.id, now: memory.due, timeZone: utc)
        #expect(filtered.totals.activeFlashcards == 3)
        #expect(filtered.totals.eligible == entry.counts.eligible)
        #expect(filtered.totals.dueNow == 1)
    }

    @Test func rejectsInvalidStudyFilesWithoutRecovery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Public")
        var settings = LibraryMCPSettings()
        settings.enabled = true
        settings.moduleIDs = [module.id]
        try settings.save(root: root)
        let reader = LibraryMCPReader(root: root)
        let journal = store.moduleDirectory(module.id).appendingPathComponent("reviews.jsonl")
        try Data("invalid\n".utf8).write(to: journal)
        #expect(throws: LibraryError.self) { try reader.studyOverview() }
        try FileManager.default.removeItem(at: journal)
        try FileManager.default.createSymbolicLink(at: journal, withDestinationURL: root.appendingPathComponent("missing"))
        #expect(throws: LibraryError.self) { try reader.studyOverview() }
    }

    private func files(_ root: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            let url = root.appendingPathComponent(path)
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                result[path] = try Data(contentsOf: url)
            }
        }
        return result
    }
}
