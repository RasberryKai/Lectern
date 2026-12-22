import CoreText
import Foundation
import LecternCore
import Testing
@testable import LecternApp

@MainActor
struct ChatAttachmentInputTests {
    @Test func aPlainTextFileKeepsItsNameAndContents() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Lecture notes.txt")
        let bytes = Data("Überblick\nOne short note.".utf8)
        try bytes.write(to: url)

        #expect(ChatImageInput.acceptsFile(url))
        let attachment = try ChatImageInput.file(url).normalized()
        #expect(attachment.filename == "Lecture notes.txt")
        #expect(attachment.mediaType == "text/plain")
        #expect(attachment.data == bytes)
    }

    @Test func searchablePDFBecomesSupportingTextOnly() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".PDF")
        defer { try? FileManager.default.removeItem(at: url) }
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for line in ["First reference", "Second reference"] {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 20, y: 100)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line)), context)
            context.endPDFPage()
        }
        context.closePDF()
        #expect(ChatImageInput.acceptsFile(url))
        let attachment = try ChatImageInput.file(url).normalized()
        #expect(attachment.filename == url.lastPathComponent)
        #expect(attachment.mediaType == "text/plain")
        let text = try #require(String(data: attachment.data, encoding: .utf8))
        #expect(text.contains("First reference"))
        #expect(text.contains("Second reference"))
        #expect(!text.contains("%PDF"))
    }

    @Test(arguments: ["txt", "text", "md", "markdown", "csv", "tsv"])
    func utf16DocumentsBecomeUTF8(_ suffix: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + suffix)
        defer { try? FileManager.default.removeItem(at: url) }
        let text = "Überblick\t参考資料\n"
        try text.write(to: url, atomically: true, encoding: .utf16)
        #expect(ChatImageInput.acceptsFile(url))
        let attachment = try ChatImageInput.file(url).normalized()
        #expect(attachment.data == Data(text.utf8))
        #expect(attachment.filename == url.lastPathComponent)
    }

    @Test func largeTextUsesMarkedExcerptAndEnforcesSourceLimit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        defer { try? FileManager.default.removeItem(at: url) }
        let limit = 20 * 1024 * 1024
        try Data(repeating: 0x61, count: limit).write(to: url)
        let attachment = try ChatImageInput.file(url).normalized()
        #expect(attachment.data.count <= ChatAttachment.maximumTextBytes)
        #expect(String(decoding: attachment.data, as: UTF8.self) == String(repeating: "a", count: 12_000) + "\n[Excerpt ends here.]")
        try Data(repeating: 0x61, count: limit + 1).write(to: url)
        #expect(throws: AIError.self) { try ChatImageInput.file(url).normalized() }
    }

    @Test func invalidDocumentsAndSymlinksCannotBecomeDraftAttachments() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("notes.txt")
        for invalid in [Data([0xFF]), Data("a\0b".utf8), Data(" \n ".utf8), Data()] {
            try invalid.write(to: url)
            #expect(throws: AIError.self) { try ChatImageInput.file(url).normalized() }
        }
        let pdf = folder.appendingPathComponent("slides.pdf")
        try Data("Not a PDF".utf8).write(to: pdf)
        #expect(throws: AIError.self) { try ChatImageInput.file(pdf).normalized() }
        try Data("Private text".utf8).write(to: url)
        let link = folder.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        #expect(throws: LibraryError.self) { try ChatImageInput.file(link).normalized() }
    }
}
