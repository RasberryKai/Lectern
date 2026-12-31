import Foundation
import Testing
@testable import LecternCore

struct ModulePracticeTests {
    private let epoch = Date(timeIntervalSince1970: 10_000)
    private let day: TimeInterval = 86_400

    private struct Pool {
        let catalog: PracticeCatalog
        let tasks: [PracticeTask]
        let topic: TopicMap.Topic
        var record = PracticeRecord()

        init(_ sheets: [[Int]]) throws {
            let skills = (0...max(sheets.flatMap { $0 }.max() ?? 0, 0)).map { TopicMap.Part(title: "Skill \($0)", sources: []) }
            topic = TopicMap.Topic(title: "Workshop", parts: skills)
            var workspace = ModuleWorkspace(), map = TopicMap()
            map.contents.topics = [topic]
            for (i, links) in sheets.enumerated() {
                let file = PracticeFile(name: "Sheet \(i)", kind: .exercises,
                                        questions: links.indices.map { .init(page: 1, text: "Exercise \($0)", type: "Task") },
                                        pageCount: 1, digest: "digest-\(i)")
                workspace.files.append(file)
                for (index, skill) in links.enumerated() {
                    map.contents.evidence.append(.init(fileID: file.id, question: index + 1, partID: skills[skill].id))
                }
            }
            workspace.map = map
            catalog = PracticeCatalog(workspace)
            tasks = try catalog.sheets(for: .module).flatMap { try $0.material(in: workspace) }
        }

        mutating func finish(_ index: Int, _ result: PracticeVerdict, _ date: Date, session: UUID = UUID()) throws {
            let response = PracticeAttempt.Response(answers: [.text("work")], verdict: result, helped: false)
            let attempt = PracticeAttempt(sessionID: session, scope: .topic(topic.id), task: tasks[index],
                                          responses: [response], finished: date)
            try record.append(attempt, material: tasks)
        }

        func plan(_ now: Date) -> ModulePractice.Plan {
            ModulePractice(catalog: catalog, record: record, scheduling: .spaced).plan(now: now)
        }
    }

    @Test func dormantReviewsIgnoreOldAndNewIntervals() throws {
        var pool = try Pool([[0,1,2,3,4]])
        try pool.finish(0, .gotIt, epoch)
        try pool.finish(0, .gotIt, epoch + day)
        try pool.finish(1, .partly, epoch + day)
        let now = epoch + 100 * day
        #expect(pool.plan(now).reviews == 2) // Explicitly exercise the archived schedule.
        let stored = try JSONEncoder().encode(pool.record)
        pool.record = try JSONDecoder().decode(PracticeRecord.self, from: stored)
        let options = try #require(PracticeSettings(length: 1, shuffle: true))
        let queue = ModulePractice(catalog: pool.catalog, record: pool.record, settings: options)
        let ids = pool.tasks.map(\.id)
        for time in [epoch, now, .distantFuture] {
            #expect(queue.plan(now: time).ids == Array(ids.dropFirst(2)))
            #expect(queue.plan(now: time).reviews == 0)
        }
        try pool.finish(2, .missed, now)
        let updated = ModulePractice(catalog: pool.catalog, record: pool.record, settings: options)
        #expect(updated.plan(now: now).ids == Array(ids.dropFirst(3)))
        #expect(updated.plan(now: .distantFuture).reviews == 0)
        #expect(pool.record.skillHistory.values.allSatisfy { $0.reviewDate() == nil })
        #expect(pool.record.goodSessions[pool.topic.parts[0].id] == 2)
        let skills = pool.topic.parts.map(\.id)
        let order = PracticeRecord.priority(skills, record: pool.record, now: now)
        #expect(order == [2,3,4,1,0].map { skills[$0] })
        #expect(PracticeRecord.priority(skills, record: pool.record, now: .distantPast) == order)
    }

    @Test func intervalsAndSessionBoundaries() throws {
        var pool = try Pool([[0]])
        let id = pool.topic.parts[0].id
        #expect(!pool.plan(epoch).repeating && pool.plan(epoch).reviews == 0)
        try pool.finish(0, .gotIt, epoch)
        #expect(pool.record.goodSessions[id] == 1)
        #expect(pool.plan(epoch + 3 * day - 1).repeating)
        #expect(pool.plan(epoch + 3 * day).reviews == 1)
        try pool.finish(0, .gotIt, epoch + 3 * day)
        #expect(pool.record.goodSessions[id] == 2)
        #expect(pool.plan(epoch + 17 * day - 1).repeating)
        #expect(pool.plan(epoch + 17 * day).reviews == 1)
        try pool.finish(0, .missed, epoch + 17 * day)
        #expect(pool.record.goodSessions[id] == 1 && pool.plan(epoch + 17 * day).reviews == 1)
        try pool.finish(0, .partly, epoch + 18 * day)
        #expect(pool.record.goodSessions[id] == 1 && pool.plan(epoch + 19 * day - 1).repeating)
        #expect(pool.plan(epoch + 19 * day).reviews == 1)
        try pool.finish(0, .missed, epoch + 19 * day)
        #expect(pool.record.goodSessions[id] == 0)
        #expect(pool.plan(epoch + 19 * day).ids == [pool.tasks[0].id])
    }

    @Test func alternateSourceAndWorstResult() throws {
        var pool = try Pool([[0,0,1],[0,1]])
        let ids = pool.tasks.map(\.id)
        let group = UUID()
        try pool.finish(0, .missed, epoch, session: group)
        #expect(pool.plan(epoch).ids == [ids[3],ids[2],ids[1],ids[4]])
        try pool.finish(1, .gotIt, epoch + 1, session: group)
        #expect(pool.record.goodSessions[pool.topic.parts[0].id] == 0)
        #expect(pool.plan(epoch + 1).ids.first == ids[3])
        try pool.finish(3, .gotIt, epoch + 2)
        #expect(pool.plan(epoch + 2).ids == [ids[2],ids[4]])
        try pool.finish(0, .missed, epoch + 3)
        #expect(pool.plan(epoch + 3).ids.first == ids[3])
        #expect(pool.plan(epoch + 3).reviews == 1)
    }

    @Test func mixedRoundsAndRepeatRotation() throws {
        var pool = try Pool([Array(0..<18)])
        let ids = pool.tasks.map(\.id)
        #expect(pool.plan(epoch).ids == Array(ids.prefix(10)))
        for i in 0..<4 { try pool.finish(i, .missed, epoch) }
        for i in 4..<8 {
            try pool.finish(i, .gotIt, epoch)
            try pool.finish(i, .gotIt, epoch + 1)
        }
        let now = epoch + 15 * day
        let plan = pool.plan(now)
        #expect(plan.ids == [0,8,1,9,4,2,10,3,11,5].map { ids[$0] })
        #expect(plan.reviews == 6 && Set(plan.ids).count == 10)
        for i in pool.tasks.indices { try pool.finish(i, .gotIt, now) }
        #expect(pool.plan(now).repeating && pool.plan(now).count == 10)
        for i in 0..<10 { try pool.finish(i, .gotIt, now + 1) }
        #expect(pool.plan(now + 1).ids == ([10,11,12,13,14,15,16,17,0,1].map { ids[$0] }))
        let empty = try Pool([]).plan(now)
        #expect(empty.ids.isEmpty && !empty.repeating)
    }

    @Test func newQuestionsRotateAcrossSkillsAndFiles() throws {
        var pool = try Pool([[0,0,0,1],[2,2]])
        let ids = pool.tasks.map(\.id)
        #expect(pool.plan(epoch).ids == [0,3,4,1,5,2].map { ids[$0] })
        try pool.finish(0, .gotIt, epoch)
        #expect(pool.plan(epoch).ids == [1,3,4,2,5].map { ids[$0] })
        try pool.finish(1, .missed, epoch + 1)
        #expect(pool.plan(epoch + 1).ids.first == ids[2])
    }

    @Test func shuffledPrioritiesAndLimits() throws {
        struct Seed: RandomNumberGenerator {
            var state: UInt64 = 29
            mutating func next() -> UInt64 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return state
            }
        }
        var pool = try Pool([Array(0..<40)])
        for i in 0..<8 { try pool.finish(i, .missed, epoch) }
        for i in 8..<14 {
            try pool.finish(i, .gotIt, epoch)
            try pool.finish(i, .gotIt, epoch + 1)
        }
        let now = epoch + 15 * day
        let normal = pool.plan(now)
        let settings = try #require(PracticeSettings(length: 10, shuffle: true))
        let queue = ModulePractice(catalog: pool.catalog, record: pool.record, settings: settings, scheduling: .spaced)
        var first = Seed(), second = Seed()
        let shuffled = queue.plan(now: now, using: &first)
        #expect(shuffled.ids == queue.plan(now: now, using: &second).ids)
        #expect(shuffled.ids != normal.ids && shuffled.reviews == normal.reviews)
        func bands(_ plan: ModulePractice.Plan) -> [Int] {
            plan.picks.map { $0.index < 8 ? 0 : $0.index < 14 ? 2 : 1 }
        }
        #expect(bands(shuffled) == bands(normal))
        #expect(bands(shuffled) == [0,1,0,1,2,0,1,0,1,2])
        for length in [1, 2, 7, 30] {
            let option = try #require(PracticeSettings(length: length, shuffle: true))
            let plan = ModulePractice(catalog: pool.catalog, record: pool.record, settings: option, scheduling: .spaced).plan(now: now, using: &first)
            #expect(plan.count == length && Set(plan.ids).count == length && bands(plan).first == 0)
        }
        let before = queue.plan(now: epoch + 2, using: &first)
        #expect(!bands(before).contains(2))
    }

    @Test func settingsAreOptionalValidatedAndModuleLocal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let id = try await store.createModule(name: "One").id
        let second = try await store.createModule(name: "Two").id
        let original = try await store.workspace(id)
        #expect(original.practiceOptions == nil && original.practiceSettings.length == 10 && !original.practiceSettings.shuffle)
        for invalid in [-2,0,31,Int.max] {
            #expect(PracticeSettings(length: invalid, shuffle: false) == nil)
        }
        let corrupt = Data(#"{"length":-2,"shuffle":true}"#.utf8)
        #expect(try JSONDecoder().decode(PracticeSettings.self, from: corrupt) == PracticeSettings())
        let options = try #require(PracticeSettings(length: 3, shuffle: true))
        let changed = try await store.setPracticeSettings(options, moduleID: id, revision: original.revision)
        #expect(changed.practiceSettings == options && changed.practice == original.practice)
        #expect(try await store.workspace(second).practiceSettings == PracticeSettings())
        let reopened = LibraryStore(rootURL: root)
        #expect(try await reopened.workspace(id) == changed)
        await #expect(throws: LectureError.self) {
            _ = try await reopened.setPracticeSettings(PracticeSettings(), moduleID: id, revision: original.revision)
        }
        let reset = try await reopened.setPracticeSettings(PracticeSettings(), moduleID: id, revision: changed.revision)
        #expect(reset.practiceOptions == nil && reset.practiceSettings == original.practiceSettings)
        _ = try await reopened.setModuleArchived(moduleID: id, archived: true)
        await #expect(throws: LibraryError.self) {
            _ = try await reopened.setPracticeSettings(options, moduleID: id, revision: reset.revision)
        }
    }
}
