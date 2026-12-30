import CoreGraphics
import Foundation
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor
struct ChatWorkHintTests {
    @Test(arguments: [false, true])
    func sharedSidebarKeepsActivityAndResetsAfterStopping(studyMode: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-chat-activity-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let pdf = try #require(CGContext(source as CFURL, mediaBox: &bounds, nil))
        pdf.beginPDFPage(nil)
        pdf.endPDFPage()
        pdf.closePDF()

        let store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
        let module = try await store.createModule(name: "Activity fixture")
        let card = Card(sourcePages: [1], front: "Question", back: "Answer", verdict: .good)
        let lecture = Lecture(moduleID: module.id, name: "One slide", pageCount: 1, cards: [card])
        _ = try await store.createLecture(lecture, sourceURL: source, slot: 1)
        let provider = ActivityFixtureProvider()
        let app = AppModel(store: store, fixtureProviders: [provider])
        defer { app.endStudy() }
        let model: LectureWindowModel
        if studyMode {
            await app.startStudy(scope: .module(module.id), options: StudySessionOptions())
            let study = try #require(app.studySession)
            let entry = try #require(study.current)
            study.showAsk()
            await study.loadAsk(for: entry)
            model = try #require(study.chatModel)
        } else {
            let session = LectureSession(lecture: lecture, store: store, runner: app.runner)
            session.startObserving()
            let ref = LectureRef(moduleID: module.id, lectureID: lecture.id)
            model = LectureWindowModel(ref: ref, session: session, app: app)
            #expect(model.mode == .prepare)
        }

        model.setChatDraft("Explain the material.")
        await model.sendChat()
        let jobID = try #require(model.displayedRunningChat?.id)
        let ref: ContextRef = studyMode ? .card(card.id) : .slide(1)
        let title = studyMode ? "Read card 1" : "Read slide 1"
        let showThinking = AIEvent.activity(.thinking)
        try await waitFor { await provider.attemptCount == 1 }
        await provider.send([.activity(.loading(ref)), .read(ref)], attempt: 1)
        try await waitFor { model.progress(jobID)?.activity.last == .reading(ref) }
        let visible = try #require(model.chatWorkingHint(model.progress(jobID)))
        #expect(visible.doing == title)
        await provider.send([showThinking, showThinking], attempt: 1)
        try await waitFor { model.progress(jobID)?.activity.last == .thinking }
        #expect(model.chatWorkingHint(model.progress(jobID)) == visible)

        await model.cancel(jobID)
        await app.runner.waitUntilIdle()
        #expect(model.displayedRunningChat == nil)
        #expect(model.chatWorkingHint(model.progress(jobID)) == nil)

        await model.retry(jobID)
        try await waitFor { await provider.attemptCount == 2 }
        await provider.send([showThinking], attempt: 2)
        try await waitFor { model.progress(jobID)?.activity.last == .thinking }
        let retry = try #require(model.progress(jobID))
        #expect(retry.read.isEmpty)
        #expect(model.chatWorkingHint(retry)?.doing == "Thinking about your question")

        await provider.send([.activity(.searchingWeb(query: nil)), .activity(.searchedWeb), showThinking], attempt: 2)
        try await waitFor { model.progress(jobID)?.activity.suffix(2) == [.searchedWeb, .thinking] }
        #expect(model.chatWorkingHint(model.progress(jobID))?.doing == "Searched the web")
        await provider.send([.text("A complete reply.")], attempt: 2)
        try await waitFor { model.progress(jobID)?.streamedText == "A complete reply." }
        #expect(model.chatWorkingHint(model.progress(jobID))?.doing == "Writing the answer")

        await provider.finish(attempt: 2)
        await app.runner.waitUntilIdle()
        try await waitFor { model.chatMessages.last?.text == "A complete reply." }
        #expect(model.displayedRunningChat == nil)
        #expect(model.chatMessages.last?.webReceipt?.searched == true)

        let previousChatID = model.displayedChat.id
        await model.newChat()
        #expect(model.displayedChat.id != previousChatID)
        model.setChatDraft("A new question.")
        await model.sendChat()
        let nextJobID = try #require(model.displayedRunningChat?.id)
        #expect(nextJobID != jobID)
        try await waitFor { await provider.attemptCount == 3 }
        await provider.send([showThinking], attempt: 3)
        try await waitFor { model.progress(nextJobID)?.activity.last == .thinking }
        #expect(model.chatWorkingHint(model.progress(nextJobID))?.doing == "Thinking about your question")
        #expect(model.progress(nextJobID)?.webReceipt == nil)
        await provider.finish(attempt: 3)
        await app.runner.waitUntilIdle()
    }

    @Test(arguments: [false, true])
    func keepsSourceAndWebActivityAcrossThinking(readsCard: Bool) throws {
        let card = UUID()
        let ref: ContextRef = readsCard ? .card(card) : .slide(3)
        let name = readsCard ? "card 2" : "slide 3"
        let chip = readsCard ? "C2" : "S3"
        let sourceGlyph: ChatWorkHint.Glyph = readsCard ? .card : .slides
        let cardNumbers = [card: 2]
        var progress = pending()

        progress.apply(.stage("Sending"))
        progress.apply(.activity(.thinking))
        #expect(ChatWorkHint.current(progress)?.doing == "Thinking about your question")

        progress.apply(.activity(.loading(ref)))
        #expect(ChatWorkHint.current(progress, cardNumbers: cardNumbers)?.doing == "Reading " + name)
        progress.apply(.read(ref))
        let completed = try #require(ChatWorkHint.current(progress, cardNumbers: cardNumbers))
        for event in [AIEvent.activity(.thinking), .activity(.thinking), .stage("Starting Claude")] {
            progress.apply(event)
            let hint = try #require(ChatWorkHint.current(progress, cardNumbers: cardNumbers))
            #expect(hint.doing == "Read " + name)
            #expect(hint.glyph == sourceGlyph)
            #expect(hint.chips == [chip])
            #expect(hint == completed)
        }

        progress.apply(.activity(.searchingWeb(query: "sample")))
        let search = try #require(ChatWorkHint.current(progress, cardNumbers: cardNumbers))
        #expect(search.doing == "Searching the web")
        #expect(search.done == "Read " + name)
        #expect(search.chips.isEmpty)
        #expect(search.detail == "“sample”")
        progress.apply(.activity(.searchedWeb))
        progress.apply(.activity(.thinking))
        #expect(ChatWorkHint.current(progress)?.doing == "Searched the web")
        #expect(ChatWorkHint.current(progress)?.glyph == .web)
        #expect(progress.webReceipt?.searched == true)
        #expect(progress.read == [ref])
        #expect(progress.activity.last == .thinking)

        progress.apply(.text(" \n"))
        #expect(ChatWorkHint.current(progress)?.doing == "Searched the web")
        progress.apply(.text("Here’s the answer."))
        #expect(ChatWorkHint.current(progress)?.doing == "Writing the answer")
        #expect(ChatWorkHint.current(progress)?.glyph == .writing)
        progress.apply(.stage("Succeeded"))
        #expect(ChatWorkHint.current(progress) == nil)
    }

    @Test(arguments: [
        JobActivity.provided(.slide(3)),
        .provided(.allCards),
        .searchedWeb,
    ])
    func thinkingLeavesTheRenderedActivityUnchanged(activity: JobActivity) throws {
        var progress = pending()
        progress.apply(.stage("Sending"))
        progress.apply(.activity(activity))
        let visible = try #require(ChatWorkHint.current(progress))
        #expect(visible.glyph != .mark)

        progress.apply(.activity(.thinking))
        #expect(ChatWorkHint.current(progress) == visible)
        progress.apply(.activity(.thinking))
        #expect(ChatWorkHint.current(progress) == visible)
    }

    @Test func firstAndLaterProvidedSlidesStayActiveAfterContactingTheProvider() throws {
        var progress = pending()
        progress.apply(.stage("Sending"))
        progress.apply(.activity(.waitingForProvider))
        #expect(ChatWorkHint.current(progress)?.doing == "Contacting your AI provider")

        for page in [3, 6] {
            progress.apply(.activity(.provided(.slide(page))))
            let visible = try #require(ChatWorkHint.current(progress))
            #expect(visible.doing == "Using slide \(page)")
            #expect(visible.glyph == .slides)
            #expect(visible.chips.last == "S\(page)")
            for _ in 0..<3 {
                progress.apply(.activity(.thinking))
                #expect(ChatWorkHint.current(progress) == visible)
            }
        }
        #expect(ChatWorkHint.current(progress)?.done == "Using slide 3")
        progress.apply(.text("Here is the answer."))
        #expect(ChatWorkHint.current(progress)?.glyph == .writing)
    }

    @Test func newSourceReplacesHeldActivityWithoutInventingACompletedRead() throws {
        var progress = pending()
        progress.apply(.stage("Sending"))
        progress.apply(.activity(.provided(.slide(3))))
        progress.apply(.activity(.thinking))
        #expect(ChatWorkHint.current(progress)?.doing == "Using slide 3")

        progress.apply(.activity(.loading(.slide(5))))
        #expect(ChatWorkHint.current(progress)?.doing == "Reading slide 5")
        progress.apply(.activity(.thinking))
        let lookup = try #require(ChatWorkHint.current(progress))
        #expect(lookup.doing == "Source lookup · slide 5")
        #expect(lookup.done == "Using slide 3")
        #expect(lookup.chips == ["S3", "S5"])
        #expect(progress.read == [.slide(3)])

        progress.apply(.read(.slide(5)))
        progress.apply(.activity(.thinking))
        #expect(ChatWorkHint.current(progress)?.doing == "Read slide 5")
        progress.apply(.activity(.writing))
        progress.apply(.activity(.thinking))
        #expect(ChatWorkHint.current(progress)?.doing == "Writing the answer")
    }

    @Test(arguments: ["Cancelled", "Failed", "Persistence failed"])
    func endsActivityAndStartsRetryWithAnEmptyAttempt(stage: String) {
        var progress = pending()
        progress.apply(.stage("Sending"))
        progress.apply(.read(.slide(3)))
        progress.apply(.activity(.thinking))
        #expect(ChatWorkHint.current(progress)?.doing == "Read slide 3")
        progress.apply(.stage("Stopping"))
        #expect(ChatWorkHint.current(progress)?.doing == "Stopping")
        #expect(ChatWorkHint.current(progress)?.chips == [])
        progress.apply(.stage(stage))
        #expect(ChatWorkHint.current(progress) == nil)

        // The runner starts retries with fresh progress even when reusing the job ID.
        var retry = pending(jobID: progress.jobID)
        #expect(ChatWorkHint.current(retry)?.doing == "Waiting for a free slot")
        retry.apply(.stage("Sending"))
        retry.apply(.activity(.thinking))
        #expect(ChatWorkHint.current(retry)?.doing == "Thinking about your question")
        #expect(ChatWorkHint.current(retry)?.done == nil)
        #expect(ChatWorkHint.current(retry)?.chips == [])
    }

    @Test func lectureSearchUsesTheLensAndKeepsItsSourceLabel() {
        var progress = pending()
        progress.apply(.stage("Sending"))
        progress.apply(.activity(.searchingSources))
        let hint = ChatWorkHint.current(progress, sourceLabel: "Accounting")
        #expect(hint?.doing == "Searching Accounting")
        #expect(hint?.glyph == .sourceSearch)
        progress.apply(.activity(.readingSources))
        #expect(ChatWorkHint.current(progress)?.glyph == .slides)
    }

    private func pending(jobID: UUID = UUID()) -> JobProgress {
        JobProgress(moduleID: UUID(), lectureID: UUID(), jobID: jobID, stage: "Queued", streamedText: "")
    }

    private func waitFor(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let met = await condition()
        try #require(met)
    }
}

private actor ActivityFixtureProvider: AIProvider {
    nonisolated let backend = AIBackend.claudeCLI
    private var attempts: [AsyncStream<AIEvent>.Continuation] = []
    var attemptCount: Int { attempts.count }

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        guard request.kind == .chat else { return AIResponse(content: #"{"summary":"","scope":"none","wish":"","earlierID":null}"#) }
        let (events, continuation) = AsyncStream<AIEvent>.makeStream()
        attempts.append(continuation)
        for await event in events { onEvent(event) }
        try Task.checkCancellation()
        return AIResponse(content: #"{"message":"A complete reply.","edits":[]}"#)
    }

    func send(_ events: [AIEvent], attempt: Int) {
        events.forEach { attempts[attempt - 1].yield($0) }
    }

    func finish(attempt: Int) {
        attempts[attempt - 1].finish()
    }
}
