// Build against each checkout's release LecternCore.o (see Docs/Storage-v2.md).
import Foundation
import LecternCore

@main struct StorageBenchmark {
    static func bytes(_ value: some Encodable) throws -> Int { try JSONEncoder().encode(value).count }

    static func fixture(_ module: UUID, large: Bool) throws -> Lecture {
        let n = large ? 100 : 10
        var lecture = Lecture(moduleID: module, name: "Synthetic")
        let prompt = String(repeating: "P", count: large ? 40_700 : 13_906)
        lecture.jobs = (0..<n).map { _ in
            Job(kind: .chat, pages: [], state: .failed, prompt: prompt)
        }
        let jobBytes = large ? 5_100_000 : 174_019
        let diagnostics = String(repeating: "D", count: (jobBytes - (try bytes(lecture.jobs))) / n - 11)
        for i in lecture.jobs.indices { lecture.jobs[i].error = diagnostics }
        let count = large ? 120 : 12
        lecture.cards = (0..<count).map { Card(front: "Question \($0)", back: "Answer", verdict: .good) }
        let cardBytes = large ? 200_000 : 17_944
        let feedback = String(repeating: "F", count: (cardBytes - (try bytes(lecture.cards))) / count)
        for i in lecture.cards.indices { lecture.cards[i].feedback = feedback }
        let chatBytes = large ? 76_000 : 10_318
        lecture.currentChat.summary = String(repeating: "S", count: chatBytes - (try bytes(lecture.currentChat)))
        let target = large ? 5_380_000 : 205_794
        lecture.name += String(repeating: "N", count: max(0, target - (try bytes(lecture))))
        return lecture
    }

    @MainActor static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Library")
        let store = LibraryStore(rootURL: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = try await LibraryMigrationRehearsal.cutOver(from: root, retainingAt: folder.appendingPathComponent("Old"))
        let module = try await store.createModule(name: "Benchmark")
        var totals = Array(repeating: 0, count: 5)
        for i in 0..<108 {
            let item = try fixture(module.id, large: i == 0)
            let sizes = try [bytes(item), bytes(item.jobs), item.jobs.reduce(0) { $0 + $1.prompt.utf8.count },
                             bytes(item.cards), bytes(item.currentChat)]
            if i == 0 { print("largest", sizes) }
            totals = zip(totals, sizes).map(+)
            _ = try await store.createLecture(item)
        }
        print("totals", totals)
        let id = try await store.loadModule(moduleID: module.id).lectureIDs[0]
        let original = try await store.loadLecture(moduleID: module.id, lectureID: id)
        let session = LectureSession(lecture: original, store: store, runner: JobRunner(store: store, providers: []))
        let card = original.cards[0].id
        let focused = CommandLine.arguments.contains("--study-only")
        let operations = focused ? ["study", "grade"] : ["verdict", "edit", "job", "chat", "rows", "study", "grade"]
        let count = focused ? 60 : 30
        for op in operations {
            var samples: [Double] = []
            for i in 0..<(count + 3) {
                let entry = op == "grade" ? try await store.studyCatalog().decks[0].approvedCards[0] : nil
                let start = DispatchTime.now().uptimeNanoseconds
                switch op {
                case "verdict": try await session.setReviewVerdict(cardID: card, verdict: i.isMultiple(of: 2) ? .bad : .good)
                case "edit": try await session.dispatch(.commitEdit(cardID: card, front: "Question \(i)", back: "Edited", sourcePages: []))
                case "job":
                    _ = try await store.updateLecture(moduleID: module.id, lectureID: id) {
                        var job = $0.jobs[0]
                        job.finishedAt = Date()
                        try LectureReducer.reduce(&$0, action: .updateJob(job))
                    }
                case "chat":
                    _ = try await store.updateLecture(moduleID: module.id, lectureID: id) { $0.currentChat.draft = "Edit \(i)" }
                case "rows": _ = try await LibraryStore(rootURL: root).libraryRows()
                case "study": _ = try await store.studyCatalog()
                default:
                    _ = try await store.gradeStudyCard(entry!, rating: .good, eventID: UUID(), now: Date(),
                        answeringTime: 1, permitEarly: true, extraNewPerModule: 100, timeZone: .current)
                }
                if i >= 3 { samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6) }
            }
            if focused { print("samples", op, samples) }
            samples.sort()
            print(op, "ms p50", samples[count / 2 - 1], "p95", samples[count * 95 / 100 - 1])
        }
    }
}
