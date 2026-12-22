import Foundation
import CoreGraphics
import Testing
@testable import LecternCore

struct SolveStudyPersistenceTests {
    @Test func legacySolveCardsRemainStoredButNeverEnterStudyOrReview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Lectern-Solve-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Statistics")
        let pdf = root.appendingPathComponent("Variance.pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 300, height: 200)
        let context = try #require(CGContext(pdf as CFURL, mediaBox: &mediaBox, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        let lecture = try await store.importPDF(from: pdf, moduleID: module.id)
        let flip = Card(sourcePages: [1], front: "How do you calculate variance?", back: "E(X²) − E(X)²", verdict: .good)
        let sample = SolveVariance(outcomes: [0, 2], weights: [1, 1]).exercise
        let draft = SolveDraft(skill: "Calculate variance", reason: "Apply the formula", variation: "Vary the distribution", sample: sample)
        let draftID = UUID()
        let variant = SolveVariance(outcomes: [0, 4], weights: [1, 1]).exercise
        _ = try await store.updateLecture(moduleID: module.id, lectureID: lecture.id) { latest in
            latest.cards = [flip]
            var job = Job(id: draftID, kind: .generate, pages: [1])
            job.state = .running
            try LectureReducer.reduce(&latest, action: .startJob(job))
            try LectureReducer.reduce(&latest, action: .landGeneration(jobID: draftID,
                cards: [CardDraft(front: sample.prompt, back: sample.explanation, sourcePages: [1], solve: draft)],
                skipped: [], usage: nil))
        }
        let generated = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        let solve = try #require(generated.cards.last)
        #expect(solve.solve?.activeCases.count == 1)
        #expect(solve.verdict == .unreviewed)
        let beforeApproval = StudyCard(moduleID: module.id, lectureID: lecture.id, lectureName: lecture.name,
                                       moduleName: module.name, card: solve, memory: nil)
        #expect(try await store.solveRefillCandidate(beforeApproval) == nil)
        #expect(try await store.appendSolveCases([variant], to: beforeApproval) == 0)
        _ = try await store.updateLecture(moduleID: module.id, lectureID: lecture.id) { latest in
            try LectureReducer.reduce(&latest, action: .setVerdict(cardID: solve.id, .good))
        }

        let at = Date(timeIntervalSince1970: 1_767_312_000)
        let catalog = try await store.studyCatalog(now: at)
        #expect(catalog.decks.first?.approvedCards.map(\.id) == [flip.id])
        var options = StudySessionOptions()
        options.cardTypes = .solve
        #expect(catalog.plan(options: options, now: at).cards.map(\.id) == [flip.id])
        let persisted = try await LibraryStore(rootURL: root).loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(persisted.cards.last?.solve == solve.solve)
        #expect(persisted.visibleCards.allSatisfy { $0.solve == nil })
        #expect(persisted.coverage(page: 1) == 1)
    }

    @Test func legacyProposalExportsOnlyTheFlip() throws {
        let flip = Card(sourcePages: [1], front: "Variance formula", back: "E(X²) − E(X)²", verdict: .good)
        let sample = SolveVariance(outcomes: [0, 4], weights: [1, 1]).exercise
        let draft = SolveDraft(skill: "Calculate variance", reason: "Practice calculation", variation: "New probabilities", sample: sample)
        var lecture = Lecture(moduleID: UUID(), name: "Statistics", pageCount: 1, cards: [flip])
        let proposal = Proposal(jobID: UUID(), baseRevisionID: try #require(flip.currentRevisionID),
                                cards: [CardDraft(front: sample.prompt, back: sample.explanation, sourcePages: [1], solve: draft)])
        lecture.cards[0].proposal = proposal
        try LectureReducer.reduce(&lecture, action: .acceptProposal(cardID: flip.id, approve: true))
        #expect(lecture.cards.first == flip)
        let solve = try #require(lecture.cards.last)
        #expect(solve.id != flip.id && solve.solve?.draft == draft)
        let exported = try AnkiExporter.export(lecture: lecture, moduleName: "Math")
        #expect(exported.cardIDs == [flip.id])
        #expect(!exported.text.contains("Var(X)"))
        #expect(!exported.text.contains("4.0"))
    }

    @Test(arguments: [false, true])
    func orderingCardsStayHiddenAcrossSavedAttempts(withLegacyHistory: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Lectern-Ordering-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Accounting")
        let pdf = root.appendingPathComponent("Closing.pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 300, height: 200)
        let context = try #require(CGContext(pdf as CFURL, mediaBox: &mediaBox, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        let lecture = try await store.importPDF(from: pdf, moduleID: module.id)
        let sequence = ["Adjust", "Close", "Verify"]
        let sample = SolveCaseContent(prompt: "Put the closing stages in order.", fields: [
            SolveField(prompt: "Closing stages", order: SolveOrder(items: sequence, sequences: [sequence]))
        ], explanation: "Adjust the balances, close temporary accounts, then verify the post-closing balances.")
        let draft = SolveDraft(skill: "Closing sequence", reason: "Recall the steps", variation: "Shuffle the steps", sample: sample)
        var variant = sample
        variant.prompt = "Reorder the month-end closing stages."
        let legacyVariant = SolveCase(content: variant)
        var solve = SolveCard(draft: draft)
        let sampleCase = try #require(solve.cases.first)
        if withLegacyHistory { solve.cases.append(legacyVariant) }
        var orderingCard = Card(sourcePages: [1], front: sample.prompt, back: sample.explanation, verdict: .good)
        orderingCard.solve = solve
        let card = orderingCard
        _ = try await store.updateLecture(moduleID: module.id, lectureID: lecture.id) { $0.cards = [card] }

        let at = Date(timeIntervalSince1970: 1_767_312_000)
        let directory = store.moduleDirectory(module.id)
        let snapshot = directory.appendingPathComponent(StudyJournal.snapshotName)
        if withLegacyHistory {
            var journal = try StudyJournal(directory: directory)
            try journal.append(StudyJournalEvent(
                id: UUID(), cardID: card.id, at: at, studyDay: StudyCatalog.studyDay(at: at, timeZone: .current),
                source: .presentation, payload: .present(caseID: sampleCase.id)
            ))
            try FileManager.default.removeItem(at: snapshot)
        }

        let catalog = try await store.studyCatalog(now: at)
        #expect(catalog.plan(now: at).cards.isEmpty)
        let reopened = try await LibraryStore(rootURL: root).loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(reopened.cards.first?.solve == card.solve)
    }
}
