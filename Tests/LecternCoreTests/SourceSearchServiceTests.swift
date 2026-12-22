import Foundation
import PDFKit
import SQLite3
import Testing
@testable import LecternCore

struct SourceSearchServiceTests {
    @Test func replacingOneModuleDoesNotChangeAnotherModulesIdenticalIDs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let index = SourceSearchIndex(rootURL: root)
        let id = UUID(), card = UUID()
        func install(_ module: UUID, _ term: String) throws -> ChatSourceLecture {
            let item = Lecture(id: id, moduleID: module, name: term, cards: [
                Card(id: card, front: "Shared keyword", back: term, verdict: .good)
            ])
            _ = try index.replaceLecture(moduleName: term, lectureNumber: 1, lecture: item, slideTexts: [:])
            return ChatSourceLecture(id: id, moduleID: module, moduleName: term, name: term,
                                     number: 1, slideCount: 0, approvedCardCount: 1)
        }
        let a = try install(UUID(), "Alpha")
        let b = try install(UUID(), "Beta")
        _ = try install(a.moduleID, "Changed")
        let service = try SourceSearchService.freeze(index: index, jobDirectory: root.appendingPathComponent("job"), lectures: [b])
        let hits = try service.search(groups: [.init(idea: "Scope", terms: ["keyword"])])
        #expect(hits.map(\.moduleID) == [b.moduleID])
        let hit = try #require(hits.first)
        #expect(try service.read(refs: [hit.ref]).first?.moduleID == b.moduleID)
        #expect(try index.card(moduleID: a.moduleID, lectureID: id, cardID: card)?.back == "Changed")
        #expect(throws: AIError.self) {
            try SourceSearchService.freeze(index: index, jobDirectory: root.appendingPathComponent("ambiguous"), lectures: [a, b])
        }
    }

    @Test func duplicateNamesPageByIDAndRejectDetachedOrFocusedOnlyLectures() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let index = SourceSearchIndex(rootURL: root)
        let texts = Dictionary(uniqueKeysWithValues: (1...18).map { ($0, "Evidence on page \($0).") })
        let sources = try (1...3).map { n in
            let lecture = Lecture(moduleID: UUID(), name: "Repeated", pageCount: 18)
            return try indexedSource(index, moduleID: lecture.moduleID, moduleName: "Repeated", number: 1,
                lecture: lecture, slideTexts: n == 3 ? texts.mapValues { "Private " + $0 } : texts)
        }
        let job = root.appendingPathComponent("job")
        let service = try SourceSearchService.freeze(index: index, jobDirectory: job, lectures: sources,
                                                     focusOnlyLectureID: sources[2].id)
        #expect(!service.promptLegend.contains("Evidence"))
        for source in sources.prefix(2) {
            #expect(service.promptLegend.contains(source.id.uuidString))
            let args = ["lectureID": source.id.uuidString, "content": "slides"]
            let first = try service.readLecture(arguments: args)
            #expect(first.contains(#""nextOffset":16"#))
            #expect(!first.contains("page 17."))
            #expect(try service.receipt().incompleteLectureRead == true)
            let last = try service.readLecture(arguments: ["lectureID": source.id.uuidString, "content": "slides", "offset": 16])
            #expect(last.contains("page 18."))
            #expect(!last.contains("nextOffset"))
            #expect(last.contains(#""incomplete":false"#))
            let selected = try service.readLecture(arguments: ["lectureID": source.id.uuidString, "content": "both", "slides": [7]])
            #expect(selected.contains("page 7."))
            #expect(!selected.contains("page 8."))
        }
        #expect(try service.receipt().slideCount == 36)
        #expect(try service.receipt().incompleteLectureRead != true)
        #expect(try service.search(groups: [.init(idea: "outside", terms: ["Private"])]).isEmpty)
        for id in [sources[2].id, UUID(), sources[0].moduleID] {
            #expect(throws: AIError.self) { try service.readLecture(arguments: ["lectureID": id.uuidString, "content": "both"]) }
        }
        #expect(throws: AIError.self) { try service.validateRetry(selection: .init(lectureIDs: [sources[0].id])) }
        #expect(throws: AIError.self) {
            try service.validateRetry(selection: .init(wholeModuleIDs: sources.map(\.moduleID),
                fullLectures: [sources[0].id: .init(includeSlides: false)]))
        }
    }

    @Test func phraseBeyondPreviewMatchesAcrossExtractedLineBreaksAndStaysScoped() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-source-index-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let index = SourceSearchIndex(rootURL: root)
        let includedModule = UUID()
        let excludedModule = UUID()
        let paragraph = String(repeating: "Preview text ", count: 14) + "lease\nliabilities require remeasurement under IFRS."
        var included = Lecture(moduleID: includedModule, name: "Financial Accounting", pageCount: 2)
        included.pdfLayoutRevision = UUID()
        let selected = try indexedSource(index, moduleID: includedModule, moduleName: "Financial Accounting",
                                         number: 6, lecture: included, slideTexts: [1: paragraph, 2: paragraph])
        var excluded = Lecture(moduleID: excludedModule, name: "Financial Analysis", pageCount: 1)
        excluded.pdfLayoutRevision = UUID()
        _ = try indexedSource(index, moduleID: excludedModule, moduleName: "Financial Analysis",
                              number: 8, lecture: excluded, slideTexts: [1: "lease liabilities also appear here."])
        let job = root.appendingPathComponent("Jobs/\(UUID().uuidString)", isDirectory: true)
        let service = try SourceSearchService.freeze(index: index, jobDirectory: job, lectures: [selected])

        let query = [ChatSourceSearchGroup(idea: "Lease measurement", terms: ["lease liabilities"])]
        let first = try service.search(groups: query)
        let second = try service.search(groups: query)
        #expect(first.map(\.ref) == ["L6 S1", "L6 S2"])
        #expect(first.map(\.ref) == second.map(\.ref))
        #expect(first.first?.snippet.contains("lease liabilities") == true)
        #expect((first.first?.snippet.count ?? 999) <= 242)
        #expect(try service.receipt().references["L6 S1"]?.page == 1)
        #expect(throws: AIError.self) { try service.read(refs: ["L8 S1"]) }
    }

    @Test func ignoresIndexedTextAfterSameSizePDFChangeWithRestoredModificationDate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-source-version-\(UUID())")
        let moduleID = UUID()
        let lecture = Lecture(moduleID: moduleID, name: "Accounting", pageCount: 1)
        let pdf = LibraryLayout.source(in: root, moduleID: moduleID, lectureID: lecture.id)
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: pdf.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: pdf)
        let modification = Date(timeIntervalSince1970: 1_767_225_600)
        try files.setAttributes([.modificationDate: modification], ofItemAtPath: pdf.path)
        let legacyIdentity = try SourceSearchIndex.pdfIdentity(pdf)
        let index = SourceSearchIndex(rootURL: root)
        _ = try index.replaceLecture(moduleName: "Accounting", lectureNumber: 1, lecture: lecture, slideTexts: [1: "Old text"])
        #expect(try index.cachedSlideTexts(moduleID: moduleID, lectureID: lecture.id,
                                           pdfLayoutRevision: lecture.pdfLayoutRevision, pageCount: 1) == [1: "Old text"])

        let file = try FileHandle(forWritingTo: pdf)
        try file.write(contentsOf: Data("new".utf8))
        try file.close()
        try files.setAttributes([.modificationDate: modification], ofItemAtPath: pdf.path)
        #expect(try SourceSearchIndex.pdfIdentity(pdf) == legacyIdentity)
        #expect(try index.cachedSlideTexts(moduleID: moduleID, lectureID: lecture.id,
                                           pdfLayoutRevision: lecture.pdfLayoutRevision, pageCount: 1) == nil)
    }

    @Test func reopensFrozenJSONSourcesWithLegacyIndexIdentity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-frozen-source-\(UUID())")
        let moduleID = UUID()
        let card = Card(front: "What is a recognition threshold?", back: "A criterion for recording.", verdict: .good)
        let lecture = Lecture(moduleID: moduleID, name: "Accounting", pageCount: 1, cards: [card])
        let pdfURL = LibraryLayout.source(in: root, moduleID: moduleID, lectureID: lecture.id)
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: pdfURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        try #require(pdf.write(to: pdfURL))

        let index = SourceSearchIndex(rootURL: root)
        let source = try indexedSource(index, moduleID: moduleID, moduleName: "Accounting",
                                       number: 1, lecture: lecture, slideTexts: [1: ""])
        let job = root.appendingPathComponent("Jobs/\(UUID().uuidString)")
        _ = try SourceSearchService.freeze(index: index, jobDirectory: job, lectures: [source])
        let legacy = try SourceSearchIndex.pdfIdentity(pdfURL)
        var database: OpaquePointer?
        let opened = sqlite3_open(index.databaseURL.path, &database)
        defer { sqlite3_close(database) }
        try #require(opened == SQLITE_OK)
        try #require(sqlite3_exec(database, "UPDATE source_lectures SET pdf_identity = '\(legacy)'",
                                 nil, nil, nil) == SQLITE_OK)
        let reopened = try SourceSearchService(index: index, jobDirectory: job)
        let query = [ChatSourceSearchGroup(idea: "Recognition", terms: ["recognition threshold"])]
        let hit = try #require(reopened.search(groups: query).first)
        #expect(try reopened.read(refs: [hit.ref]).first?.card?.id == card.id)

        try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_767_225_600)], ofItemAtPath: pdfURL.path)
        #expect(throws: AIError.self) { try reopened.search(groups: query) }
    }

    @Test func warmsCardOnlyLectureWithoutPDF() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-source-card-only-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let moduleID = UUID()
        let card = Card(front: "What is a recognition threshold?", back: "A criterion for recording.", verdict: .good)
        let lecture = Lecture(moduleID: moduleID, name: "Recognition", pageCount: 0, cards: [card])
        let pdfURL = root.appendingPathComponent("Modules/\(moduleID.uuidString)/Lectures/\(lecture.id.uuidString)/source.pdf")
        let index = SourceSearchIndex(rootURL: root)

        let status = try index.warmLecture(moduleName: "Accounting", lectureNumber: 1, lecture: lecture, pdfURL: pdfURL)
        #expect(status.pageCount == 0)
        #expect(status.hasText == false)
        #expect(try index.cachedSlideTexts(moduleID: moduleID, lectureID: lecture.id,
                                           pdfLayoutRevision: lecture.pdfLayoutRevision, pageCount: 0) == [:])
        #expect(try index.hasSlideText(moduleID: moduleID, lectureID: lecture.id,
                                       pdfLayoutRevision: lecture.pdfLayoutRevision, pageCount: 0) == false)

        let source = ChatSourceLecture(id: lecture.id, moduleID: moduleID, moduleName: "Accounting",
                                       name: lecture.name, number: 1, slideCount: 0, approvedCardCount: 1,
                                       hasSearchableSlideText: false)
        let service = try SourceSearchService.freeze(index: index,
            jobDirectory: root.appendingPathComponent("Jobs/\(UUID().uuidString)"), lectures: [source])
        let hit = try #require(try service.search(groups: [ChatSourceSearchGroup(
            idea: "Recognition", terms: ["recognition threshold"]
        )]).first)
        #expect(hit.ref == "L1 C1")
        #expect(try service.read(refs: [hit.ref]).first?.card?.id == card.id)
    }

    @Test func searchesOnlyGoodCurrentCardsExcludesSolveSampleAndReadsLinkedSlideImage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-source-cards-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let moduleID = UUID()
        let index = SourceSearchIndex(rootURL: root)
        let lectureID = UUID()

        let flip = Card(sourcePages: [2], front: "What is copper?", back: "Metal", verdict: .good)
        var sampleCard = Card(id: UUID(), sourcePages: [2], front: "What is a risk premium?",
                              back: "The return above the risk-free rate.", verdict: .good)
        sampleCard.solve = SolveCard(draft: SolveDraft(
            skill: "Measure a reserve", reason: "Apply the recognized method.", variation: "Change the amount.",
            sample: SolveCaseContent(prompt: "Calculate the dormant salvage reserve.",
                                     fields: [SolveField(prompt: "What is the recognized amount?")],
                                     explanation: "The dormant salvage reserve is recorded after the estimate.")))
        let unreviewed = Card(front: "unreviewed quartz phrase", back: "Never search this.", verdict: .unreviewed)
        let bad = Card(front: "bad cobalt phrase", back: "Never search this.", verdict: .bad)
        let needsWork = Card(front: "needswork amber phrase", back: "Never search this.", verdict: .needsAdjustment)
        let superseded = Card(front: "superseded jade phrase", back: "Never search this.", verdict: .good, supersededBy: [UUID()])
        var lecture = Lecture(id: lectureID, moduleID: moduleID, name: "Accounting", pageCount: 2,
                              cards: [flip, sampleCard, unreviewed, bad, needsWork, superseded])
        lecture.pdfLayoutRevision = UUID()
        let pdfURL = root.appendingPathComponent("Modules/\(moduleID.uuidString)/Lectures/\(lectureID.uuidString)/source.pdf")
        try FileManager.default.createDirectory(at: pdfURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        pdf.insert(PDFPage(), at: 1)
        guard pdf.write(to: pdfURL) else { throw SourceSearchIndexError.unavailable("Could not write the test PDF.") }

        let source = try indexedSource(index, moduleID: moduleID, moduleName: "Accounting", number: 6,
                                       lecture: lecture, slideTexts: [1: "", 2: ""])
        let job = root.appendingPathComponent("Jobs/\(UUID().uuidString)", isDirectory: true)
        let service = try SourceSearchService.freeze(index: index, jobDirectory: job, lectures: [source])
        let hits = try service.search(groups: [
            ChatSourceSearchGroup(idea: "Unreviewed", terms: ["unreviewed quartz"]),
            ChatSourceSearchGroup(idea: "Bad", terms: ["bad cobalt"]),
            ChatSourceSearchGroup(idea: "Needs work", terms: ["needswork amber"]),
            ChatSourceSearchGroup(idea: "Superseded", terms: ["superseded jade"]),
            ChatSourceSearchGroup(idea: "Metal", terms: ["copper"]),
            ChatSourceSearchGroup(idea: "Solve sample", terms: ["dormant salvage reserve"])
        ])
        #expect(hits.count == 1)
        let hit = try #require(hits.first)
        #expect(hit.idea == "Metal")
        #expect(hit.reference.kind == .card)
        #expect(hit.reference.cardID == flip.id)
        #expect(hit.reference.sourcePages == [2])

        let cardReads = try service.read(refs: [hit.ref])
        let cardRead = try #require(cardReads.first)
        #expect(cardRead.card?.solveSample == nil)
        #expect(cardRead.sourceSlideRefs == ["L6 S2"])
        let slideRead = try service.read(refs: cardRead.sourceSlideRefs)
        #expect(slideRead.count == 1)
        #expect(slideRead[0].kind == .slide)
        #expect(slideRead[0].imagePNG?.starts(with: Data([137, 80, 78, 71])) == true)
    }

    @Test func cardReferencesKeepTheirFrozenNumberWhenCardsAreReordered() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-source-card-order-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let moduleID = UUID()
        let index = SourceSearchIndex(rootURL: root)
        let selectedCard = Card(id: UUID(), front: "Distinctive actuarial reserve", back: "A measured obligation.", verdict: .good)
        let otherCard = Card(id: UUID(), front: "Another approved concept", back: "A separate topic.", verdict: .good)
        let original = Lecture(id: UUID(), moduleID: moduleID, name: "Risk", cards: [selectedCard, otherCard])
        let source = try indexedSource(index, moduleID: moduleID, moduleName: "Risk", number: 1,
                                       lecture: original, slideTexts: [:])
        let job = root.appendingPathComponent("Jobs/\(UUID().uuidString)", isDirectory: true)
        let service = try SourceSearchService.freeze(index: index, jobDirectory: job, lectures: [source])
        let hit = try #require(try service.search(groups: [ChatSourceSearchGroup(
            idea: "Reserve", terms: ["distinctive actuarial reserve"]
        )]).first)
        #expect(hit.ref == "L1 C1")

        var reordered = original
        reordered.cards = [otherCard, selectedCard]
        reordered.updatedAt = original.updatedAt.addingTimeInterval(1)
        _ = try index.replaceLecture(moduleName: "Risk", lectureNumber: 1, lecture: reordered, slideTexts: [:])
        let retryHit = try #require(try service.search(groups: [ChatSourceSearchGroup(
            idea: "Reserve", terms: ["distinctive actuarial reserve"]
        )]).first)
        #expect(retryHit.ref == "L1 C1")
        #expect(retryHit.reference.cardID == selectedCard.id)
        let read = try #require(try service.read(refs: [retryHit.ref]).first)
        #expect(read.card?.id == selectedCard.id)
        #expect(read.card?.number == 1)
        #expect(try index.cardMatches(reference: retryHit.reference, lecture: reordered))
    }

    @Test func fullReadBudgetCountsRepeatedRefsAndSurvivesProviderReconstruction() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-source-budget-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let moduleID = UUID()
        let index = SourceSearchIndex(rootURL: root)
        let card = Card(front: "What is an accounting policy?", back: "A chosen method.", verdict: .good)
        let lecture = Lecture(moduleID: moduleID, name: "Accounting", cards: [card])
        let source = try indexedSource(index, moduleID: moduleID, moduleName: "Accounting", number: 1,
                                       lecture: lecture, slideTexts: [:])
        let job = root.appendingPathComponent("Jobs/\(UUID().uuidString)", isDirectory: true)
        let firstProcess = try SourceSearchService.freeze(index: index, jobDirectory: job, lectures: [source])
        let hit = try #require(try firstProcess.search(groups: [ChatSourceSearchGroup(
            idea: "Policy", terms: ["accounting policy"]
        )]).first)

        #expect(try firstProcess.read(refs: [hit.ref, hit.ref]).count == 1)
        for _ in 0..<5 { _ = try firstProcess.read(refs: [hit.ref]) }
        let reopened = try SourceSearchService(jobDirectory: job)
        for _ in 0..<6 { _ = try reopened.read(refs: [hit.ref]) }
        #expect(throws: AIError.self) { try reopened.read(refs: [hit.ref]) }
        #expect(try reopened.receipt().cardCount == 1)
        #expect(try reopened.receipt().readCount == 1)

        try reopened.resetUsage()
        #expect(try reopened.read(refs: [hit.ref]).count == 1)
        for _ in 0..<6 {
            _ = try reopened.search(groups: [ChatSourceSearchGroup(idea: "Policy", terms: ["accounting policy"])])
        }
        #expect(throws: AIError.self) {
            try reopened.search(groups: [ChatSourceSearchGroup(idea: "Policy", terms: ["accounting policy"])])
        }
    }

    @Test func moduleTagsAlwaysMatchCitationSyntax() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-source-tags-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let index = SourceSearchIndex(rootURL: root)
        let firstModule = UUID()
        let secondModule = UUID()
        var firstLecture = Lecture(moduleID: firstModule, name: "Financial Accounting", pageCount: 1)
        firstLecture.pdfLayoutRevision = UUID()
        var secondLecture = Lecture(moduleID: secondModule, name: "123 !!!", pageCount: 1)
        secondLecture.pdfLayoutRevision = UUID()
        let first = try indexedSource(index, moduleID: firstModule, moduleName: "Financial Accounting & Financial Statements",
                                      number: 6, lecture: firstLecture, slideTexts: [1: "Capital reserves are measured."])
        let second = try indexedSource(index, moduleID: secondModule, moduleName: "123 !!!", number: 2,
                                       lecture: secondLecture, slideTexts: [1: "Capital reserves are reported."])
        let service = try SourceSearchService.freeze(index: index,
            jobDirectory: root.appendingPathComponent("Jobs/\(UUID().uuidString)"), lectures: [first, second])
        let hits = try service.search(groups: [ChatSourceSearchGroup(idea: "Reserves", terms: ["capital reserves"])])
        #expect(hits.contains { $0.ref.hasPrefix("FA L6 ") })
        #expect(hits.contains { $0.ref.hasPrefix("M L2 ") })
        #expect(hits.allSatisfy { ChatCitationMarkup.sourceReference(in: $0.ref) == $0.ref })
        #expect(service.promptLegend.contains("Financial Accounting & Financial Statements"))
    }

    private func indexedSource(_ index: SourceSearchIndex, moduleID: UUID, moduleName: String, number: Int,
                               lecture: Lecture, slideTexts: [Int: String]) throws -> ChatSourceLecture {
        let status = try index.replaceLecture(moduleName: moduleName, lectureNumber: number,
                                              lecture: lecture, slideTexts: slideTexts)
        return ChatSourceLecture(id: lecture.id, moduleID: moduleID, moduleName: moduleName,
                                 name: lecture.name, number: number, slideCount: lecture.pageCount,
                                 approvedCardCount: lecture.cards.filter { $0.verdict == .good && !$0.isSuperseded }.count,
                                 hasSearchableSlideText: status.hasText)
    }
}
