import Foundation
import PDFKit
import Testing
@testable import LecternCore

/// Sol can opt into a fresh slot. Normal test runs only create temporary libraries.
struct TopicMapFixtureTests {
    private func lecturePDF(_ url: URL, number: Int) throws {
        let pdf = PDFDocument()
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 640 + number, height: 480), for: .mediaBox)
        let note = PDFAnnotation(bounds: CGRect(x: 40, y: 220, width: 560, height: 180), forType: .freeText, withProperties: nil)
        note.contents = "FS \(number) · Accounting\nRecognise revenue. Split the price of a bundle.\nCalculate depreciation and compare methods.\nExample: a €120 asset is written off over three years."
        page.addAnnotation(note)
        pdf.insert(page, at: 0)
        try #require(pdf.write(to: url))
    }

    /// Seed only the motion scenario in a fresh QA slot. The QA provider uses fixed six-page readings.
    @Test func topicMotionFixture() async throws {
        guard let location = ProcessInfo.processInfo.environment["LECTERN_MOTION_QA_FIXTURE"] else { return }
        let fixture = URL(fileURLWithPath: location).resolvingSymlinksInPath()
        let root = fixture.appendingPathComponent("Library")
        try #require(fixture.deletingLastPathComponent().lastPathComponent == "fixtures")
        try #require(fixture.lastPathComponent.count == 64)
        try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Accounting")
        for i in 1...3 {
            let pdf = PDFDocument()
            let url = fixture.appendingPathComponent("FS \(i).pdf")
            for j in 0..<6 {
                try lecturePDF(url, number: 6 * (i - 1) + j + 1)
                let page = try #require(PDFDocument(url: url)?.page(at: 0))
                pdf.insert(page, at: j)
            }
            try #require(pdf.write(to: url))
            _ = try await store.importPDF(from: url, moduleID: module.id)
        }
        for marker in ["lectern-ask-fixture", "lectern-topic-motion"] {
            try Data().write(to: root.appendingPathComponent(marker), options: .withoutOverwriting)
        }
    }

    private func seed(_ root: URL) async throws {
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let exam = try ExamDate(date: Date().addingTimeInterval(35 * 86400), timeZone: .current)
        _ = try await store.createModule(Module(name: "Psychology & Organizational Behavior", plannedLectureCount: 12))
        let ready = try await store.createModule(Module(name: "Financial Accounting & Financial Statements", plannedLectureCount: 12, examDate: exam))
        let pending = try await store.createModule(name: "Business Law")
        let topics = ["Recognise revenue", "Write an asset down", "Read an income statement",
                      "Recognise liabilities and provisions", "Finance the operations", "Read a cash flow statement"]
        let titles = ["Set cost, life and residual value", "Compare depreciation methods", "Test an asset for impairment"]
        let responses = try topics.map { title in
            let skills = titles.map { TopicMap.Skill(topic: title, part: $0, pages: [1]) }
            return AIResponse(content: try PromptBuilder.json(["skills": skills]))
        }
        let noMerges = AIResponse(content: #"{"topics":[],"parts":[]}"#)
        let provider = FakeAIProvider(responses: responses.flatMap { [$0, noMerges] })
        let runner = JobRunner(store: store, providers: [provider])
        for number in 1...6 {
            let url = folder.appendingPathComponent("FS \(number).pdf")
            try lecturePDF(url, number: number)
            let lecture = try await store.importPDF(from: url, moduleID: ready.id)
            if number == 1 {
                // Let QA compare the same Ask controls in Review, Study and the map.
                _ = try await store.updateLecture(moduleID: ready.id, lectureID: lecture.id) { value in
                    value.cards = [
                        Card(sourcePages: [1], front: "What is depreciation?", back: "An allocation of cost.", verdict: .good),
                        Card(sourcePages: [1], front: "When is revenue recognised?", back: "As obligations are satisfied.")
                    ]
                }
            }
            _ = try await store.importPDF(from: url, moduleID: pending.id)
            _ = try await runner.generateMap(ready.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
        }
        let batchRunner = JobRunner(store: store, providers: [FakeAIProvider(responses: responses + [noMerges])])
        let batch = try await batchRunner.generateMap(pending.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
        let current = try await store.workspace(ready.id)
        #expect(current.map?.topics.map(\.title) == topics)
        #expect(batch.map?.topics.map(\.title) == topics)
        #expect(await provider.requests.count == 12)
        _ = try await store.changeWorkspace(pending.id) { workspace, _ in workspace = ModuleWorkspace() }
        var map = try #require(current.map)
        let first = map.topics[1].parts[1].id
        let question = PracticeFile.Question(page: 1, text: "Compare depreciation methods for 8 marks", type: "Calculation", marks: 8)
        let extra = PracticeFile.Question(page: 1, text: "Explain hedge accounting", type: "Explanation")
        let url = folder.appendingPathComponent("Old exam 2024.pdf")
        try lecturePDF(url, number: 7)
        let data = try Data(contentsOf: url)
        let file = PracticeFile(name: "Old exam 2024", kind: .exam, questions: [question, extra], pageCount: 1, digest: PromptBuilder.hash(data))
        let saved = try await store.addPractice([(file, data)], moduleID: ready.id)
        let match = FakeAIProvider(responses: [.init(content: #"{"matches":[{"question":1,"part":"\#(first)"},{"question":2,"part":""}]}"#)])
        let matching = JobRunner(store: store, providers: [match])
        let updated = try await matching.generateMap(ready.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
        map = try #require(updated.map)
        #expect(map.focus(files: saved.files).first?.title == topics[1])
        #expect(map.evidence.filter { $0.partID == nil }.count == 1)
        #expect(map.topics.count == 6)
        _ = try await store.setPracticeKind(.exercises, moduleID: ready.id, fileID: file.id)
        let corrected = try await matching.generateMap(ready.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
        #expect(corrected.map?.focus(files: corrected.files).isEmpty == true)
        _ = try await store.setPracticeKind(.exam, moduleID: ready.id, fileID: file.id)
        let final = try await matching.generateMap(ready.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
        #expect(await match.requests.count == 1)
        for i in map.topics.indices {
            map.contents.topics[i].detail = .init(explanation: "All methods write off the same total. They differ in when.",
                    question: "What is the annual charge on a €120 asset used for three years?",
                    answer: "With straight-line depreciation and no residual value, €120 divided by 3 gives €40.")
        }
        map.messages = ["What does the exam ask?", "Compare depreciation methods for 8 marks."]
        _ = try await store.publish(map, moduleID: ready.id, revision: final.revision)
        try await seedLargeMap(store, pdf: folder.appendingPathComponent("FS 1.pdf"))
    }

    /// As big as a real two-course map, with nothing explained yet.
    private func seedLargeMap(_ store: LibraryStore, pdf: URL) async throws {
        let module = try await store.createModule(name: "Large topic map")
        let pages = try #require(PDFDocument(url: pdf))
        for i in 1...11 { pages.insert(PDFPage(), at: i) }
        let source = pdf.deletingLastPathComponent().appendingPathComponent("Practice lecture.pdf")
        try #require(pages.write(to: source))
        _ = try await store.importPDF(from: source, moduleID: module.id)
        let skills = (1...110).flatMap { topic in
            (1...5).map { TopicMap.Skill(topic: "Topic \(topic)", part: "Skill \($0) of topic \(topic)", pages: [$0, $0 + 5, 12]) }
        }
        let placements = (0..<11).map { i in
            TopicMap.Placement(name: "Theme \(i + 1)", topics: Array((10 * i + 1)...(10 * i + 10)))
        }
        let groups = try PromptBuilder.json(placements)
        let provider = FakeAIProvider(responses: [
            .init(content: try PromptBuilder.json(["skills": skills])),
            .init(content: #"{"topics":[],"parts":[],"themes":\#(groups)}"#)
        ])
        let result = try await JobRunner(store: store, providers: [provider])
            .generateMap(module.id, backend: .claudeCLI, model: "opus") { _, _, _ in }
        let map = try #require(result.map)
        #expect(map.topics.count == 110)
        #expect(map.themes.map(\.name) == placements.map(\.name))
        let requests = await provider.requests
        #expect(requests.count == 2 && requests.last?.pdf == nil)
    }

    @Test func incrementalAndBatchAgreeOnSixLectures() async throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        if let location = ProcessInfo.processInfo.environment["LECTERN_TOPIC_QA_FIXTURE"] {
            let fixture = URL(fileURLWithPath: location).resolvingSymlinksInPath()
            let root = fixture.appendingPathComponent("Library")
            try #require(fixture.deletingLastPathComponent().lastPathComponent == "fixtures")
            try #require(fixture.lastPathComponent.count == 64)
            try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
            try await seed(root)
            try Data().write(to: root.appendingPathComponent("lectern-ask-fixture"), options: .withoutOverwriting)
        } else {
            try await seed(temporary)
        }
    }

    @Test func failedGroupingWaitsForAnUpdateAndLegacySortRunsOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let id = try await store.createModule(name: "Methods").id
        let url = root.appendingPathComponent("Methods.pdf")
        try lecturePDF(url, number: 1)
        _ = try await store.importPDF(from: url, moduleID: id)
        let skills = (1...20).map { TopicMap.Skill(topic: "Topic \($0)", part: "Skill \($0)", pages: [1]) }
        let sorted = AIResponse(content: #"{"themes":[{"name":"A","topics":[1,2,3,4,5,6,7,8,9,10]},{"name":"B","topics":[11,12,13,14,15,16,17,18,19,20]}]}"#)
        let provider = FakeAIProvider(responses: [
            .init(content: try PromptBuilder.json(["skills": skills])),
            .init(content: #"{"topics":[],"parts":[],"themes":[{"name":"Incomplete","topics":[1]}]}"#),
            sorted, sorted
        ])
        let runner = JobRunner(store: store, providers: [provider])
        let first = try await runner.generateMap(id, backend: .claudeCLI, model: "test") { _,_,_ in }
        let flat = try #require(first.map)
        #expect(flat.topics.count == 20 && flat.themes.isEmpty && !flat.needsThemeMigration)
        _ = try await runner.sortLegacyMap(id, backend: .claudeCLI, model: "test")
        _ = try await runner.generateMap(id, backend: .claudeCLI, model: "test", automatic: true) { _,_,_ in }
        #expect(await provider.requests.count == 2)

        let data = try Data(contentsOf: url)
        let file = PracticeFile(name: "Practice", kind: .exercises, questions: [], pageCount: 1, digest: PromptBuilder.hash(data))
        _ = try await store.addPractice([(file, data)], moduleID: id)
        let updated = try await runner.generateMap(id, backend: .claudeCLI, model: "test", automatic: true) { _,_,_ in }
        #expect(updated.map?.themes.count == 2 && updated.map?.topics == flat.topics)
        #expect(await provider.requests.count == 3)

        _ = try await store.changeWorkspace(id) { value, _ in
            value.map?.contents.themes = nil
            value.map?.contents.topics[0].parts[0].detail = .init(explanation: "Legacy", question: "Q", answer: "A")
        }
        let migrated = try await runner.sortLegacyMap(id, backend: .claudeCLI, model: "test")
        #expect(migrated.map?.themes.count == 2 && migrated.map?.topics[0].detail == nil)
        #expect(migrated.map?.topics[0].parts[0].detail?.explanation == "Legacy")
        _ = try await runner.sortLegacyMap(id, backend: .claudeCLI, model: "test")
        let requests = await provider.requests
        #expect(requests.count == 4 && requests.dropFirst().allSatisfy { $0.pdf == nil })
    }

    @Test func selectionsAndDeletionSurviveRestartAndFailedReads() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let id = try await store.createModule(name: "Accounting").id
        var lectures: [UUID] = []
        for n in 1...2 {
            let url = root.appendingPathComponent("Lecture \(n).pdf")
            try lecturePDF(url, number: n)
            lectures.append(try await store.importPDF(from: url, moduleID: id).id)
        }
        let first = lectures[0]
        let responses = (1...2).map { n in
            AIResponse(content: #"{"skills":[{"topic":"Topic \#(n)","part":"Test","pages":[1]},{"topic":"Other \#(n)","part":"More","pages":[1]}]}"#)
        }
        let provider = FakeAIProvider(responses: responses + [.init(content: "{}"), .init(content: #"{"topics":[],"parts":[]}"#)])
        let runner = JobRunner(store: store, providers: [provider])
        let generated = try await runner.generateMap(id, backend: .claudeCLI, model: "opus") { _, _, _ in }
        var original = try #require(generated.map)
        original.contents.topics[0].parts[0].edited = true
        original.contents.topics[0].parts[0].detail = .init(explanation: "A", question: "B", answer: "C")
        original.messages = ["Question", "Answer"]
        original.savedChats = [.init(messages: ["Earlier", "Answer"], updatedAt: Date())]
        let saved = try await store.publish(original, moduleID: id, revision: generated.revision)
        await #expect(throws: LibraryError.self) {
            _ = try await store.selectMapLectures(id, revision: saved.revision, excluding: Set(lectures))
        }
        let left = try await store.selectMapLectures(id, revision: saved.revision, excluding: [first])
        #expect(left.map?.removedTopicCount == 1)
        #expect(left.map?.topics.first?.parts.first?.sources.isEmpty == true)
        let automatic = try await runner.generateMap(id, backend: .claudeCLI, model: "opus", automatic: true) { _, _, _ in }
        #expect(automatic == left)
        let restored = try await store.acknowledgeMap(id, revision: left.revision, undo: true)
        #expect(restored.excluded.isEmpty && restored.map == original)
        _ = try await store.selectMapLectures(id, revision: restored.revision, excluding: [first])
        let included = try await runner.generateMap(id, backend: .claudeCLI, model: "opus", excluding: []) { _, _, _ in }
        #expect(included.map?.lectureCount == 2)
        #expect(await provider.requests.count == 4)
        let again = try await store.acknowledgeMap(id, revision: included.revision, undo: true)
        #expect(again.excluded == [first] && again.map?.lectureCount == 1)
        let deleted = try await store.deleteMap(id, revision: again.revision)
        #expect(deleted.cache.isEmpty && deleted.map == nil && deleted.excluded == [first])
        let idle = try await runner.generateMap(id, backend: .claudeCLI, model: "opus", automatic: true) { _, _, _ in }
        #expect(idle == deleted)
        _ = try await store.selectMapLectures(id, revision: idle.revision, excluding: [])
        let failure = JobRunner(store: store, providers: [FakeAIProvider(responses: [responses[0], .init(content: "{}")])])
        await #expect(throws: (any Error).self) {
            _ = try await failure.generateMap(id, backend: .claudeCLI, model: "opus") { _, _, _ in }
        }
        let reopened = LibraryStore(rootURL: root)
        let partial = try await reopened.workspace(id)
        #expect(partial.cache.count == 1 && partial.canRestoreMap)
        let undo = try await reopened.restoreMap(id, revision: partial.revision)
        #expect(undo.map == again.map && undo.excluded == again.excluded && undo.cache == again.cache)
        _ = try await reopened.deleteMap(id, revision: undo.revision)
        let fresh = JobRunner(store: reopened, providers: [FakeAIProvider(responses: [responses[1]])])
        let replacement = try await fresh.generateMap(id, backend: .claudeCLI, model: "opus") { _, _, total in
            #expect(total == 1)
        }
        #expect(!replacement.canRestoreMap && replacement.map?.messages.isEmpty == true)
    }

    @Test func splitNamesTheChosenGroupAndFallsBackWithoutLosingParts() async throws {
        let page = TopicMap.Page(lectureID: UUID(), page: 1)
        let names = ["Cost", "Price", "Lifetime", "Allocation", "Residual value", "Timing", "Tax", "Cash", "Margin"]
        let edits = names.map { TopicMap.Edit(action: .add, topic: "Accounting", part: $0, value: "", sources: [page]) }
        var map = TopicMap()
        try await map.addReading(edits, read: [page]) { _, _ in
            .init(title: "Calculate depreciation", indices: [1, 3, 5])
        }
        #expect(map.topics.map(\.title) == ["Accounting", "Calculate depreciation"])
        #expect(map.topics[1].parts.map(\.title) == ["Cost", "Lifetime", "Residual value"])
        var fallback = TopicMap()
        try await fallback.addReading(edits, read: [page]) { _, _ in throw AIError.configuration("Offline") }
        #expect(fallback.topics.map(\.title) == ["Accounting", "Accounting 2"])
        #expect(Set(fallback.topics.flatMap(\.parts).map(\.title)) == Set(names))
    }
}
