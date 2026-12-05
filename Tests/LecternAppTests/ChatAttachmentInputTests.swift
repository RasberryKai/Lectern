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

    @Test func oversizedAndInvalidTextCannotBecomeDraftAttachments() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("notes.txt")
        for invalid in [Data([0xFF]), Data(repeating: 0x61, count: ChatAttachment.maximumTextBytes + 1)] {
            try invalid.write(to: url)
            #expect(throws: LibraryError.self) { try ChatImageInput.file(url).normalized() }
        }
        #expect(!ChatImageInput.acceptsFile(folder.appendingPathComponent("slides.pdf")))
    }
}
