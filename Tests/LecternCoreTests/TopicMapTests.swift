import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct TopicMapTests {
    @Test func pageSentencesUseAttachmentOrderAndIgnoreBadEntries() throws {
        let attachment = [UUID(), UUID(), UUID()].map { TopicMap.Page(lectureID: $0, page: 17) }
        let json = """
        {"explanation":"A","question":"B","answer":"C","sentences":[
            {"page":1,"text":"Unrequested exercise"},{"page":3,"text":" Notes "},
            {"page":4,"text":"Unknown"},{"page":2},{"page":"2","text":"Wrong type"},
            null,{"page":2,"text":" "},{"page":2,"text":"Lecture"},{"page":2,"text":"Duplicate"}]}
        """
        let response = try JSONDecoder().decode(TopicExplanationResponse.self, from: Data(json.utf8))
        let detail = response.mapped(to: attachment, requested: [2, 3])
        #expect(detail.sentences?.map(\.source) == [attachment[2], attachment[1]])
        #expect(detail.sentences?.map(\.text) == ["Notes", "Lecture"])
        let legacy = Data(#"{"explanation":"A","question":"B","answer":"C"}"#.utf8)
        let saved = try JSONDecoder().decode(TopicMap.Explanation.self, from: legacy)
        #expect(saved.sentences == nil)
        #expect(response.mapped(to: attachment, requested: []) == saved)
    }

    @Test func changesAreAtomicAndRequireReadPages() throws {
        var map = TopicMap()
        let page = TopicMap.Page(lectureID: UUID(), page: 1)
        func add(_ n: Int) -> TopicMap.Edit {
            .init(action: .add, topic: "Recognise revenue", part: "Allocate price \(n)", value: "", sources: [page])
        }
        try map.apply([add(0)], read: [page], automatic: true)
        let pin = TopicMap.Edit(action: .pin, topic: "Recognise revenue", part: "Allocate price 0", value: "", sources: [])
        try map.apply([pin], read: [], automatic: false)
        try map.apply((1...8).map(add), read: [page], automatic: true)
        #expect(map.topics.count == 2)
        #expect(map.topics.first?.parts.first?.edited == true)
        let before = map
        let hide = TopicMap.Edit(action: .hide, topic: "Recognise revenue", part: "Allocate price 0", value: "", sources: [])
        #expect(throws: LibraryError.self) { try map.apply([hide, add(9)], read: [], automatic: false) }
        #expect(map == before)
        #expect(throws: LectureError.self) { try map.apply([hide], read: [page], automatic: true) }
        map.removeLecture(page.lectureID)
        map.prune()
        #expect(map.topics.flatMap(\.parts).map(\.title) == ["Allocate price 0"])
    }

    @Test func fullEditedTopicKeepsItsPartsAndNewOnesFollow() throws {
        var map = TopicMap()
        let page = TopicMap.Page(lectureID: UUID(), page: 1)
        func add(_ n: Int) -> TopicMap.Edit {
            .init(action: .add, topic: "Revenue", part: "Part \(n)", value: "", sources: [page])
        }
        try map.apply((1...8).map(add), read: [page], automatic: true)
        try map.apply([.init(action: .rename, topic: "Revenue", part: "", value: "Recognise revenue", sources: [])], read: [], automatic: false)
        let before = map.topics[0]
        func more(_ n: Int) -> TopicMap.Edit {
            .init(action: .add, topic: "Recognise revenue", part: "Part \(n)", value: "", sources: [page])
        }
        try map.apply([more(9), more(10), more(9)], read: [page], automatic: true)
        #expect(map.topics[0] == before)
        #expect(map.topics.count == 2)
        #expect(map.topics[1].parts.map(\.title) == ["Part 9", "Part 10"])
    }

    @Test func chatChangesReadAsOneSplit() {
        func edit(_ action: TopicMap.Edit.Action, _ part: String, _ value: String = "") -> TopicMap.Edit {
            .init(action: action, topic: "Write an asset down", part: part, value: value, sources: [])
        }
        let split = TopicMap.Change(title: "Split into two parts", before: "Both", after: ["First", "Second"])
        #expect(TopicMap.Change.list([edit(.hide, "Revalue"), edit(.rename, "Both", "First"), edit(.split, "First", "Second")])
            == [.init(title: "Hidden", before: "Revalue", after: []), split])
        #expect(TopicMap.Change.list([edit(.split, "Both", "Second"), edit(.rename, "Both", "First")]) == [split])
    }

    @Test func uploadNoticeOutlivesAChatChangeAndItsUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Accounting")
        let file = UUID()
        let upload = TopicMap.Contents()
        let chat = TopicMap.Contents(topics: [.init(title: "Before chat", parts: [.init(title: "Part", sources: [], edited: true)])])
        func save(changes: [TopicMap.Change], previous: TopicMap.Contents) async throws -> ModuleWorkspace {
            var map = TopicMap()
            map.notice = "Exam added"
            map.changedFileID = file
            map.changes = changes
            map.previous = previous
            return try await store.publish(map, moduleID: module.id, revision: store.workspace(module.id).revision)
        }
        let hidden = TopicMap.Change(title: "Hidden", before: "Part", after: [])

        var value = try await save(changes: [hidden], previous: chat)
        value = try await store.acknowledgeMap(module.id, revision: value.revision, undo: true)
        #expect(value.map?.notice == "Exam added" && value.map?.changedFileID == file)
        #expect(value.map?.topics.first?.title == "Before chat")
        #expect(value.map?.changes == [hidden] && value.map?.canUndo == false)
        #expect(value.map?.canRedo == true)
        let undoneRevision = value.revision
        value = try await store.acknowledgeMap(module.id, revision: value.revision, undo: false)
        #expect(value.map?.notice == nil && value.map?.canRedo == true)
        await #expect(throws: LectureError.self) {
            _ = try await store.redoMapChange(module.id, revision: undoneRevision)
        }
        value = try await store.newMapChat(module.id, revision: value.revision)
        #expect(value.map?.canRedo == false && value.map?.changes.isEmpty == true)
        let clearedRevision = value.revision
        await #expect(throws: LectureError.self) {
            _ = try await store.redoMapChange(module.id, revision: clearedRevision)
        }

        value = try await save(changes: [hidden], previous: chat)
        value = try await store.acknowledgeMap(module.id, revision: value.revision, undo: false)
        #expect(value.map?.notice == nil && value.map?.changes == [hidden] && value.map?.canUndo == true)

        value = try await save(changes: [hidden], previous: chat)
        value = try await store.newMapChat(module.id, revision: value.revision)
        #expect(value.map?.notice == "Exam added" && value.map?.canUndo == false)

        value = try await save(changes: [], previous: upload)
        value = try await store.acknowledgeMap(module.id, revision: value.revision, undo: true)
        #expect(value.map?.notice == nil && value.map?.changedFileID == nil && value.map?.canUndo == false)
    }

    @Test func typedExamDates() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let today = try ExamDate(year: 2026, month: 12, day: 22).date(in: zone)
        func read(_ text: String) -> ExamDate? { ExamDate(typed: text, today: today, timeZone: zone) }
        let exam = try ExamDate(year: 2027, month: 1, day: 29)
        for text in ["29.1.2027", "29.01.27", "29/1", "29. Jan. 2027", "29 january", "Jan 29, 2027", "29. Januar", "2027-01-29"] {
            #expect(read(text) == exam, "\(text)")
        }
        #expect(try read("24.12") == ExamDate(year: 2026, month: 12, day: 24))
        #expect(try read("3 März") == ExamDate(year: 2027, month: 3, day: 3))
        for text in ["31.2.2027", "29", "29.1.2", "soon", "29 xyz", "1.2.3.4"] { #expect(read(text) == nil, "\(text)") }
    }

    @Test func generateExplainAskUndoAndReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Accounting")
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        let url = root.appendingPathComponent("FS1.pdf")
        try #require(pdf.write(to: url))
        let lecture = try await store.importPDF(from: url, moduleID: module.id)
        let provider = FakeAIProvider(responses: [
            .init(content: #"{"skills":[{"topic":"Revenue","part":"Price","pages":[1]},{"topic":"Revenue","part":"Timing","pages":[1]},{"topic":"Revenue","part":"Allocation","pages":[1]}]}"#),
            .init(content: #"{"topics":[],"parts":[]}"#),
            .init(content: #"{"explanation":"A","question":"B","answer":"C","sentences":[{"page":1,"text":"Price."}]}"#),
            .init(content: #"{"pages":[{"lectureID":"\#(lecture.id)","page":1}]}"#),
            .init(content: #"{"message":"Done","edits":[{"action":"hide","topic":"Revenue","part":"Price","value":"","sources":[]},{"action":"rename","topic":"Revenue","part":"Timing","value":"When to post","sources":[]}]}"#)
        ])
        let runner = JobRunner(store: store, providers: [provider])
        let first = try await runner.generateMap(module.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
        let topic = try #require(first.map?.topics.first)
        #expect(topic.detail == nil)
        for _ in 0..<2 {
            _ = try await runner.generateMap(module.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
            _ = try await runner.explainTopic(topic.id, in: module.id, backend: .claudeCLI, model: "opus")
        }
        let revision = try await store.workspace(module.id).revision
        let turn = try await runner.askMap("Hide Price and rename Timing", in: module.id, backend: .claudeCLI,
                                           model: "opus", revision: revision, topicID: topic.id)
        guard case .proposal(let proposal) = turn else { Issue.record("Missing proposal"); return }
        let changed = try await runner.applyMapProposal(proposal, backend: .claudeCLI, model: "opus")
        #expect(changed.map?.topics.first?.parts.first?.hidden == true)
        #expect(changed.map?.topics.first?.parts[1].title == "When to post")
        #expect(changed.map?.changedMessage == 1)
        #expect(changed.map?.changes.map(\.title) == ["Hidden", "Renamed"])
        let restored = try await store.acknowledgeMap(module.id, revision: changed.revision, undo: true)
        #expect(restored.map?.topics.first?.detail?.answer == "C")
        #expect(restored.map?.topics.first?.detail?.sentences?.first?.source == TopicMap.Page(lectureID: lecture.id, page: 1))
        #expect(restored.map?.topics.first?.parts[1].title == "Timing")
        #expect(restored.map?.canUndo == false)
        #expect(try await LibraryStore(rootURL: root).workspace(module.id) == restored)
        let cleared = try await store.newMapChat(module.id, revision: restored.revision)
        #expect(cleared.map?.messages.isEmpty == true)
        #expect(cleared.map?.topics == restored.map?.topics)
        #expect(await provider.requests.count == 5)
        for request in await provider.requests {
            _ = try JSONSerialization.jsonObject(with: Data(try #require(request.outputSchema).utf8))
        }
    }

    /// Answers only when told to, so a test decides which reading finishes first.
    private actor GatedProvider: AIProvider {
        nonisolated let backend: AIBackend = .claudeCLI
        private var waiting: [(AIRequest, CheckedContinuation<AIResponse, Never>)] = []
        private(set) var requests: [AIRequest] = []

        func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
            requests.append(request)
            if request.isLive == true {
                onEvent(.text(#"{"explanation":"First ha"#))
                onEvent(.text(#"lf","question":"Q"#))
            }
            return await withCheckedContinuation { waiting.append((request, $0)) }
        }

        func started(_ count: Int) async throws {
            for _ in 0..<1000 where requests.count < count { try await Task.sleep(for: .milliseconds(5)) }
            try #require(requests.count >= count)
        }

        func answer(_ text: String, _ content: String) throws {
            let index = try #require(waiting.firstIndex { $0.0.prompt.contains(text) })
            waiting.remove(at: index).1.resume(returning: AIResponse(content: content))
        }
    }

    private actor Drafts {
        private(set) var last: TopicMap.Explanation?
        func add(_ draft: TopicMap.Explanation) { if draft.length > (last?.length ?? 0) { last = draft } }
    }

    @Test func topicsAreReadSideBySideAndDuringAMapUpdate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Psychology")
        func upload(_ name: String, width: CGFloat) async throws {
            let pdf = PDFDocument(), page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: width, height: 480), for: .mediaBox)
            pdf.insert(page, at: 0)
            let url = root.appendingPathComponent(name)
            try #require(pdf.write(to: url))
            _ = try await store.importPDF(from: url, moduleID: module.id)
        }
        try await upload("Psych 1.pdf", width: 640)
        let skills = #"{"skills":[{"topic":"Theory","part":"Define","pages":[1]},{"topic":"Hypothesis","part":"Test","pages":[1]}]}"#
        let provider = GatedProvider()
        let runner = JobRunner(store: store, providers: [provider])
        let generate = { @Sendable in try await runner.generateMap(module.id, backend: .claudeCLI, model: "opus") { _, _, _ in } }
        let first = Task { try await generate() }
        try await provider.started(1)
        try await provider.answer("Read this lecture only", skills)
        try await provider.started(2)
        try await provider.answer("Review the module", #"{"topics":[],"parts":[]}"#)
        let topics = try #require(try await first.value.map).topics

        // The update holds the background slot until the end of the test.
        try await upload("Psych 2.pdf", width: 641)
        let update = Task { try await generate() }
        try await provider.started(3)

        let drafts = Drafts()
        let theory = Task { try await runner.explainTopic(topics[0].id, in: module.id, backend: .claudeCLI, model: "opus") { draft in
            Task { await drafts.add(draft) }
        } }
        try await provider.started(4)
        let hypothesis = Task { try await runner.explainTopic(topics[1].id, in: module.id, backend: .claudeCLI, model: "opus") }
        try await provider.started(5)
        for _ in 0..<1000 where await drafts.last?.question != "Q" { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await drafts.last == .init(explanation: "First half", question: "Q", answer: ""))

        try await provider.answer("\nHypothesis", #"{"explanation":"H","question":"Q","answer":"A"}"#)
        _ = try await hypothesis.value
        try await provider.answer("\nTheory", #"{"explanation":"T","question":"Q","answer":"A"}"#)
        _ = try await theory.value
        try await provider.answer("Read this lecture only", skills)
        let updated = try #require(try await update.value.map)
        #expect(updated.topics.allSatisfy { $0.detail == nil })
        #expect(updated.topics.flatMap(\.parts).allSatisfy { $0.sources.count == 2 })
        #expect(try await LibraryStore(rootURL: root).workspace(module.id).map == updated)
    }

    @Test func legacySkillsAndPartialThemeReplies() throws {
        var map = TopicMap()
        let old = TopicMap.Explanation(explanation: "Legacy", question: "Q", answer: "A")
        map.contents.topics = (1...20).map { i in
            .init(title: "Topic \(i)", parts: [.init(title: "Skill", sources: [], detail: old)])
        }
        let encoded = try JSONEncoder().encode(map)
        map = try JSONDecoder().decode(TopicMap.self, from: encoded)
        #expect(map.needsThemeMigration)
        #expect(map.topics.first?.parts.first?.detail == old && map.topics.first?.detail == nil)
        #expect(try !ChatSourceToolContract.readMap(map).contains("Legacy"))
        let numbered = Dictionary(uniqueKeysWithValues: map.topics.enumerated().map { ($0.offset + 1, $0.element.id) })
        let incomplete = map.place([.init(name: "Incomplete", topics: [1, 2])], numbered: numbered)
        #expect(!incomplete)
        let duplicate = map.place([.init(name: "Duplicate", topics: Array(1...20) + [2])], numbered: numbered)
        #expect(!duplicate)
        #expect(map.themes.isEmpty && map.contents.themes == nil)
        let initial = map.place([.init(name: "A", topics: Array(1...10)), .init(name: "B", topics: Array(11...20))], numbered: numbered)
        #expect(initial)
        let groups = map.themes
        map.contents.topics[0].hidden = true
        #expect(map.themes.map(\.id) == groups.map(\.id))
        #expect(map.themes[0].topicIDs == Array(groups[0].topicIDs.dropFirst()))
        map.contents.topics[0].hidden = false
        let extra = TopicMap.Topic(title: "New")
        map.contents.topics.append(extra)
        #expect(map.themes.isEmpty)
        let reassigned = map.place([.init(name: "B", topics: [1])], numbered: numbered)
        #expect(!reassigned)
        #expect(map.contents.themes == groups)
        let appended = map.place([.init(name: "B", topics: [21])], numbered: [21: extra.id])
        #expect(appended)
        #expect(map.themes.first == groups.first && map.themes.last?.id == groups.last?.id)
        #expect(map.themes.last?.topicIDs.last == extra.id)
    }

    @Test func onlyExplanationsThatStillFitAreKept() {
        let text = TopicMap.Explanation(explanation: "E", question: "Q", answer: "A")
        let page = TopicMap.Page(lectureID: UUID(), page: 1)
        var base = TopicMap()
        base.contents.topics = ["Same", "Renamed", "Asked", "New source"].map {
            .init(title: $0, parts: [.init(title: "Skill", sources: [page])])
        }
        var latest = base
        for i in latest.topics.indices { latest.contents.topics[i].detail = text }
        var next = base
        next.contents.topics[1].parts[0].title = "New name"
        next.contents.evidence = [.init(fileID: UUID(), question: 1, partID: base.topics[2].parts[0].id)]
        next.contents.topics[3].parts[0].sources.append(.init(lectureID: page.lectureID, page: 2))
        next.refreshDetails(from: latest)
        #expect(next.topics.map { $0.detail != nil } == [true, false, false, false])
    }
}
