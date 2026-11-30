import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import LecternCore

@Suite(.serialized)
struct SourceMCPProcessTests {
    @Test func stdioServerInitializesListsSearchesReadsAndSharesItsReceipt() async throws {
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
        let jobDirectory = root.appendingPathComponent("job", isDirectory: true)
        try FileManager.default.createDirectory(at: jobDirectory, withIntermediateDirectories: true)
        let source = ChatSourceLecture(id: lecture.id, moduleID: module.id, moduleName: module.name,
            name: lecture.name, number: 1, slideCount: 1, approvedCardCount: 0)
        _ = try SourceSearchService.freeze(index: index, jobDirectory: jobDirectory, lectures: [source])

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["mcp-sources", "--job", jobDirectory.path]
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        stdin.fileHandleForWriting.write(try requests(query: "Unique ledger recognition phrase"))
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
        #expect(responses.count == 4)
        let initialize = try result(for: 1, in: responses)
        #expect((initialize["serverInfo"] as? [String: Any])?["name"] as? String == "lectern")
        let tools = try result(for: 2, in: responses)["tools"] as? [[String: Any]]
        #expect(Set((tools ?? []).compactMap { $0["name"] as? String }) == ["search_sources", "read_source"])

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

        let receipt = try SourceSearchService(jobDirectory: jobDirectory).receipt()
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

private func requests(query: String) throws -> Data {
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
