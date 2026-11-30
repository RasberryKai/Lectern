import Foundation

/// One schema and one name set shared by the Messages API, Codex app-server,
/// Claude Code's MCP adapter, and the bundled stdio server.
public enum ChatSourceToolContract {
    public static let searchName = "search_sources"
    public static let readName = "read_source"
    public static let mcpServerName = "lectern"

    public static let searchDescription = "Search the selected read-only source lectures for snippets grouped by idea. Include alternate terms and wording in the source language."
    public static let readDescription = "Read full text and visual evidence for source references returned by search_sources. Source lectures are read-only."

    public static var searchInputSchema: [String: Any] {
        ["type": "object", "additionalProperties": false, "required": ["groups"], "properties": [
            "groups": ["type": "array", "minItems": 1, "maxItems": 40, "items": [
                "type": "object", "additionalProperties": false, "required": ["idea", "terms"], "properties": [
                    "idea": ["type": "string", "minLength": 1],
                    "terms": ["type": "array", "minItems": 1, "items": ["type": "string", "minLength": 1]]
                ]
            ]]
        ]]
    }

    public static var readInputSchema: [String: Any] {
        ["type": "object", "additionalProperties": false, "required": ["refs"], "properties": [
            "refs": ["type": "array", "minItems": 1, "maxItems": 12, "items": ["type": "string", "minLength": 1]]
        ]]
    }

    /// Anthropic Messages API tool definitions.
    public static var messagesTools: [[String: Any]] {
        [
            ["name": searchName, "description": searchDescription, "input_schema": searchInputSchema],
            ["name": readName, "description": readDescription, "input_schema": readInputSchema]
        ]
    }

    /// Codex app-server dynamic tool definitions.
    public static var codexTools: [[String: Any]] {
        [
            ["type": "function", "name": searchName, "description": searchDescription, "inputSchema": searchInputSchema],
            ["type": "function", "name": readName, "description": readDescription, "inputSchema": readInputSchema]
        ]
    }

    /// MCP `tools/list` definitions. MCP uses camel-case `inputSchema`.
    public static var mcpTools: [[String: Any]] {
        [
            ["name": searchName, "description": searchDescription, "inputSchema": searchInputSchema],
            ["name": readName, "description": readDescription, "inputSchema": readInputSchema]
        ]
    }

    public static func localName(for providerName: String) -> String? {
        switch providerName {
        case searchName, "mcp__lectern__search_sources": return searchName
        case readName, "mcp__lectern__read_source": return readName
        default: return nil
        }
    }

    public static func isEnabled(in snapshot: ChatSnapshot) -> Bool {
        !(snapshot.sourceLectures ?? []).isEmpty
    }

    public static func reportPastedTextIfPresent(in snapshot: ChatSnapshot,
                                                 onEvent: @escaping @Sendable (AIEvent) -> Void) {
        if snapshot.pastedText?.isEmpty == false || snapshot.priorPastedText?.isEmpty == false {
            onEvent(.stage("Read pasted text"))
        }
    }

    public static func stage(for toolName: String) -> String? {
        guard let name = localName(for: toolName) else { return nil }
        switch name {
        case searchName: return "Searching sources…"
        case readName: return "Reading sources…"
        default: return nil
        }
    }

    public static func searchGroups(from arguments: [String: Any]) throws -> [ChatSourceSearchGroup] {
        guard Set(arguments.keys) == ["groups"], let data = try? JSONSerialization.data(withJSONObject: arguments),
              let payload = try? JSONDecoder().decode(SearchArguments.self, from: data),
              !payload.groups.isEmpty, payload.groups.allSatisfy({ !$0.idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.terms.isEmpty }) else {
            throw AIError.invalidResponse("search_sources requires groups with a non-empty idea and at least one term.")
        }
        return payload.groups
    }

    public static func sourceRefs(from arguments: [String: Any]) throws -> [String] {
        guard Set(arguments.keys) == ["refs"], let refs = arguments["refs"] as? [String],
              !refs.isEmpty, refs.count <= 12,
              refs.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw AIError.invalidResponse("read_source requires 1–12 source references returned by search_sources.")
        }
        return refs
    }

    public static func recoverableToolError(_ error: Error) -> String? {
        guard let error = error as? AIError else { return nil }
        switch error {
        case .invalidResponse, .limit: return error.localizedDescription
        default: return nil
        }
    }

    /// Compact, prompt-facing fields only; internal UUID/revision mapping stays in the job manifest.
    public static func searchResultText(_ hits: [ChatSourceSearchHit]) throws -> String {
        let values = hits.map {
            SearchHitPayload(idea: $0.idea, ref: $0.ref, snippet: $0.snippet,
                             module: $0.moduleName, lecture: $0.lectureName,
                             lectureNumber: $0.lectureNumber, language: $0.language)
        }
        return try encode(values)
    }

    public static func readResultText(_ value: ChatSourceRead) throws -> String {
        let card = value.card.map {
            SourceCardPayload(number: $0.number, front: $0.front, back: $0.back,
                              sourcePages: $0.sourcePages, solveSample: $0.solveSample)
        }
        return try encode(ReadPayload(ref: value.ref, module: value.moduleName, lecture: value.lectureName,
                                      lectureNumber: value.lectureNumber, language: value.language,
                                      text: value.text, card: card, sourceSlideRefs: value.sourceSlideRefs))
    }

    public static func anthropicReadContent(_ reads: [ChatSourceRead]) throws -> [[String: Any]] {
        try reads.flatMap { read -> [[String: Any]] in
            var blocks: [[String: Any]] = [["type": "text", "text": try readResultText(read)]]
            if let bytes = read.imagePNG {
                blocks.append(["type": "image", "source": [
                    "type": "base64", "media_type": "image/png", "data": bytes.base64EncodedString()
                ]])
            }
            return blocks
        }
    }

    public static func codexReadContent(_ reads: [ChatSourceRead]) throws -> [[String: Any]] {
        try reads.flatMap { read -> [[String: Any]] in
            var blocks: [[String: Any]] = [["type": "inputText", "text": try readResultText(read)]]
            if let bytes = read.imagePNG {
                blocks.append(["type": "inputImage", "imageUrl": "data:image/png;base64," + bytes.base64EncodedString()])
            }
            return blocks
        }
    }

    public static func mcpReadContent(_ reads: [ChatSourceRead]) throws -> [[String: Any]] {
        try reads.flatMap { read -> [[String: Any]] in
            var blocks: [[String: Any]] = [["type": "text", "text": try readResultText(read)]]
            if let bytes = read.imagePNG {
                blocks.append(["type": "image", "mimeType": "image/png", "data": bytes.base64EncodedString()])
            }
            return blocks
        }
    }

    private static func encode<Value: Encodable>(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private struct SearchArguments: Decodable { let groups: [ChatSourceSearchGroup] }
    private struct SearchHitPayload: Encodable {
        let idea: String
        let ref: String
        let snippet: String
        let module: String
        let lecture: String
        let lectureNumber: Int
        let language: String?
    }
    private struct SourceCardPayload: Encodable {
        let number: Int
        let front: String
        let back: String
        let sourcePages: [Int]
        let solveSample: SolveCaseContent?
    }
    private struct ReadPayload: Encodable {
        let ref: String
        let module: String
        let lecture: String
        let lectureNumber: Int
        let language: String?
        let text: String
        let card: SourceCardPayload?
        let sourceSlideRefs: [String]
    }
}

/// Emits live source-lookup hints from Claude Code's newline-delimited stream.
/// Tool results are parsed later by the provider, but progress should not wait
/// for the whole CLI process to finish.
final class ChatSourceProgressTracker: @unchecked Sendable {
    private let onEvent: @Sendable (AIEvent) -> Void

    init(onEvent: @escaping @Sendable (AIEvent) -> Void) {
        self.onEvent = onEvent
    }

    func receive(_ data: Data) {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = event["message"] as? [String: Any],
              let blocks = message["content"] as? [[String: Any]] else { return }
        for block in blocks where block["type"] as? String == "tool_use" {
            guard let name = block["name"] as? String,
                  let stage = ChatSourceToolContract.stage(for: name) else { continue }
            onEvent(.stage(stage))
        }
    }
}
