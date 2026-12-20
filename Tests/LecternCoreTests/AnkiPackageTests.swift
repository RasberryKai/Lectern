import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct AnkiPackageTests {
    @Test func modulePackageIncludesOnlyApprovedPracticeFlipCardsWithoutProgress() async throws {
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
        let selected = UUID()
        let origin = CardOrigin.generated(jobID: selected)
        var solve = Card(sourcePages: [1], front: sample.prompt, back: sample.explanation, verdict: .good, origin: origin)
        solve.solve = SolveCard(draft: SolveDraft(skill: "Variance", reason: "Apply formula",
                                                  variation: "Change outcomes", sample: sample))
        let hidden = Card(sourcePages: [1], front: "Other set", back: "Answer", verdict: .good,
                          origin: .generated(jobID: UUID()))
        let draft = Card(sourcePages: [1], front: "Draft", back: "Answer", origin: origin)
        let rejected = Card(sourcePages: [1], front: "Rejected", back: "Answer", verdict: .bad, origin: origin)
        let replaced = Card(sourcePages: [1], front: "Replaced", back: "Answer", verdict: .good,
                            origin: origin, supersededBy: [draft.id])
        var first = Lecture(moduleID: module.id, name: "Basics", pageCount: 1,
                            cards: [solve, hidden, draft, rejected, replaced])
        first.viewPreferences.reviewCardScope = .generation(selected)
        _ = try await store.createLecture(first, sourceURL: source)
        try Data("existing".utf8).write(to: output)
        await #expect(throws: LibraryError.self) {
            try await store.exportAnkiPackage(moduleID: module.id, to: output)
        }
        #expect(try Data(contentsOf: output) == Data("existing".utf8))
        let flip = Card(sourcePages: [1], front: "A < B & C?", back: "Yes\nIndeed", verdict: .good, feedback: "private", origin: origin)
        _ = try await store.updateLecture(moduleID: module.id, lectureID: first.id) { $0.cards.append(flip) }
        let now = Date()
        let catalog = try await store.studyCatalog(now: now)
        let entry = try #require(catalog.decks.first?.approvedCards.first { $0.id == flip.id })
        _ = try await store.gradeStudyCard(entry, rating: .good, eventID: UUID(), now: now,
                                           answeringTime: 2, permitEarly: false, extraNewPerModule: 0)
        let manual = Card(front: "Manual", back: "Answer", verdict: .good)
        var second = Lecture(moduleID: module.id, name: "Basics", pageCount: 1, cards: [
            manual, Card(sourcePages: [1], front: "Generated", back: "Answer", verdict: .good, origin: origin)
        ])
        second.viewPreferences.reviewCardScope = .other
        _ = try await store.createLecture(second, sourceURL: source)
        let archived = Lecture(moduleID: module.id, name: "Archived",
                               cards: [Card(front: "Archived", back: "Answer", verdict: .good)])
        _ = try await store.createLecture(archived)
        try await store.setLectureArchived(moduleID: module.id, lectureID: archived.id, archived: true)
        let practice = try await store.studyCatalog().decks.flatMap(\.approvedCards).filter { $0.card.solve == nil }
        #expect(practice.map(\.id) == [flip.id, manual.id])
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
        #expect(String(decoding: result, as: UTF8.self) == "A &lt; B &amp; C?|Yes<br>Indeed\nManual|Answer\n2|0\n0\n")
        #expect(try await store.loadLecture(moduleID: module.id, lectureID: first.id) == before)
    }
}
