import AppKit
import Foundation
import PDFKit
import SwiftUI
import Testing
@testable import LecternApp
@testable import LecternCore

/// Answers the map's search and reply requests. A question containing "wait" runs until it is stopped.
private actor MapProvider: AIProvider {
    nonisolated let backend: AIBackend
    let lecture: UUID
    init(_ backend: AIBackend, lecture: UUID) { self.backend = backend; self.lecture = lecture }

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        if request.prompt.contains("Student: wait") { try await Task.sleep(for: .seconds(60)) }
        if request.prompt.contains("Student: fail") { throw AIError.configuration("Sign in first.") }
        if request.outputSchemaOverride?.contains(#""edits""#) == true {
            let edits = request.prompt.contains("Student: hide")
                ? #"[{"action":"hide","topic":"Revenue","part":"Price","value":"","sources":[]}]"# : "[]"
            return AIResponse(content: #"{"message":"**Revenue** comes first.","edits":\#(edits)}"#)
        }
        return AIResponse(content: #"{"pages":[{"lectureID":"\#(lecture)","page":1}]}"#)
    }
}

@Suite(.serialized)
@MainActor
struct TopicAskTests {
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-topic-ask-\(UUID())")
        let app: AppModel
        let controller: TopicController

        @MainActor init() async throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
            try await store.initializeEmptyLibrary()
            let module = try await store.createModule(name: "Accounting")
            let pdf = PDFDocument()
            pdf.insert(PDFPage(), at: 0)
            let url = root.appendingPathComponent("FS1.pdf")
            try #require(pdf.write(to: url))
            let lecture = try await store.importPDF(from: url, moduleID: module.id)
            let reading = FakeAIProvider(responses: [
                .init(content: #"{"skills":[{"topic":"Revenue","part":"Price","pages":[1]},{"topic":"Revenue","part":"Timing","pages":[1]},{"topic":"Revenue","part":"Allocation","pages":[1]}]}"#)
            ])
            let workspace = try await JobRunner(store: store, providers: [reading])
                .generateMap(module.id, backend: .claudeCLI, model: "opus") { _, _, _ in }
            app = AppModel(store: store, fixtureProviders: AIBackend.allCases.map { MapProvider($0, lecture: lecture.id) })
            controller = app.topics(module.id)
            controller.workspace = workspace
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    private func settle(_ controller: TopicController) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while controller.working || controller.generating, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!controller.working && !controller.generating)
    }

    @Test func lecturePickerReconcilesOnlyIncludedLecturesOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Accounting")
        var lectures: [UUID] = []
        for number in 4...6 {
            let pdf = PDFDocument(), page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: 640 + number, height: 480), for: .mediaBox)
            pdf.insert(page, at: 0)
            let url = root.appendingPathComponent("FS\(number).pdf")
            try #require(pdf.write(to: url))
            lectures.append(try await store.importPDF(from: url, moduleID: module.id).id)
        }
        let providers = AIBackend.allCases.map { backend in
            FakeAIProvider(responses: [
                .init(content: #"{"skills":[{"topic":"Measure leases","part":"Initial liability","pages":[1]}]}"#),
                .init(content: #"{"skills":[{"topic":"Lease recognition","part":"Initial liability","pages":[1]}]}"#),
                .init(content: #"{"topics":[[1,2]],"parts":[[2,1]]}"#)
            ], backend: backend)
        }
        let app = AppModel(store: store, fixtureProviders: providers)
        try await app.reloadNow()
        let controller = app.topics(module.id)
        controller.choose(app, excluding: [lectures[2]])
        try await settle(controller)
        let map = try #require(controller.workspace.map)
        #expect(map.topics.count == 1)
        #expect(map.topics.first?.parts.count == 1)
        #expect(map.topics.first?.parts.first?.sources == lectures.prefix(2).map { TopicMap.Page(lectureID: $0, page: 1) })
        controller.generate(app)
        try await settle(controller)
        let provider = try #require(providers.first { $0.backend == app.settings.backend })
        let requests = await provider.requests
        try #require(requests.count == 3)
        #expect(requests.compactMap(\.pdf).count == 2)
        #expect(requests[2].pdf == nil)
        #expect(!requests[2].prompt.contains(lectures[2].uuidString))
        #expect(try await LibraryStore(rootURL: root).workspace(module.id).map == map)
    }

    @Test func deleteStopAndUndoFromModule() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let (app, controller) = (fixture.app, fixture.controller)
        let original = controller.workspace.map
        app.topicModuleID = controller.moduleID
        controller.delete(app)
        try await settle(controller)
        #expect(app.topicModuleID == nil && controller.workspace.canRestoreMap)
        controller.choose(app, excluding: [])
        controller.stop()
        try await settle(controller)
        #expect(controller.workspace.canRestoreMap && controller.error == nil)
        controller.restore(app)
        try await settle(controller)
        #expect(controller.workspace.map == original && !controller.workspace.canRestoreMap)
    }

    @Test func answersChangesAndKeepsEarlierChats() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let (app, controller) = (fixture.app, fixture.controller)

        controller.ask(app, "hide the price")
        #expect(controller.asking == "hide the price")
        try await settle(controller)
        #expect(controller.askFailure == nil)
        #expect(controller.workspace.map?.messages == ["hide the price", "**Revenue** comes first."])
        #expect(controller.workspace.map?.topics.first?.parts.first?.hidden == true)

        controller.newChat(app)
        try await settle(controller)
        #expect(controller.workspace.map?.messages.isEmpty == true)
        #expect(controller.workspace.map?.topics.first?.parts.first?.hidden == true)
        let earlier = try #require(controller.workspace.map?.earlierChats.first)
        #expect(earlier.title == "hide the price")

        controller.ask(app, "what first?")
        try await settle(controller)
        controller.resumeChat(app, earlier.id)
        try await settle(controller)
        #expect(controller.workspace.map?.messages.first == "hide the price")
        #expect(controller.workspace.map?.earlierChats.map(\.title) == ["what first?"])
        let other = try #require(controller.workspace.map?.earlierChats.first)
        controller.deleteChat(app, other.id)
        try await settle(controller)
        #expect(controller.workspace.map?.earlierChats.isEmpty == true)
        #expect(controller.error == nil)
    }

    @Test func stoppingAndFailingKeepTheQuestion() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let (app, controller) = (fixture.app, fixture.controller)

        controller.ask(app, "wait for it")
        try await Task.sleep(for: .milliseconds(50))
        controller.stopAsking()
        try await settle(controller)
        #expect(controller.askFailure?.stopped == true)
        #expect(controller.workspace.map?.messages.isEmpty == true)
        controller.dismissAskFailure()
        #expect(controller.askDraft == "wait for it")
        #expect(controller.askFailure == nil)

        controller.ask(app, "fail please")
        try await settle(controller)
        #expect(controller.askFailure?.stopped == false)
        #expect(controller.askFailure?.question == "fail please")
        // The draft the student typed meanwhile wins over the failed question.
        controller.dismissAskFailure()
        #expect(controller.askDraft == "wait for it")
        #expect(controller.error == nil)
    }

    @Test func returnSendsAndEscapeStops() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let (app, controller) = (fixture.app, fixture.controller)
        let map = try #require(controller.workspace.map)
        controller.askDraft = "wait for it"

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 700),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: TopicAskPanel(controller: controller, map: map).environment(app))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
        let editor = try #require(descendants(host).first { ChatComposerTextView.owns($0) })
        func press(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) throws {
            editor.keyDown(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
        }

        try press(Key.returnKey, "\r", .shift)
        #expect(controller.asking == nil)
        controller.askDraft = "wait for it"
        try press(Key.returnKey, "\r")
        #expect(controller.asking == "wait for it")
        #expect(controller.askDraft.isEmpty)
        try press(Key.escape, "\u{1b}")
        try await settle(controller)
        #expect(controller.askFailure?.stopped == true)
    }

    @Test func mapsSavedBeforeEarlierChatsStillOpen() throws {
        var map = TopicMap()
        map.messages = ["Question", "Answer"]
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(map)) as? [String: Any])
        object["savedChats"] = nil
        object["chatUpdatedAt"] = nil
        let old = try JSONDecoder().decode(TopicMap.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.earlierChats.isEmpty)
        #expect(old.messages == map.messages)
    }
}
