import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import LecternCore

@Suite(.serialized)
struct SourceMCPProcessTests {
    @Test func moduleOverviewClaudeHelperCombinesScopes() async throws {
        guard let path = ProcessInfo.processInfo.environment["LECTERN_MCP_EXECUTABLE"] else { return }
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let second = try await f.store.createLecture(.init(moduleID: f.module.id, name: "Second"))
        let request = try await f.request()
        let executable = URL(fileURLWithPath: path)
        let args = try ClaudeCLIProvider.arguments(for: request, model: "opus", pdfURL: nil,
                                                   sourceMCPExecutableURL: executable)
        #expect(args.contains("mcp__lectern__propose_lecture_change") && args.contains("mcp__lectern__read_lecture"))
        #expect(args.contains("mcp__lectern__propose_lecture_order"))
        let config = try #require(args.firstIndex(of: "--mcp-config"))
        let server = try #require(JSONSerialization.jsonObject(with: Data(args[config + 1].utf8)) as? [String: [String: [String: Any]]])
        let launch = try #require(server["mcpServers"]?["lectern"]?["args"] as? [String])
        try JSONEncoder().encode(request.mapLookup).write(to: request.workingDirectory.appendingPathComponent("map.json"))
        let process = Process()
        process.executableURL = executable
        process.arguments = launch
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        let calls: [[String: Any]] = [
            ["name": "list_lectures"], ["name": "list_themes"],
            ["name": "read_lecture", "arguments": ["lectureID": f.lecture.id.uuidString, "content": "cards"]],
            ["name": "read_lecture", "arguments": ["lectureID": f.linked.id.uuidString, "content": "cards"]],
            ["name": "propose_module_change", "arguments": ["moduleID": f.module.id.uuidString, "icon": "curve"]],
            ["name": "propose_lecture_order", "arguments": ["moduleID": f.module.id.uuidString,
                "lectureIDs": [second.id.uuidString, f.lecture.id.uuidString]]]
        ]
        for (id, params) in calls.enumerated() {
            let data = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": "tools/call", "params": params])
            input.fileHandleForWriting.write(data + Data([10]))
        }
        input.fileHandleForWriting.closeFile()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let rows = try data.split(separator: 10).map { row -> (Bool, String) in
            let response = try #require(JSONSerialization.jsonObject(with: Data(row)) as? [String: Any])
            let result = try #require(response["result"] as? [String: Any])
            let blocks = try #require(result["content"] as? [[String: String]])
            return (result["isError"] as? Bool == true, blocks.first?["text"] ?? "")
        }
        try #require(rows.count == 6)
        #expect(rows.map(\.0) == [false, false, false, true, false, false])
        #expect(rows[0].1.contains("Ledger") && rows[1].1.contains("All topics"))
        #expect(rows[2].1.contains("UniqueEvidence") && !rows[3].1.contains("LinkedEvidence"))
        let receipt = try #require(JSONSerialization.jsonObject(with: Data(rows[4].1.utf8)) as? [String: Any])
        let token = try #require(UUID(uuidString: receipt["proposalID"] as? String ?? ""))
        let lookup = try #require(request.mapLookup?.overview)
        let proposal = try lookup.proposal(token, in: request.workingDirectory, question: "Change icon")
        #expect(proposal.lines == ["Icon → curve"])
        #expect(rows[5].1.contains("L2 → L1") && rows[5].1.contains("L1 → L2"))
        #expect(try await f.store.loadModule(moduleID: f.module.id).lectureIDs == [f.lecture.id, second.id])
        #expect(try await f.store.loadModule(moduleID: f.module.id).look.icon == f.module.look.icon)
    }

    enum Storage: CaseIterable { case legacy, migrated, restored }

    @Test(arguments: Storage.allCases)
    func stdioServerInitializesListsSearchesReadsAndSharesItsReceipt(_ storage: Storage) async throws {
        guard let executable = ProcessInfo.processInfo.environment["LECTERN_MCP_EXECUTABLE"] else {
            // The script `scripts/check-source-mcp.sh` builds the executable and
            // sets this path. Ordinary unit-test runs need not build the tool.
            return
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-source-mcp-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        let store = LibraryStore(rootURL: libraryRoot)
        let module = try await store.createModule(name: "Source MCP Fixture")
        let pdfURL = root.appendingPathComponent("source.pdf")
        try makePDF(at: pdfURL, text: "Unique ledger recognition phrase for scoped source search.")
        let lecture = try await store.importPDF(from: pdfURL, moduleID: module.id)
        let pdf = try #require(PDFDocument(url: store.sourceURL(moduleID: module.id, lectureID: lecture.id)))
        let pageText = try #require(pdf.page(at: 0)?.string)
        #expect(pageText.localizedCaseInsensitiveContains("Unique ledger recognition phrase"))

        let index = SourceSearchIndex(rootURL: libraryRoot)
        _ = try index.replaceLecture(moduleName: module.name, lectureNumber: 1, lecture: lecture, slideTexts: [1: pageText])
        let jobID = UUID()
        let jobDirectory = store.jobDirectory(moduleID: module.id, lectureID: lecture.id, jobID: jobID)
        try FileManager.default.createDirectory(at: jobDirectory, withIntermediateDirectories: true)
        let source = ChatSourceLecture(id: lecture.id, moduleID: module.id, moduleName: module.name,
            name: lecture.name, number: 1, slideCount: 1, approvedCardCount: 0)
        _ = try SourceSearchService.freeze(index: index, jobDirectory: jobDirectory, lectures: [source])
        var readStore = store
        if storage != .legacy {
            _ = try await LibraryMigrationRehearsal.cutOver(from: libraryRoot, retainingAt: root.appendingPathComponent("Previous"))
        }
        if storage == .restored {
            let backup = root.appendingPathComponent("SQLite Backup.zip")
            let preferences = try PropertyListSerialization.data(fromPropertyList: [:], format: .xml, options: 0)
            try await store.exportLibraryBackup(to: backup, preferences: preferences)
            readStore = LibraryStore(rootURL: root.appendingPathComponent("Restored"))
            let lock = try LibrarySessionLock(rootURL: readStore.rootURL)
            defer { withExtendedLifetime(lock) {} }
            try await readStore.stageLibraryBackupImport(from: backup)
            _ = try await readStore.restorePendingLibraryBackup(previousPreferences: preferences)
            try await readStore.finishPendingLibraryBackupImport()
        }
        let readJob = readStore.jobDirectory(moduleID: module.id, lectureID: lecture.id, jobID: jobID)


        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["mcp-sources", "--job", readJob.path]
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        stdin.fileHandleForWriting.write(try requests(query: "Unique ledger recognition phrase", lectureID: lecture.id))
        stdin.fileHandleForWriting.closeFile()

        // Drain both output pipes while the helper is running. The slide image
        // returned by `read_source` can exceed a pipe buffer, so waiting first
        // would deadlock the child before it exits.
        let stdoutDrain = ProcessPipeDrain(stdout.fileHandleForReading)
        let stderrDrain = ProcessPipeDrain(stderr.fileHandleForReading)
        let stdoutTask = Task.detached { stdoutDrain.drain() }
        let stderrTask = Task.detached { stderrDrain.drain() }
        process.waitUntilExit()
        await stdoutTask.value
        await stderrTask.value
        let responseData = stdoutDrain.data
        let errorData = stderrDrain.data
        #expect(process.terminationStatus == 0, "MCP subprocess failed: \(String(decoding: errorData, as: UTF8.self))")

        let responses = try responseData.split(separator: 10).map { line in
            try #require(JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])
        }
        #expect(responses.count == 5)
        let initialize = try result(for: 1, in: responses)
        #expect((initialize["serverInfo"] as? [String: Any])?["name"] as? String == "lectern")
        let tools = try result(for: 2, in: responses)["tools"] as? [[String: Any]]
        #expect(Set((tools ?? []).compactMap { $0["name"] as? String }) == ["search_sources", "read_source", "read_lecture"])

        let search = try result(for: 3, in: responses)
        #expect(search["isError"] as? Bool == false)
        let searchContent = try #require(search["content"] as? [[String: Any]])
        let searchJSON = try #require(searchContent.first?["text"] as? String)
        let searchPayload = try #require(JSONSerialization.jsonObject(with: Data(searchJSON.utf8)) as? [[String: Any]])
        let ref = try #require(searchPayload.first?["ref"] as? String)
        #expect(ref == "L1 S1")

        let read = try result(for: 4, in: responses)
        #expect(read["isError"] as? Bool == false)
        let readContent = try #require(read["content"] as? [[String: Any]])
        #expect((readContent.first?["text"] as? String)?.contains("Unique ledger recognition phrase") == true)
        #expect(readContent.contains { $0["type"] as? String == "image" && $0["mimeType"] as? String == "image/png" && $0["data"] != nil })

        let page = try result(for: 5, in: responses)
        #expect((page["content"] as? [[String: String]])?.first?["text"]?.contains("Unique ledger recognition phrase") == true)
        let receipt = try SourceSearchService(jobDirectory: readJob).receipt()
        #expect(receipt.searchCount == 1)
        #expect(receipt.readCount == 1)
        #expect(receipt.slideCount == 1)
        #expect(receipt.references[ref]?.lectureID == lecture.id)
    }
}

private final class ProcessPipeDrain: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    private var storedData = Data()

    init(_ handle: FileHandle) { self.handle = handle }

    var data: Data {
        lock.lock(); defer { lock.unlock() }
        return storedData
    }

    func drain() {
        let bytes = handle.readDataToEndOfFile()
        lock.lock(); storedData = bytes; lock.unlock()
    }
}

private func requests(query: String, lectureID: UUID) throws -> Data {
    let values: [[String: Any]] = [
        ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [
            "protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "LecternTests", "version": "1"]
        ]],
        ["jsonrpc": "2.0", "method": "notifications/initialized"],
        ["jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": [:]],
        ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": [
            "name": "search_sources", "arguments": ["groups": [["idea": "recognition", "terms": [query]]]]
        ]],
        ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": [
            "name": "read_source", "arguments": ["refs": ["L1 S1"]]
        ]],
        ["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": [
            "name": "read_lecture", "arguments": ["lectureID": lectureID.uuidString, "content": "slides", "slides": [1]]
        ]]
    ]
    return try values.reduce(into: Data()) { output, value in
        output.append(try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]))
        output.append(10)
    }
}

private func result(for id: Int, in responses: [[String: Any]]) throws -> [String: Any] {
    let response = try #require(responses.first { ($0["id"] as? Int) == id })
    return try #require(response["result"] as? [String: Any])
}

private func makePDF(at url: URL, text: String) throws {
    var mediaBox = CGRect(x: 0, y: 0, width: 480, height: 300)
    guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
        throw AIError.slideRead("Could not create the source-search PDF fixture.")
    }
    context.beginPDFPage(nil)
    let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
    let attributed = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
    let line = CTLineCreateWithAttributedString(attributed)
    context.textPosition = CGPoint(x: 20, y: 140)
    context.textMatrix = .identity
    CTLineDraw(line, context)
    context.endPDFPage()
    context.closePDF()
}

@Suite(.serialized)
struct LibraryMCPProcessTests {
    @Test(arguments: [false, true])
    func sharedModuleCanBeReadAndRevokedWithinOneConnection(migrateToSQLite: Bool) async throws {
        guard let executable = ProcessInfo.processInfo.environment["LECTERN_MCP_EXECUTABLE"] else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-library-mcp-\(UUID())")
        let fixture = root.appendingPathComponent("Fixture.pdf")
        let library = root.appendingPathComponent("Library")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try makePDF(at: fixture, text: "Synthetic evidence for ledger reconciliation")
        let store = LibraryStore(rootURL: library)
        let module = try await store.createModule(name: "Accounting")
        let privateModule = try await store.createModule(name: "Unshared")
        let lesson = try await store.importPDF(from: fixture, moduleID: module.id)
        let secondLesson = try await store.importPDF(from: fixture, moduleID: module.id)
        _ = try await store.updateModuleSettings(moduleID: module.id, name: module.name, plannedLectureCount: 3, examDate: ExamDate(year: 2027, month: 2, day: 12), instructions: "SYNTHETIC MODULE INSTRUCTIONS")
        _ = try await store.updateLecture(moduleID: module.id, lectureID: lesson.id) {
            $0.slides[0].note = "PRIVATE-NOTE-FIXTURE"
        }
        if migrateToSQLite {
            _ = try await LibraryMigrationRehearsal.cutOver(from: library, retainingAt: root.appendingPathComponent("Retained"))
        }

        let child = Process()
        let input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: executable)
        child.arguments = ["mcp-library", "--root", library.path]
        child.standardInput = input
        child.standardOutput = output
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }
        let responses = output.fileHandleForReading
        func request(_ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
            let frame = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
            try input.fileHandleForWriting.write(contentsOf: frame + Data([10]))
            var reply = Data()
            // Read until one JSON-RPC response line, without waiting for the server to exit.
            while let byte = try responses.read(upToCount: 1), !byte.isEmpty, byte.first != 10 { reply.append(byte) }
            #expect(!String(decoding: reply, as: UTF8.self).contains("PRIVATE-NOTE-FIXTURE"))
            let response = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
            return try #require(response["result"] as? [String: Any])
        }
        func tool(_ name: String, _ args: [String: Any] = [:]) async throws -> [String: Any] {
            try await request("tools/call", ["name": name, "arguments": args])
        }
        func payload(_ response: [String: Any]) throws -> [String: Any] {
            try #require(response["structuredContent"] as? [String: Any])
        }

        let initReply = try await request("initialize", [
            "protocolVersion": "2025-11-25", "clientInfo": ["name": "codex-mcp-client", "version": "fixture"]
        ])
        #expect(initReply["protocolVersion"] as? String == "2025-11-25")
        let catalog = try await request("tools/list")
        let tools = try #require(catalog["tools"] as? [[String: Any]])
        #expect(Set(tools.compactMap { $0["name"] as? String }) == [
            "app_info", "get_study_overview", "get_module_notes", "add_module_notes", "get_module_settings", "update_module_settings",
            "get_custom_study_settings", "update_custom_study_settings",
            "get_topic_map", "get_topic_theme", "get_topic",
            "list_modules", "get_module", "search_module", "read_lecture", "lecture_pdfs"
        ])
        let mutator = tools.first { $0["name"] as? String == "update_module_settings" }
        #expect((mutator?["annotations"] as? [String: Bool])?["readOnlyHint"] == false)
        #expect((initReply["instructions"] as? String)?.contains("get_module_settings") == true)
        let schema = try #require(mutator?["inputSchema"] as? [String: Any])
        #expect((schema["required"] as? [String])?.contains("read_token") == true)
        let info = try payload(await tool("app_info"))
        #expect(info["application"] as? String == "Lectern")
        #expect((info["workflow"] as? [[String: String]])?.contains { $0["area"] == "Study" } == true)
        #expect(info["modules"] == nil)
        let disabled = try await tool("list_modules")
        #expect(disabled["isError"] as? Bool == true)
        #expect(LibraryMCPActivity.history(root: library) == .init())

        var settings = LibraryMCPSettings()
        settings.enabled = true
        settings.moduleIDs = [module.id]
        try settings.save(root: library)
        let moduleArgs = ["module_id": module.id.uuidString]
        let lectureArgs = moduleArgs.merging(["lecture_id": lesson.id.uuidString]) { _, new in new }
        let denied = try await tool("get_module", ["module_id": privateModule.id.uuidString])
        #expect(denied["isError"] as? Bool == true)
        let invalid = try await request("tools/call", ["name": "list_modules", "arguments": "invalid"])
        #expect(invalid["isError"] as? Bool == true)
        #expect(LibraryMCPActivity.history(root: library) == .init())

        let listing = try payload(await tool("list_modules"))
        #expect(listing["total"] as? Int == 1)
        let firstRead = LibraryMCPActivity.history(root: library)
        #expect(firstRead.lastReads[.codex] != nil)
        #expect(firstRead.lastReads.count == 1)
        #expect(firstRead.lastUnattributedRead == nil)

        let mapTools = ["get_topic_map", "get_topic_theme", "get_topic"]
        for name in mapTools {
            let item = try #require(tools.first { $0["name"] as? String == name })
            #expect((item["annotations"] as? [String: Bool])?["readOnlyHint"] == true)
            #expect((initReply["instructions"] as? String)?.contains(name) == true)
            #expect(String(describing: info).contains(name))
        }
        let empty = try payload(await tool("get_topic_map", moduleArgs))
        #expect(empty["has_map"] as? Bool == false)
        for offset: Any in [0, -1, 1_000_001, true, 1.5, "1"] {
            let bad = try await tool("get_topic_map", ["module_id": module.id.uuidString, "offset": offset])
            #expect(bad["isError"] as? Bool == true)
        }
        let topicID = UUID(), themeID = UUID()
        let routes = [("get_topic_map", moduleArgs),
                      ("get_topic_theme", ["module_id": module.id.uuidString, "theme_id": themeID.uuidString]),
                      ("get_topic", ["module_id": module.id.uuidString, "topic_id": topicID.uuidString])]
        if migrateToSQLite {
            try await exerciseTopicMap(store: LibraryStore(rootURL: library), module: module, lesson: lesson,
                                       topicID: topicID, themeID: themeID, call: tool)
        }
        for (name, args) in routes {
            var other = args
            other["module_id"] = privateModule.id.uuidString
            let blocked = try await tool(name, other)
            #expect(blocked["isError"] as? Bool == true)
        }

        let detail = try payload(await tool("get_module", moduleArgs))
        #expect(detail["planned_slots"] as? Int == 3)
        #expect(detail["imported_lectures"] as? Int == 2)
        let slots = try #require(detail["slots"] as? [[String: Any]])
        #expect(slots[0]["preview_citation"] as? String == "\(lesson.name), p. 1")
        #expect(slots[2]["status"] as? String == "notImported")
        let search = try payload(await tool("search_module", ["module_id": module.id.uuidString, "query": "Ledger reconciliation"]))
        let hits = try #require(search["hits"] as? [[String: Any]])
        #expect(Set(hits.compactMap { $0["lecture_id"] as? String }) == [lesson.id.uuidString, secondLesson.id.uuidString])
        let pageResult = try payload(await tool("read_lecture", lectureArgs))
        let pages = try #require(pageResult["pages"] as? [[String: Any]])
        #expect((pages.first?["text"] as? String)?.contains("Synthetic evidence") == true)
        let tooMany = try await tool("read_lecture", ["module_id": module.id.uuidString, "lecture_id": lesson.id.uuidString, "page_count": 9])
        #expect(tooMany["isError"] as? Bool == true)
        let pdfDenied = try await tool("lecture_pdfs", moduleArgs)
        #expect(pdfDenied["isError"] as? Bool == true)
        settings.pdfAccess = true
        try settings.save(root: library)
        let manifest = try payload(await tool("lecture_pdfs", moduleArgs))
        let files = try #require(manifest["files"] as? [[String: Any]])
        #expect(files.count == 2)
        let original = store.sourceURL(moduleID: module.id, lectureID: lesson.id)
        #expect(files.first?["local_path"] as? String == original.resolvingSymlinksInPath().path)
        let lectureFolder = original.deletingLastPathComponent()
        let marker = lectureFolder.appendingPathComponent(".pending-pdf-edit", isDirectory: true)
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        let pending = try await tool("read_lecture", lectureArgs)
        #expect(pending["isError"] as? Bool == true)
        #expect(FileManager.default.fileExists(atPath: marker.path))
        try FileManager.default.removeItem(at: marker)
        try FileManager.default.removeItem(at: original)
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: fixture)
        let linked = try payload(await tool("lecture_pdfs", lectureArgs))
        let linkedFiles = try #require(linked["files"] as? [[String: Any]])
        #expect(linkedFiles.first?["local_path"] == nil)

        let overview = try payload(await tool("get_study_overview"))
        let overviewModules = try #require(overview["modules"] as? [[String: Any]])
        #expect(overviewModules.count == 1)
        #expect(overviewModules.first?["module_id"] as? String == module.id.uuidString)
        #expect(overviewModules.first?["exam_date"] as? String == "2027-02-12")
        #expect((overview["totals"] as? [String: Any])?["not_imported_slots"] as? Int == 1)
        let deniedOverview = try await tool("get_study_overview", ["module_id": privateModule.id.uuidString])
        #expect(deniedOverview["isError"] as? Bool == true)

        let moduleSettings = try payload(await tool("get_module_settings", moduleArgs))
        #expect(moduleSettings["instructions"] == nil)
        #expect(moduleSettings["readToken"] == nil)
        let guide = try #require(moduleSettings["settingsGuide"] as? [String: Any])
        let descriptions = try #require(guide["studyOverrides"] as? [String: String])
        let effective = try #require(moduleSettings["effectiveStudy"] as? [String: Any])
        #expect(Set(descriptions.keys) == Set(effective.keys))
        #expect(descriptions["desiredRetention"]?.contains("percent") == true)
        #expect(descriptions["flipFirstCorrect"]?.contains("minutes") == true)
        #expect(descriptions["solveFirstCorrect"] == nil)
        let initialRevision = try #require(moduleSettings["revision"] as? String)
        var token: String?
        func patch(_ revision: String, _ changes: [String: Any]) async throws -> [String: Any] {
            var args: [String: Any] = ["module_id": module.id.uuidString, "expected_revision": revision, "patch": changes]
            args["read_token"] = token
            return try await tool("update_module_settings", args)
        }
        let noConsent = try await patch(initialRevision, ["studyOverrides": ["newCardLimit": 8]])
        #expect(noConsent["isError"] as? Bool == true)
        settings.moduleSettingsWrites = true
        settings.moduleInstructionsAccess = true
        try settings.save(root: library)
        let optInSettings = try payload(await tool("get_module_settings", moduleArgs))
        #expect(optInSettings["instructions"] as? String == "SYNTHETIC MODULE INSTRUCTIONS")
        let revision = try #require(optInSettings["revision"] as? String)
        if migrateToSQLite {
            let change = ["studyOverrides": ["newCardLimit": 8]]
            let missing = try await patch(revision, change)
            #expect(missing["isError"] as? Bool == true)
            token = try #require(optInSettings["readToken"] as? String)
            #expect(optInSettings["instructionsContentType"] as? String == "user_data")
            #expect(!String(describing: optInSettings["settingsGuide"]).contains("SYNTHETIC MODULE INSTRUCTIONS"))

            // A new handshake ends the previous session even on the same transport.
            _ = try await request("initialize")
            let disconnected = try await patch(revision, change)
            #expect(disconnected["isError"] as? Bool == true)
            settings.moduleIDs.insert(privateModule.id)
            try settings.save(root: library)
            let other = try payload(await tool("get_module_settings", ["module_id": privateModule.id.uuidString]))
            let fresh = try payload(await tool("get_module_settings", moduleArgs))
            token = try #require(other["readToken"] as? String)
            let wrongModule = try await patch(revision, change)
            #expect(wrongModule["isError"] as? Bool == true)
            token = try #require(fresh["readToken"] as? String)
            let wrongRevision = try await patch(initialRevision, change)
            #expect(wrongRevision["isError"] as? Bool == true)
            settings.moduleSettingsWrites = false
            try settings.save(root: library)
            let disabledWrite = try await patch(revision, change)
            #expect(disabledWrite["isError"] as? Bool == true)
            settings.moduleSettingsWrites = true
            try settings.save(root: library)
            let reread = try payload(await tool("get_module_settings", moduleArgs))
            let replaced = try await patch(revision, change)
            #expect(replaced["isError"] as? Bool == true)
            token = try #require(reread["readToken"] as? String)
            let instructionWrite = try await patch(revision, ["instructions": "Practice with simple examples.",
                                                              "studyOverrides": ["newCardLimit": 8]])
            #expect(instructionWrite["isError"] as? Bool == true)
            let afterDenied = try payload(await tool("get_module_settings", moduleArgs))
            token = try #require(afterDenied["readToken"] as? String)
            let edit = try payload(await patch(revision, ["studyOverrides": ["newCardLimit": 8]]))
            #expect((edit["studyOverrides"] as? [String: Any])?["newCardLimit"] as? Int == 8)
            #expect(edit["instructions"] as? String == "SYNTHETIC MODULE INSTRUCTIONS")
            let stale = try await patch(revision, ["studyOverrides": ["newCardLimit": 9]])
            #expect(stale["isError"] as? Bool == true)
            let saved = try await store.loadModule(moduleID: module.id)
            #expect(saved.instructions == "SYNTHETIC MODULE INSTRUCTIONS")
            #expect(saved.plannedLectureCount == 3)
            #expect(saved.examDate == (try ExamDate(year: 2027, month: 2, day: 12)))
            let currentRevision = try #require(edit["revision"] as? String)
            #expect(edit["readToken"] == nil)
            let reused = try await patch(currentRevision, change)
            #expect(reused["isError"] as? Bool == true)
            let afterEdit = try payload(await tool("get_module_settings", moduleArgs))
            token = try #require(afterEdit["readToken"] as? String)
            let malformed = try await patch(currentRevision, ["studyOverrides": ["newCardLimit": true]])
            #expect(malformed["isError"] as? Bool == true)
            let reset = try payload(await patch(currentRevision, ["studyOverrides": ["newCardLimit": NSNull()]]))
            #expect((reset["studyOverrides"] as? [String: Any])?["newCardLimit"] == nil)
            #expect((reset["effectiveStudy"] as? [String: Any])?["newCardLimit"] as? Int == 20)

            // Even a successful no-op consumes the read when the revision stays identical.
            let inherited = try payload(await tool("get_module_settings", moduleArgs))
            let inheritedRevision = try #require(inherited["revision"] as? String)
            token = try #require(inherited["readToken"] as? String)
            let noop = try payload(await patch(inheritedRevision, ["studyOverrides": ["newCardLimit": NSNull()]]))
            #expect(noop["revision"] as? String == inheritedRevision)
            let replay = try await patch(inheritedRevision, change)
            #expect(replay["isError"] as? Bool == true)

            // An external writer can invalidate a valid token/revision pair on disk.
            let latest = try payload(await tool("get_module_settings", moduleArgs))
            token = try #require(latest["readToken"] as? String)
            var external = StudyOverrides()
            external.newCardLimit = 12
            try await store.saveStudyOverrides(moduleID: module.id, external)
            let conflict = try await patch(inheritedRevision, change)
            #expect(conflict["isError"] as? Bool == true)
            #expect(String(describing: conflict).contains("settings changed"))

            func custom(_ read: [String: Any], _ change: [String: Any]) async throws -> [String: Any] {
                try await tool("update_custom_study_settings", change.merging(
                    ["read_token": read["readToken"] ?? "", "expected_revision": read["revision"] ?? ""]) { old, _ in old })
            }
            let unread = try await custom([:], ["reset": true])
            #expect(unread["isError"] as? Bool == true)
            let customRead = try payload(await tool("get_custom_study_settings"))
            #expect(customRead["settingsGuide"] != nil)
            for change: [String: Any] in [[:], ["reset": false], ["reset": true, "patch": ["queueOrder": "mixed"]], ["patch": "mixed"]] {
                #expect(try await custom(customRead, change)["isError"] as? Bool == true)
            }
            let customEdit = try payload(await custom(customRead, ["patch": ["queueOrder": "mixed"]]))
            #expect((customEdit["customStudy"] as? [String: String]) == ["queueOrder": "mixed"])
            #expect(try await custom(customRead, ["reset": true])["isError"] as? Bool == true)
            let customLatest = try payload(await tool("get_custom_study_settings"))
            let customReset = try payload(await custom(customLatest, ["reset": true]))
            #expect((customReset["customStudy"] as? [String: Any])?.isEmpty == true)
        } else {
            #expect(optInSettings["readToken"] == nil)
            let legacyDenied = try await patch(revision, ["instructions": "Do not save on legacy storage."])
            #expect(legacyDenied["isError"] as? Bool == true)
            #expect(try await store.loadModule(moduleID: module.id).instructions == "SYNTHETIC MODULE INSTRUCTIONS")
        }

        settings.moduleIDs = []
        try settings.save(root: library)
        let lastRead = LibraryMCPActivity.history(root: library)
        for (name, args) in routes {
            let blocked = try await tool(name, args)
            #expect(blocked["isError"] as? Bool == true)
        }
        let revoked = try await tool("read_lecture", lectureArgs)
        #expect(revoked["isError"] as? Bool == true)
        settings.enabled = false
        try settings.save(root: library)
        let disabledAgain = try await tool("list_modules")
        #expect(disabledAgain["isError"] as? Bool == true)
        #expect(LibraryMCPActivity.history(root: library) == lastRead)
        #expect(!FileManager.default.fileExists(atPath: library.appendingPathComponent("index/sources.sqlite").path))
    }

    private func exerciseTopicMap(store: LibraryStore, module: Module, lesson: Lecture, topicID: UUID, themeID: UUID,
                                  call: (String, [String: Any]) async throws -> [String: Any]) async throws {
        let marker = "PRIVATE-NOTE-FIXTURE"
        let page = TopicMap.Page(lectureID: lesson.id, page: 1)
        let skill = TopicMap.Part(title: "Reconcile", sources: [page, .init(lectureID: UUID(), page: 1),
                                                              .init(lectureID: lesson.id, page: 999)])
        let hidden = TopicMap.Topic(title: marker, hidden: true)
        var topic = TopicMap.Topic(id: topicID, title: "Ledger", parts: [skill, .init(title: marker, sources: [], hidden: true)])
        topic.parts += (1...8).map { TopicMap.Part(title: "Skill \($0)", sources: []) }
        let exam = PracticeFile(name: marker, kind: .exam, questions: [.init(page: 1, text: marker, type: marker)],
                                pageCount: 1, digest: marker)
        var map = TopicMap()
        map.messages = [marker]
        map.readings[lesson.id] = .init(digest: try LibraryLayout.assetHash(store.sourceURL(moduleID: module.id, lectureID: lesson.id)), skills: [])
        map.contents.topics = [hidden, topic]
        map.contents.evidence = [1, 1, 2].map { .init(fileID: exam.id, question: $0, partID: skill.id) }
        let group = TopicMap.Group(id: themeID, name: "Accounts", topicIDs: [hidden.id, topicID])
        map.contents.themes = [group]
        func save(_ value: TopicMap) async throws {
            try await store.changeWorkspace(module.id) { workspace, _ in
                workspace.map = value
                workspace.files = [exam]
            }
        }
        func read(_ name: String, _ extra: [String: Any] = [:]) async throws -> [String: Any] {
            var args = extra
            args["module_id"] = module.id.uuidString
            let reply = try await call(name, args)
            return try #require(reply["structuredContent"] as? [String: Any])
        }
        try await save(map)
        // Established groups retain their visible members even below the
        // creation threshold. Test a genuinely flat map separately.
        let filtered = try await read("get_topic_theme", ["theme_id": themeID.uuidString])
        #expect(filtered["topic_count"] as? Int == 1)
        #expect((filtered["topics"] as? [[String: Any]])?.first?["topic_id"] as? String == topicID.uuidString)
        map.contents.themes = nil
        try await save(map)
        let flat = try await read("get_topic_map")
        #expect(flat["has_themes"] as? Bool == false)
        #expect(flat["topic_count"] as? Int == 1)
        #expect((flat["topics"] as? [[String: Any]])?.first?["topic_id"] as? String == topicID.uuidString)
        let denied = try await call("get_topic", ["module_id": module.id.uuidString, "topic_id": hidden.id.uuidString])
        #expect(denied["isError"] as? Bool == true)
        let noTheme = try await call("get_topic_theme", ["module_id": module.id.uuidString, "theme_id": themeID.uuidString])
        #expect(noTheme["isError"] as? Bool == true)
        map.contents.themes = nil
        map.contents.topics += (1...32).map { TopicMap.Topic(title: String(repeating: "A", count: 1000) + String($0)) }
        try await save(map)
        let legacy = try await read("get_topic_map")
        #expect(legacy["has_themes"] as? Bool == false)
        #expect(legacy["next_offset"] as? Int == 31)
        #expect(try JSONSerialization.data(withJSONObject: legacy).count < 16_000)
        map.contents.themes = [.init(id: themeID, name: group.name, topicIDs: map.topics.map(\.id))]
        try await save(map)
        let outline = try await read("get_topic_map")
        #expect((outline["themes"] as? [[String: Any]])?.first?["theme_id"] as? String == themeID.uuidString)
        #expect(outline["topics"] == nil)
        let theme = try await read("get_topic_theme", ["theme_id": themeID.uuidString])
        #expect(theme["next_offset"] as? Int == 31)
        #expect(theme["topic_count"] as? Int == 33)
        let last = try await read("get_topic_theme", ["theme_id": themeID.uuidString, "offset": 31])
        #expect((last["topics"] as? [[String: Any]])?.count == 3)
        #expect(last["next_offset"] == nil)
        for (name, key) in [("get_topic", "topic_id"), ("get_topic_theme", "theme_id")] {
            let foreign = try await call(name, ["module_id": module.id.uuidString, key: UUID().uuidString])
            #expect(foreign["isError"] as? Bool == true)
            let missing = try await call(name, ["module_id": module.id.uuidString])
            #expect(missing["isError"] as? Bool == true)
        }
        let detail = try await read("get_topic", ["topic_id": topicID.uuidString])
        #expect(detail["theme_id"] as? String == themeID.uuidString)
        #expect(detail["next_offset"] as? Int == 9)
        let finalSkills = try await read("get_topic", ["topic_id": topicID.uuidString, "offset": 9])
        #expect((finalSkills["skills"] as? [[String: Any]])?.count == 1)
        #expect(finalSkills["next_offset"] == nil)
        let first = try #require((detail["skills"] as? [[String: Any]])?.first)
        #expect(first["exam_question_count"] as? Int == 1)
        let citations = try #require(first["citations"] as? [[String: Any]])
        #expect(citations.count == 1)
        #expect(citations.first?["lecture_id"] as? String == lesson.id.uuidString)
        #expect(citations.first?["page"] as? Int == 1)
        #expect(first["citations_incomplete"] as? Bool == true)
        map.readings[lesson.id] = .init(digest: "stale", skills: [])
        try await save(map)
        let stale = try await read("get_topic", ["topic_id": topicID.uuidString])
        let staleSkill = try #require((stale["skills"] as? [[String: Any]])?.first)
        #expect((staleSkill["citations"] as? [[String: Any]])?.isEmpty == true)
    }

    @Test func readsSurviveHelperExitWithOnlyKnownClientNamesAttributed() throws {
        guard let executable = ProcessInfo.processInfo.environment["LECTERN_MCP_EXECUTABLE"] else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-mcp-history-\(UUID())")
        let library = root.appendingPathComponent("Library")
        let libraryAlias = root.appendingPathComponent("Library Alias")
        let commandAlias = root.appendingPathComponent("Lectern Tool")
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = LibraryMCPSettings()
        settings.enabled = true
        try settings.save(root: library)
        try FileManager.default.createSymbolicLink(at: libraryAlias, withDestinationURL: library)
        try FileManager.default.createSymbolicLink(at: commandAlias, withDestinationURL: URL(fileURLWithPath: executable))

        for name in ["claude-ai", "proxy-for-codex"] {
            let child = Process()
            let input = Pipe(), output = Pipe()
            child.executableURL = commandAlias
            child.arguments = ["mcp-library", "--root", libraryAlias.path]
            child.standardInput = input
            child.standardOutput = output
            try child.run()
            let requests: [[String: Any]] = [
                ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                 "params": ["clientInfo": ["name": name, "version": "fixture"]]],
                ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "list_modules"]]
            ]
            for request in requests {
                try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: request) + Data([10]))
            }
            try input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            #expect(child.terminationStatus == 0)
            let responses = try data.split(separator: 10).map {
                try #require(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
            }
            #expect(responses.count == 2)
            let result = try #require(responses.last?["result"] as? [String: Any])
            #expect(result["structuredContent"] != nil)
        }

        let history = LibraryMCPActivity.history(root: library)
        #expect(history.lastReads[.claudeDesktop] != nil)
        #expect(history.lastReads.count == 1)
        #expect(history.lastUnattributedRead != nil)
        #expect(LibraryMCPActivity.history(root: libraryAlias) == history)
    }
}
