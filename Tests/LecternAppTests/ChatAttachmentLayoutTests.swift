import AppKit
import LecternCore
import SwiftUI
import Testing
@testable import LecternApp

@MainActor
@Suite(.serialized)
struct ChatAttachmentLayoutTests {
    enum Scenario: CaseIterable {
        case singleImage, imagesAndTextFile, attachmentOnly, narrowSidebar

        var imageCount: Int {
            switch self {
            case .singleImage, .attachmentOnly: 1
            case .imagesAndTextFile: 2
            case .narrowSidebar: 4
            }
        }

        var width: CGFloat { self == .narrowSidebar ? 240 : 460 }
        var question: String { self == .attachmentOnly ? "" : "Can you explain this?" }
    }

    @Test(arguments: Scenario.allCases)
    func sentAttachmentsAlignWhenTheyFitAndKeepTheirReadingOrderWhenTheyOverflow(_ scenario: Scenario) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-chat-layout-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("slide.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let pdf = try #require(CGContext(source as CFURL, mediaBox: &bounds, nil))
        pdf.beginPDFPage(nil)
        pdf.endPDFPage()
        pdf.closePDF()

        let store = LibraryStore(rootURL: root.appendingPathComponent("Library"))
        let module = try await store.createModule(name: "Chat layout")
        let lecture = Lecture(moduleID: module.id, name: "One slide", pageCount: 1)
        _ = try await store.createLecture(lecture, sourceURL: source, slot: 1)
        let app = AppModel(store: store, fixtureProviders: [ChatReply()])
        let session = LectureSession(lecture: lecture, store: store, runner: app.runner)
        let model = LectureWindowModel(ref: LectureRef(moduleID: module.id, lectureID: lecture.id), session: session, app: app)

        let image = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        image.setFillColor(NSColor.systemBlue.cgColor)
        image.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let bitmap = NSBitmapImageRep(cgImage: try #require(image.makeImage()))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        var attachments: [ChatAttachment] = []
        for index in 1...scenario.imageCount {
            attachments.append(try await store.importChatAttachment(moduleID: module.id, lectureID: lecture.id,
                data: png, filename: "Slide \(index).png", mediaType: "image/png"))
        }
        if scenario == .imagesAndTextFile {
            attachments.append(try await store.importChatAttachment(moduleID: module.id, lectureID: lecture.id,
                data: Data("Synthetic notes.".utf8), filename: "Notes.txt", mediaType: "text/plain"))
        }
        model.chatDraftAttachments = attachments
        model.setChatDraft(scenario.question)
        await model.sendChat()
        await app.runner.waitUntilIdle()
        try await session.refresh()
        let sent = try #require(model.chatMessages.last { $0.role == .user })
        #expect(sent.text == scenario.question)
        #expect(sent.attachments == attachments)
        #expect(model.chatDraftAttachments.isEmpty)

        // The sent row reports its horizontal strip's real layout once hosted by AppKit.
        // Leave the window unordered so it never steals focus.
        _ = NSApplication.shared
        var geometry: ScrollGeometry?
        var scrollProxy: ScrollViewProxy?
        let row = ScrollViewReader { proxy in
            ChatMessageView(model: model, message: sent, hasLaterUserMessage: false, openAttachment: { _ in })
                .frame(width: scenario.width)
                .onAppear { scrollProxy = proxy }
        }.onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { _, value in
            geometry = value
        }
        let host = NSHostingView(rootView: row)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while clock.now < deadline {
            if let geometry, scenario == .narrowSidebar || geometry.contentInsets.leading > 0 { break }
            try await clock.sleep(for: .milliseconds(10))
        }

        let strip = try #require(geometry)
        let spareWidth = strip.containerSize.width - strip.contentSize.width
        if scenario == .narrowSidebar {
            #expect(spareWidth < -1)
            #expect(abs(strip.contentOffset.x) < 1)
            let lastAttachment = try #require(sent.attachments.last)
            try #require(scrollProxy).scrollTo(lastAttachment.id, anchor: .trailing)
            let scrollDeadline = clock.now + .seconds(2)
            while clock.now < scrollDeadline, geometry?.contentOffset.x == strip.contentOffset.x {
                try await clock.sleep(for: .milliseconds(10))
            }
            let scrolled = try #require(geometry)
            #expect(abs(scrolled.visibleRect.maxX - scrolled.contentSize.width) <= 4)
        } else {
            #expect(spareWidth > 1)
            #expect(abs(strip.contentInsets.leading - spareWidth) < 1)
            #expect(abs(strip.contentInsets.trailing) < 1)
        }
    }
}

private struct ChatReply: AIProvider {
    let backend = AIBackend.claudeCLI

    func execute(_ request: AIRequest, onEvent: @escaping @Sendable (AIEvent) -> Void) async throws -> AIResponse {
        AIResponse(content: request.kind == .chat ? "A synthetic answer." : #"{"summary":"","scope":"none","wish":"","earlierID":null}"#)
    }
}
