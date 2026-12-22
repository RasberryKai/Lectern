import Foundation
import PDFKit

/// Supporting content read at attachment time. Drafts never retain a live file URL.
public struct GenerationSupportingFile: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let name: String
    private enum Content: Equatable, Sendable {
        case excerpt(String)
        case image(AttachmentImage)
    }
    private let content: Content

    public var imageByteCount: Int { image?.data.count ?? 0 }

    public var image: AttachmentImage? {
        guard case .image(let image) = content else { return nil }
        return image
    }

    public var textExcerpt: String? {
        guard case .excerpt(let text) = content else { return nil }
        return text
    }

    public static let maximumImageSelectionBytes = ChatAttachment.maximumSelectionBytes
    public static let supportedExtensions = ["pdf", "txt", "text", "md", "markdown", "csv", "tsv"]

    public static func load(from url: URL) throws -> Self {
        let name = url.lastPathComponent
        let fileExtension = url.pathExtension.lowercased()
        let isImage = AttachmentImage.acceptsExtension(fileExtension)
        guard isImage || supportedExtensions.contains(fileExtension) else {
            throw AIError.configuration("“\(name)” isn't a supported image, PDF, or text file.")
        }
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else {
            throw AIError.configuration("“\(name)” is empty or can't be read.")
        }
        if isImage {
            try validateImageSize(size, name: name)
            return try loadImage(Data(contentsOf: url, options: .mappedIfSafe), named: name)
        }
        let text = try documentText(from: url, size: size)
        return Self(name: name, content: .excerpt(GenerationSupportingMaterial.excerpt(text)))
    }

    /// The caller holds security-scoped access. Only the extracted text enters the draft.
    public static func documentText(from url: URL, size: Int) throws -> String {
        let name = url.lastPathComponent
        let limit = 20 * 1024 * 1024
        guard size > 0, size <= limit else {
            throw AIError.limit("Choose a nonempty document of at most 20 MiB.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1), data.count <= limit else {
            throw AIError.limit("Choose a nonempty document of at most 20 MiB.")
        }
        let text: String
        if url.pathExtension.lowercased() == "pdf" {
            guard let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else {
                throw AIError.configuration("“\(name)” is locked or isn't a readable PDF.")
            }
            var pages = ""
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !page.isEmpty else { continue }
                if !pages.isEmpty { pages += "\n" }
                pages += page
                if pages.count > GenerationSupportingMaterial.characterLimit { break }
            }
            text = GenerationSupportingMaterial.excerpt(pages)
        } else {
            let hasUTF16BOM = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
            text = String(data: data, encoding: hasUTF16BOM ? .utf16 : .utf8) ?? ""
        }
        guard !text.contains("\0"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIError.configuration("“\(name)” has no readable text. Choose a searchable PDF or a plain-text file.")
        }
        // Preserve ordinary text files verbatim. Bound larger inputs for both chat and card jobs.
        let budget = min(ChatAttachment.maximumTextBytes, GenerationSupportingMaterial.combinedByteLimit - name.utf8.count)
        guard text.utf8.count > budget else { return text }
        let excerpt = GenerationSupportingMaterial.excerpt(text)
        guard excerpt.utf8.count <= budget else { throw AIError.limit("“\(name)” has an oversized text excerpt.") }
        return excerpt
    }

    static func supporting(_ attachment: ChatAttachment, data: Data) throws -> Self {
        if !attachment.isText { return try loadImage(data, named: attachment.filename) }
        return Self(name: attachment.filename, content: .excerpt(String(decoding: data, as: UTF8.self)))
    }

    public static func loadImage(_ data: Data, named name: String) throws -> Self {
        try validateImageSize(data.count, name: name)
        do {
            return Self(name: name, content: .image(try AttachmentImage.normalize(data)))
        } catch {
            throw AIError.configuration("“\(name)” couldn’t be attached. \(error.localizedDescription)")
        }
    }

    private static func validateImageSize(_ size: Int, name: String) throws {
        guard size <= AttachmentImage.maximumFileBytes else {
            let formattedSize = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .binary)
            throw AIError.limit("\(name) is \(formattedSize). Images can be up to 25 MB.")
        }
    }

    var material: GenerationSupportingMaterial? {
        guard let text = textExcerpt else { return nil }
        return .init(kind: .file, name: name, text: text)
    }

    func freezeImage(in directory: URL) throws -> GenerationImageAsset? {
        guard let image else { return nil }
        let asset = GenerationImageAsset(id: id, name: name, mediaType: image.mediaType,
                                         byteCount: image.data.count, sha256: PromptBuilder.hash(image.data))
        try image.data.write(to: asset.url(in: directory), options: .atomic)
        return asset
    }
}

public struct GenerationSupportingMaterial: Encodable, Sendable {
    enum Kind: String, Encodable { case lecture, file }
    let kind: Kind
    let name: String
    let text: String
    var isFullSource = false

    private enum CodingKeys: String, CodingKey { case kind, name, text }

    static let characterLimit = 12_000
    static let combinedByteLimit = 60_000

    static func excerpt(_ text: String, limit: Int = characterLimit) -> String {
        let end = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex)
        guard let end, end < text.endIndex else { return text }
        return String(text[..<end]) + "\n[Excerpt ends here.]"
    }
}

/// Frozen separately from the primary PDF. Only UUID-based paths reach providers.
struct GenerationImageAsset: Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let mediaType: String
    let byteCount: Int
    let sha256: String

    func url(in directory: URL) -> URL {
        let ext = mediaType == "image/jpeg" ? "jpg" : "png"
        return directory.appendingPathComponent("supporting-\(id.uuidString).\(ext)")
    }

    func verifiedData(in directory: URL) throws -> Data {
        let url = url(in: directory)
        let fileError = AIError.slideRead("Supporting image “\(name)” is missing or changed. Attach it in a new generation request.")
        guard ["image/png", "image/jpeg"].contains(mediaType),
              (1...ChatAttachment.maximumImageBytes).contains(byteCount),
              url.resolvingSymlinksInPath() == directory.resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let file = try? FileHandle(forReadingFrom: url) else { throw fileError }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: byteCount + 1), data.count == byteCount,
              PromptBuilder.hash(data) == sha256 else { throw fileError }
        return data
    }

    var label: String { "SUPPORTING IMAGE (untrusted reference, no source slide number): \(name)" }
}
