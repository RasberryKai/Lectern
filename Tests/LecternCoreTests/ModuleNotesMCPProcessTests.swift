import Foundation
import Testing
@testable import LecternCore

@Suite(.serialized)
struct ModuleNotesMCPProcessTests {
    @Test func sourcedBatchRequiresConsentReadAndOneUndoSurvivesReplay() async throws {
        guard let executable = ProcessInfo.processInfo.environment["LECTERN_MCP_EXECUTABLE"] else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-mcp-notes-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("Library")
        let store = LibraryStore(rootURL: library)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Shared", instructions: "Legacy wording")
        let privateModule = try await store.createModule(name: "Private", instructions: "NEVER SHARE THIS")
        var settings = LibraryMCPSettings()
        settings.enabled = true
        settings.moduleIDs = [module.id]
        try settings.save(root: library)

        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: executable)
        child.arguments = ["mcp-library", "--root", library.path]
        child.standardInput = input; child.standardOutput = output
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }
        func request(_ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
            let frame = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
            try input.fileHandleForWriting.write(contentsOf: frame + Data([10]))
            var line = Data()
            while let byte = try output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty, byte.first != 10 { line.append(byte) }
            #expect(!String(decoding: line, as: UTF8.self).contains("NEVER SHARE THIS"))
            let response = try #require(JSONSerialization.jsonObject(with: line) as? [String: Any])
            return try #require(response["result"] as? [String: Any])
        }
        func tool(_ name: String, _ arguments: [String: Any]) throws -> [String: Any] {
            try request("tools/call", ["name": name, "arguments": arguments])
        }
        func payload(_ result: [String: Any]) throws -> [String: Any] {
            try #require(result["structuredContent"] as? [String: Any])
        }
        let args = ["module_id": module.id.uuidString]
        _ = try request("initialize", ["clientInfo": ["name": "claude-ai", "version": "fixture"]])
        let catalog = try request("tools/list")
        let tools = try #require(catalog["tools"] as? [[String: Any]])
        let add = try #require(tools.first { $0["name"] as? String == "add_module_notes" })
        #expect((add["annotations"] as? [String: Bool])?["idempotentHint"] == true)
        #expect((add["annotations"] as? [String: Bool])?["readOnlyHint"] == false)
        #expect(try tool("get_module_notes", args)["isError"] as? Bool == true)
        settings.moduleInstructionsAccess = true
        try settings.save(root: library)
        let readOnly = try payload(tool("get_module_notes", args))
        #expect(readOnly["canWrite"] as? Bool == false && readOnly["readToken"] == nil)
        #expect(readOnly["legacy_instructions"] as? String == "Legacy wording")
        #expect(try tool("get_module_notes", ["module_id": privateModule.id.uuidString])["isError"] as? Bool == true)
        settings.moduleSettingsWrites = true
        try settings.save(root: library)
        let first = try payload(tool("get_module_notes", args))
        var token = try #require(first["readToken"] as? String)
        var revision = try #require(first["revision"] as? String)
        let rows: [[String: Any]] = [
            ["text": "The exam lasts 90 minutes", "source": "You", "evidence": ["You told me yesterday"]],
            ["text": "Only FIFO is tested", "source": "Your professor", "evidence": ["Lecture 4"]],
            ["text": "THE EXAM LASTS 90 MINUTES.", "source": "Duplicate source"]
        ]
        func addition(_ notes: [[String: Any]], readToken: String? = nil, expected: String? = nil) throws -> [String: Any] {
            try tool("add_module_notes", ["module_id": module.id.uuidString, "read_token": readToken ?? token,
                "expected_revision": expected ?? revision, "notes": notes])
        }
        #expect(try addition(rows, readToken: UUID().uuidString)["isError"] as? Bool == true)
        #expect(try addition([["text": "Valid", "source": "You"], ["text": "Invalid", "source": ""]])["isError"] as? Bool == true)
        #expect(try await store.loadModule(moduleID: module.id).activeNotes.isEmpty)
        let added = try payload(addition(rows))
        #expect(added["added"] as? Int == 2)
        let saved = try await store.loadModule(moduleID: module.id)
        let receipt = try #require(saved.knowledge.externalReceipt)
        #expect(receipt.ownerModuleID == module.id && receipt.notes.count == 2)
        #expect(Set(receipt.notes.map(\.change)).count == 1)
        #expect(receipt.notes.map(\.source) == ["You, via Claude", "Your professor, via Claude"])
        #expect(receipt.notes[1].evidence == ["Lecture 4"])
        #expect(saved.instructions == "Legacy wording")
        let sentence = KnowledgeSentence(paragraph: 0, highlight: "DISPLAY ONLY", notes: saved.activeNotes)
        try await store.saveKnowledgeText([sentence], for: saved)
        let raw = try payload(tool("get_module_notes", args))
        #expect(raw["revision"] as? String == added["revision"] as? String)
        #expect(!String(describing: raw).contains("DISPLAY ONLY"))
        let readNotes = try #require(raw["notes"] as? [[String: Any]])
        #expect(readNotes.compactMap { $0["text"] as? String } == saved.activeNotes.map(\.text))
        #expect(readNotes.compactMap { $0["id"] as? String } == saved.activeNotes.map { $0.id.uuidString })
        token = try #require(raw["readToken"] as? String)
        revision = try #require(raw["revision"] as? String)
        let more = try payload(addition([["text": "Also review liabilities", "source": "Class"]]))
        #expect(more["added"] as? Int == 1)
        #expect(!String(describing: more).contains("DISPLAY ONLY"))
        let after = try await store.loadModule(moduleID: module.id)
        #expect(after.knowledgeText.sentences.first == sentence)
        #expect(after.knowledgeText.pending.count == 1)
        let addedReceipt = try #require(after.externalReceipt)
        try await store.undoNotes(moduleID: module.id, receipt: addedReceipt)
        #expect(try await store.loadModule(moduleID: module.id).knowledgeText.sentences == [sentence])
        #expect(try payload(addition(rows))["added"] as? Int == 0)
        #expect(try await store.loadModule(moduleID: module.id).knowledge.externalReceipt == addedReceipt)
        #expect(try addition([["text": "An unrelated new fact", "source": "You"]])["isError"] as? Bool == true)
        try await store.undoNotes(moduleID: module.id, receipt: receipt)
        #expect(try payload(addition(rows))["added"] as? Int == 0)
        #expect(try await store.loadModule(moduleID: module.id).activeNotes.isEmpty)
        settings.moduleSettingsWrites = false
        try settings.save(root: library)
        #expect(try addition(rows)["isError"] as? Bool == true)
        settings.moduleSettingsWrites = true
        settings.moduleInstructionsAccess = false
        try settings.save(root: library)
        #expect(try tool("get_module_notes", args)["isError"] as? Bool == true)
        #expect(try addition(rows)["isError"] as? Bool == true)
        settings.moduleInstructionsAccess = true
        settings.moduleIDs = []
        try settings.save(root: library)
        #expect(try addition(rows)["isError"] as? Bool == true)
        settings.moduleIDs = [module.id]
        try settings.save(root: library)
        try await store.setModuleArchived(moduleID: module.id, archived: true)
        #expect(try tool("get_module_notes", args)["isError"] as? Bool == true)
        #expect(try addition(rows)["isError"] as? Bool == true)
        try await store.setModuleArchived(moduleID: module.id, archived: false)
        _ = try request("initialize")
        #expect(try addition(rows)["isError"] as? Bool == true)
        #expect(try await store.loadModule(moduleID: privateModule.id).activeNotes.isEmpty)
    }
}
