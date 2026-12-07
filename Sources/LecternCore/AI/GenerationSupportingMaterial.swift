import Foundation
import PDFKit

/// A PDF or text excerpt read at attachment time. Drafts never retain a live file URL.
public struct GenerationSupportingFile: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let name: String
    let text: String

    public static let supportedExtensions = ["pdf", "txt", "text", "md", "markdown", "csv", "tsv"]

    public static func load(from url: URL) throws -> Self {
        let name = url.lastPathComponent
        let fileExtension = url.pathExtension.lowercased()
        guard supportedExtensions.contains(fileExtension) else {
            throw AIError.configuration("“\(name)” isn't a PDF or a supported text file.")
        }
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else {
            throw AIError.configuration("“\(name)” is empty or can't be read.")
        }
        guard size <= 20 * 1024 * 1024 else { throw AIError.limit("“\(name)” exceeds the 20 MB attachment limit.") }
        let rawText: String?
        if fileExtension == "pdf" {
            guard let document = PDFDocument(url: url), !document.isLocked, document.pageCount > 0 else {
                throw AIError.configuration("“\(name)” is locked or isn't a readable PDF.")
            }
            rawText = document.string
        } else {
            let data = try Data(contentsOf: url)
            let hasUTF16BOM = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
            rawText = String(data: data, encoding: hasUTF16BOM ? .utf16 : .utf8)
        }
        let text = rawText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty, !text.contains("\0") else {
            throw AIError.configuration("“\(name)” has no readable text. Choose a searchable PDF or a plain-text file.")
        }
        return Self(name: name, text: GenerationSupportingMaterial.excerpt(text))
    }

    var material: GenerationSupportingMaterial { .init(kind: .file, name: name, text: text) }
}

public struct GenerationSupportingMaterial: Encodable, Sendable {
    enum Kind: String, Encodable { case lecture, file }
    let kind: Kind
    let name: String
    let text: String

    static let characterLimit = 12_000
    static let combinedByteLimit = 60_000

    static func excerpt(_ text: String, limit: Int = characterLimit) -> String {
        let end = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex)
        guard let end, end < text.endIndex else { return text }
        return String(text[..<end]) + "\n[Excerpt ends here.]"
    }
}
