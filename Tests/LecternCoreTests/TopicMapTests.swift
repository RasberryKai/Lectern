import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct TopicMapTests {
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
            .init(content: #"{"explanation":"A","question":"B","answer":"C"}"#),
            .init(content: #"{"pages":[{"lectureID":"\#(lecture.id)","page":1}]}"#),
            .init(content: #"{"message":"Done","edits":[{"action":"hide","topic":"Revenue","part":"Price","value":"","sources":[]},{"action":"rename","topic":"Revenue","part":"Timing","value":"When to post","sources":[]}]}"#)
        ])
        let runner = JobRunner(store: store, providers: [provider])
        let first = try await runner.generateMap(module.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
        let part = try #require(first.map?.topics.first?.parts.first)
        #expect(part.detail == nil)
        for _ in 0..<2 {
            _ = try await runner.generateMap(module.id, backend: .claudeCLI, model: "opus") { _,_,_ in }
            _ = try await runner.explainPart(part.id, in: module.id, backend: .claudeCLI, model: "opus")
        }
        let changed = try await runner.askMap("Hide Price and rename Timing", in: module.id, backend: .claudeCLI, model: "opus")
        #expect(changed.map?.topics.first?.parts.first?.hidden == true)
        #expect(changed.map?.topics.first?.parts[1].title == "When to post")
        #expect(changed.map?.changedMessage == 1)
        #expect(changed.map?.changes.map(\.title) == ["Hidden", "Renamed"])
        let restored = try await store.acknowledgeMap(module.id, revision: changed.revision, undo: true)
        #expect(restored.map?.topics.first?.parts.first?.detail?.answer == "C")
        #expect(restored.map?.topics.first?.parts[1].title == "Timing")
        #expect(restored.map?.canUndo == false)
        #expect(try await LibraryStore(rootURL: root).workspace(module.id) == restored)
        let cleared = try await store.newMapChat(module.id, revision: restored.revision)
        #expect(cleared.map?.messages.isEmpty == true)
        #expect(cleared.map?.topics == restored.map?.topics)
        #expect(await provider.requests.count == 4)
        for request in await provider.requests {
            _ = try JSONSerialization.jsonObject(with: Data(try #require(request.outputSchema).utf8))
        }
    }
}
