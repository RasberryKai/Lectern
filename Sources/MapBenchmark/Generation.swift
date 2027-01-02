import Foundation
import LecternCore
import PDFKit

struct Call: Codable {
    let model, system, prompt: String
    let pdfHash: String?
    let pages: Int?
    let seconds: Double
    let response: AIResponse?
    let failure: String?
}

/// Archive the exact model inputs (PDF by digest) and outputs, including failed optional reviews.
actor Recorder: AIProvider {
    nonisolated let backend: AIBackend = .codexCLI
    let provider: any AIProvider
    let root: URL
    let allowed: [String: Int]
    var calls: [Call] = []

    init(provider: any AIProvider, root: URL, lectures: [Manifest.Lecture]) {
        self.provider = provider
        self.root = root
        allowed = Dictionary(uniqueKeysWithValues: lectures.map { ($0.sha256, $0.pages) })
    }

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        let hash = request.pdf.map(digest)
        let count = request.pdf.flatMap { PDFDocument(data: $0)?.pageCount }
        if let hash {
            try require(count != nil && allowed[hash] == count, "Unexpected PDF passed to provider")
        }
        let start = Date()
        let url = root.appending(path: "call-\(calls.count + 1).json")
        func record(_ response: AIResponse?, _ failure: String?) throws {
            let call = Call(model: request.model, system: request.systemPrompt, prompt: request.prompt,
                            pdfHash: hash, pages: count, seconds: Date().timeIntervalSince(start),
                            response: response, failure: failure)
            try save(call, url)
            calls.append(call)
        }
        try record(nil, "pending")
        calls.removeLast()
        let response: AIResponse
        do {
            response = try await provider.execute(request, onEvent: onEvent)
        } catch {
            try record(nil, error.localizedDescription)
            throw error
        }
        try record(response, nil)
        return response
    }
}

struct Generation: Codable {
    let plan: Plan
    let slots: [UUID: Int]
    let readings: [Int: [MapExperiment.Candidate]]
    let map: TopicMap
    let seconds: Double
    let callCount: Int
    let pairedHash: String?
}

func generate(_ plan: Plan, input: URL, output: URL, provider: any AIProvider) async throws -> Generation {
    let root = output.appending(path: plan.key)
    let result = root.appending(path: "generation.json")
    let fm = FileManager.default
    if fm.fileExists(atPath: result.path) {
        let prior = try load(Generation.self, result)
        try require(prior.plan == plan, "Existing run settings differ. Use a new output directory.")
        return prior
    }
    try require(!fm.fileExists(atPath: root.path), "Incomplete run at \(root.path). Keep it for inspection and choose a new output.")
    try directory(root)
    try save(plan, root.appending(path: "plan.json"))
    let start = Date()
    let store = LibraryStore(rootURL: root.appending(path: "Library"))
    try await store.initializeEmptyLibrary()
    let module = try await store.createModule(name: plan.course.id)
    var slots: [UUID: Int] = [:]
    for pdf in plan.course.lectures {
        let lecture = try await store.importPDF(from: input.appending(path: pdf.file), moduleID: module.id)
        slots[lecture.id] = pdf.slot
    }
    var drafts: [UUID: [MapExperiment.Candidate]]?
    var pairedHash: String?
    if plan.variant == .C {
        var paired = plan
        paired.variant = .B
        let file = output.appending(path: paired.key).appending(path: "generation.json")
        let bytes = try Data(contentsOf: file)
        let baseline = try JSONDecoder().decode(Generation.self, from: bytes)
        try require(baseline.plan == paired, "C requires the corresponding B drafts from the same trial.")
        drafts = slots.compactMapValues { baseline.readings[$0] }
        pairedHash = digest(bytes)
    }
    let recorder = Recorder(provider: provider, root: root, lectures: plan.course.lectures)
    let runner = JobRunner(store: store, providers: [recorder])
    let experiment = MapExperiment(independent: plan.variant != .A, extraction: plan.prompts.extract,
                                   verification: plan.prompts.verify, drafts: drafts) { map in
        try save(map, root.appending(path: "before-review.json"))
    }
    let workspace = try await MapExperiment.$current.withValue(experiment) {
        try await runner.generateMap(module.id, backend: .codexCLI, model: plan.model) { step, index, total in
            log("\(plan.key) " + (step.lecture == nil ? "review" : "lecture \(index + 1)/\(total)"))
        }
    }
    guard let map = workspace.map else { throw LibraryError.invalid("No map published") }
    let calls = await recorder.calls
    try require(calls.compactMap(\.pdfHash) == plan.course.lectures.map(\.sha256), "Incomplete or reordered PDF delivery")
    let candidates = MapExperiment.readings(map)
    var readings: [Int: [MapExperiment.Candidate]] = [:]
    for (id, slot) in slots {
        guard let reading = candidates[id] else { throw LibraryError.invalid("Missing reading") }
        readings[slot] = reading
    }
    let generation = Generation(plan: plan, slots: slots, readings: readings, map: map,
                                seconds: Date().timeIntervalSince(start), callCount: calls.count, pairedHash: pairedHash)
    try save(generation, result)
    return generation
}
