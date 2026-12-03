import Foundation
import LecternCore

// Deliberately separate from the desktop app: no preferences, Keychain, network or real provider.
enum PerformanceBenchmark {
    private static let clock = ContinuousClock()

    private struct Sample: Codable {
        var milliseconds: [String: Double] = [:]
        var counts: [String: Int] = [:]
    }

    static func run(_ arguments: [String]) async throws {
        switch arguments.first {
        case "prepare" where arguments.count == 3:
            guard let size = PerformanceFixture.Size(rawValue: arguments[2]) else {
                throw LibraryError.invalid("Fixture size must be small or large.")
            }
            try await PerformanceFixture.prepare(at: directory(arguments[1]), size: size)
            print("Prepared the \(size.rawValue) synthetic fixture.")
        case "run" where (2...5).contains(arguments.count):
            let launches = try sampleCount(arguments.dropFirst(2).first, defaultValue: 30)
            let reviews = try sampleCount(arguments.dropFirst(3).first, defaultValue: 100)
            let chatPairs = try sampleCount(arguments.dropFirst(4).first, defaultValue: reviews)
            try await runSuites(fixtureDirectory: directory(arguments[1]), launches: launches, reviews: reviews, chatPairs: chatPairs)
        case "launch-sample" where arguments.count == 2:
            let root = directory(arguments[1])
            let fixture = try PerformanceFixture.read(from: root)
            let sample = try await launch(root: root, fixture: fixture)
            FileHandle.standardOutput.write(try JSONEncoder().encode(sample))
        default:
            throw LibraryError.invalid("Use 'lectern benchmark prepare DIRECTORY small|large' or 'lectern benchmark run DIRECTORY [launches] [reviews] [chat pairs]'.")
        }
    }

    private static func directory(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL }

    private static func sampleCount(_ argument: String?, defaultValue: Int) throws -> Int {
        guard let argument else { return defaultValue }
        guard let count = Int(argument), (0...1_000).contains(count) else {
            throw LibraryError.invalid("Sample counts must be between zero and 1,000.")
        }
        return count
    }

    private static func runSuites(fixtureDirectory: URL, launches: Int, reviews: Int, chatPairs: Int) async throws {
        let fixture = try PerformanceFixture.read(from: fixtureDirectory)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("Lectern-benchmark-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copy = scratch.appendingPathComponent("Library", isDirectory: true)
        var failures = 0
        print("\(fixture.size.rawValue) fixture v\(fixture.revision) · OS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        print("Launch measurements are CLI process timings. System file cache state is uncontrolled.")
        // Each reset happens outside measured spans. The source fixture is always read-only.
        for (flow, samples, action) in [
            ("Library launch", launches, { @Sendable in try runLaunchChild(root: copy) }),
            ("Review", reviews, { @Sendable in try await review(root: copy, fixture: fixture) }),
            ("Chat", chatPairs, { @Sendable in try await chat(root: copy, fixture: fixture) })
        ] as [(String, Int, @Sendable () async throws -> Sample)] where samples > 0 {
            var results: [Sample] = []
            for index in 0..<samples {
                do {
                    try copyFixture(from: fixtureDirectory, to: copy)
                    results.append(try await action())
                } catch {
                    // Report failed samples without recording paths or fixture contents in timing output.
                    let code = error as NSError
                    FileHandle.standardError.write(Data("\(flow) sample \(index + 1) failed (\(code.domain) \(code.code)).\n".utf8))
                }
                if FileManager.default.fileExists(atPath: copy.path) { try FileManager.default.removeItem(at: copy) }
            }
            let failed = samples - results.count
            failures += failed
            printSummary(flow, samples: results, failures: failed)
        }
        guard failures == 0 else { throw LibraryError.invalid("There were \(failures) failed benchmark samples.") }
    }

    private static func copyFixture(from source: URL, to destination: URL) throws {
        let copy = Process()
        copy.executableURL = URL(fileURLWithPath: "/bin/cp")
        // Keep any links that were added to a fixture from pointing out of the scratch copy.
        copy.arguments = ["-cRL", source.path, destination.path]
        copy.standardError = FileHandle.nullDevice
        try copy.run()
        copy.waitUntilExit()
        guard copy.terminationStatus == 0 else { throw LibraryError.invalid("Could not reset the benchmark copy.") }
    }

    private static func runLaunchChild(root: URL) throws -> Sample {
        let child = Process()
        child.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["benchmark", "launch-sample", root.path]
        let stdout = Pipe()
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        let start = clock.now
        try child.run()
        let bytes = stdout.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        let end = clock.now
        guard child.terminationStatus == 0 else { throw LibraryError.invalid("The launch benchmark child exited with an error.") }
        var sample = try JSONDecoder().decode(Sample.self, from: bytes)
        sample.milliseconds["child process wall time"] = elapsed(from: start, to: end)
        return sample
    }

    private static func launch(root: URL, fixture: PerformanceFixture) async throws -> Sample {
        let start = clock.now
        let store = LibraryStore(rootURL: root)
        let lock = try LibrarySessionLock(rootURL: root)
        defer { withExtendedLifetime(lock) {} }
        let runner = JobRunner(store: store, providers: [])
        let service = LibraryService(store: store, runner: runner)
        #if LECTERN_PERFORMANCE_BASELINE
        _ = try await service.bootstrap(importLegacy: false)
        let bootstrapped = clock.now
        let dashboard = try await store.dashboard(now: PerformanceFixture.clock, timeZone: PerformanceFixture.timeZone)
        let modules = try await store.modules()
        #else
        try await service.prepareForLibraryAccess()
        let bootstrapped = clock.now
        let snapshot = try await store.libraryRows(now: PerformanceFixture.clock, timeZone: PerformanceFixture.timeZone)
        let dashboard = snapshot.dashboard
        let modules = snapshot.modules
        #endif
        let projected = clock.now
        #if !LECTERN_PERFORMANCE_BASELINE
        _ = try await runner.recoverInterruptedJobs()
        try await runner.cleanSnapshots()
        #endif
        let beforeStudy = clock.now
        let catalog = try await store.studyCatalog(now: PerformanceFixture.clock, timeZone: PerformanceFixture.timeZone)
        let study = clock.now
        #if LECTERN_PERFORMANCE_BASELINE
        let rows = try await store.lectures(in: fixture.moduleID, includingArchived: true)
        let rowsReady = clock.now
        let rowCount = rows.count
        let revisitedStart = clock.now
        let revisitedCount = try await store.lectures(in: fixture.moduleID, includingArchived: true).count
        #else
        let rowsReady = projected
        let rowCount = snapshot.rowsByModule[fixture.moduleID]?.count ?? 0
        let revisitedStart = clock.now
        let revisitedCount = snapshot.rowsByModule[fixture.moduleID]?.count ?? 0
        #endif
        let revisited = clock.now
        guard modules.count == fixture.size.modules, dashboard.modules.count == fixture.size.modules - 1,
              catalog.decks.count == fixture.size.modules - 1,
              rowCount == fixture.size.lecturesPerModule, rowCount == revisitedCount,
              catalog.decks.first(where: { $0.id == fixture.moduleID })?.memory.isEmpty == false else {
            throw LibraryError.invalid("Launch benchmark did not load the expected fixture rows and study history.")
        }
        var sample = Sample(milliseconds: [
            "1. core bootstrap before rows": elapsed(from: start, to: bootstrapped),
            "2. dashboard + module projection": elapsed(from: bootstrapped, to: projected),
            "3. study catalog": elapsed(from: beforeStudy, to: study),
            "4. core start to first module rows": elapsed(from: start, to: rowsReady),
            "5. warm module row lookup": elapsed(from: revisitedStart, to: revisited)
        ], counts: ["module rows": modules.count, "selected module lecture rows": rowCount])
        #if !LECTERN_PERFORMANCE_BASELINE
        sample.milliseconds["6. deferred job recovery + cleanup"] = elapsed(from: projected, to: beforeStudy)
        let warmStart = clock.now
        let warmRows = try await store.libraryRows(now: PerformanceFixture.clock, timeZone: PerformanceFixture.timeZone)
        let warmRowsReady = clock.now
        let warmStudy = try await store.studyCatalog(now: PerformanceFixture.clock, timeZone: PerformanceFixture.timeZone)
        let warmStudyReady = clock.now
        guard warmRows == snapshot, warmStudy == catalog else {
            throw LibraryError.invalid("An unchanged library produced different warm projections.")
        }
        sample.milliseconds["7. unchanged row refresh"] = elapsed(from: warmStart, to: warmRowsReady)
        sample.milliseconds["8. unchanged study refresh"] = elapsed(from: warmRowsReady, to: warmStudyReady)
        #endif
        return sample
    }

    @MainActor private static func review(root: URL, fixture: PerformanceFixture) async throws -> Sample {
        let store = LibraryStore(rootURL: root)
        let runner = JobRunner(store: store, providers: [])
        let lecture = try await store.loadLecture(moduleID: fixture.moduleID, lectureID: fixture.reviewLectureID)
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        let verdicts: [CardVerdict] = (0..<10).map { $0.isMultiple(of: 2) ? .good : .bad }
        let reviewedCards = Array(lecture.cards.prefix(verdicts.count))
        guard reviewedCards.count == verdicts.count, reviewedCards.allSatisfy({ $0.verdict == .unreviewed }),
              let edited = reviewedCards.first else { throw LibraryError.invalid("Fixture lacks the expected review sequence.") }
        let editedFront = "What follows the first corrected sample?"
        session.stageCardEdit(cardID: edited.id, front: editedFront, back: edited.back, sourcePages: edited.sourcePages)
        var sample = Sample()
        let start = clock.now
        for (index, item) in zip(reviewedCards, verdicts).enumerated() {
            let (card, verdict) = item
            let begin = clock.now
            #if LECTERN_PERFORMANCE_BASELINE
            try await session.flushEdits()
            try await session.dispatch(.setVerdict(cardID: card.id, verdict))
            #else
            try await session.setReviewVerdict(cardID: card.id, verdict: verdict)
            #endif
            if index == 0 { sample.milliseconds["dirty card verdict commit"] = elapsed(from: begin) }
        }
        let beforeUndo = clock.now
        try await session.undo()
        let end = clock.now
        sample.milliseconds["ten verdicts + undo commit"] = elapsed(from: start, to: end)
        sample.milliseconds["undo commit"] = elapsed(from: beforeUndo, to: end)
        try await session.closeAndFlush()
        let reopened = try await LibraryStore(rootURL: root).loadLecture(moduleID: fixture.moduleID, lectureID: fixture.reviewLectureID)
        var expected = verdicts
        expected[expected.count - 1] = .unreviewed
        let reviewed = reopened.cards.prefix(expected.count)
        guard reviewed.map(\.id) == reviewedCards.map(\.id), reviewed.map(\.verdict) == expected,
              reviewed.first?.front == editedFront,
              reopened.cards.dropFirst(expected.count) == lecture.cards.dropFirst(expected.count) else {
            throw LibraryError.invalid("Mixed verdicts, the staged edit or Undo did not survive reopening.")
        }
        sample.counts["verified verdicts"] = expected.count
        return sample
    }

    @MainActor private static func chat(root: URL, fixture: PerformanceFixture) async throws -> Sample {
        let store = LibraryStore(rootURL: root)
        let provider = BenchmarkProvider()
        let runner = JobRunner(store: store, providers: [provider])
        let lecture = try await store.loadLecture(moduleID: fixture.moduleID, lectureID: fixture.chatLectureID)
        let session = LectureSession(lecture: lecture, store: store, runner: runner)
        var sample = Sample()
        var questionIDs: [UUID] = []
        for turn in ["1. first send", "2. repeat send"] {
            let questionID = UUID()
            questionIDs.append(questionID)
            let start = clock.now
            let jobID: UUID
            do {
                jobID = try await session.chat(question: "What pattern does the first slide show?", contextRefs: [.slide(1)], messageID: questionID)
            } catch {
                await runner.waitUntilIdle()
                throw error
            }
            let enqueueAndRefresh = clock.now
            await runner.waitUntilIdle()
            let idle = clock.now
            guard let timing = await provider.turns[jobID] else {
                throw LibraryError.invalid("The benchmark chat did not reach the offline provider.")
            }
            sample.milliseconds["\(turn) to provider entry"] = elapsed(from: start, to: timing.entry)
            sample.milliseconds["\(turn) to provider text emission"] = elapsed(from: start, to: timing.text)
            sample.milliseconds["\(turn) to session enqueue + refresh return"] = elapsed(from: start, to: enqueueAndRefresh)
            sample.milliseconds["\(turn) to idle after answer save"] = elapsed(from: start, to: idle)
            #if !LECTERN_PERFORMANCE_BASELINE
            let assets = await runner.chatSlideAssetMetrics()
            sample.counts["\(turn) cumulative page renders"] = assets.renders
            sample.counts["\(turn) cumulative page cache hits"] = assets.hits
            sample.counts["\(turn) cumulative frozen snapshot hits"] = assets.snapshotHits
            sample.counts["\(turn) cumulative page cache evictions"] = assets.evictions
            sample.counts["\(turn) page cache resident bytes"] = assets.residentBytes
            #endif
        }
        let saved = try await store.loadLecture(moduleID: fixture.moduleID, lectureID: fixture.chatLectureID)
        let jobIDs = await provider.turns.keys
        guard jobIDs.count == 2, saved.jobs.filter({ jobIDs.contains($0.id) && $0.state == .succeeded }).count == 2,
              saved.currentChat.messages.filter({ $0.role == .user }).map(\.id) == questionIDs,
              saved.currentChat.messages.filter({ $0.role == .assistant }).count == questionIDs.count else {
            throw LibraryError.invalid("The benchmark chat did not save two distinct questions and two answers.")
        }
        sample.counts["provider calls"] = jobIDs.count
        return sample
    }

    private static func elapsed(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant = clock.now) -> Double {
        let delta = start.duration(to: end).components
        return Double(delta.seconds) * 1_000 + Double(delta.attoseconds) / 1e15
    }

    private static func printSummary(_ flow: String, samples: [Sample], failures: Int) {
        print("\n\(flow) · \(samples.count) successful · \(failures) failed")
        for (name, values) in merged(samples.map(\.milliseconds)) {
            let p50 = percentile(0.5, of: values)
            let p95 = percentile(0.95, of: values)
            print(String(format: "%@ · p50 %.2f ms · p95 %.2f ms", name, p50, p95))
        }
        for (name, values) in merged(samples.map(\.counts)) {
            if let minimum = values.first, let maximum = values.last {
                print("\(name) · \(minimum == maximum ? String(minimum) : "\(minimum)–\(maximum)") per sample")
            }
        }
    }

    private static func merged<Value: Comparable>(_ entries: [[String: Value]]) -> [(String, [Value])] {
        let pairs = entries.flatMap { $0.map { ($0.key, $0.value) } }
        return Dictionary(grouping: pairs, by: \.0).mapValues { $0.map(\.1).sorted() }.sorted { $0.key < $1.key }
    }

    private static func percentile(_ fraction: Double, of values: [Double]) -> Double {
        values[Int((Double(values.count) * fraction).rounded(.up)) - 1]
    }
}

private actor BenchmarkProvider: AIProvider {
    nonisolated let backend: AIBackend = .claudeCLI

    struct Turn: Sendable {
        var entry: ContinuousClock.Instant
        var text: ContinuousClock.Instant
    }

    private(set) var turns: [UUID: Turn] = [:]

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        guard request.kind == .chat else { throw AIError.configuration("Unexpected job kind in the benchmark.") }
        let clock = ContinuousClock()
        let entry = clock.now
        try await clock.sleep(until: entry.advanced(by: .milliseconds(500)))
        turns[request.jobID] = Turn(entry: entry, text: clock.now)
        onEvent(.text("The slide compares relative values in the sample."))
        return AIResponse(content: #"{"message":"The slide compares relative values in the sample.","edits":[]}"#)
    }
}
