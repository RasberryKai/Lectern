import Foundation
import PDFKit
import SwiftUI
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor
struct TopicLoadingTests {
    @Test func boardFrames() {
        let duration = 3.8 / 3
        let reading = TopicMotion.Slide(duration * 0.36)
        #expect(abs(reading.sweep - 0.5) < 0.0001)
        #expect(reading.move == 0)
        #expect(abs(TopicMotion.Slide(duration * 0.87).move - 0.5) < 0.0001)
        #expect(TopicMotion.Slide(duration * 7.1).index == 7)
        #expect(TopicMotion.beam(0.03, edge: 0.06) == 0.5)
        let swap = TopicMotion.Sort(elapsed: 0.25, sinceCompletion: 0, reduceMotion: false).line(1)
        #expect(swap.x == 15 && swap.y == 19 && swap.highlight == 1)
        let repeatSwap = TopicMotion.Sort(elapsed: 3.65, sinceCompletion: 0, reduceMotion: false).line(1)
        #expect(abs(repeatSwap.y - swap.y) < 0.0001)
        let final = TopicMotion.Sort(elapsed: 3.65, sinceCompletion: 0.6, reduceMotion: false).line(1)
        #expect(final.x == 18 && final.y == 37 && final.width == 44 && final.highlight == 0)

        let row = TopicMotion.Row(1.5, pages: 16, still: false)
        #expect(row.start == 0 && row.count == 6 && abs(row.beamX - 360) < 0.0001)
        #expect(row.page(2).y < 0 && row.page(0).y == 0)
        let last = TopicMotion.Row(7.9, pages: 16, still: false)
        #expect(last.start == 12 && last.count == 4 && abs(last.beamX - 238.6) < 0.0001)
        #expect(TopicMotion.Row(9.61, pages: 16, still: false).start == 0)
        #expect(TopicMotion.Row(3.21, pages: 4, still: false).page(3).opacity == 1)
        let still = TopicMotion.Row(7.9, pages: 16, still: true)
        #expect(still.start == 0 && still.opacity == 0 && still.page(2).y == 0 && still.page(2).opacity == 1)
    }

    @Test func reduceMotionShowsTheFinishedThemesThroughoutSorting() {
        let finished = TopicMotion.Sort(elapsed: 3.65, sinceCompletion: 0.6, reduceMotion: false)
        for elapsed in [0.0, 0.25, 1.2, 3.65, 28.0] {
            let still = TopicMotion.Sort(elapsed: elapsed, sinceCompletion: 0, reduceMotion: true)
            #expect(still.settled == 1)
            for i in 0..<8 {
                let line = still.line(i), target = finished.line(i)
                #expect(line.x == target.x && line.y == target.y && line.width == target.width)
                #expect(line.highlight == 0)
            }
        }
        let moving = TopicMotion.Sort(elapsed: 0.25, sinceCompletion: 0, reduceMotion: false)
        #expect(moving.settled == 0 && moving.line(1).highlight == 1)
        #expect(TopicMotion.Sort(elapsed: 0.25, sinceCompletion: 0.3, reduceMotion: false).settled == 0.5)
    }

    @Test func attachmentNamesAndRealThumbnails() async throws {
        let ids = [UUID(), UUID(), UUID()]
        let pages = [0, 0, 1, 2].enumerated().map { TopicMap.Page(lectureID: ids[$0.element], page: $0.offset + 1) }
        let doc = PDFDocument()
        for i in pages.indices { doc.insert(PDFPage(), at: i) }
        let attachment = ExplanationAttachment(pages: pages, pdf: try #require(doc.dataRepresentation()),
                                               names: [ids[0]: "OB 2", ids[1]: "OB 3", ids[2]: "OB 4"])
        #expect(attachment.status == "Reading 4 pages from OB 2, OB 3 and OB 4")
        #expect(await attachment.previews.thumbnail(3) != nil)
        #expect(await attachment.previews.thumbnail(4) == nil)
        for scheme in [ColorScheme.light, .dark] {
            let view = VStack {
                ExplanationScan(attachment: attachment)
                ExplanationText(text: "Sample", writing: true)
            }.frame(width: 720).environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            #expect(renderer.cgImage?.width == 720)
        }
    }
}

private actor LoadingProvider: AIProvider {
    nonisolated let backend: AIBackend
    private var attempts = 0

    init(_ backend: AIBackend) { self.backend = backend }

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        let schema = request.outputSchemaOverride ?? ""
        try await Task.sleep(for: .milliseconds(150))
        if schema.contains(#""skills""#) {
            return AIResponse(content: #"{"skills":[{"topic":"Revenue","part":"Timing","pages":[1]},{"topic":"Expenses","part":"Matching","pages":[1]}]}"#)
        }
        if schema.contains(#""support""#) {
            return AIResponse(content: #"{"topics":[],"parts":[],"themes":[],"support":[]}"#)
        }
        attempts += 1
        if attempts == 1 { throw AIError.configuration("Offline") }
        onEvent(.text(#"{"explanation":"Recognise "#))
        try await Task.sleep(for: .milliseconds(150))
        return AIResponse(content: #"{"explanation":"Recognise revenue.","question":"When?","answer":"On delivery."}"#)
    }
}

extension TopicLoadingTests {
    private func wait(until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !ready() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(ready())
    }

    @Test func pickerStopRestartSortAndExplanationRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Accounting")
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        let url = root.appendingPathComponent("FS1.pdf")
        try #require(pdf.write(to: url))
        let lecture = try await store.importPDF(from: url, moduleID: module.id)
        let app = AppModel(store: store, fixtureProviders: AIBackend.allCases.map(LoadingProvider.init))
        try await app.reloadNow()
        let controller = app.topics(module.id)
        controller.choose(app, excluding: [])
        try await wait { controller.scan?.lecture?.id == lecture.id }
        #expect(controller.done == 0 && controller.scan?.topics == 0)
        controller.stop()
        try await wait { !controller.generating }
        #expect(controller.scan == nil && controller.workspace.map == nil && controller.error == nil)
        controller.choose(app, excluding: [])
        try await wait { controller.scan?.sorting != nil }
        #expect(controller.done == 1 && controller.scan?.topics == 2 && controller.reading.isEmpty)
        let scan = try #require(controller.scan)
        for scheme in [ColorScheme.light, .dark] {
            let view = TopicMapViewer(scan: scan, store: store).environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            #expect(renderer.cgImage?.width == 132)
            #expect(renderer.cgImage?.height == 84)
        }
        try await wait { !controller.generating }
        #expect(controller.scan?.finished != nil)
        let topic = try #require(controller.workspace.map?.topics.first)
        controller.explain(topic, app: app)
        try await wait { controller.explainErrors[topic.id] != nil }
        #expect(controller.attachments.isEmpty && controller.explaining.isEmpty)
        controller.explain(topic, app: app)
        try await wait { controller.attachments[topic.id] != nil }
        #expect(controller.attachments[topic.id]?.count == 1)
        try await wait { controller.explaining[topic.id].flatMap { $0 } != nil }
        #expect(controller.attachments.isEmpty)
        try await wait { controller.explaining.isEmpty }
        let saved = try #require(controller.workspace.map?.topics.first)
        #expect(saved.detail?.answer == "On delivery.")
        controller.explain(saved, app: app)
        #expect(controller.explaining.isEmpty && controller.attachments.isEmpty)
    }
}
