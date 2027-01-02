import Foundation
import LecternCore

/// Thread-safe holder for the provider configuration the user chose in Settings.
nonisolated final class ProviderConfiguration: @unchecked Sendable {
    private let lock = NSLock()
    private var settings: AISettings
    init(_ settings: AISettings) { self.settings = settings }
    var current: AISettings { lock.withLock { settings } }
    func update(_ settings: AISettings) { lock.withLock { self.settings = settings } }
}

/// The JobRunner owns global concurrency and must live as long as the library, so it is
/// created once. Instead of recreating it when Settings change, each call builds the real
/// provider from the configuration current at that moment. A running call keeps the provider
/// it started with; new calls pick up a changed CLI path, API version or output limit.
nonisolated struct ConfigurableProvider: AIProvider {
    let backend: AIBackend
    let configuration: ProviderConfiguration
    let keychain: KeychainStore

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        let settings = configuration.current
        switch backend {
        case .claudeCLI:
            return try await ClaudeCLIProvider(settings: settings).execute(request, onEvent: onEvent)
        case .codexCLI:
            return try await CodexCLIProvider(settings: settings).execute(request, onEvent: onEvent)
        case .messagesAPI:
            return try await MessagesAPIProvider(settings: settings, keychain: keychain).execute(request, onEvent: onEvent)
        }
    }
}

extension AIBackend {
    var displayName: String {
        switch self {
        case .claudeCLI: "Claude CLI"
        case .codexCLI: "Codex CLI"
        case .messagesAPI: "Anthropic API"
        }
    }
    var billingNote: String {
        switch self {
        case .claudeCLI: "your subscription"
        case .codexCLI: "your ChatGPT account"
        case .messagesAPI: "billed per token"
        }
    }

    var assistantName: String {
        switch self {
        case .claudeCLI: "Claude"
        case .codexCLI: "Codex"
        case .messagesAPI: "AI"
        }
    }

    var iconName: String {
        switch self {
        case .claudeCLI, .codexCLI: "terminal"
        case .messagesAPI: "key"
        }
    }

    var foundStatus: String {
        switch self {
        case .claudeCLI: "Claude CLI found"
        case .codexCLI: "Codex CLI found"
        case .messagesAPI: "Anthropic API key saved"
        }
    }

    var missingStatus: String {
        switch self {
        case .claudeCLI: "Claude CLI not found"
        case .codexCLI: "Codex CLI not found"
        case .messagesAPI: "API key missing"
        }
    }
}

/// Available only with an explicitly selected synthetic fixture library.
nonisolated struct PerformanceFixtureProvider: AIProvider {
    let backend: AIBackend
    let offline: Bool

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        guard !offline else { throw AIError.transport("The fixture provider is offline.") }
        guard request.kind == .chat, request.chatSnapshot != nil else {
            throw AIError.configuration("This fixture provider only answers lecture chat.")
        }
        try await Task.sleep(for: .milliseconds(500))
        onEvent(.text("The fixture slide compares"))
        try await Task.sleep(for: .milliseconds(900))
        onEvent(.text(" relative values in the sample."))
        return AIResponse(content: #"{"message":"The fixture slide compares relative values in the sample.","edits":[]}"#)
    }
}


/// Offline input for Ask QA. The QA app never constructs live providers.
actor AskFixtureProvider: AIProvider {
    nonisolated let backend: AIBackend
    private var failed = Set<UUID>()
    private var failedPractice = false
    private let motionFixture = QAFixture.root.map {
        FileManager.default.fileExists(atPath: $0.appendingPathComponent("Library/lectern-topic-motion").path)
    } ?? false

    #if LECTERN_QA
    private let batchFixtureLibrary = QAFixture.root.map { $0.appendingPathComponent("Library") }.flatMap { library in
        FileManager.default.fileExists(atPath: library.appendingPathComponent("lectern-batch-fixture").path) ? library : nil
    }

    private func batchFixtureResponse(_ request: AIRequest, schema: String, library: URL) async throws -> AIResponse? {
        if schema.contains(#""required":["kind","questions","notes"]"#) {
            if request.pdf?.range(of: Data("Lectern QA Background".utf8)) != nil {
                try await Task.sleep(for: .seconds(2))
                return AIResponse(content: #"{"kind":"Other","questions":[],"notes":[{"page":1,"text":"Set useful life and residual value."}]}"#)
            }
            if request.pdf?.range(of: Data("Lectern QA Exercises".utf8)) != nil {
                try await Task.sleep(for: .seconds(2))
                return AIResponse(content: #"{"kind":"Exercises","questions":[{"page":1,"text":"Calculate depreciation.","type":"Calculation","marks":null,"partStarts":[],"mathSpans":[],"figures":[]}],"notes":[]}"#)
            }
        }
        if schema.contains(#""required":["missingQuestions","missingPages","checks"]"#) {
            try await Task.sleep(for: .seconds(2))
            return AIResponse(content: #"{"missingQuestions":false,"missingPages":[],"checks":[{"number":1,"decision":"confirm","needsPage":false,"partStarts":[],"mathSpans":[],"figures":[]}]}"#)
        }
        if schema.contains(#""required":["notes","guidance","conflict"]"#) {
            try await Task.sleep(for: .seconds(7))
            let control = (try? String(contentsOf: library.appendingPathComponent("lectern-batch-provider-state"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            switch control {
            case "offline": throw URLError(.notConnectedToInternet)
            case "signed-out": throw AIError.configuration("Sign in to your AI provider to continue.")
            case "limit": throw AIError.limit("Claude Code reached its limit.")
            case "fail-item" where request.pdf?.range(of: Data("Lectern QA Failure".utf8)) != nil:
                throw AIError.invalidResponse("Synthetic file reading failure.")
            default: break
            }
            // Let the exam use the scripted findings and conflict below. Other fixtures add no notes.
            guard request.pdf?.range(of: Data("Lectern QA Exam".utf8)) == nil else { return nil }
            return AIResponse(content: #"{"notes":[],"guidance":"","conflict":null}"#)
        }
        if schema.contains(#""noteIDs""#),
           let line = request.prompt.components(separatedBy: "\nNotes: ").last?.split(separator: "\n").first {
            try await Task.sleep(for: .seconds(5))
            nonisolated struct Input: Decodable { let id: Int; let write: Bool; let text: String }
            let notes = try JSONDecoder().decode([Input].self, from: Data(line.utf8)).filter(\.write)
            let sentences: [[String: Any]] = notes.map {
                ["paragraph": 0, "before": "", "highlight": $0.text, "after": "", "noteIDs": [$0.id]]
            }
            return AIResponse(content: String(decoding: try JSONSerialization.data(withJSONObject: ["sentences": sentences]), as: UTF8.self))
        }
        if schema.contains(#""skills""#) { try await Task.sleep(for: .seconds(4)) }
        return nil
    }
    #endif

    init(backend: AIBackend) { self.backend = backend }

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        #if LECTERN_QA
        if request.chatSnapshot != nil && request.prompt.hasSuffix(#""qa-question""#) ||
            request.mapLookup != nil && request.prompt.contains("\nStudent: qa-question\n") {
            try await Task.sleep(for: .seconds(2))
            var response = AIResponse(content: "You have two cards about that. Which one do you mean?")
            response.question = try ChatQuestion(arguments: [
                "question": response.content, "options": [
                    ["label": "Card 7", "detail": "How do you calculate the weighted average cost per unit?"],
                    ["label": "Card 9", "detail": "When does the weighted average change?"],
                    ["label": "Both"]
                ]
            ])
            return response
        }
        #endif
        if let schema = request.outputSchemaOverride {
            #if LECTERN_QA
            if let fixture = batchFixtureLibrary,
               let response = try await batchFixtureResponse(request, schema: schema, library: fixture) {
                return response
            }
            if schema.contains("\"noteIDs\""), let line = request.prompt.components(separatedBy: "\nNotes: ").last?.split(separator: "\n").first {
                // Scripted, offline answers for the knowledge page's rewrite and retry states.
                try await Task.sleep(for: .seconds(2))
                nonisolated struct Input: Decodable { let id: Int; let write: Bool; let text: String }
                let notes = try JSONDecoder().decode([Input].self, from: Data(line.utf8)).filter(\.write)
                guard notes.count == 1, let note = notes.first, note.text == "Allow 25 minutes per case." else {
                    throw AIError.transport("No scripted note for this QA fixture.")
                }
                return AIResponse(content: #"""
                {"sentences":[{"paragraph":0,"before":"Allow ","highlight":"25 minutes per case","after":".","noteIDs":[\#(note.id)]}]}
                """#)
            }
            if schema.contains("proposalID"), let lookup = request.mapLookup {
                try await Task.sleep(for: .seconds(2))
                let directory = request.workingDirectory
                // Hold each actual lookup in the offline fixture so QA can inspect it.
                func call(_ name: String, _ input: [String: Any]) throws -> String {
                    if let step = lookup.activity(for: name, arguments: input) { onEvent(.moduleActivity(step)) }
                    if ChatSourceToolContract.localName(for: name) != nil {
                        let service = try SourceSearchService(jobDirectory: directory)
                        return try ChatSourceToolContract.execute(name, arguments: input, service: service,
                                                                  transport: .messages).first?["text"] as? String ?? ""
                    }
                    return try lookup.call(name, input, in: directory)
                }
                let list = try call("list_lectures", [:])
                let page = try JSONSerialization.jsonObject(with: Data(list.utf8)) as? [String: Any]
                let items = page?["items"] as? [[String: Any]] ?? []
                let command = request.prompt.components(separatedBy: "\nStudent: ").last?.split(separator: "\n").first
                let current = items.filter { $0["readOnly"] as? Bool == false }
                if command == "qa-note" {
                    onEvent(.moduleActivity(.noting))
                    try await Task.sleep(for: .seconds(2))
                    _ = try ModuleNotesTool.call(["edits": [["text": "Allow 25 minutes per case."]]], in: directory)
                    return AIResponse(content: #"{"message":"Noted.","edits":[],"proposalID":null}"#)
                }
                if command == "qa-activity" {
                    try await Task.sleep(for: .seconds(5))
                    _ = try call("search_sources", ["groups": [["idea": "matching principle", "terms": ["matching"]],
                                                                 ["idea": "revenue recognition", "terms": ["revenue"]]]])
                    try await Task.sleep(for: .seconds(5))
                    for (row, content) in zip(current, ["slides", "cards"]) {
                        guard let id = row["lectureID"] as? String else { continue }
                        _ = try call("read_lecture", ["lectureID": id, "content": content])
                        try await Task.sleep(for: .seconds(content == "slides" ? 4 : 7))
                    }
                    _ = try call("list_themes", [:])
                    try await Task.sleep(for: .seconds(5))
                    onEvent(.text("Read the module."))
                    try await Task.sleep(for: .seconds(3))
                    return AIResponse(content: #"{"message":"Read the module.","edits":[],"proposalID":null}"#)
                }
                if command == "swap lecture 2 and 3 please", let module = current.first?["moduleID"] as? String,
                   let second = current.firstIndex(where: { $0["slot"] as? Int == 2 }),
                   let third = current.firstIndex(where: { $0["slot"] as? Int == 3 }) {
                    var order = current.compactMap { $0["lectureID"] as? String }
                    order.swapAt(second, third)
                    let preview = try lookup.call("propose_lecture_order", ["moduleID": module, "lectureIDs": order], in: directory)
                    let object = try JSONSerialization.jsonObject(with: Data(preview.utf8)) as? [String: Any]
                    guard let id = object?["proposalID"] as? String else { throw LectureError.staleSnapshot }
                    return AIResponse(content: #"{"message":"Review this change.","edits":[],"proposalID":"\#(id)"}"#)
                }
                if let row = current.first,
                   let module = row["moduleID"] as? String, let lecture = row["lectureID"] as? String,
                   command == "qa-rename" || command == "qa-remove" || command == "qa-move" {
                    var args: [String: Any] = ["moduleID": module, "lectureID": lecture, "action": "remove"]
                    if command == "qa-rename" { args["action"] = "rename"; args["name"] = "Revenue recognition" }
                    if command == "qa-move" { args["action"] = "move"; args["slot"] = 4 }
                    let preview = try lookup.call("propose_lecture_change", args, in: directory)
                    let object = try JSONSerialization.jsonObject(with: Data(preview.utf8)) as? [String: Any]
                    guard let id = object?["proposalID"] as? String else { throw LectureError.staleSnapshot }
                    return AIResponse(content: #"{"message":"Review this change.","edits":[],"proposalID":"\#(id)"}"#)
                }
                return AIResponse(content: #"{"message":"I found \#(items.count) lectures in scope.","edits":[],"proposalID":null}"#)
            }
            #endif
            if let root = QAFixture.root,
               let target = try? String(contentsOf: root.appendingPathComponent("Library/lectern-format-target"), encoding: .utf8),
               UUID(uuidString: target) != nil {
                #if LECTERN_QA
                if schema.contains(#""forgottenFact""#) {
                    // Let the recap use its normal practice-only fallback for the synthetic miss.
                    return AIResponse(content: #"{"results":[]}"#)
                }
                if schema.contains(#""estimates""#),
                   let line = request.prompt.components(separatedBy: "\nSkills: ").last?.components(separatedBy: "\n").first,
                   let skills = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [[String: Any]] {
                    let values = skills.compactMap { item -> [String: Any]? in
                        guard let id = item["skill"] as? String else { return nil }
                        return ["skill": id, "score": 54, "recognized": false]
                    }
                    let data = try JSONSerialization.data(withJSONObject: ["estimates": values])
                    return AIResponse(content: String(decoding: data, as: UTF8.self))
                }
                if schema.contains(#""observations""#), request.prompt.contains("apply it to the seller"),
                   let line = request.prompt.components(separatedBy: "Candidate rubrics: ").last?.components(separatedBy: "\n").first,
                   let row = try? JSONDecoder().decode([PracticeRubric].self, from: Data(line.utf8)).first {
                    return AIResponse(content: #"""
                    {"rating":"partial","feedback":"You stated the rule. Apply it to the seller.","mistake":"","observations":[
                      {"id":"\#(row.id)","skillID":"\#(row.skillID)","decision":"omission","quote":"","missing":"apply it to the seller",
                       "certain":true,"reason":"The rule was stated without applying it to the seller."}]}
                    """#)
                }
                if schema.contains(#""observations""#), request.prompt.contains("Break-even volume"),
                   let line = request.prompt.components(separatedBy: "Candidate rubrics: ").last?.components(separatedBy: "\n").first,
                   let rows = try? JSONDecoder().decode([PracticeRubric].self, from: Data(line.utf8)) {
                    // Give native QA time to switch to B and type before A returns.
                    let slowPart = request.prompt.contains("Find the unit margin.") && request.prompt.contains("variable cost 12")
                    try await Task.sleep(for: slowPart ? .seconds(12) : .milliseconds(500))
                    var observations = rows.map { rubric -> [String: Any] in
                        let margin = rubric.title == "Contribution margin"
                        let volume = rubric.title == "Break-even volume"
                        let quote = margin ? "20 - 12 = 6" : "120 / 6 = 20"
                        let exact = (margin || volume) && request.prompt.components(separatedBy: "Current submission: ").last?.contains(quote) == true
                        return ["id": rubric.id, "skillID": rubric.skillID.uuidString, "certain": exact,
                                "decision": exact ? (margin ? "error" : "carried") : "unassessed", "quote": exact ? quote : "",
                                "reason": !exact ? "No evidence for this skill." : margin ? "The difference should be 8." : "Correctly divided fixed costs by your earlier margin."]
                    }
                    if let line = request.prompt.components(separatedBy: "Additional visible module skills [UUID, topic and name]: ").last?.components(separatedBy: "\n").first,
                       let extras = try? JSONDecoder().decode([[String]].self, from: Data(line.utf8)),
                       let id = extras.first(where: { $0.last?.hasSuffix("Break-even volume") == true })?.first,
                       request.prompt.components(separatedBy: "Current submission: ").last?.contains("120 / 6 = 20") == true {
                        observations.append(["id": id, "skillID": id, "certain": true, "decision": "carried",
                                             "role": "embedded", "quote": "120 / 6 = 20", "reason": "Correctly divided by your earlier margin."])
                    }
                    let complete = request.prompt.contains(#"Current submission: "15""#)
                    let prose = request.prompt.components(separatedBy: "Current submission: ").last?.contains("added the cost") == true
                    let addition = prose ? "The unit margin is the selling price less the variable cost."
                        : #"For each sale I retain \(20 - 12 = 8\) euros."#
                    let data = try JSONSerialization.data(withJSONObject: [
                        "rating": complete ? "correct" : "partial",
                        "mistake": complete ? "" : prose ? "added the cost" : "20 - 12 = 6",
                        "additions": complete ? [] : [addition],
                        "feedback": complete ? #"At \(\frac{120}{8}=15\) sales, the fixed costs are covered."#
                            : prose ? "Check how the variable cost affects margin."
                            : #"The unit margin is \(20 - 12 = 8\)."# + "\nYour division follows from your earlier result.",
                        "observations": observations
                    ])
                    return AIResponse(content: String(decoding: data, as: UTF8.self))
                }
                if schema.contains(#""coverage""#) && schema.contains(#""rubrics""#) {
                    try await Task.sleep(for: .seconds(2))
                    let goal = request.prompt.components(separatedBy: "Skill ID: ").last?.prefix(36) ?? ""
                    if let data = try? Data(contentsOf: root.appendingPathComponent("Library/lectern-practice-replies.json")),
                       let replies = try? JSONDecoder().decode([String: String].self, from: data),
                       let reply = replies[String(goal)] {
                        return AIResponse(content: reply)
                    }
                    if request.prompt.contains("Break-even volume"),
                       let line = request.prompt.components(separatedBy: "Available skills (data): ").last?.components(separatedBy: "\n").first,
                       let skills = try? JSONDecoder().decode([[String: String]].self, from: Data(line.utf8)),
                       let margin = skills.first(where: { $0["name"] == "Contribution margin" })?["id"],
                       let volume = skills.first(where: { $0["name"] == "Break-even volume" })?["id"] {
                        if request.prompt.contains("variable cost 12"), schema.contains(#""parts""#) {
                            return AIResponse(content: #"""
                            {"skill":"\#(goal)","context":"A shop sells items at \\(20\\) euros each, with variable cost 12 and fixed costs of \\(120\\) euros.","sources":[1],"parts":[
                                {"question":"Find the unit margin.","solution":"Subtract twelve from twenty to get eight euros.","key":{"kind":"number","value":"8"},"rubrics":[{"skill":"\#(margin)","step":"unit margin","criterion":"Subtract cost from price.","source":1}]},
                                {"question":"Find the break-even volume.","solution":"Divide rent by eight to get fifteen.","key":{"kind":"number","value":"15"},"rubrics":[{"skill":"\#(volume)","step":"break-even volume","criterion":"Divide fixed costs by the margin.","source":1}]},
                                {"question":"Explain why the break-even volume covers rent.","solution":"At fifteen units, total margin equals rent.","key":{"kind":"written","value":""},"rubrics":[{"skill":"\#(volume)","step":"break-even volume","criterion":"Explain how the total margin equals fixed costs.","source":1}]}]}
                            """#)
                        }
                        return AIResponse(content: #"{"skill":"\#(goal)","coverage":"shop rent","question":"A shop charges 20 per item, pays 12 for each unit and owes 120 in rent. Show the unit margin and sales needed to cover rent.","key":{"kind":"number","value":"15"},"sources":[1],"solution":"The unit margin is 8. Dividing 120 by 8 gives 15 sales.","rubrics":[{"skill":"\#(margin)","step":"unit margin","criterion":"Subtract variable cost from the unit price.","source":1},{"skill":"\#(volume)","step":"sales needed","criterion":"Divide rent by the margin, accepting an earlier margin error.","source":1}]}"#)
                    }
                    if request.prompt.contains("Poisson counts") {
                        return AIResponse(content: #"{"skill":"\#(goal)","coverage":"arrival rates","question":"A Poisson process averages \\(2\\) arrivals per hour. How many arrivals are expected in \\(3\\) hours?","key":{"kind":"number","value":"6"},"sources":[1],"solution":"Multiply the rate by time: \\(\\mathbb E[X] = 2 \\times 3 = 6\\) arrivals.","rubrics":[{"skill":"\#(goal)","step":"How many arrivals","criterion":"Multiply the hourly rate by the duration.","source":1}]}"#)
                    }
                    return AIResponse(content: #"{"skill":"\#(goal)","coverage":"combined quantities","question":"A tray has \\(7\\) red and \\(5\\) blue tiles. How many tiles are there in total?","key":{"kind":"number","value":"12"},"sources":[1],"solution":"Combine the two groups: \\(7 + 5 = 12\\) tiles.","rubrics":[{"skill":"\#(goal)","step":"How many tiles","criterion":"Combine both groups to find the total.","source":1}]}"#)
                }
                #endif
                if schema.contains(#""explanation","question","answer""#) {
                    let chunks = [
                        #"{"explanation":"First square \\(t^2\\). "#,
                        #"Then add \\(\\frac{1}"#,
                        #"{2}\\) to the result. "#,
                        #"Check the units.","question":"What is \\(2^2\\)?","answer":"It is \\(4\\)."#
                    ]
                    for chunk in chunks {
                        onEvent(.text(chunk))
                        try await Task.sleep(for: .seconds(3))
                    }
                    return AIResponse(content: chunks.joined() + #""}"#)
                }
                if schema.contains(#""missingQuestions""#) {
                    try await Task.sleep(for: .seconds(4))
                    guard request.pdf != nil else { throw AIError.invalidResponse("Missing evidence") }
                    if request.prompt.contains("amber beads") {
                        return AIResponse(content: #"{"missingQuestions":false,"missingPages":[],"checks":[{"number":1,"decision":"correct","needsPage":false,"partStarts":["(a) Count","(b) Evaluate"],"figures":[{"page":1,"part":0,"x":0.1,"y":0.34,"width":0.8,"height":0.36}],"mathSpans":[{"source":"t² + 1","latex":"\\(t^{2}+1\\)"},{"source":"t = 3","latex":"\\(t=3\\)"}]}]}"#)
                    }
                    return AIResponse(content: #"{"missingQuestions":false,"missingPages":[],"checks":[{"number":1,"decision":"correct","needsPage":false,"partStarts":["(a) Count","(b) Find","(c) Draw","(d) Contrast"],"mathSpans":[]}]}"#)
                }
                if schema.contains(#""partStarts""#) {
                    try await Task.sleep(for: .seconds(3))
                    if request.pdf != nil {
                        return AIResponse(content: #"{"kind":"Exercises","questions":[{"page":1,"type":"Calculation","text":"An urn contains 9 amber beads. (a) Count the beads. (b) Evaluate t² + 1 for t = 3.","marks":null,"partStarts":[],"figures":[{"page":1,"part":0,"x":0.1,"y":0.34,"width":0.8,"height":0.36}],"mathSpans":[]}],"notes":[]}"#)
                    }
                    throw AIError.invalidResponse("Missing exercise PDF")
                }
                if schema.contains(#""matches""#), request.prompt.contains("amber beads") {
                    return AIResponse(content: #"{"matches":[{"question":1,"part":"\#(target)"}]}"#)
                }
            }
            #if LECTERN_QA
            if schema.contains(#""workedAnswer""#) {
                try await Task.sleep(for: .seconds(2))
                if request.prompt.contains("Double 4"), !failedPractice {
                    failedPractice = true
                    throw AIError.transport("Synthetic failure")
                }
                let answer: String
                if request.prompt.contains("variable cost 12") { answer = "The margin is 8 and the break-even volume is 15." }
                else if request.prompt.contains("Add 2 and 3") { answer = #"Add the two values. \(2 + 3 = 5\)."# }
                else if request.prompt.contains("Add two and three") { answer = #"In \(\mathbb N\), \(\operatorname{sum}(2,3)=5\)."# }
                else if request.prompt.contains("Double 4") { answer = #"Double by adding. \(4 + 4 = 8\)."# }
                else if request.prompt.contains("e^{bt}") { answer = #"Use the chain rule. The derivative of \(e^{bt}\) is \(b e^{bt}\)."# }
                else if request.prompt.contains("h′ₓ(S)") { answer = "Compare h′ₓ(S) with ±7 at S(2,0)." }
                else { answer = "" }
                if schema.contains(#""parts""#),
                   let line = request.prompt.components(separatedBy: "Parts: ").last?.components(separatedBy: "\n").first,
                   let parts = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [[String: Any]] {
                    let rows = parts.compactMap { part -> [String: Any]? in
                        guard let id = part["part"] as? Int else { return nil }
                        return ["part": id, "sufficientContext": !answer.isEmpty, "workedAnswer": answer]
                    }
                    return AIResponse(content: String(decoding: try JSONSerialization.data(withJSONObject: ["parts": rows]), as: UTF8.self))
                }
                let result: [String: Any] = ["sufficientContext": !answer.isEmpty, "workedAnswer": answer]
                return AIResponse(content: String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
            }
            #endif
            #if LECTERN_QA
            if schema.contains(#""required":["notes"]"#),
               let text = request.prompt.components(separatedBy: "Original: ").last?.components(separatedBy: "\n").first,
               let original = try? JSONDecoder().decode(String.self, from: Data(text.utf8)) {
                try await Task.sleep(for: .seconds(2))
                let rows = original.split(whereSeparator: \.isNewline).map(String.init)
                return AIResponse(content: String(decoding: try JSONEncoder().encode(["notes": rows]), as: UTF8.self))
            }
            if schema.contains(#""required":["notes","guidance","conflict"]"#) {
                try await Task.sleep(for: .seconds(2))
                var findings: [String: Any] = [
                    "notes": ["The exam is half multiple choice, half calculations.", "Calculations start with a short case and one table of numbers."],
                    "guidance": "New questions look like the ones in this exam.", "conflict": NSNull()
                ]
                if let line = request.prompt.components(separatedBy: "Current note IDs and provenance (data):\n").last?.components(separatedBy: "\n").first,
                   let records = try? JSONDecoder().decode([[String: String]].self, from: Data(line.utf8)),
                   let id = records.first(where: { $0["text"]?.contains("Never LIFO") == true })?["id"] {
                    findings["conflict"] = [
                        "noteID": id, "question": "This exam has a LIFO task. Can it come up this year?",
                        "options": [["label": "No", "detail": "Your professor said never"], ["label": "Yes", "detail": "Like in this exam"]]
                    ] as [String: Any]
                }
                return AIResponse(content: String(decoding: try JSONSerialization.data(withJSONObject: findings), as: UTF8.self))
            }
            if schema.contains(#""required":["text","reply"]"#), request.prompt.contains("Resolve the conflict for this exact note") {
                guard request.prompt.contains(#"Answer: "Yes""#) else {
                    return AIResponse(content: #"{"text":null,"reply":"I kept your note as it was."}"#)
                }
                return AIResponse(content: #"{"text":"LIFO can come up in the exam.","reply":"I updated the note."}"#)
            }
            #endif
            if motionFixture {
                if schema.contains(#""skills""#) {
                    try await Task.sleep(for: .seconds(5))
                    return AIResponse(content: #"{"skills":[{"topic":"Recognise revenue","part":"Identify obligations","pages":[1,2,3,4,5,6]},{"topic":"Allocate the price","part":"Compare methods","pages":[1]}]}"#)
                }
                if schema.contains(#""support""#) {
                    try await Task.sleep(for: .seconds(6))
                    return AIResponse(content: #"{"topics":[],"parts":[],"themes":[],"support":[]}"#)
                }
                if schema.contains(#""explanation","question","answer""#) {
                    try await Task.sleep(for: .seconds(9))
                }
            }
            if schema.contains(#""skills""#) {
                try await Task.sleep(for: .seconds(1))
                return AIResponse(content: #"{"skills":[{"topic":"Recognise revenue","part":"Identify obligations","pages":[1]},{"topic":"Recognise revenue","part":"Allocate the price","pages":[1]},{"topic":"Recognise revenue","part":"Determine timing","pages":[1]}]}"#)
            }
            if schema.contains(#""questions""#) {
                try await Task.sleep(for: .seconds(2))
                if request.prompt.contains("student chose Other") {
                    return AIResponse(content: #"{"kind":"Other","notes":[{"page":1,"text":"Set useful life and residual value."}],"questions":[]}"#)
                }
                let kind = request.prompt.contains("student chose Exercises") ? "Exercises" : "Exam"
                return AIResponse(content: #"{"kind":"\#(kind)","questions":[{"text":"Explain hedge accounting","type":"Explanation","page":1}],"notes":[]}"#)
            }
            if schema.contains(#""support""#) {
                return AIResponse(content: #"{"topics":[],"parts":[],"themes":[],"support":[{"note":1,"parts":[1]}]}"#)
            }
            if schema.contains(#""matches""#) {
                let questions = request.prompt.split(separator: "\n").compactMap { line -> Int? in
                    guard let end = line.firstIndex(of: ":") else { return nil }
                    return Int(line[..<end])
                }
                let matches = questions.map { #"{"question":\#($0),"part":""}"# }.joined(separator: ",")
                return AIResponse(content: #"{"matches":[\#(matches)]}"#)
            }
            if schema.contains(#""explanation","question","answer""#) {
                for text in [#"{"explanation":"Assign the bundle price "#, #"to its components.","question":"Split "#, #"€90 equally.","answer":"€45 "#] {
                    try await Task.sleep(for: .seconds(2))
                    onEvent(.text(text))
                }
                try await Task.sleep(for: .seconds(2))
                return AIResponse(content: #"{"explanation":"Assign the bundle price to its components.","question":"Split €90 equally.","answer":"€45 each."}"#)
            }
            if schema.contains(#""message","edits""#) {
                try await Task.sleep(for: .seconds(2))
                if let root = QAFixture.root, let lookup = request.mapLookup,
                   let command = request.prompt.components(separatedBy: "\nStudent: ").last?.split(separator: "\n").first,
                   command == "qa-unhide-topic" || command == "qa-unhide-skill" {
                    let file = root.appendingPathComponent("Library/lectern-unhide.json")
                    let targets = try JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: file))
                    let args = targets[command == "qa-unhide-topic" ? "topic" : "skill"] ?? [:]
                    let edit = try lookup.call("propose_unhide", args)
                    return AIResponse(content: #"{"message":"Review this change.","edits":[\#(edit)]}"#)
                }
                if request.prompt.contains("Student: qa-fail") {
                    throw AIError.configuration("Sign in to your AI provider to continue.")
                }
                if request.prompt.contains("Student: Rename Theme 2 to Applications and move Topic 1 there") {
                    return AIResponse(content: #"{"message":"Done. I made two changes.","edits":[{"action":"renameTheme","topic":"Theme 2","part":"","value":"Applications","sources":[]},{"action":"moveTopic","topic":"Topic 1","part":"","value":"Applications","sources":[]}]}"#)
                }
                if request.prompt.contains("Student: Hide Compare depreciation methods") {
                    return AIResponse(content: #"{"message":"I hid Compare depreciation methods.","edits":[{"action":"hide","topic":"Write an asset down","part":"Compare depreciation methods","value":"","sources":[]}]}"#)
                }
                return AIResponse(content: #"{"message":"This is a synthetic map.","edits":[]}"#)
            }
            if schema.hasPrefix(#"{"type":"object","additionalProperties":false,"required":["pages"]"#) {
                try await Task.sleep(for: .seconds(2))
                return AIResponse(content: #"{"pages":[]}"#)
            }
        }
        if request.kind == .distil { return AIResponse(content: #"{"summary":"","scope":"none","wish":"","earlierID":null}"#) }
        if request.kind == .generate {
            onEvent(.stage("Reading"))
            try await Task.sleep(for: .seconds(2))
            onEvent(.stage("Writing"))
            try await Task.sleep(for: .seconds(6))
            onEvent(.stage("Checking"))
            try await Task.sleep(for: .seconds(1))
            let output = GeneratedCards(cards: [
                WireCard(front: "What is limited liability?", back: "Losses are limited to the investment.", sourceSlides: [1]),
                WireCard(front: "Who owns shares?", back: "Shareholders.", sourceSlides: [1])
            ])
            return AIResponse(content: String(decoding: try JSONEncoder().encode(output), as: UTF8.self))
        }
        guard request.kind == .chat, let snapshot = request.chatSnapshot else {
            throw AIError.configuration("The Ask fixture only answers lecture chat.")
        }
        func pause(_ milliseconds: Int) async throws {
            try await Task.sleep(for: .milliseconds(milliseconds))
        }
        let scenario = request.prompt.components(separatedBy: "\nSTUDENT QUESTION:\n").last?.lowercased() ?? ""
        #if LECTERN_QA
        if scenario.contains("qa-fix-only"), let card = snapshot.cards.first, let revision = card.currentRevisionID {
            let edit = ChatCardEdit(cardID: card.id, baseRevisionID: revision, front: card.front,
                                    back: "Revised explanation without a separate message.")
            let reply = ChatReply(message: "", edits: [edit])
            return AIResponse(content: String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))
        }
        if scenario.contains("qa-fix") || scenario.contains("qa-wait") {
            onEvent(.activity(.loading(.slide(1))))
            try await pause(scenario.contains("qa-wait") ? 45_000 : 12_000)
            onEvent(.stage("Writing"))
            try await pause(1200)
            let targets = scenario.contains("qa-fix-study") ? [1, 2] : [31, 34]
            let edits = scenario.contains("qa-fix") ? targets.compactMap { number -> ChatCardEdit? in
                guard snapshot.cards.indices.contains(number - 1) else { return nil }
                let card = snapshot.cards[number - 1]
                guard let revision = card.currentRevisionID else { return nil }
                return ChatCardEdit(cardID: card.id, baseRevisionID: revision, front: card.front,
                                    back: "Revised explanation for card \(number).")
            } : []
            let reply = ChatReply(message: edits.isEmpty ? "Finished reading." : "Revised both explanations.", edits: edits)
            return AIResponse(content: String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))
        }
        #endif
        if scenario.contains("qa-create"), snapshot.allowsCardCreation == true {
            onEvent(.stage("Reading"))
            try await pause(1500)
            onEvent(.stage("Writing"))
            try await pause(4000)
            onEvent(.stage("Checking"))
            try await pause(1000)
            let reply = ChatReply(message: "Here are two practice questions.", newCards: [
                .init(front: "What is limited liability?", back: "Losses are limited to the investment.", sourceSlides: []),
                .init(front: "Who owns shares?", back: "Shareholders.", sourceSlides: [])
            ])
            return AIResponse(content: String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))
        }
        let stickyActivity = scenario.contains("qa-sticky-activity")
        let card = snapshot.initialRefs.first { if case .card = $0 { return true }; return false }
            ?? snapshot.cards.first.map { .card($0.id) }
        let slide = snapshot.slides.first.map { ContextRef.slide($0.page) }
        let ref = scenario.contains("qa-card-only") ? card : slide
        try await pause(500)
        onEvent(.activity(.thinking))
        try await pause(850)
        if let ref {
            onEvent(.activity(.loading(ref)))
            try await pause(1200)
            onEvent(.read(ref))
            if stickyActivity {
                for _ in 0..<3 {
                    onEvent(.activity(.thinking))
                    try await pause(1000)
                }
            }
        }
        let searchesWeb = scenario.contains("qa-web-on") || scenario.contains("qa-search-only")
        if searchesWeb {
            onEvent(.activity(.searchingWeb(query: "GmbH minimum share capital")))
            try await pause(1200)
            onEvent(.activity(.searchedWeb))
        }
        if scenario.contains("qa-web-on") {
            for url in ["https://example.com/company/capital", "https://example.org/study/founding"] {
                guard let source = ChatWebSource(url) else { continue }
                onEvent(.activity(.readingWebPage(host: source.host)))
                try await pause(850)
                onEvent(.activity(.readWebPage(source)))
            }
        }
        if searchesWeb && stickyActivity {
            onEvent(.activity(.thinking))
            try await pause(3000)
        }
        if scenario.contains("qa-error"), failed.insert(request.jobID).inserted {
            throw AIError.transport("The fixture provider simulated an error.")
        }
        onEvent(.activity(.writing))
        let citation: String
        switch ref {
        case .card(let id):
            citation = snapshot.cards.firstIndex(where: { $0.id == id }).map { "[C\($0 + 1)]" } ?? ""
        case .slide(let page): citation = "[S\(page)]"
        default: citation = ""
        }
        // The reference reveals its first three blocks at 11.2, 12.2, and
        // 13.4 seconds. Model that arrival cadence only in the offline fixture.
        var chunks: [(delay: Int, text: String)] = [
            (0, "Limited liability means shareholders "),
            (400, "risk what they put in. \(citation)\n"),
            (400, "\n"),
        ]
        if searchesWeb {
            chunks += [
                (1000, "The sample uses **share capital**. [Minimum share capital](https://example.com/company/capital) explains the rule.\n\n"),
                (1200, "See [Founding a company](https://example.org/study/founding) and [Further reading](https://example.net).\n\n"),
            ]
        } else {
            chunks += [
                (500, "The sample uses **share capital**. [Ex"),
                (500, "ample source](https://example.com) explains the rule.\n\n"),
                (1200, "Compare this with a sole trader's personal liability.\n\n"),
            ]
        }
        chunks += [
            (500, "- First"),
            (500, " item\n- Second item\n\n```swift\nlet value = 2\n\n"),
            (1000, "print(value)\n```\n\n"),
            (500, #"The equation is \(x_i + y_i\)."#),
        ]
        for chunk in chunks {
            if chunk.delay > 0 { try await pause(chunk.delay) }
            onEvent(.text(chunk.text))
        }
        try await pause(500)
        let payload = try JSONSerialization.data(withJSONObject: ["message": chunks.map(\.text).joined(), "edits": []])
        var response = AIResponse(content: String(decoding: payload, as: UTF8.self))
        response.read = [ref].compactMap { $0 }
        return response
    }
}
