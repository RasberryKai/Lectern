import Foundation
import LecternCore
import PDFKit
import Testing
@testable import MapBenchmark

private actor FixtureProvider: AIProvider {
    nonisolated let backend: AIBackend = .codexCLI
    var requests: [AIRequest] = []

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        requests.append(request)
        let schema = try #require(request.outputSchemaOverride)
        _ = try JSONSerialization.jsonObject(with: Data(schema.utf8))
        let prompt = request.prompt
        if prompt.hasPrefix(Matches.instruction) || prompt.hasPrefix(Audit.instruction) {
            #expect(request.pdf == nil)
            #expect(!prompt.contains("Squares-1-") && !prompt.contains("finalIDs") && !prompt.contains("readingIDs"))
            if prompt.hasPrefix(Audit.instruction) {
                return .init(content: #"{"duplicates":[],"unsupported":[],"uncertain":[]}"#)
            }
            #expect(prompt.contains("JUDGE_ONLY"))
            let skills = try JSONDecoder().decode([Int: Pool.Skill].self, from: Data(try #require(prompt.components(separatedBy: "\nSkills: ").last).utf8))
            let rows = ["perimeter", "scaling", "diagonal"].enumerated().map { index, word in
                Match(objective: "Q\(index + 1)", full: skills.filter { $0.value.task.contains(word) }.map(\.key),
                      partial: [], reason: "Synthetic \(word) lookup")
            }
            return .init(content: String(decoding: try encoded(Matches(matches: rows)), as: UTF8.self))
        }

        #expect(!prompt.contains("JUDGE_ONLY") && !prompt.contains("diagonal"))
        if request.pdf == nil {
            #expect(prompt.hasPrefix("Review the module"))
            return .init(content: #"{"topics":[],"parts":[],"themes":[],"support":[]}"#)
        }
        let data = try #require(request.pdf)
        #expect(try Data(contentsOf: request.workingDirectory.appending(path: "input.pdf")) == data)
        let first = PDFDocument(data: data)?.string?.contains("perimeter") == true
        let task = first ? "Compute perimeter" : "Compute area"
        if prompt.hasPrefix("Read this lecture only") {
            #expect(prompt.contains("Existing map"))
            if !first { #expect(prompt.contains("Compute perimeter")) }
            return .init(content: #"{"skills":[{"topic":"Lengths","part":"\#(task)","pages":[1]}]}"#)
        }
        #expect(!prompt.contains("Existing map"))
        if prompt.hasPrefix("Custom verification") {
            #expect(prompt.contains(task))
            #expect(!prompt.contains(first ? "Compute area" : "Compute perimeter"))
            return .init(content: first ? #"{"skills":[]}"# :
                #"{"skills":[{"concept":"Lengths","task":"Explain area scaling","pages":[1]}]}"#)
        }
        #expect(prompt.hasPrefix("Custom extraction"))
        #expect(!prompt.contains("Compute perimeter"))
        return .init(content: #"{"skills":[{"concept":"Lengths","task":"\#(task)","pages":[1]}]}"#)
    }
}

struct MapBenchmarkTests {
    private var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Fixtures/TopicMapBenchmark")
    }

    @Test func pairedPipelineAndReplay() async throws {
        let out = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try directory(out)
        defer { try? FileManager.default.removeItem(at: out) }
        let override = out.appending(path: "prompts.json")
        try save(Prompts(extract: "Custom extraction", verify: "Custom verification"), override)
        let args = ["--manifest", fixtures.appending(path: "manifest.json").path, "--output", out.path,
                    "--prompts", override.path, "--model", "gpt-fixture", "--judge", "gpt-judge"]
        let provider = FixtureProvider()
        for action in ["validate", "generate", "generate", "grade", "report"] {
            try await Command.run(Options([action] + args), provider: provider)
        }
        let requests = await provider.requests
        #expect(requests.filter { $0.pdf != nil }.count == 6)
        #expect(requests.filter { $0.prompt.hasPrefix("Review the module") }.count == 3)
        #expect(requests.filter { $0.model == "gpt-judge" }.count == 6)
        #expect(requests.count == 15)
        var ids = Set<UUID>()
        for variant in Variant.allCases {
            let folder = out.appending(path: "Squares-1-\(variant.rawValue)")
            let run = try load(Generation.self, folder.appending(path: "generation.json"))
            #expect(run.plan.provider == "simulation")
            #expect(run.map.topics.flatMap(\.parts).count == (variant == .C ? 3 : 2))
            #expect(Set(run.slots.values) == [1, 3])
            #expect(ids.isDisjoint(with: run.slots.keys))
            ids.formUnion(run.slots.keys)
            #expect(FileManager.default.fileExists(atPath: folder.appending(path: "Library/library.sqlite").path))
            let call = try load(Call.self, folder.appending(path: "call-1.json"))
            #expect(call.response != nil && call.pages == 1)
            let pool = try Pool(run)
            let good = Match(objective: "Q", full: [1], partial: [], reason: "Evidence")
            try Matches(matches: [good]).validate(["Q"], pool: pool)
            for rows in [[], [good,good], [Match(objective: "Q", full: [999], partial: [], reason: "Unknown")],
                         [Match(objective: "Q", full: [1], partial: [1], reason: "Double counted")]] {
                #expect(throws: (any Error).self) { try Matches(matches: rows).validate(["Q"], pool: pool) }
            }
            #expect(throws: (any Error).self) {
                try Audit(unsupported: [], uncertain: [], duplicates: [[1,2],[1,2]]).validate(pool)
            }
            #expect(!Page(slot: 1, page: 2).valid(run.plan.course))
            #expect(!Page(slot: 2, page: 1).valid(run.plan.course))
        }
        #expect(MapExperiment.current == nil)
    }

    @Test func rejectUnverifiedPDFs() throws {
        let item = Manifest.Lecture(slot: 1, pages: 1, file: "length.pdf", sha256: "wrong")
        let course = Manifest.Course(id: "Example", rubric: "rubric.json", lectures: [item])
        #expect(throws: (any Error).self) { try course.validate(in: fixtures) }
        #expect(throws: (any Error).self) { try Rubric.read(course, in: fixtures) }
    }
}
