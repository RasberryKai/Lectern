import Foundation
import LecternCore

/// Minimal stdio MCP adapter for Claude Code. The server reconstructs its
/// authority from the immutable job manifest; the model cannot supply scope or
/// a database path in a tool call.
struct SourceMCPServer {
    private let jobDirectory: URL
    private let output: FileHandle

    init(jobDirectory: URL, output: FileHandle = .standardOutput) {
        self.jobDirectory = jobDirectory
        self.output = output
    }

    func run(mode: String) throws {
        let mapOnly = mode == "mcp-map"
        let chat = mode == "mcp-chat" || mode == "mcp-chat-sources"
        let lookup = mapOnly ? try JSONDecoder().decode(MapLookup.self, from: Data(contentsOf: jobDirectory.appendingPathComponent("map.json"))) : nil
        let service = mode == "mcp-sources" || mode == "mcp-chat-sources" || lookup?.hasSources == true ? try SourceSearchService(jobDirectory: jobDirectory) : nil
        while let line = readLine() {
            let data = Data(line.utf8)
            guard let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                try write(["jsonrpc": "2.0", "id": NSNull(), "error": [
                    "code": -32700, "message": "Invalid JSON-RPC request."
                ]])
                continue
            }
            guard let method = request["method"] as? String else {
                if let id = request["id"] { try write(jsonRPCError(id: id, code: -32600, message: "Missing method.")) }
                continue
            }
            guard let id = request["id"], !(id is NSNull) else { continue }
            do {
                let result = try handle(method: method, params: request["params"] as? [String: Any] ?? [:], service: service, lookup: lookup, chat: chat)
                try write(["jsonrpc": "2.0", "id": id, "result": result])
            } catch MCPServerError.methodNotFound(let method) {
                try write(jsonRPCError(id: id, code: -32601, message: "Unsupported MCP method: \(method)."))
            } catch {
                try write(jsonRPCError(id: id, code: -32603, message: error.localizedDescription))
            }
        }
    }

    private func handle(method: String, params: [String: Any], service: SourceSearchService?, lookup: MapLookup?, chat: Bool) throws -> [String: Any] {
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? "2025-11-25"
            return [
                "protocolVersion": requested,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": ChatSourceToolContract.mcpServerName, "version": "1.0.0"]
            ]
        case "ping":
            return [:]
        case "tools/list":
            let scoped = lookup?.scopedTools ?? (chat ? [ChatSourceToolContract.questionTool] : [])
            return ["tools": scoped + (service == nil ? [] : ChatSourceToolContract.mcpTools) + (ModuleNotesTool.enabled(in: jobDirectory) ? [ModuleNotesTool.tool] : [])]
        case "tools/call":
            if let name = params["name"] as? String, ModuleNotesTool.matches(name), ModuleNotesTool.enabled(in: jobDirectory) {
                do {
                    let text = try ModuleNotesTool.call(params["arguments"] as? [String: Any] ?? [:], in: jobDirectory)
                    return ["content": [["type": "text", "text": text]], "isError": false]
                } catch { return toolError(error.localizedDescription) }
            }
            if chat || lookup != nil, params["name"] as? String == ChatSourceToolContract.questionName {
                do {
                    _ = try ChatQuestion(arguments: params["arguments"] as? [String: Any] ?? [:])
                    return ["content": [["type": "text", "text": "Question submitted. End the turn now."]], "isError": false]
                } catch { return toolError(error.localizedDescription) }
            }
            if let lookup, ChatSourceToolContract.localName(for: params["name"] as? String ?? "") == nil {
                guard let name = params["name"] as? String else { return toolError("Missing tool.") }
                do {
                    let result = try lookup.call(name, params["arguments"] as? [String: Any] ?? [:], in: jobDirectory)
                    return ["content": [["type": "text", "text": result]], "isError": false]
                } catch { return toolError(error.localizedDescription) }
            }
            guard let service else { return toolError("No source service.") }
            return try callTool(params: params, service: service)
        default:
            throw MCPServerError.methodNotFound(method)
        }
    }

    private func callTool(params: [String: Any], service: SourceSearchService) throws -> [String: Any] {
        guard let name = params["name"] as? String,
              let localName = ChatSourceToolContract.localName(for: name) else {
            return toolError("Unknown Lectern source tool.")
        }
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        do {
            let content = try ChatSourceToolContract.execute(localName, arguments: arguments, service: service, transport: .mcp)
            return ["content": content, "isError": false]
        } catch {
            let message = error.localizedDescription
            let detail = ChatSourceToolContract.recoverableToolError(error).map { _ in message }
                ?? "LECTERN_FATAL_SOURCE_ERROR: \(message)"
            return toolError(detail)
        }
    }

    private func toolError(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }

    private func jsonRPCError(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private func write(_ value: [String: Any]) throws {
        guard JSONSerialization.isValidJSONObject(value) else { throw MCPServerError.invalidResponse }
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) + Data([10])
        output.write(data)
    }
}

private enum MCPServerError: LocalizedError {
    case invalidResponse
    case methodNotFound(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "Lectern returned an invalid MCP response."
        case .methodNotFound(let method): return "Unsupported MCP method: \(method)."
        }
    }
}
