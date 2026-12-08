import AppKit
import ImageIO
import LecternCore
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum ChatImageInput: Sendable {
    case file(URL)
    case data(Data, filename: String)

    static func acceptsFile(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .plainText)
    }

    static func attachments(on pasteboard: NSPasteboard) -> [ChatImageInput] {
        let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .filter(acceptsFile)
        if !files.isEmpty { return files.map(Self.file) }
        let images = (pasteboard.pasteboardItems ?? []).compactMap { item -> ChatImageInput? in
            // Read each item separately so a multi-image drop keeps every image.
            for type in [.png, .tiff] + item.types {
                guard let imageType = UTType(type.rawValue), imageType.conforms(to: .image),
                      let data = item.data(forType: type) else { continue }
                return .data(data, filename: "Image." + (imageType.preferredFilenameExtension ?? "png"))
            }
            return nil
        }
        if !images.isEmpty { return images }
        if let image = pasteboard.readObjects(forClasses: [NSImage.self])?.first as? NSImage,
           let data = image.tiffRepresentation { return [.data(data, filename: "Pasted image.tiff")] }
        return []
    }

    /// Decode one frame, apply orientation, and bound the upload independently of
    /// the source format. Each provider accepts the resulting PNG/JPEG.
    func normalized() throws -> (data: Data, filename: String, mediaType: String) {
        let bytes: Data
        let filename: String
        switch self {
        case .file(let url):
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true else { throw LibraryError.invalid("Choose an image or text file.") }
            let size = values.fileSize ?? 0
            if UTType(filenameExtension: url.pathExtension)?.conforms(to: .plainText) == true {
                guard size <= ChatAttachment.maximumTextBytes else {
                    throw LibraryError.invalid("Choose a text file of at most 64 KiB.")
                }
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                guard data.count <= ChatAttachment.maximumTextBytes,
                      let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw LibraryError.invalid("Choose a nonempty UTF-8 text file of at most 64 KiB.")
                }
                return (data, url.lastPathComponent, "text/plain")
            }
            guard size <= 25 * 1_024 * 1_024 else { throw LibraryError.invalid("Choose an image smaller than 25 MB.") }
            bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            filename = url.lastPathComponent
        case .data(let data, let name): bytes = data; filename = name
        }
        guard bytes.count <= 25 * 1_024 * 1_024,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let sourceType = CGImageSourceGetType(source) as String?, UTType(sourceType)?.conforms(to: .image) == true,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2_048,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw LibraryError.invalid("This image couldn’t be opened. Choose a valid image file.") }
        func encode(_ type: UTType, quality: Double? = nil) -> Data? {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
            let options = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
            CGImageDestinationAddImage(destination, image, options)
            return CGImageDestinationFinalize(destination) ? output as Data : nil
        }
        let base = (filename as NSString).deletingPathExtension
        if let png = encode(.png), png.count <= 5 * 1_024 * 1_024 {
            return (png, base + ".png", "image/png")
        }
        guard let jpeg = encode(.jpeg, quality: 0.85), jpeg.count <= 5 * 1_024 * 1_024 else {
            throw LibraryError.invalid("This image is too large to attach. Try a smaller image.")
        }
        return (jpeg, base + ".jpg", "image/jpeg")
    }
}

extension LectureWindowModel {
    var canAttachChatImages: Bool { !readOnly && !isImportingChatImages && !isStartingChat && pendingNewChat == nil }
    func chooseChatAttachments() {
        guard canAttachChatImages else { return }
        let panel = NSOpenPanel()
        panel.title = "Attach images or text files"
        panel.message = "Images can be up to 5 MiB each after resizing. UTF-8 text files can be up to 64 KiB each."
        panel.prompt = "Attach"
        panel.allowedContentTypes = [.image, .plainText]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK { Task { await importChatImages(panel.urls.map(ChatImageInput.file)) } }
    }

    @discardableResult
    func importChatText(_ text: String) async -> Bool {
        guard canAttachChatImages, text.count > 500 else { return false }
        let chatID = lecture.currentChat.id
        isImportingChatImages = true
        chatAttachmentError = nil
        defer { isImportingChatImages = false }
        do {
            let data = Data(text.utf8)
            guard data.count <= ChatAttachment.maximumTextBytes else {
                throw LibraryError.invalid("Pasted text must be at most 64 KiB.")
            }
            guard lecture.currentChat.id == chatID, !isClosing else { return false }
            let attachment = try await app.store.importChatAttachment(
                moduleID: ref.moduleID, lectureID: ref.lectureID,
                data: data, filename: "Pasted text.txt", mediaType: "text/plain"
            )
            guard lecture.currentChat.id == chatID, !isClosing else { return false }
            let additions = chatDraftAttachments + [attachment]
            try ChatAttachment.validateSelection(additions)
            chatDraftAttachments = additions
            chatDraftSaveTask?.cancel()
            try await session.setChatDraft(chatDraft, attachments: chatDraftAttachments, chatID: chatID)
            return true
        } catch {
            chatAttachmentError = Self.describe(error)
            return false
        }
    }

    @discardableResult
    func importChatImages(_ inputs: [ChatImageInput]) async -> Bool {
        guard canAttachChatImages, !inputs.isEmpty else { return false }
        let chatID = lecture.currentChat.id
        isImportingChatImages = true
        chatAttachmentError = nil
        defer { isImportingChatImages = false }
        do {
            let existing = chatDraftAttachments
            let normalized = try await Task.detached(priority: .userInitiated) {
                var imageBytes = existing.filter { !$0.isText }.reduce(0) { $0 + $1.byteCount }
                var textBytes = existing.filter(\.isText).reduce(0) { $0 + $1.byteCount }
                return try inputs.map { input in
                    let attachment = try input.normalized()
                    if attachment.mediaType == "text/plain" {
                        textBytes += attachment.data.count
                        guard textBytes <= ChatAttachment.maximumTextSelectionBytes else {
                            throw LibraryError.invalid("Attached text must total at most 128 KiB per message.")
                        }
                    } else {
                        imageBytes += attachment.data.count
                        guard imageBytes <= ChatAttachment.maximumSelectionBytes else {
                            throw LibraryError.invalid("Attached images must total at most 10 MiB per message.")
                        }
                    }
                    return attachment
                }
            }.value
            guard lecture.currentChat.id == chatID, !isClosing else { return false }
            var additions: [ChatAttachment] = []
            for attachment in normalized {
                let stored = try await app.store.importChatAttachment(moduleID: ref.moduleID, lectureID: ref.lectureID,
                    data: attachment.data, filename: attachment.filename, mediaType: attachment.mediaType)
                guard lecture.currentChat.id == chatID, !isClosing else { return false }
                additions.append(stored)
            }
            try ChatAttachment.validateSelection(chatDraftAttachments + additions)
            chatDraftAttachments += additions
            // Cancel any text save scheduled while decoding; persist the latest
            // text and images as one draft so an older task cannot erase images.
            chatDraftSaveTask?.cancel()
            try await session.setChatDraft(chatDraft, attachments: chatDraftAttachments, chatID: chatID)
            return true
        } catch { chatAttachmentError = Self.describe(error); return false }
    }

    func removeChatImage(_ id: UUID) {
        guard !readOnly, !isStartingChat else { return }
        chatDraftAttachments.removeAll { $0.id == id }
        chatAttachmentError = nil
        setChatDraft(chatDraft)
    }
}

struct ChatAttachmentStrip: View {
    let model: LectureWindowModel
    let attachments: [ChatAttachment]
    var remove: ((UUID) -> Void)?
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    if attachment.isText {
                        ChatTextAttachmentChip(model: model, attachment: attachment, remove: remove)
                    } else {
                        ChatAttachmentThumbnail(model: model, attachment: attachment, remove: remove)
                    }
                }
            }.padding(3)
        }
        .defaultScrollAnchor(.trailing, for: .alignment)
    }
}

struct ChatComposerAttachment: View {
    let model: LectureWindowModel
    let attachment: ChatAttachment
    var remove: (() -> Void)?

    var body: some View {
        ChatComposerChip(title: attachment.filename, remove: remove) {
            if attachment.isText {
                ChatTextAttachmentChip(model: model, attachment: attachment, remove: nil, compact: true)
            } else {
                ChatAttachmentThumbnail(model: model, attachment: attachment, remove: nil, compact: true)
            }
        }
    }
}

private struct ChatTextAttachmentChip: View {
    let model: LectureWindowModel
    let attachment: ChatAttachment
    let remove: ((UUID) -> Void)?
    var compact = false
    @State private var preview = false
    @State private var text: String?
    @State private var failed = false

    var body: some View {
        Button { preview = true } label: {
            if compact {
                Label(attachment.filename, systemImage: "doc.text")
                    .lineLimit(1).truncationMode(.middle)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text").frame(width: 28, height: 28)
                        .background(Theme.inset, in: RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(attachment.filename).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                        Text("\(Format.count(attachment.wordCount ?? 0, "word"))")
                            .font(.system(size: 10)).foregroundStyle(Theme.quiet)
                    }
                    if failed { Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.bad) }
                }
                .padding(6).frame(width: 190, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border))
            }
        }
        .buttonStyle(.plain).help("Preview \(attachment.filename)").accessibilityLabel("\(attachment.filename), \(attachment.wordCount ?? 0) words")
        .overlay(alignment: .topTrailing) {
            if let remove {
                Button { remove(attachment.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 22, height: 22)
                        .background(Theme.surface.opacity(0.95), in: Circle()).contentShape(Circle())
                }.buttonStyle(.plain).help("Remove \(attachment.filename)")
                    .accessibilityLabel("Remove \(attachment.filename)").offset(x: 3, y: -3)
            }
        }
        .popover(isPresented: $preview) {
            VStack(alignment: .leading, spacing: 10) {
                Text(attachment.filename).font(.system(size: 14, weight: .semibold))
                ScrollView { Text(text ?? (failed ? "This text is unavailable." : "Loading…"))
                    .font(Theme.small).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(width: 440, height: 300)
            }.padding(14)
        }
        .task(id: attachment.id) {
            do {
                let data = try await model.app.store.loadChatAttachment(moduleID: model.ref.moduleID, lectureID: model.ref.lectureID, attachment: attachment)
                text = String(data: data, encoding: .utf8)
                failed = text == nil
            } catch { failed = true }
        }
    }
}

private struct ChatAttachmentThumbnail: View {
    let model: LectureWindowModel
    let attachment: ChatAttachment
    let remove: ((UUID) -> Void)?
    var compact = false
    @State private var image: NSImage?
    @State private var failed = false
    @State private var preview = false
    var body: some View {
        Button { preview = true } label: {
            if compact {
                Label(attachment.filename, systemImage: "photo")
                    .lineLimit(1).truncationMode(.middle)
            } else {
                Group {
                    if let image { Image(nsImage: image).resizable().scaledToFill() }
                    else { Image(systemName: failed ? "exclamationmark.triangle" : "photo").foregroundStyle(Theme.quiet) }
                }.frame(width: 74, height: 64).background(Theme.inset).clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.border))
            }
        }.buttonStyle(.plain).help(attachment.filename).accessibilityLabel("Preview \(attachment.filename)")
            .onDrag {
                guard image != nil else { return NSItemProvider() }
                return NSItemProvider(contentsOf: model.app.store.chatAttachmentURL(moduleID: model.ref.moduleID, lectureID: model.ref.lectureID, attachment: attachment)) ?? NSItemProvider()
            }
            .overlay(alignment: .topTrailing) {
                if let remove {
                    Button { remove(attachment.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 24, height: 24)
                            .background(Theme.surface.opacity(0.95), in: Circle()).contentShape(Circle())
                    }.buttonStyle(.plain).help("Remove \(attachment.filename)")
                        .accessibilityLabel("Remove \(attachment.filename)").offset(x: 3, y: -3)
                }
            }
            .popover(isPresented: $preview) {
                VStack(alignment: .leading, spacing: 10) {
                    if let image { Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 640, maxHeight: 480) }
                    else { Text("This image is unavailable.").font(Theme.body) }
                    Text(attachment.filename).font(Theme.caption).foregroundStyle(Theme.quiet)
                }.padding(14)
            }
            .task(id: attachment.id) {
                do {
                    let data = try await model.app.store.loadChatAttachment(moduleID: model.ref.moduleID, lectureID: model.ref.lectureID, attachment: attachment)
                    image = NSImage(data: data)
                    failed = image == nil
                } catch { failed = true }
            }
    }
}
