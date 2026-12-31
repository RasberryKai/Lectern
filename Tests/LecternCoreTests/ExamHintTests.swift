import Foundation
import Testing
@testable import LecternCore

struct ExamHintTests {
    @Test func oneHintInTheFinalThreeWeeksEvenAfterReopen() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(rootURL: folder)
        try await store.initializeEmptyLibrary()
        let exam = try ExamDate(year: 2028, month: 3, day: 23)
        let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let today = try ExamDate(year: 2028, month: 3, day: 2).date(in: zone)
        let module = try await store.createModule(Module(name: "Tax", examDate: exam))
        #expect(try await !store.claimExamHint(moduleID: module.id, now: today.addingTimeInterval(-1), timeZone: zone))
        #expect(try await store.claimExamHint(moduleID: module.id, now: today, timeZone: zone))
        let reopened = LibraryStore(rootURL: folder)
        #expect(try await !reopened.claimExamHint(moduleID: module.id, now: today, timeZone: zone))
        let second = try await store.createModule(Module(name: "Economics", examDate: exam))
        #expect(try await !store.claimExamHint(moduleID: second.id, now: exam.date(in: zone), timeZone: zone))
        #expect(try await store.claimExamHint(moduleID: second.id, now: today, timeZone: zone))
    }
}
