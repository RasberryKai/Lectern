import AppKit
import LecternCore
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

    /// Read and validate a chat attachment before storing it in the draft.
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
            guard size <= AttachmentImage.maximumFileBytes else { throw LibraryError.invalid("Choose an image smaller than 25 MB.") }
            bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            filename = url.lastPathComponent
        case .data(let data, let name): bytes = data; filename = name
        }
        let image = try AttachmentImage.normalize(bytes)
        let base = (filename as NSString).deletingPathExtension
        return (image.data, base + "." + image.fileExtension, image.mediaType)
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
        pendingChatAttachmentCount = 1
        chatAttachmentError = nil
        defer { pendingChatAttachmentCount = 0 }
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
        pendingChatAttachmentCount = inputs.count
        chatAttachmentError = nil
        defer { pendingChatAttachmentCount = 0 }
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
