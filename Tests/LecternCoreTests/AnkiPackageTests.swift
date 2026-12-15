import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct AnkiPackageTests {
    @Test func modulePackageIncludesAllCurrentFlipCardsWithoutProgress() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
        let module = try await store.createModule(name: "Statistics")
        let output = root.appendingPathComponent("Statistics.apkg")
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        let source = root.appendingPathComponent("Fixture.pdf")
        try #require(pdf.write(to: source))
        let sample = SolveVariance(outcomes: [0, 2], weights: [1, 1]).exercise
        var solve = Card(sourcePages: [1], front: sample.prompt, back: sample.explanation)
        solve.solve = SolveCard(draft: SolveDraft(skill: "Variance", reason: "Apply formula",
                                                  variation: "Change outcomes", sample: sample))
        let first = Lecture(moduleID: module.id, name: "Basics", pageCount: 1, cards: [solve])
        _ = try await store.createLecture(first, sourceURL: source)
        try Data("existing".utf8).write(to: output)
        await #expect(throws: LibraryError.self) {
            try await store.exportAnkiPackage(moduleID: module.id, to: output)
        }
        #expect(try Data(contentsOf: output) == Data("existing".utf8))
        let flip = Card(sourcePages: [1], front: "A < B & C?", back: "Yes\nIndeed", verdict: .good, feedback: "private")
        _ = try await store.updateLecture(moduleID: module.id, lectureID: first.id) { $0.cards.append(flip) }
        let now = Date()
        let catalog = try await store.studyCatalog(now: now)
        let entry = try #require(catalog.decks.first?.approvedCards.first)
        _ = try await store.gradeStudyCard(entry, rating: .good, eventID: UUID(), now: now,
                                           answeringTime: 2, permitEarly: false, extraNewPerModule: 0)
        let second = Lecture(moduleID: module.id, name: "Basics", pageCount: 1,
                             cards: [Card(sourcePages: [1], front: "Draft", back: "Answer")])
        _ = try await store.createLecture(second, sourceURL: source)
        try await store.setLectureArchived(moduleID: module.id, lectureID: second.id, archived: true)
        let before = try await store.loadLecture(moduleID: module.id, lectureID: first.id)
        try await store.exportAnkiPackage(moduleID: module.id, to: output)
        let unpack = Process()
        unpack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unpack.arguments = ["-x", "-k", output.path, root.path]
        try unpack.run()
        unpack.waitUntilExit()
        try #require(unpack.terminationStatus == 0)
        let query = Process()
        let pipe = Pipe()
        query.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        query.arguments = [root.appendingPathComponent("collection.anki2").path, """
            SELECT replace(flds, char(31), '|') FROM notes ORDER BY id;
            SELECT count(DISTINCT did), sum(type+queue+ivl+factor+reps+lapses) FROM cards;
            SELECT count(*) FROM revlog;
            """]
        query.standardOutput = pipe
        try query.run()
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        query.waitUntilExit()
        #expect(query.terminationStatus == 0)
        #expect(String(decoding: result, as: UTF8.self) == "A &lt; B &amp; C?|Yes<br>Indeed\nDraft|Answer\n2|0\n0\n")
        #expect(try await store.loadLecture(moduleID: module.id, lectureID: first.id) == before)
    }
}
