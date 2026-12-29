import AppKit
import Foundation
import CoreGraphics
import CoreText
import PDFKit
import Testing
@testable import LecternCore

@Suite struct CodexProviderTests {
    @Test func questionToolEndsAnEphemeralThreadWithoutSources() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "question")
        var request = try makeRequest(root: root, kind: .chat)
        let cards = Data("[]".utf8)
        try cards.write(to: request.workingDirectory.appendingPathComponent("cards.json"))
        request.chatSnapshot = ChatSnapshot(slides: [], cards: [], initialRefs: [])
        request.chatSnapshot?.assetHashes = ["cards.json": PromptBuilder.hash(cards)]
        let result = try await makeProvider(executable: executable, root: root).execute(request, onEvent: { _ in })
        #expect(result.question?.options.map(\.label) == ["One", "Two"])
    }

    // Feed the same pipe callback synchronously before starting the consumer.
    private func unstartedConnection() -> CodexRPCConnection {
        let root = FileManager.default.temporaryDirectory
        return CodexRPCConnection(executable: root, directory: root, timeout: 5, trace: nil, codexHome: root)
    }

    @Test func burstPreservesOrderAndCompletion() async throws {
        let connection = unstartedConnection()
        let messages = (0..<1_024).map { #"{"id":\#($0)}"# } +
            [#"{"method":"turn/completed","params":{"turn":{"status":"completed"}}}"#]
        connection.receive(Data((messages.joined(separator: "\n") + "\n").utf8))
        let queued = connection.queueMetrics
        #expect(queued.pending == 1_025)
        #expect(queued.peakPendingAtEnqueue == 1_025)
        await connection.shutdown()
        for id in 0..<1_024 {
            let message = try await connection.next()
            #expect(message?["id"] as? Int == id)
        }
        let completion = try await connection.next()
        #expect(completion?["method"] as? String == "turn/completed")
        let params = completion?["params"] as? [String: Any]
        #expect((params?["turn"] as? [String: Any])?["status"] as? String == "completed")
        let end = try await connection.next()
        #expect(end == nil)
        let metrics = connection.queueMetrics
        #expect(metrics.pending == 0)
        #expect(metrics.processed == 1_025)
        #expect(metrics.dropped == 0)
        #expect(metrics.traceWrite.count == 0)
        for timing in [metrics.compact, metrics.queueWait, metrics.decode] {
            #expect(timing.count == metrics.processed)
            #expect(timing.total >= timing.peak)
        }
    }

    @Test func pendingOverflowFailsAfterBufferedMessages() async throws {
        let connection = unstartedConnection()
        connection.receive(Data(String(repeating: "{}\n", count: 2_050).utf8))
        let metrics = connection.queueMetrics
        #expect(metrics.peakPendingAtEnqueue == 2_048)
        #expect(metrics.pending == 2_048)
        #expect(metrics.dropped == 1)
        #expect(metrics.compact.count == 2_049)
        await connection.shutdown()
        do {
            while try await connection.next() != nil {}
            Issue.record("Expected pending message limit")
        } catch AIError.limit(let reason) {
            #expect(reason.contains("pending message limit"))
        }
        #expect(connection.queueMetrics.processed == 2_048)
    }

    @Test func cumulativeRetainedByteLimitStillApplies() async throws {
        let connection = unstartedConnection()
        let line = Data(repeating: 32, count: 16 * 1_024 * 1_024 - 2) + Data("{}\n".utf8)
        for _ in 0..<4 { connection.receive(line) }
        connection.receive(Data("{}\n".utf8))
        #expect(connection.queueMetrics.pending == 4)
        await connection.shutdown()
        do {
            while try await connection.next() != nil {}
            Issue.record("Expected retained byte limit")
        } catch AIError.limit(let reason) {
            #expect(reason.contains("64 MiB"))
        }
    }

    @Test func moduleOverviewCodexRoundTrip() async throws {
        let f = try await ModuleAskFixture()
        defer { f.clean() }
        let executable = try fixture(in: f.root, mode: "moduleAsk")
        let provider = makeProvider(executable: executable, root: f.root)
        let runner = JobRunner(store: f.store, providers: [provider])
        let (events, sink) = AsyncStream<TopicMapAskStep>.makeStream()
        let result = try await runner.askMap("Rename my first lecture to Cash", in: f.module.id,
            backend: .codexCLI, model: "gpt-fixture", revision: 0, topicID: nil, overviewSources: .init()) { sink.yield($0) }
        sink.finish()
        var steps = [TopicMapAskStep]()
        for await step in events { steps.append(step) }
        let module = try await f.store.loadModule(moduleID: f.module.id)
        let overview = TopicMapAskStep.module(.overview(imported: 1, planned: module.plannedLectureCount))
        // A list_themes call without a map and a change proposal should both be silent.
        #expect(steps == [overview, .module(.reading(lectures: [1], slides: false, cards: true)), overview, .module(.writing)])
        guard case .module(let proposal) = result else { Issue.record("Missing proposal"); return }
        #expect(proposal.lectureID == f.lecture.id)
        #expect(try await f.store.loadLecture(moduleID: f.module.id, lectureID: f.lecture.id).name == "Ledger")
        _ = try await f.store.applyModuleProposal(proposal)
        #expect(try await f.store.loadLecture(moduleID: f.module.id, lectureID: f.lecture.id).name == "Cash")
        let record = try String(contentsOf: f.root.appendingPathComponent("moduleAsk/requests.jsonl"), encoding: .utf8)
        #expect(record.contains("propose_lecture_order"))
        #expect(record.contains("read_lecture") && record.contains("list_themes") && record.contains("propose_module_change"))
        #expect(!record.contains("LinkedEvidence") && !record.contains("NotApproved"))
    }

    @Test func mapLookupRoundTrip() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "mapLookup")
        let provider = makeProvider(executable: executable, root: root)
        var request = try makeRequest(root: root)
        var map = TopicMap()
        map.contents.topics = [.init(title: "Revenue", parts: [.init(title: "Price", sources: []), .init(title: "Archived", sources: [], hidden: true)])]
        request.mapLookup = MapLookup(map, module: UUID())
        _ = try await provider.execute(request, onEvent: { _ in })
        let record = try String(contentsOf: executable.deletingLastPathComponent().appendingPathComponent("requests.jsonl"), encoding: .utf8)
        #expect(record.contains("Archived") && record.contains("propose_unhide"))
        #expect(record.contains("Price") && record.contains("list_topics") && !record.contains("read_slides"))
    }

    @Test func structuredGenerateRecordsJSONRPCDiagnostics() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "success")
        let job = try jobDirectory(in: root)
        let pdfURL = root.appendingPathComponent("one-page.pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 240, height: 180)
        let pdfContext = try #require(CGContext(pdfURL as CFURL, mediaBox: &mediaBox, nil))
        pdfContext.beginPDFPage(nil)
        pdfContext.setFillColor(CGColor(gray: 0.5, alpha: 1))
        pdfContext.fill(CGRect(x: 10, y: 10, width: 80, height: 60))
        pdfContext.endPDFPage()
        pdfContext.closePDF()
        let provider = CodexCLIProvider(executableURL: executable,
            settings: AISettings(codexModel: "gpt-fixture"), timeout: 5, codexHomeURL: root.appendingPathComponent("codex-home"))
        var request = AIRequest(jobID: UUID(), kind: .generate, model: "gpt-fixture",
            prompt: "Generate one card.", pdf: try Data(contentsOf: pdfURL), workingDirectory: job)

        let page = try #require(PDFDocument(url: pdfURL)?.page(at: 0))
        let tiff = try #require(page.thumbnail(of: CGSize(width: 80, height: 60), for: .cropBox).tiffRepresentation)
        let bytes = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        let image = GenerationImageAsset(id: UUID(), name: "Synthetic diagram.png", mediaType: "image/png",
                                         byteCount: bytes.count, sha256: PromptBuilder.hash(bytes))
        try bytes.write(to: image.url(in: job))
        request.generationImages = [image]

        let response = try await provider.execute(request, onEvent: { _ in })
        let output = try JSONDecoder().decode(GeneratedCards.self, from: Data(response.content.utf8))
        #expect(output.cards.first?.front == "Fixture question")
        #expect(response.usage.inputTokens == 12)
        let logs = try traceDirectory(in: job)
        let exitData = try Data(contentsOf: logs.appendingPathComponent("codex-exit.json"))
        let exit = try #require(JSONSerialization.jsonObject(with: exitData) as? [String: Any])
        let queue = try #require(exit["queue"] as? [String: Any])
        let processed = try #require(queue["processed"] as? Int)
        #expect(processed > 0)
        #expect(queue["dropped"] as? Int == 0)
        for stage in ["jsonDecode", "receivedTrace", "offerToDequeue", "turnHandling"] {
            let timing = try #require(queue[stage] as? [String: Int])
            let count = try #require(timing["count"])
            #expect(count > 0)
            if stage != "turnHandling" { #expect(count == processed) }
            let total = try #require(timing["totalNs"])
            let peak = try #require(timing["peakNs"])
            #expect(total >= peak)
        }
        let invocation = try Data(contentsOf: logs.appendingPathComponent("codex-invocation.json"))
        let launch = try #require(JSONSerialization.jsonObject(with: invocation) as? [String: Any])
        #expect((launch["arguments"] as? [String])?.contains(#"web_search="disabled""#) == true)
        let sent = try String(contentsOf: logs.appendingPathComponent("codex-rpc-sent.jsonl"), encoding: .utf8)
        let received = try String(contentsOf: logs.appendingPathComponent("codex-rpc-received.jsonl"), encoding: .utf8)
        #expect(sent.contains("thread/start"))
        #expect(sent.contains("outputSchema"))
        #expect(sent.contains("[image data omitted;"))
        #expect(!sent.contains("data:image/png;base64,"))
        #expect(received.contains("turn/completed"))
        let requestLog = try String(contentsOf: root.appendingPathComponent("success/requests.jsonl"), encoding: .utf8)
        #expect(requestLog.contains(root.appendingPathComponent("codex-home").path))
        #expect(requestLog.contains("gpt-fixture"))
        #expect(requestLog.contains("Snapshot PDF page 1."))
        #expect(requestLog.contains(image.label))
        #expect(requestLog.contains("data:image/png;base64," + bytes.base64EncodedString()))
    }

    @Test(arguments: [
        ("success", "Signed in with ChatGPT (plus)."),
        ("signedOut", "Not signed in. Choose Sign in with ChatGPT to continue.")
    ])
    func settingsShowsAccountStateWithoutStartingAModel(mode: String, expected: String) async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: mode)
        let home = root.appendingPathComponent("isolated-home")
        #expect(try await CodexCLIProvider.accountStatus(executableURL: executable, codexHomeURL: home) == expected)
        let requests = try String(contentsOf: root.appendingPathComponent("\(mode)/requests.jsonl"), encoding: .utf8)
        #expect(requests.contains(home.path))
        #expect(requests.contains("account/read"))
        #expect(!requests.contains("thread/start"))
    }

    @Test func settingsOpensManagedLoginAndVerifiesAccountAfterCompletion() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "settingsLogin")
        try await CodexCLIProvider.signIn(executableURL: executable, codexHomeURL: root.appendingPathComponent("isolated-home")) { url in
            #expect(url.absoluteString == "https://auth.openai.com/fixture")
        }
        let requests = try String(contentsOf: root.appendingPathComponent("settingsLogin/requests.jsonl"), encoding: .utf8)
        let login = try #require(requests.range(of: "account/login/start"))
        let account = try #require(requests.range(of: "account/read"))
        #expect(login.lowerBound < account.lowerBound)
    }

    @Test func rejectsAPIKeyAccountWithoutFallingBack() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "apiKey")
        let provider = makeProvider(executable: executable, root: root)
        do {
            _ = try await provider.execute(makeRequest(root: root), onEvent: { _ in })
            Issue.record("Expected a ChatGPT account requirement.")
        } catch let error as AIError {
            guard case .configuration(let message) = error else { Issue.record("Wrong Codex account error: \(error)"); return }
            #expect(message.contains("API-key accounts are not used"))
        }
    }

    @Test func largeInputAndToolEchoesDoNotConsumeResponseLimits() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "largeEchoes")
        let request = try makeRequest(root: root)
        let response = try await CodexCLIProvider(executableURL: executable, timeout: 30,
            codexHomeURL: root.appendingPathComponent("home")).execute(request, onEvent: { _ in })
        #expect(try JSONDecoder().decode(GeneratedCards.self, from: Data(response.content.utf8)).cards.first?.front == "Fixture question")
        let logs = try traceDirectory(in: request.workingDirectory)
        let exit = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: logs.appendingPathComponent("codex-exit.json"))) as? [String: Any])
        #expect((exit["receivedBytes"] as? Int ?? 0) > 64 * 1_024 * 1_024)
        #expect((exit["retainedBytes"] as? Int ?? Int.max) < 10_000)
        let received = try Data(contentsOf: logs.appendingPathComponent("codex-rpc-received.jsonl"))
        #expect(received.count < 10_000)
        #expect(!String(decoding: received, as: UTF8.self).contains("data:image/png;base64,"))
    }

    @Test(arguments: ["oversizedAnswer", "oversizedRequest", "oversizedEOF"])
    func largeAnswersAndServerRequestsStillFail(mode: String) async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: mode)
        do {
            _ = try await CodexCLIProvider(executableURL: executable, timeout: 30,
                codexHomeURL: root.appendingPathComponent("home")).execute(makeRequest(root: root), onEvent: { _ in })
            Issue.record("Expected the semantic message limit to remain enforced.")
        } catch let error as AIError {
            guard case .limit(let message) = error else { throw error }
            #expect(message.contains("response message exceeded 16 MiB"))
        }
    }

    @Test func turnQuotaFailureRemainsLimitWhenProcessExitsSuccessfully() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "quota")
        do {
            _ = try await makeProvider(executable: executable, root: root).execute(makeRequest(root: root), onEvent: { _ in })
            Issue.record("Expected Codex quota failure.")
        } catch let error as AIError {
            guard case .limit(let message) = error else { Issue.record("Wrong Codex quota error: \(error)"); return }
            #expect(message.lowercased().contains("quota limit"))
        }
    }

    @Test func successfulProcessExitWithoutTurnCompletionFails() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "missingCompletion")
        do {
            _ = try await makeProvider(executable: executable, root: root).execute(makeRequest(root: root), onEvent: { _ in })
            Issue.record("Expected missing turn completion to fail.")
        } catch let error as AIError {
            guard case .transport(let message) = error else { Issue.record("Wrong incomplete-turn error: \(error)"); return }
            #expect(message.contains("Codex disconnected"))
        }
    }

    @Test func commentaryDeltasNeverReachChatPreviewOrFinalAnswer() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "commentary")
        let request = try makeRequest(root: root, kind: .chat)
        let events = AIEventRecorder()

        let response = try await makeProvider(executable: executable, root: root).execute(request) { events.append($0) }
        let reply = try JSONDecoder().decode(ChatReply.self, from: Data(response.content.utf8))
        #expect(reply.message == "The public answer.")
        #expect(!events.text.contains("private planning"))
        #expect(events.text.contains("The public answer."))
    }

    @Test func webItemsReportTheirObservedActionsOnlyWhenWebIsEnabled() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "webActivity")
        let provider = makeProvider(executable: executable, root: root)

        for kind: JobKind in [.chat, .generate] {
            let request = try makeRequest(root: root, kind: kind)
            let events = AIEventRecorder()
            _ = try await provider.execute(request) { events.append($0) }
            let web = events.activity.filter {
                switch $0 {
                case .accessingWeb, .searchingWeb, .searchedWeb, .readingWebPage, .readWebPage: true
                default: false
                }
            }
            let source = try #require(ChatWebSource("https://example.com/capital"))
            #expect(web == (kind == .chat ? [.searchingWeb(query: "sample"), .searchedWeb,
                                             .accessingWeb, .readWebPage(source)] : []))
        }
    }

    @Test func timeoutAndCancellationStopTheChildProcess() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "hang")
        let timeoutRequest = try makeRequest(root: root)
        do {
            _ = try await CodexCLIProvider(executableURL: executable, timeout: 0.15,
                codexHomeURL: root.appendingPathComponent("timeout-home")).execute(timeoutRequest, onEvent: { _ in })
            Issue.record("Expected Codex timeout.")
        } catch let error as AIError {
            guard case .limit(let message) = error else { Issue.record("Wrong Codex timeout error: \(error)"); return }
            #expect(message.contains("time limit"))
        }
        #expect(try codexProcessExited(in: traceDirectory(in: timeoutRequest.workingDirectory)))

        let cancellationExecutable = try fixture(in: root, mode: "cancel")
        let provider = CodexCLIProvider(executableURL: cancellationExecutable, timeout: 20,
            codexHomeURL: root.appendingPathComponent("cancel-home"))
        let cancellationRequest = try makeRequest(root: root)
        let task = Task { try await provider.execute(cancellationRequest, onEvent: { _ in }) }
        let received = root.appendingPathComponent("cancel/requests.jsonl")
        var reachedTurnStart = false
        for _ in 0..<200 {
            if let text = try? String(contentsOf: received, encoding: .utf8), text.contains("turn/start") {
                reachedTurnStart = true
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(reachedTurnStart)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try codexProcessExited(in: traceDirectory(in: cancellationRequest.workingDirectory)))
    }

    @Test func chatToolRoundTripUsesVerifiedFrozenSlideAndAttachmentBytes() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "toolRoundTrip")
        let job = try jobDirectory(in: root)
        let slides = job.appendingPathComponent("slides")
        let attachments = job.appendingPathComponent("attachments")
        try FileManager.default.createDirectory(at: slides, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+j2ioAAAAASUVORK5CYII="))
        let slidePNG = slides.appendingPathComponent("001.png")
        let slideText = slides.appendingPathComponent("001.txt")
        let cardsJSON = job.appendingPathComponent("cards.json")
        let attachmentID = UUID()
        let attachment = ChatAttachment(id: attachmentID, filename: "diagram.png", mediaType: "image/png",
            byteCount: png.count, sha256: PromptBuilder.hash(png))
        let attachmentURL = attachments.appendingPathComponent("\(attachmentID.uuidString).png")
        try png.write(to: slidePNG); try Data("frozen slide sentinel".utf8).write(to: slideText)
        try Data("[]".utf8).write(to: cardsJSON); try png.write(to: attachmentURL)
        var snapshot = ChatSnapshot(slides: [ChatSlide(page: 1, text: "frozen slide sentinel", note: "fixture note", imagePath: "slides/001.png")],
            cards: [], initialRefs: [.slide(1)])
        snapshot.images = [ChatSnapshotImage(attachment: attachment, messageID: UUID(), isCurrent: true)]
        snapshot.assetHashes = [
            "attachments/\(attachmentID.uuidString).png": PromptBuilder.hash(png),
            "cards.json": PromptBuilder.hash(try Data(contentsOf: cardsJSON)),
            "slides/001.png": PromptBuilder.hash(png),
            "slides/001.txt": PromptBuilder.hash(try Data(contentsOf: slideText))
        ]
        var request = AIRequest(jobID: UUID(), kind: .chat, model: "gpt-fixture", prompt: "Fixture prompt.", pdf: nil, workingDirectory: job)
        request.chatSnapshot = snapshot
        request.systemPrompt = "Only answer from frozen context."

        let response = try await makeProvider(executable: executable, root: root).execute(request, onEvent: { _ in })
        let reply = try JSONDecoder().decode(ChatReply.self, from: Data(response.content.utf8))
        #expect(reply.message == "Read the frozen material.")
        #expect(response.searchedLecture)
        #expect(response.read.contains(.slide(1)))
        let requestLog = try String(contentsOf: root.appendingPathComponent("toolRoundTrip/requests.jsonl"), encoding: .utf8)
        #expect(requestLog.contains("frozen slide sentinel"))
        #expect(requestLog.contains("inputImage"))
        #expect(requestLog.contains(attachmentID.uuidString))
        #expect(requestLog.contains(png.base64EncodedString()))
        #expect(requestLog.contains("Only answer from frozen context."))
        #expect(requestLog.contains("using Markdown links"))
        #expect(requestLog.contains("built-in web search"))
        #expect(requestLog.contains(#""networkAccess":false"#))
        let logs = try traceDirectory(in: job)
        let invocation = try Data(contentsOf: logs.appendingPathComponent("codex-invocation.json"))
        let launch = try #require(JSONSerialization.jsonObject(with: invocation) as? [String: Any])
        #expect((launch["arguments"] as? [String])?.contains(#"web_search="live""#) == true)
    }

    @Test(arguments: ["largeDeck", "retryCardLookup"])
    func bulkCardLookupReturnsEveryRevisionAndCanRecover(mode: String) async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: mode)
        var request = try makeRequest(root: root, kind: .chat)
        let cards = (1...129).map { Card(front: "Term \($0)", back: "Definition \($0)") }
        var snapshot = ChatSnapshot(slides: [], cards: cards, initialRefs: [.allCards])
        snapshot.cardContextVersion = 1
        var hashes: [String: String] = [:]
        try FileManager.default.createDirectory(at: request.workingDirectory.appendingPathComponent("cards"), withIntermediateDirectories: true)
        func write<T: Encodable>(_ value: T, path: String) throws {
            let data = try JSONEncoder().encode(value)
            try data.write(to: request.workingDirectory.appendingPathComponent(path))
            hashes[path] = PromptBuilder.hash(data)
        }
        try write(ChatCardContent.deck(cards), path: "cards.json")
        for index in cards.indices {
            try write(ChatCardContent(cards[index], number: index + 1, includeEditIDs: true), path: snapshot.cardPath(at: index))
        }
        snapshot.assetHashes = hashes
        request.chatSnapshot = snapshot

        let response = try await makeProvider(executable: executable, root: root).execute(request, onEvent: { _ in })
        let reply = try JSONDecoder().decode(ChatReply.self, from: Data(response.content.utf8))
        #expect(reply.edits.count == cards.count)
        #expect(response.read == [.allCards] + cards.map { .card($0.id) })
        for (edit, card) in zip(reply.edits, cards) {
            #expect(edit.cardID == card.id)
            #expect(edit.baseRevisionID == card.currentRevisionID)
            #expect(edit.front == card.back)
            #expect(edit.back == card.front)
        }
        let log = try String(contentsOf: root.appendingPathComponent("\(mode)/requests.jsonl"), encoding: .utf8)
        #expect(log.contains("\"success\":true"))
        if mode == "retryCardLookup" {
            #expect(log.components(separatedBy: "\"success\":false").count == 4)
            #expect(log.contains("Unknown card C999"))
        }
    }

    @Test func codexDispatchesOnDemandSolveCaseLookupFromFrozenManifest() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "solveCaseLookup")
        var request = try makeRequest(root: root, kind: .chat)
        let content = SolveCaseContent(prompt: "Frozen case question", fields: [
            SolveField(prompt: "Value", input: SolveInput(kind: .number, answers: ["42"]))
        ], explanation: "Frozen explanation")
        var card = Card(front: content.prompt, back: content.explanation)
        try card.setSolveDraft(SolveDraft(skill: "Calculate", reason: "Apply the rule", variation: "Change inputs", sample: content))
        var variant = content
        variant.prompt = "Frozen second case"
        card.solve?.cases.append(SolveCase(content: variant))
        var snapshot = ChatSnapshot(slides: [], cards: [card], initialRefs: [])
        snapshot.cardContextVersion = 1
        snapshot.solveCaseContextVersion = 1
        try FileManager.default.createDirectory(at: request.workingDirectory.appendingPathComponent("cards"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: request.workingDirectory.appendingPathComponent("cases"), withIntermediateDirectories: true)
        var hashes: [String: String] = [:]
        func write<T: Encodable>(_ value: T, path: String) throws {
            let bytes = try ChatContextJSON.encode(value).data(using: .utf8)!
            try bytes.write(to: request.workingDirectory.appendingPathComponent(path))
            hashes[path] = PromptBuilder.hash(bytes)
        }
        try write(ChatCardContent.deck([card]), path: "cards.json")
        try write(ChatCardContent(card, number: 1, includeEditIDs: true), path: snapshot.cardPath(at: 0))
        try write(ChatSolveCaseLookup(card: card, number: 1), path: snapshot.solveCasePath(at: 0))
        snapshot.assetHashes = hashes
        request.chatSnapshot = snapshot

        let result = try await makeProvider(executable: executable, root: root).execute(request, onEvent: { _ in })
        #expect(try JSONDecoder().decode(ChatReply.self, from: Data(result.content.utf8)).message == "Read the frozen solve cases.")
        #expect(result.read == [.card(card.id)])
        #expect(result.searchedLecture)
        let log = try String(contentsOf: root.appendingPathComponent("solveCaseLookup/requests.jsonl"), encoding: .utf8)
        #expect(!log.contains("get_solve_cases"))
        #expect(log.contains("Frozen second case"))
        #expect(log.contains(ChatSolveCaseEdit.contentHash(variant)))
        #expect(log.contains("\\\"editable\\\":true"))
    }

    @Test(arguments: [false, true]) func codexSourceReadDispatchPreservesNativeImageBlocks(generate: Bool) async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try fixture(in: root, mode: "sourceRead")
        var request = try makeRequest(root: root, kind: generate ? .generate : .chat)
        let store = LibraryStore(rootURL: root.appendingPathComponent("library", isDirectory: true))
        let module = try await store.createModule(name: "Financial Accounting")
        let pdfURL = root.appendingPathComponent("source.pdf")
        try makeSourcePDF(at: pdfURL, text: "Unique ledger recognition phrase for the source-read fixture.")
        let lecture = try await store.importPDF(from: pdfURL, moduleID: module.id)
        let storedPDF = try #require(PDFDocument(url: store.sourceURL(moduleID: module.id, lectureID: lecture.id)))
        let pageText = try #require(storedPDF.page(at: 0)?.string)
        let source = ChatSourceLecture(id: lecture.id, moduleID: module.id, moduleName: module.name,
            name: lecture.name, number: 1, slideCount: lecture.pageCount, approvedCardCount: 0)
        var snapshot = ChatSnapshot(slides: [], cards: [], initialRefs: [])
        snapshot.sourceLectures = [source]
        let cardsData = try JSONEncoder().encode(ChatCardContent.deck([]))
        try cardsData.write(to: request.workingDirectory.appendingPathComponent("cards.json"))
        snapshot.assetHashes = ["cards.json": PromptBuilder.hash(cardsData)]
        request.chatSnapshot = snapshot
        let index = SourceSearchIndex(rootURL: store.rootURL)
        _ = try index.replaceLecture(moduleName: module.name, lectureNumber: 1, lecture: lecture, slideTexts: [1: pageText])
        _ = try SourceSearchService.freeze(index: index, jobDirectory: request.workingDirectory, lectures: [source])
        if generate {
            request.chatSnapshot = nil
            request.sourceScopeHash = try SourceSearchService(jobDirectory: request.workingDirectory).scopeHash()
        }

        let response = try await makeProvider(executable: executable, root: root).execute(request, onEvent: { _ in })
        if generate {
            let output = try JSONDecoder().decode(GeneratedCards.self, from: Data(response.content.utf8))
            #expect(output.cards.first?.sourceSlides == [1])
        } else {
            let reply = try JSONDecoder().decode(ChatReply.self, from: Data(response.content.utf8))
            #expect(reply.message == "Read [L1 S1] from the selected source.")
        }
        #expect(response.searchedLecture)
        let log = try String(contentsOf: root.appendingPathComponent("sourceRead/requests.jsonl"), encoding: .utf8)
        #expect(log.contains("search_sources"))
        #expect(log.contains("read_source"))
        #expect(log.contains("read_lecture"))
        #expect(log.contains("inputText"))
        #expect(log.contains("inputImage"))
        let receipt = try SourceSearchService(jobDirectory: request.workingDirectory).receipt()
        #expect(receipt.searchCount == 1)
        #expect(receipt.readCount == 1)
        #expect(receipt.references["L1 S1"]?.lectureID == lecture.id)
    }
}

private func makeProvider(executable: URL, root: URL) -> CodexCLIProvider {
    CodexCLIProvider(executableURL: executable, settings: AISettings(codexModel: "gpt-fixture"), timeout: 5,
        codexHomeURL: root.appendingPathComponent("\(executable.deletingLastPathComponent().lastPathComponent)-home"))
}

private func makeRequest(root: URL, kind: JobKind = .generate) throws -> AIRequest {
    let job = try jobDirectory(in: root)
    return AIRequest(jobID: UUID(), kind: kind, model: "gpt-fixture", prompt: "Fixture prompt.",
        pdf: nil, workingDirectory: job)
}

private func jobDirectory(in root: URL) throws -> URL {
    let job = root.appendingPathComponent("job-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
    return job
}

private func temporaryRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-codex-provider-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func traceDirectory(in job: URL) throws -> URL {
    let root = job.appendingPathComponent("ai-logs")
    return try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
}

private func codexProcessExited(in logs: URL) throws -> Bool {
    let data = try Data(contentsOf: logs.appendingPathComponent("codex-exit.json"))
    return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["exited"] as? Bool == true
}

private final class AIEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var textValue = ""
    private var activityValue: [JobActivity] = []
    var text: String { lock.withLock { textValue } }
    var activity: [JobActivity] { lock.withLock { activityValue } }
    func append(_ event: AIEvent) {
        lock.withLock {
            switch event {
            case .text(let value): textValue += value
            case .activity(let step): activityValue.append(step)
            default: break
            }
        }
    }
}

private func fixture(in root: URL, mode: String) throws -> URL {
    let directory = root.appendingPathComponent(mode, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let executable = directory.appendingPathComponent("codex-fixture")
    let source = #"""
    #!/usr/bin/env python3
    import json, os, sys, time
    mode = "MODE_PLACEHOLDER"
    record = os.path.join(os.path.dirname(sys.argv[0]), "requests.jsonl")
    with open(record, "a", encoding="utf-8") as output:
        output.write("CODEX_HOME=" + os.environ.get("CODEX_HOME", "") + "\n")
    def send(value):
        sys.stdout.write(json.dumps(value, separators=(",", ":")) + "\n")
        sys.stdout.flush()
    def read():
        line = sys.stdin.readline()
        if not line:
            return None
        value = json.loads(line)
        with open(record, "a", encoding="utf-8") as output:
            output.write(json.dumps(value, separators=(",", ":")) + "\n")
        return value
    while True:
        message = read()
        if message is None:
            break
        method = message.get("method")
        request_id = message.get("id")
        params = message.get("params", {})
        if method == "initialize":
            send({"id": request_id, "result": {}})
        elif method == "account/read":
            kind = "apiKey" if mode == "apiKey" else "chatgpt"
            account = None if mode == "signedOut" else {"type": kind, "planType": "plus"}
            send({"id": request_id, "result": {"account": account}})
        elif method == "account/login/start" and mode == "settingsLogin":
            send({"id": request_id, "result": {"loginId": "fixture", "authUrl": "https://auth.openai.com/fixture"}})
            send({"method": "account/login/completed", "params": {"loginId": "fixture", "success": True}})
        elif method == "thread/start":
            if mode == "question":
                names = [tool["name"] for tool in params["dynamicTools"]]
                assert "ask_question" in names and "search_sources" not in names
            send({"id": request_id, "result": {"thread": {"id": "thread-fixture"}, "model": params.get("model")}})
        elif method == "turn/start":
            send({"id": request_id, "result": {"turn": {"id": "turn-fixture"}}})
            if mode == "question":
                send({"id": 901, "method": "item/tool/call", "params": {"tool": "ask_question",
                     "arguments": {"question": "Which?", "options": [{"label": "One"}, {"label": "Two"}]}}})
                read()
                break
            if mode in ("largeEchoes", "oversizedAnswer", "oversizedRequest", "oversizedEOF"):
                image = "data:image/png;base64," + "A" * (17 * 1024 * 1024)
                user = {"id": "user-1", "type": "userMessage", "content": [{"type": "image", "url": image}]}
                if mode == "largeEchoes":
                    for lifecycle in ("item/started", "item/completed"):
                        send({"method": lifecycle, "params": {"threadId": "thread-fixture", "item": user}})
                    send({"method": "item/completed", "params": {"item": {"type": "dynamicToolCall", "contentItems": [{"type": "inputImage", "imageUrl": image}], "success": True}}})
                elif mode == "oversizedRequest":
                    # Requests must never be compacted, even with echo-like method names.
                    send({"id": 9002, "method": "item/completed", "params": {"item": user}})
                    break
                else:
                    oversized = {"method": "item/completed", "params": {"item": {"type": "agentMessage", "phase": "final_answer", "text": image}}}
                    if mode == "oversizedEOF":
                        sys.stdout.write(json.dumps(oversized, separators=(",", ":")))
                        sys.stdout.flush()
                    else:
                        send(oversized)
                    break
            if mode in ("hang", "cancel"):
                time.sleep(30)
                break
            if mode == "missingCompletion":
                break
            if mode == "mapLookup":
                args = {}
                for j, name in enumerate(["list_themes","list_topics","list_skills"]):
                    send({"id": 500+j, "method": "item/tool/call", "params": {
                        "threadId": "thread-fixture", "turnId": "turn-fixture", "tool": name, "arguments": args}})
                    row = json.loads(read()["result"]["contentItems"][0]["text"])["items"][0]
                    if j < 2: args = {"themeID" if j == 0 else "topicID": row["id"]}
                topic = args["topicID"]
                send({"id": 503, "method": "item/tool/call", "params": {
                    "threadId": "thread-fixture", "turnId": "turn-fixture", "tool": "list_skills",
                    "arguments": {"topicID": topic, "visibility": "hidden"}}})
                skill = json.loads(read()["result"]["contentItems"][0]["text"])["items"][0]
                send({"id": 504, "method": "item/tool/call", "params": {
                    "threadId": "thread-fixture", "turnId": "turn-fixture", "tool": "propose_unhide",
                    "arguments": {"topicID": topic, "kind": "skill", "skillID": skill["id"]}}})
                assert json.loads(read()["result"]["contentItems"][0]["text"])["action"] == "show"
            if mode == "toolRoundTrip":
                send({"id": 9001, "method": "item/tool/call", "params": {
                    "threadId": "thread-fixture", "turnId": "turn-fixture", "tool": "read_slides", "arguments": {"pages": [1]}}})
                tool_result = read()
                if tool_result is None or "contentItems" not in tool_result.get("result", {}):
                    sys.exit(9)
            if mode == "solveCaseLookup":
                send({"id": 9003, "method": "item/tool/call", "params": {
                    "threadId": "thread-fixture", "turnId": "turn-fixture", "tool": "get_solve_cases", "arguments": {"ids": ["C1"]}}})
                tool_result = read()
                if tool_result is None or tool_result.get("result", {}).get("success") is not True:
                    sys.exit(13)
                cases = json.loads(tool_result["result"]["contentItems"][0]["text"])
                if cases[0]["cases"][1]["content"]["prompt"] != "Frozen second case":
                    sys.exit(14)
            if mode == "sourceRead":
                send({"id": 7001, "method": "item/tool/call", "params": {
                    "threadId": "thread-fixture", "turnId": "turn-fixture", "tool": "search_sources",
                    "arguments": {"groups": [{"idea": "Ledger", "terms": ["ledger", "recognition"]}]}}})
                search_result = read()
                if search_result is None or search_result.get("result", {}).get("success") is not True:
                    sys.exit(15)
                hits = json.loads(search_result["result"]["contentItems"][0]["text"])
                if not hits:
                    sys.exit(16)
                ref = hits[0]["ref"]
                send({"id": 7002, "method": "item/tool/call", "params": {
                    "threadId": "thread-fixture", "turnId": "turn-fixture", "tool": "read_source",
                    "arguments": {"refs": [ref]}}})
                read_result = read()
                if read_result is None or read_result.get("result", {}).get("success") is not True:
                    sys.exit(17)
                content = read_result["result"].get("contentItems", [])
                if not any(item.get("type") == "inputText" for item in content):
                    sys.exit(18)
                if not any(item.get("type") == "inputImage" for item in content):
                    sys.exit(19)
                send({"id": 7003, "method": "item/tool/call", "params": {
                    "threadId": "thread-fixture", "turnId": "turn-fixture", "tool": "read_lecture",
                    "arguments": {"lectureID": hits[0]["lectureID"], "content": "both"}}})
                page = json.loads(read()["result"]["contentItems"][0]["text"])
                if page["items"][0]["ref"] != ref or page["hasMore"]:
                    sys.exit(20)
            if mode in ("largeDeck", "retryCardLookup"):
                if mode == "retryCardLookup":
                    for index, arguments in enumerate(({"ids": []}, {"ids": ["C999"]}, {"ids": True})):
                        send({"id": 8000 + index, "method": "item/tool/call", "params": {
                            "tool": "get_cards", "arguments": arguments}})
                        rejected = read()
                        if rejected is None or rejected.get("result", {}).get("success") is not False:
                            sys.exit(10)
                # Read the 129-card deck, then check duplicate displayed/UUID aliases.
                refs = ["C" + str(index) for index in range(1, 130)]
                send({"id": 9001, "method": "item/tool/call", "params": {
                    "tool": "get_cards", "arguments": {"ids": refs}}})
                tool_result = read()
                if tool_result is None or tool_result.get("result", {}).get("success") is not True:
                    sys.exit(11)
                cards = json.loads(tool_result["result"]["contentItems"][0]["text"])
                send({"id": 9002, "method": "item/tool/call", "params": {
                    "tool": "get_cards", "arguments": {"ids": ["C1", "C1", cards[0]["cardID"]]}}})
                duplicate_result = read()
                if len(json.loads(duplicate_result["result"]["contentItems"][0]["text"])) != 3:
                    sys.exit(12)
            text = "{\"cards\":[{\"front\":\"Fixture question\",\"back\":\"Fixture answer\",\"sourceSlides\":[1],\"flag\":null}],\"skipped\":[]}"
            if mode in ("largeDeck", "retryCardLookup"):
                text = json.dumps({"message": "Flipped the cards.", "quiz": [], "edits": [
                    {"cardID": card["cardID"], "baseRevisionID": card["baseRevisionID"],
                     "front": card["back"], "back": card["front"]} for card in cards]})
            if mode == "toolRoundTrip":
                text = "{\"message\":\"Read the frozen material.\",\"edits\":[],\"quiz\":[]}"
            if mode == "solveCaseLookup":
                text = "{\"message\":\"Read the frozen solve cases.\",\"edits\":[],\"quiz\":[]}"
            if mode == "moduleAsk":
                def call(i, name, args):
                    send({"id": i, "method":"item/tool/call", "params": {
                        "threadId":"thread-fixture", "turnId":"turn-fixture", "tool":name,"arguments":args}})
                    result = read()["result"]
                    assert result["success"], result
                    return json.loads(result["contentItems"][0]["text"])
                call(509, "list_themes", {})
                row = call(510, "list_lectures", {})["items"][0]
                assert "UniqueEvidence" not in str(params) and "Ledger" not in str(params)
                assert "UniqueEvidence" in str(call(511, "read_lecture", {"lectureID":row["lectureID"], "content":"cards"}))
                assert "effectiveStudy" in call(512, "get_module_settings", {})
                preview = call(513, "propose_lecture_change", {"moduleID":row["moduleID"], "lectureID":row["lectureID"], "action":"rename", "name":"Cash"})
                text = json.dumps({"message":"Review the change.", "edits":[], "proposalID":preview["proposalID"]})
            if mode == "sourceRead" and "cards" not in params.get("outputSchema", {}).get("properties", {}):
                text = "{\"message\":\"Read [L1 S1] from the selected source.\",\"edits\":[],\"quiz\":[]}"
            if mode == "webActivity":
                for method, item in [
                    ("item/started", {"id": "search", "query": "sample"}),
                    ("item/completed", {"id": "search", "action": {"type": "search", "query": "sample"}}),
                    ("item/started", {"id": "open", "query": ""}),
                    ("item/completed", {"id": "open", "action": {"type": "openPage", "url": "https://example.com/capital"}}),
                    ("item/completed", {"id": "unsafe", "action": {"type": "openPage", "url": "file://example.com/capital"}}),
                ]:
                    item["type"] = "webSearch"
                    send({"method": method, "params": {"threadId": "thread-fixture", "turnId": "turn-fixture", "item": item}})
                text = json.dumps({"message": "Answer using the search.", "edits": [], "cards": [], "skipped": []})
            if mode == "commentary":
                private_text = json.dumps({"message": "private planning", "edits": [], "quiz": []})
                text = json.dumps({"message": "The public answer.", "edits": [], "quiz": []})
                send({"method": "item/started", "params": {"threadId": "thread-fixture", "turnId": "turn-fixture", "item": {"id": "commentary-1", "type": "agentMessage", "phase": "commentary"}}})
                send({"method": "item/agentMessage/delta", "params": {"threadId": "thread-fixture", "turnId": "turn-fixture", "itemId": "commentary-1", "delta": private_text}})
                send({"method": "item/completed", "params": {"threadId": "thread-fixture", "turnId": "turn-fixture", "item": {"id": "commentary-1", "type": "agentMessage", "phase": "commentary", "text": private_text}}})
                send({"method": "item/started", "params": {"threadId": "thread-fixture", "turnId": "turn-fixture", "item": {"id": "final-1", "type": "agentMessage", "phase": "final_answer"}}})
                send({"method": "item/agentMessage/delta", "params": {"threadId": "thread-fixture", "turnId": "turn-fixture", "itemId": "final-1", "delta": text}})
            if mode == "quota":
                send({"method": "turn/completed", "params": {"threadId": "thread-fixture", "turnId": "turn-fixture", "turn": {"id": "turn-fixture", "status": "failed", "error": {"message": "Quota limit reached."}}}})
                break
            if mode == "toolRoundTrip":
                with open(record, "a", encoding="utf-8") as output:
                    output.write("TOOL_RESULT=" + json.dumps(tool_result, separators=(",", ":")) + "\n")
            send({"method": "thread/tokenUsage/updated", "params": {"threadId": "thread-fixture", "turnId": "turn-fixture", "tokenUsage": {"total": {"inputTokens": 12, "outputTokens": 7}}}})
            send({"method": "item/completed", "params": {"threadId": "thread-fixture", "turnId": "turn-fixture", "item": {"type": "agentMessage", "phase": "final_answer", "text": text}}})
            final = {"method": "turn/completed", "params": {"threadId": "thread-fixture", "turnId": "turn-fixture", "turn": {"id": "turn-fixture", "status": "completed"}}}
            if mode == "largeEchoes":
                final["params"]["turn"]["items"] = [user]
                # Completion status and trailing frames must survive EOF without newline.
                sys.stdout.write(json.dumps(final, separators=(",", ":")))
                sys.stdout.flush()
            else:
                send(final)
            break
    """#.replacingOccurrences(of: "MODE_PLACEHOLDER", with: mode)
    try Data(source.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    return executable
}

private func makeSourcePDF(at url: URL, text: String) throws {
    var mediaBox = CGRect(x: 0, y: 0, width: 480, height: 300)
    guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
        throw AIError.slideRead("Could not create the Codex source fixture PDF.")
    }
    context.beginPDFPage(nil)
    let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
    let attributed = NSAttributedString(string: text,
        attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
    let line = CTLineCreateWithAttributedString(attributed)
    context.textPosition = CGPoint(x: 20, y: 140)
    context.textMatrix = .identity
    CTLineDraw(line, context)
    context.endPDFPage()
    context.closePDF()
}
