import Foundation
import Testing
@testable import LecternCore

struct TopicReconciliationTests {
    private let fs4 = TopicMap.Page(lectureID: UUID(), page: 7)
    private let fs5 = TopicMap.Page(lectureID: UUID(), page: 3)

    private func leases() -> TopicMap {
        var map = TopicMap()
        map.contents.topics = [
            .init(title: "Measure leases", parts: [.init(title: "Initial liability", sources: [fs4])]),
            .init(title: "Lease recognition", parts: [.init(title: "Initial liability", sources: [fs4, fs5]),
                                                     .init(title: "Interest expense", sources: [fs5])])
        ]
        return map
    }

    @Test func manualSizeSurvivesAutomaticReadingAndReconciliation() async throws {
        var map = TopicMap()
        let page = fs4
        let title = "Rules"
        let parts = (1...8).map { TopicMap.Part(title: "Rule \($0)", sources: [page]) }
        map.contents.topics = [.init(title: title, parts: parts),
                               .init(title: "Extra", parts: [.init(title: "Another", sources: [page])])]
        let file = PracticeFile(name: "Exam", kind: .exam, questions: [
            .init(page: 1, text: "Use a rule", type: "Calculation")], pageCount: 1, digest: "test")
        map.contents.evidence = [.init(fileID: file.id, question: 1, partID: parts[0].id)]
        try map.apply([
            .init(action: .add, topic: title, part: "Manual", value: "", sources: [page]),
            .init(action: .split, topic: title, part: "Manual", value: "Split", sources: [page]),
            .init(action: .merge, topic: "Extra", part: "", value: title, sources: [])
        ], read: [page], automatic: false)
        let saved = map.contents
        #expect(saved.topics[0].parts.count == 11)
        let read = fs5
        func add(_ topic: String, _ part: String) -> TopicMap.Edit {
            .init(action: .add, topic: topic, part: part, value: "", sources: [read])
        }
        try await map.addReading([add(title, "Rule 1"), add(title, "New"), add("Equivalent", "Similar")],
                                 read: [read]) { _, _ in
            Issue.record("Manual topic cannot be split automatically")
            return .init(title: "Unexpected", indices: [1, 2, 3])
        }
        #expect(map.topics[0].parts.map(\.id) == saved.topics[0].parts.map(\.id))
        #expect(map.topics[0].parts[0].sources == [page, read])
        #expect(map.topics[1].parts.map(\.title) == ["New"])
        let preserved = map.topics[0]
        let review = try #require(TopicMap.Review(map, before: saved, files: [file]))
        #expect(review.applying(.init(topics: [[1,2]], parts: [])) == nil)
        try await map.reconcile(before: saved, files: [file]) { _ in
            .init(topics: [[2,3]], parts: [[12,13]])
        }
        #expect(map.topics.count == 2 && map.topics.first == preserved)
        #expect(map.evidence == saved.evidence)
        try map.apply([add(title, "More")], read: [read], automatic: true)
        #expect(map.topics.first == preserved)
        #expect(map.topics.dropFirst().allSatisfy { $0.parts.count <= 8 })
        try map.apply([.init(action: .rename, topic: title, part: "Another", value: "Updated", sources: [])],
                      read: [], automatic: false)
        #expect(map.topics.first?.parts.last?.title == "Updated")
    }

    @Test func automaticMergeCannotCreateNineSkills() throws {
        var map = TopicMap()
        map.contents.topics = [
            .init(title: "Rules", parts: (1...8).map { .init(title: "Rule \($0)", sources: [fs4]) }),
            .init(title: "Extra", parts: [.init(title: "Ninth", sources: [fs5])])
        ]
        let review = try #require(TopicMap.Review(map, before: .init(), files: []))
        #expect(review.applying(.init(topics: [[1,2]], parts: [])) == nil)
    }

    @Test func repeatedExampleKeepsExactSourcesExamLinksAndPublishedIDs() throws {
        var map = leases()
        let file = PracticeFile(name: "Exam", kind: .exam, questions: [
            .init(page: 2, text: "Measure the €27,232 lease", type: "Calculation"),
            .init(page: 9, text: "Recognise the liability", type: "Calculation")
        ], pageCount: 9, digest: "fixture")
        let first = map.topics[0].parts[0], saved = map.topics[1].parts[0]
        map.material[file.id] = .exam
        map.contents.evidence = [.init(fileID: file.id, question: 1, partID: first.id),
                                 .init(fileID: file.id, question: 2, partID: saved.id)]
        let before = TopicMap.Contents(topics: [map.topics[1]])
        let review = try #require(TopicMap.Review(map, before: before, files: [file]))
        let result = try #require(review.applying(.init(topics: [[1,2]], parts: [[2,1]])))
        #expect(result == review.applying(.init(topics: [[2,1]], parts: [[1,2]])))
        #expect(result.topics == before.topics)
        #expect(result.evidence == [.init(fileID: file.id, question: 1, partID: saved.id),
                                    .init(fileID: file.id, question: 2, partID: saved.id)])
        #expect(TopicMap.Review(map, before: before, files: []) == nil)
        map.contents = result
        #expect(map.leavingOut([fs4.lectureID]).topics[0].parts[0].sources == [fs5])
    }

    @Test func attributionDuplicatesLeaveDistinctMotivationTasksAlone() throws {
        var map = TopicMap()
        map.contents.topics = [
            .init(title: "Attribution", parts: [.init(title: "Identify the cause", sources: [fs4])]),
            .init(title: "Attribute behaviour", parts: [.init(title: "Infer causation", sources: [fs5])]),
            .init(title: "Motivation", parts: [.init(title: "Apply expectancy", sources: [fs5]),
                                              .init(title: "Apply equity", sources: [fs5])])
        ]
        let review = try #require(TopicMap.Review(map, before: .init(), files: []))
        let result = try #require(review.applying(.init(topics: [[1,2]], parts: [[1,2]])))
        #expect(result.topics.count == 2)
        #expect(result.topics[0].parts[0].sources == [fs4, fs5])
        #expect(result.topics[1] == map.topics[2])
    }

    @Test func rejectsEntireConflictingPlanAndProtectsStudentWork() throws {
        var map = leases()
        let review = try #require(TopicMap.Review(map, before: .init(), files: []))
        for bad in [[], [[0,2]], [[1,2],[2,3]], [[1,1]], [[1,4]], [[1]]] as [[[Int]]] {
            #expect(review.applying(.init(topics: [[1,2]], parts: bad)) == nil)
        }
        #expect(review.applying(.init(topics: [], parts: [[1,2]])) == nil)
        #expect(TopicMap.Review(map, before: map.contents, files: []) == nil)
        map.contents.topics[0].pinned = true
        let plan = TopicMap.Reconciliation(topics: [[1,2]], parts: [[1,2]])
        #expect(TopicMap.Review(map, before: .init(), files: [])?.applying(plan) == nil)
        map.contents.topics[0].pinned = false
        map.contents.topics[0].parts[0].edited = true
        #expect(TopicMap.Review(map, before: .init(), files: [])?.applying(plan) == nil)
        map.contents.topics[0].parts[0].edited = false
        map.contents.topics[0].parts[0].pinned = true
        #expect(TopicMap.Review(map, before: .init(), files: [])?.applying(plan) == nil)
    }

    @Test func optionalReviewFallsBackAtomicallyButHonoursCancellation() async throws {
        let original = leases()
        var map = original
        try await map.reconcile(before: .init(), files: []) { _ in throw LibraryError.invalid("Offline") }
        #expect(map == original)
        for reply in ["{}", #"{"topics":[[1,2]],"parts":[[1,2]],"delete":[]}"#,
                      #"{"topics":[[1,2]],"parts":[[1,2],[2,3]]}"#] {
            try await map.reconcile(before: .init(), files: []) { _ in
                try JSONDecoder().decode(TopicMap.Reconciliation.self, from: Data(reply.utf8))
            }
            #expect(map == original)
        }
        do {
            try await map.reconcile(before: .init(), files: []) { _ in throw CancellationError() }
            Issue.record("Cancellation must stop publication")
        } catch is CancellationError {}
        #expect(map == original)
        try await map.reconcile(before: .init(), files: []) { review in
            _ = try JSONSerialization.jsonObject(with: Data(TopicMapPrompt.reconciliation.utf8))
            let payload = String(decoding: try JSONEncoder().encode(review), as: UTF8.self)
            #expect(!payload.contains("contents"))
            let reply = #"{"topics":[[1,2]],"parts":[[1,2]]}"#
            return try JSONDecoder().decode(TopicMap.Reconciliation.self, from: Data(reply.utf8))
        }
        #expect(map.topics.count == 1)
        #expect(map.topics[0].parts[0].sources == [fs4, fs5])
    }

    @Test func groupingUsesSurvivorNumbersAndIsIndependentOfMergeValidation() async throws {
        var initial = leases()
        for i in 3...21 {
            initial.contents.topics.append(.init(title: "Topic \(i)", parts: [.init(title: "Skill \(i)", sources: [fs4])]))
        }
        initial.contents.topics[2].pinned = true
        initial.contents.topics[3].parts[0].edited = true
        let protected = Array(initial.topics[2...3])
        let survivors = [1] + Array(3...21)
        let placements: [TopicMap.Placement] = [
            .init(name: "First", topics: Array(survivors.prefix(10))),
            .init(name: "Second", topics: Array(survivors.suffix(10)))
        ]
        var grouped = initial
        try await grouped.reconcile(before: .init(), files: []) { review in
            #expect(review.themeIndex.count == 21)
            #expect(!review.sections.contains { [3, 4].contains($0.number) })
            return .init(topics: [[1, 2]], parts: [[1, 2]], themes: placements)
        }
        #expect(grouped.topics.count == 20)
        #expect(grouped.themes.flatMap(\.topicIDs) == grouped.topics.map(\.id))
        #expect(Array(grouped.topics[1...2]) == protected)

        for themes in [#"{"malformed":true}"#, #"[{"name":"Invalid","topics":[1,2]}]"#] {
            var fallback = initial
            try await fallback.reconcile(before: .init(), files: []) { _ in
                let reply = #"{"topics":[[1,2]],"parts":[[1,2]],"themes":\#(themes)}"#
                return try JSONDecoder().decode(TopicMap.Reconciliation.self, from: Data(reply.utf8))
            }
            #expect(fallback.topics == grouped.topics && fallback.themes.isEmpty)
        }

        var badMerge = initial
        try await badMerge.reconcile(before: .init(), files: []) { _ in
            .init(topics: [[1, 3]], parts: [], themes: placements + [.init(name: "Third", topics: [2])])
        }
        #expect(badMerge.topics == initial.topics)
        #expect(badMerge.themes.count == 3)

        var cancelled = initial
        do {
            try await cancelled.reconcile(before: .init(), files: []) { _ in throw CancellationError() }
            Issue.record("Cancelled grouping should not publish")
        } catch is CancellationError {}
        #expect(cancelled == initial)
    }

    @Test func cannotUndoAnOverflowSplitOrCollapseTwoPublishedIDs() throws {
        var map = leases()
        for i in 1...7 {
            map.contents.topics[0].parts.append(.init(title: "Separate task \(i)", sources: [fs4]))
        }
        let review = try #require(TopicMap.Review(map, before: .init(), files: []))
        #expect(review.applying(.init(topics: [[1,2]], parts: [[1,9]])) == nil)
        let before = map.contents
        map.contents.topics.append(.init(title: "New", parts: [.init(title: "New skill", sources: [fs5])]))
        let update = try #require(TopicMap.Review(map, before: before, files: []))
        #expect(update.applying(.init(topics: [], parts: [[1,2]])) == nil)
        #expect(update.applying(.init(topics: [[1,2]], parts: [[1,9]])) == nil)
    }
}
