import AppKit
import SwiftUI
import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import LecternApp
@testable import LecternCore

private actor DelayedStudyProvider: AIProvider {
    nonisolated let backend = AIBackend.claudeCLI
    private(set) var requests: [AIRequest] = []
    private var released = false
    private var edits: [ChatCardEdit] = []
    private var fail = false

    func change(_ cards: [Card], fail: Bool) throws {
        self.fail = fail
        edits = try cards.map { card in
            ChatCardEdit(cardID: card.id, baseRevisionID: try #require(card.currentRevisionID),
                         front: "New " + card.front, back: card.back)
        }
    }

    func propose(_ card: Card) throws {
        edits = [ChatCardEdit(cardID: card.id, baseRevisionID: try #require(card.currentRevisionID),
                              front: "Reworded question", back: card.back)]
    }

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        guard request.kind == .chat else { return AIResponse(content: #"{"summary":"","scope":"none","wish":"","earlierID":null}"#) }
        requests.append(request)
        onEvent(.text("One partial reply"))
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !released, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        if fail { throw AIError.transport("Synthetic failure") }
        return AIResponse(content: try ChatContextJSON.encode(ChatReply(message: "One complete reply", edits: edits)))
    }

    func release() { released = true }
}

@Suite(.serialized)
@MainActor
struct StudySidebarTests {
    private struct HostedAsk: View {
        let model: LectureWindowModel
        @FocusState var focus: EditorField?

        var body: some View {
            AskPanel(model: model, page: 1, cardID: nil, focus: $focus)
        }
    }

    @Test(arguments: [false, true])
    func mentionsKeepTranscriptAndEditorInPlace(inStudy: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let entry = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: entry)
        let chat = try #require(study.chatModel)
        let model = inStudy ? chat : LectureWindowModel(ref: chat.ref, session: chat.session, app: fixture.app)
        let attachment = try await fixture.app.store.importChatAttachment(
            moduleID: model.ref.moduleID, lectureID: model.ref.lectureID,
            data: Data("Synthetic notes".utf8), filename: "Notes.txt", mediaType: "text/plain")
        model.chatDraftAttachments = [attachment]
        model.setChatDraft("Explain ")

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 700),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: HostedAsk(model: model))
        window.contentView = host
        defer { window.contentView = nil }
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants($0) }
        }
        func layout() async throws -> [CGRect] {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            let frames = descendants(host).compactMap { $0 as? NSScrollView }
                .map { $0.convert($0.bounds, to: host) }.sorted { $0.height > $1.height }
            return frames
        }
        _ = try await layout()
        let editor = try #require(descendants(host).compactMap { $0 as? NSTextView }.first { ChatComposerTextView.owns($0) })
        window.makeFirstResponder(editor)
        let initial = try await layout()
        for suffix in ["@", "slide"] {
            editor.insertText(suffix, replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
            let open = try await layout()
            #expect(open.count == initial.count + 1)
            #expect(initial.allSatisfy(open.contains))
            let menu = try #require(open.first { !initial.contains($0) })
            let transcript = try #require(initial.first)
            #expect(transcript.contains(menu))
            #expect(menu.maxY == transcript.maxY)
        }
        editor.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
        #expect(try await layout() == initial)
        #expect(model.chatDraftAttachments.map(\.id) == [attachment.id])
    }

    @Test(arguments: [false, true])
    func askMentionsOfferOnlySupportedActions(inStudy: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let entry = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: entry)
        let studyModel = try #require(study.chatModel)
        let model = inStudy ? studyModel : LectureWindowModel(ref: studyModel.ref, session: studyModel.session, app: fixture.app)
        try #require(!model.lecture.slides.isEmpty)
        try #require(model.scopedCards.contains { $0.front == "Question 1" })

        let firstScope: ContextRef = inStudy ? .allCards : .allSlides
        let secondScope: ContextRef = inStudy ? .allSlides : .allCards
        model.chatContext.followsScreen = true
        model.chatContext.pin(secondScope)
        let choices = model.chatMentions
        #expect(choices.map(\.action) == [.followScreen, .pin(firstScope), .pin(secondScope), .openSources, .attachFile])

        var navigation = ChatMentionNavigation<ChatMention.ID>()
        let menu = ChatMentionMenu(choices: choices, query: "", navigation: navigation)
        #expect(menu.highlighted?.id == .pin(firstScope))
        navigation.move(by: 1, query: "", rowIDs: menu.enabledRowIDs)
        #expect(ChatMentionMenu(choices: choices, query: "", navigation: navigation).highlighted?.id == .openSources)
        navigation.move(by: 1, query: "", rowIDs: menu.enabledRowIDs)
        #expect(ChatMentionMenu(choices: choices, query: "", navigation: navigation).highlighted?.id == .attachFile)

        for query in ["slide 1", "card 1", "question 1"] {
            let filtered = ChatMentionMenu(choices: choices, query: query, navigation: navigation)
            #expect(filtered.rows.isEmpty)
            #expect(filtered.highlighted == nil)
        }
    }

    @Test func advancingKeepsClosedSidebarAndRefreshesAnExplicitlySelectedSlide() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let study = try await fixture.startStudy()

        #expect(study.pane == nil)
        study.reveal()
        await study.grade(.good)
        #expect(study.pane == nil)
        #expect(study.sourcePage == 2)

        study.reveal()
        study.showSlide()
        study.showSlide(cycle: true)
        #expect(study.sourcePage == 4)
        await study.grade(.good)
        #expect(study.pane == .slide)
        #expect(study.sourcePage == 3)
        #expect(study.sourceIndex == 0)
        #expect(!study.revealed)
    }

    @Test func studyBeginsOnFirstVisibleCard() async throws {
        let fixture = try await Fixture(startsWithSolve: true)
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        #expect(study.current != nil)
        #expect(study.current?.card.solve == nil)
    }

    @Test func undoingSkipRestoresChatContextWithoutReplacingTheConversation() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let original = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: original)
        let model = try #require(study.chatModel)
        await model.resumeChat(fixture.selectedChatID)
        study.reveal()

        await study.skip()
        let next = try #require(study.current)
        #expect(next.id != original.id)
        #expect(model.selectedCardID == next.id)

        await study.undoLast()
        #expect(study.current?.id == original.id)
        #expect(study.revealed)
        #expect(study.pane == .ask)
        #expect(study.chatModel === model)
        #expect(model.displayedChat.id == fixture.selectedChatID)
        #expect(model.selectedCardID == original.id)
    }

    @Test func multipleAdvancesKeepTheSelectedConversationAndItsOriginalStream() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let original = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: original)
        let model = try #require(study.chatModel)
        await model.resumeChat(fixture.selectedChatID)
        #expect(model.displayedChat.id == fixture.selectedChatID)
        #expect(model.earlierChats.first?.id == fixture.latestFinishedChatID)

        // Resuming a chat clears the composer pins. Add the starting card as the learner would.
        model.chatContext = ChatContext(followsScreen: false, pins: [.card(original.id)])
        model.setChatDraft("Explain the first card.")
        await model.sendChat()
        let jobID = try #require(model.runningChat?.id)
        try await waitFor { model.progress(jobID)?.streamedText == "One partial reply" }

        for expectedPage in [2, 3] {
            study.reveal()
            await study.grade(.good)
            let current = try #require(study.current)
            await study.loadAsk(for: current)
            #expect(study.sourcePage == expectedPage)
            #expect(study.pane == .ask)
            #expect(study.chatModel === model)
            #expect(model.displayedChat.id == fixture.selectedChatID)
            #expect(model.runningChat?.id == jobID)
            #expect(model.progress(jobID)?.streamedText == "One partial reply")
            #expect(model.chatMessages.last?.context == [.card(original.id)])
        }

        await fixture.provider.release()
        await fixture.app.runner.waitUntilIdle()
        try await waitFor { model.chatMessages.last?.text == "One complete reply" }
        #expect(study.pane == .ask)
        #expect(model.displayedChat.id == fixture.selectedChatID)
        #expect(model.chatMessages.filter { $0.editJobID == jobID }.map(\.role) == [.user, .assistant])
        #expect(await fixture.provider.requests.map(\.jobID) == [jobID])
        #expect(model.earlierChats.first?.id == fixture.latestFinishedChatID)

        let currentID = try #require(study.current?.id)
        #expect(model.resolvedChatContext == [.card(currentID)])
        model.setChatDraft("Now explain the current card.")
        await model.sendChat()
        await fixture.app.runner.waitUntilIdle()
        try await waitFor { model.chatMessages.count == 6 }
        let requests = await fixture.provider.requests
        #expect(requests.count == 2)
        #expect(requests.map { $0.chatSnapshot?.initialRefs } == [[.card(original.id)], [.card(currentID)]])
        #expect(model.chatMessages.filter { $0.role == .user }.suffix(2).map(\.context) ==
            [[.card(original.id)], [.card(currentID)]])

        model.chatContext.followsScreen = true
        study.reveal()
        await study.grade(.good)
        let nextID = try #require(study.current?.id)
        #expect(model.chatContext.pins.isEmpty)
        #expect(model.resolvedChatContext == [.card(nextID), .slide(4)])
    }

    @Test func aLectureBoundaryKeepsTheStreamAndFreezesTheNewScreenContext() async throws {
        let fixture = try await Fixture(firstLectureCount: 1)
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let first = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: first)
        let model = try #require(study.chatModel)
        await model.resumeChat(fixture.selectedChatID)
        model.chatContext = ChatContext(followsScreen: true, pins: [.card(first.id)])
        model.setChatDraft("What does the current card say?")
        await model.sendChat()
        let jobID = try #require(model.runningChat?.id)
        try await waitFor { model.progress(jobID)?.streamedText == "One partial reply" }

        study.reveal()
        await study.grade(.good)
        let next = try #require(study.current)
        #expect(next.lectureID != first.lectureID)
        #expect(study.sourcePage == next.card.sourcePages.first)
        await study.loadAsk(for: next)
        #expect(study.pane == .ask)
        #expect(study.chatModel === model)
        #expect(model.runningChat?.id == jobID)
        #expect(model.displayedChat.id == fixture.selectedChatID)
        let prior = try #require(await fixture.provider.requests.first)
        #expect(prior.chatSnapshot?.initialRefs == [.card(first.id), .slide(1)])
        #expect(prior.chatSnapshot?.sourceLectures == nil)
        #expect(prior.prompt.contains("Answer 1"))
        #expect(!prior.prompt.contains("Answer 2"))

        await fixture.provider.release()
        await fixture.app.runner.waitUntilIdle()
        try await waitFor { model.chatMessages.last?.text == "One complete reply" }
        study.closePane()
        study.showAsk()
        await study.loadAsk(for: next)
        #expect(study.pane == .ask)
        #expect(study.chatModel === model)
        #expect(model.displayedChat.id == fixture.selectedChatID)
        #expect(model.earlierChats.first?.id == fixture.latestFinishedChatID)

        // The same scope includes the active page, even after cycling to a secondary source.
        study.reveal()
        study.showSlide()
        study.showSlide(cycle: true)
        study.showAsk()
        let page = try #require(study.sourcePage)
        #expect(page == 4)
        #expect(model.resolvedChatContext.isEmpty)
        model.setChatDraft("Now what does the current card say?")
        await model.sendChat()
        await fixture.app.runner.waitUntilIdle()
        try await waitFor { model.chatMessages.count == 6 }

        let requests = await fixture.provider.requests
        #expect(requests.count == 2)
        #expect(requests.first == prior)
        let request = try #require(requests.last)
        #expect(request.chatSnapshot?.initialRefs == [])
        #expect(request.chatSnapshot?.sourceLectures?.map(\.id) == [next.lectureID])
        let snapshot = try #require(request.chatSnapshot)
        let slidePath = try #require(snapshot.studySlideImagePath)
        let context = ChatProviderContext(request: request, snapshot: snapshot)
        let png = try context.data(slidePath)
        #expect(png.starts(with: [137, 80, 78, 71]))
        let initial = try context.initialContent()
        let images = initial.blocks.compactMap { $0["source"] as? [String: String] }
        #expect(images.map { $0["data"] } == [png.base64EncodedString()])
        #expect(try ClaudeCLIProvider.inputPrompt(for: request, pdfURL: nil).contains(slidePath))
        #expect(request.prompt.contains("Second lecture"))
        #expect(request.prompt.contains("[L2 C1] Card 1"))
        #expect(request.prompt.contains("Answer 2"))
        #expect(request.prompt.contains("[L2 S4] Slide text: Second lecture page 4"))
        #expect(model.displayedChat.id == fixture.selectedChatID)
        #expect(model.displayedChat.sources == nil)
        let question = try #require(model.chatMessages.dropLast().last)
        #expect(question.studyFocusLabel == "Second lecture · Slide 4")
        #expect(question.context.isEmpty)
        let receipt = try #require(model.chatMessages.last?.sourceReceipt)
        #expect(receipt.references["L2 C1"]?.cardID == next.id)
        #expect(receipt.references["L2 S4"]?.lectureID == next.lectureID)
        #expect(receipt.references["L2 S4"]?.page == 4)
        #expect(receipt.cardCount == 1)
        #expect(receipt.slideCount == 1)

        model.chatContext.followsScreen = false
        model.chatContext.pin(.allSlides)
        model.setChatDraft("Use my manual scope.")
        await model.sendChat()
        await fixture.app.runner.waitUntilIdle()
        try await waitFor { model.chatMessages.count == 8 }
        let manual = try #require(await fixture.provider.requests.last)
        #expect(manual.chatSnapshot?.initialRefs == [.card(first.id), .allSlides])
        #expect(manual.chatSnapshot?.sourceLectures == nil)
        #expect(!manual.prompt.contains("WHAT THE LEARNER IS LOOKING AT"))
        #expect(study.pane == .ask)
    }

    @Test func followingScreenSkipsHiddenCards() async throws {
        let fixture = try await Fixture(firstLectureCount: 1, solvePage: 2)
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let first = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: first)
        let model = try #require(study.chatModel)

        model.chatContext.followsScreen = true
        await study.skip()
        #expect(study.current?.card.solve == nil)
        #expect(study.chatModel === model)
    }

    @Test(arguments: [false, true])
    func studyEditFollowsFrozenOwnerAcrossNavigation(crossModule: Bool) async throws {
        let fixture = try await Fixture(firstLectureCount: 1, crossModule: crossModule)
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let first = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: first)
        let model = try #require(study.chatModel)
        let chat = model.displayedChat.id
        if crossModule { model.chatContext.followsScreen = true }
        await study.skip()
        let target = try #require(study.current)
        try #require(first.lectureID != target.lectureID)
        #expect((first.moduleID != target.moduleID) == crossModule)
        try await fixture.provider.propose(target.card)
        model.setChatDraft("Rewrite the visible question")
        let full = ChatSources(lectureIDs: [target.lectureID], fullLectures: [target.lectureID: ChatSourceFullSelection()])
        await model.sendChat(sources: crossModule ? full : nil)
        let jobID = try #require(model.runningChat?.id)
        try await waitFor { model.progress(jobID)?.streamedText == "One partial reply" }
        await study.skip()
        let next = try #require(study.current)
        try #require(next.id != target.id)
        await fixture.provider.release()
        await fixture.app.runner.waitUntilIdle()
        try await waitFor { model.runningChat == nil }
        let request = try #require(await fixture.provider.requests.last)
        #expect(request.chatSnapshot?.editableCards.map(\.id) == [target.id])
        #expect(request.prompt.contains(target.id.uuidString))
        let job = try #require(model.lecture.jobs.first { $0.id == jobID })
        try #require(job.chatEditDisposition == .proposed)
        #expect(model.chatEditDiffs(job).first?.oldFront == target.card.front)
        #expect(!model.chatEditConflicted(job))
        await model.resolveChatEdits(job, apply: true)
        #expect(model.errorMessage == nil)
        #expect(model.displayedChat.id == chat)
        #expect(study.chatModel === model)
        #expect(study.current == next)
        let owner = try await fixture.app.store.loadLecture(moduleID: target.moduleID, lectureID: target.lectureID)
        #expect(owner.cards.first { $0.id == target.id }?.front == "Reworded question")
        #expect(owner.cards.first { $0.id == target.id }?.verdict == .good)
        #expect(owner.cards.first { $0.id == next.id } == next.card)
        #expect(model.lecture.cards == [first.card])
        await study.undoLast()
        #expect(study.current?.card.front == "Reworded question")
        await model.undoChatEdits(jobID: jobID)
        #expect(model.errorMessage == nil)
        #expect(study.current?.card.front == target.card.front)
        #expect(model.lecture.jobs.first { $0.id == jobID }?.chatEditsUndoneAt != nil)
        study.beginEdit()
        #expect(study.editDraft?.base == study.current)
        study.editDraft?.front = "Manual edit"
        await study.saveEdit()
        let saved = try await fixture.app.store.loadLecture(moduleID: target.moduleID, lectureID: target.lectureID)
        #expect(saved.cards.first { $0.id == target.id }?.front == "Manual edit")
        #expect(model.lecture.cards == [first.card])
    }

    @Test(arguments: ["anchor", "sibling", "stale", "archive"])
    func studyEditRejectsWrongOrUnavailableTarget(reason: String) async throws {
        let fixture = try await Fixture(firstLectureCount: 1)
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let first = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: first)
        let model = try #require(study.chatModel)
        await study.skip()
        let target = try #require(study.current)
        let store = fixture.app.store
        let owner = try await store.loadLecture(moduleID: target.moduleID, lectureID: target.lectureID)
        let sibling = try #require(owner.cards.first { $0.id != target.id })
        try await fixture.provider.propose(reason == "anchor" ? first.card : reason == "sibling" ? sibling : target.card)
        await fixture.provider.release()
        model.setChatDraft("Rewrite the visible question")
        await model.sendChat()
        await fixture.app.runner.waitUntilIdle()
        try await waitFor { model.runningChat == nil }
        let job = try #require(model.lecture.jobs.last)
        if reason == "anchor" || reason == "sibling" {
            #expect(job.state == .failed)
        } else {
            try #require(job.chatEditDisposition == .proposed)
            if reason == "archive" {
                try await store.setLectureArchived(moduleID: target.moduleID, lectureID: target.lectureID, archived: true)
            } else {
                _ = try await store.editStudyCard(target, front: "Newer", back: target.card.back)
            }
            await model.resolveChatEdits(job, apply: true, force: true)
            #expect(model.errorMessage != nil)
        }
        let latest = try await store.loadLecture(moduleID: target.moduleID, lectureID: target.lectureID)
        #expect(latest.cards.first { $0.id == target.id }?.front == (reason == "stale" ? "Newer" : target.card.front))
        #expect(latest.cards.contains(sibling))
        #expect(model.lecture.cards == [first.card])
    }

    @Test func backgroundChatNavigationAndStop() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let entry = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: entry)
        let anchor = try #require(study.chatModel)
        let model = LectureWindowModel(ref: anchor.ref, session: anchor.session, app: fixture.app)
        let tracker = fixture.app.backgroundChats
        fixture.app.observeJobs()
        model.setMode(.review)
        model.showAsk()
        tracker.panel = model
        model.setChatDraft("First question")
        await model.sendChat()
        let first = try #require(model.runningChat)
        try await waitFor { model.progress(first.id)?.streamedText == "One partial reply" }
        #expect(tracker.hidden(in: model.ref).isEmpty)
        await model.newChat()
        try await waitFor { tracker.hidden(in: model.ref).count == 1 }
        let run = try #require(tracker.hidden(in: model.ref).first)
        #expect(run.id == first.id && run.chat.title == "Latest finished")
        #expect(run.elapsed(run.chat.startedAt.addingTimeInterval(65)) == "1:05")
        #expect(tracker.hidden(in: LectureRef(moduleID: model.ref.moduleID, lectureID: UUID())).isEmpty)
        #expect(study.hiddenChats.isEmpty)
        model.setChatDraft("Make cards from the lecture")
        await model.sendChat()
        let second = try #require(model.runningChat)
        tracker.panel = nil
        model.closeRightPane()
        try await waitFor { tracker.hidden(in: model.ref).count == 2 }
        #expect(tracker.hidden(in: model.ref, preparing: true).map(\.id) == [first.id])
        model.setMode(.coverage)
        await model.openBackgroundChat(run)
        #expect(model.mode == .review && model.isAskVisible && model.runningChat?.id == first.id)
        tracker.panel = model
        #expect(tracker.hidden(in: model.ref).map(\.id) == [second.id])
        await model.stopCurrentChat()
        #expect(model.lecture.jobs.first { $0.id == first.id }?.state == .cancelled)
        tracker.panel = nil
        try await waitFor { tracker.hidden(in: model.ref).map(\.id) == [second.id] }
        await fixture.provider.release()
        await fixture.app.runner.waitUntilIdle()
        try await waitFor { tracker.hidden(in: model.ref).isEmpty }
        #expect(entry.id == study.current?.id)
        #expect(model.activeCards.allSatisfy { !tracker.updated($0.id, in: model.ref) })
    }

    @Test(arguments: ["background", "visible", "proposed", "failed"])
    func backgroundCardChanges(_ path: String) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let study = try await fixture.startStudy()
        let entry = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: entry)
        let anchor = try #require(study.chatModel)
        let model = LectureWindowModel(ref: anchor.ref, session: anchor.session, app: fixture.app)
        fixture.app.observeJobs()
        let tracker = fixture.app.backgroundChats
        let cards = model.activeCards
        try #require(cards.count == 4)
        tracker.review = model
        model.showReviewCard(cards[0].id)
        model.showAsk()
        model.chatContext = ChatContext(followsScreen: false, pins: [.allCards])
        try await fixture.provider.change(Array(cards.prefix(path == "proposed" ? 4 : 3)), fail: path == "failed")
        model.setChatDraft("Rewrite these questions")
        await model.sendChat()
        let job = try #require(model.runningChat)
        try await waitFor { tracker.hidden(in: model.ref).count == 1 }
        if path == "visible" { tracker.panel = model }
        await fixture.provider.release()
        await fixture.app.runner.waitUntilIdle()
        try await waitFor { model.runningChat == nil && tracker.hidden(in: model.ref).isEmpty }
        let completed = try #require(model.lecture.jobs.first { $0.id == job.id })
        #expect(completed.state == (path == "failed" ? .failed : .succeeded))
        if path == "proposed" { #expect(completed.chatEditDisposition == .proposed) }
        if path == "visible" || path == "background" { #expect(completed.chatEditUndo?.count == 3) }
        #expect(!tracker.updated(cards[0].id, in: model.ref))
        #expect(!tracker.updated(cards[3].id, in: model.ref))
        #expect(tracker.updated(cards[1].id, in: model.ref) == (path == "background"))
        #expect(tracker.updated(cards[2].id, in: model.ref) == (path == "background"))
        if path == "background" {
            tracker.seen(cards[1].id, in: model.ref)
            #expect(!tracker.updated(cards[1].id, in: model.ref) && tracker.updated(cards[2].id, in: model.ref))
            #expect(!BackgroundChats().updated(cards[2].id, in: model.ref))
            await model.undoChatEdits(jobID: job.id)
            #expect(!tracker.updated(cards[2].id, in: model.ref))
            #expect(model.activeCards.map(\.front) == cards.map(\.front))
        }
    }

    @Test func backgroundStudyRestoresOwnerAfterPrepare() async throws {
        let fixture = try await Fixture(firstLectureCount: 1)
        defer { fixture.remove() }
        fixture.app.observeJobs()
        let study = try await fixture.startStudy()
        let first = try #require(study.current)
        study.showAsk()
        await study.loadAsk(for: first)
        let model = try #require(study.chatModel)
        model.setChatDraft("Explain this")
        await model.sendChat()
        let job = try #require(model.runningChat)
        try await waitFor { study.hiddenChats.count == 1 }
        let run = try #require(study.hiddenChats.first)
        await study.skip()
        let second = try #require(study.current)
        #expect(first.lectureID != second.lectureID)
        study.reveal()
        await study.openPrepare(page: 1)
        #expect(study.chatModel == nil && study.hiddenChats.map(\.id) == [job.id])
        await fixture.app.returnToLibrary()
        await study.openBackgroundChat(run)
        #expect(study.chatModel?.ref == model.ref && study.pane == .ask)
        #expect(study.chatModel?.runningChat?.id == job.id && study.current?.id == second.id)
        await fixture.provider.release()
        await fixture.app.runner.waitUntilIdle()
        try await waitFor { study.hiddenChats.isEmpty && study.chatModel?.chatMessages.last?.text == "One complete reply" }
        #expect(await fixture.provider.requests.count == 1)
    }

    @Test func backgroundAnimationTimings() {
        #expect(ChatMotion.phase(0) == 0 && ChatMotion.phase(0.96) == 1 && ChatMotion.phase(1.59) == 1)
        #expect(ChatMotion.phase(1.6) == 0)
        #expect(abs(ChatMotion.phase(0.48) - 0.5) < 0.001)
        #expect(ChatMotion.scale(0) == 0 && ChatMotion.scale(0.18) == 1.5 && ChatMotion.scale(0.30) == 1)
    }

    @Test func backgroundChatWorksheetFixture() async throws {
        guard let path = ProcessInfo.processInfo.environment["LECTERN_BACKGROUND_QA_FIXTURE"] else { return }
        let fixture = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        try #require(fixture.deletingLastPathComponent().lastPathComponent == "fixtures" && fixture.lastPathComponent.count == 64)
        let root = fixture.appendingPathComponent("Library")
        try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Integration workshop")
        let source = fixture.appendingPathComponent("Synthetic.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let pdf = try #require(CGContext(source as CFURL, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.textPosition = CGPoint(x: 24, y: 120)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Integration by parts")), pdf)
        pdf.endPDFPage()
        pdf.closePDF()
        let cards = (1...38).map { index in
            Card(sourcePages: [1], front: "Integration rule \(index)", back: "Explanation \(index).", verdict: .good)
        }
        var lecture = Lecture(moduleID: module.id, name: "Integrals", pageCount: 1, cards: cards)
        lecture.viewPreferences.mode = .review
        lecture.viewPreferences.selectedCardID = cards[35].id
        _ = try await store.createLecture(lecture, sourceURL: source, slot: 1)
        try Data().write(to: root.appendingPathComponent("lectern-ask-fixture"), options: .withoutOverwriting)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-study-sidebar-\(UUID())")
        let provider = DelayedStudyProvider()
        let app: AppModel
        let scope: StudyScope
        let selectedChatID: UUID
        let latestFinishedChatID: UUID

        @MainActor
        init(firstLectureCount: Int = 4, crossModule: Bool = false, startsWithSolve: Bool = false, solvePage: Int? = nil) async throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let source = root.appendingPathComponent("source.pdf")
            var box = CGRect(x: 0, y: 0, width: 400, height: 300)
            let pdf = try #require(CGContext(source as CFURL, mediaBox: &box, nil))
            for _ in 1...4 {
                pdf.beginPDFPage(nil)
                pdf.endPDFPage()
            }
            pdf.closePDF()
            let store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
            let module = try await store.createModule(name: "Study sidebar fixture")
            let moduleID = module.id
            let previous = LectureChat(title: "Previously selected", messages: [
                ChatMessage(role: .user, text: "Earlier question"),
                ChatMessage(role: .assistant, text: "Earlier answer")
            ], createdAt: Date(timeIntervalSinceNow: -3600))
            let latest = LectureChat(title: "Latest finished", messages: [
                ChatMessage(role: .user, text: "Other question"),
                ChatMessage(role: .assistant, text: "Other answer")
            ])
            selectedChatID = previous.id
            latestFinishedChatID = latest.id
            var cards = (1...4).map { page in
                Card(sourcePages: page == 2 ? [2, 4] : [page], front: "Question \(page)", back: "Answer \(page)", verdict: .good)
            }
            if let page = startsWithSolve ? 1 : solvePage {
                let index = page - 1
                let steps = ["Adjust", "Close", "Verify"]
                let sample = SolveCaseContent(prompt: "Put the closing stages in order.", fields: [
                    SolveField(prompt: "Closing stages", order: SolveOrder(items: steps, sequences: [steps]))
                ], explanation: "Adjust the balances, close the accounts, then verify the balances.")
                cards[index] = Card(sourcePages: [page], front: sample.prompt, back: sample.explanation, verdict: .good)
                cards[index].solve = SolveCard(draft: SolveDraft(skill: "Closing sequence", reason: "Recall the sequence",
                                                            variation: "Shuffle the steps", sample: sample))
            }
            var lecture = Lecture(moduleID: moduleID, name: "First lecture", pageCount: 4, cards: Array(cards.prefix(firstLectureCount)))
            lecture.currentChat = latest
            lecture.archivedChats = [previous]
            _ = try await store.createLecture(lecture, sourceURL: source, slot: 1)
            if firstLectureCount < cards.count {
                let nextSource = root.appendingPathComponent("second-source.pdf")
                let nextPDF = try #require(CGContext(nextSource as CFURL, mediaBox: &box, nil))
                for page in 1...4 {
                    nextPDF.beginPDFPage(nil)
                    nextPDF.textPosition = CGPoint(x: 24, y: 120)
                    let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Second lecture page \(page)"))
                    CTLineDraw(line, nextPDF)
                    nextPDF.endPDFPage()
                }
                nextPDF.closePDF()
                let ownerID = crossModule ? try await store.createModule(name: "Z second module").id : moduleID
                let next = Lecture(moduleID: ownerID, name: "Second lecture", pageCount: 4, cards: Array(cards.dropFirst(firstLectureCount)))
                _ = try await store.createLecture(next, sourceURL: nextSource, slot: 2)
                scope = crossModule ? .all : .module(moduleID)
            } else {
                scope = .lectures(moduleID: moduleID, lectureIDs: [lecture.id])
            }
            if crossModule {
                _ = try await LibraryMigrationRehearsal.cutOver(from: store.rootURL, retainingAt: root.appendingPathComponent("Retained"))
            }
            app = AppModel(store: store, fixtureProviders: [provider])
        }

        @MainActor
        func startStudy() async throws -> StudySessionModel {
            var options = StudySessionOptions()
            options.spaceRelatedCards = false
            await app.startStudy(scope: scope, options: options)
            return try #require(app.studySession)
        }

        @MainActor
        func remove() {
            app.endStudy()
            try? FileManager.default.removeItem(at: root)
        }
    }
}
