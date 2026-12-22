import Foundation

public enum ContextRef: Codable, Equatable, Hashable, Sendable {
    case slide(Int), card(UUID), allSlides, allCards
}

extension Lecture {
    public func chatCitationCardID(number: Int, jobID: UUID?) -> UUID? {
        guard number > 0 else { return nil }
        let job = jobID.flatMap { id in jobs.first { $0.id == id && $0.isLectureChat == true } }
        let index = number - 1
        if let citedCards = job?.chatCitationCardIDs ?? job?.chatCardVersions?.map(\.cardID) {
            guard citedCards.indices.contains(index) else { return nil }
            let id = citedCards[index]
            return cards.contains { $0.id == id && $0.isVisibleFlashcard } ? id : nil
        }
        return cards.lazy.filter { $0.isVisibleFlashcard }.dropFirst(index).first?.id
    }
}

public struct ChatContext: Equatable, Sendable {
    public var followsScreen: Bool
    public var pins: [ContextRef]
    public init(followsScreen: Bool = true, pins: [ContextRef] = []) { self.followsScreen = followsScreen; self.pins = pins }
}
public struct QuizItem: Codable, Equatable, Identifiable, Sendable {
    public var question: String
    public var answer: String
    public var id: String { question }
    public init(question: String, answer: String) { self.question = question; self.answer = answer }
}
public struct LectureChat: Codable, Equatable, Identifiable, Sendable {
    private enum CodingKeys: String, CodingKey { case id, title, messages, summary, summarizedMessageCount, pointCursor, processedClickedAnswerIDs, sources, draftUsesTickedSlides, draft, draftAttachments, createdAt, updatedAt }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); title = try c.decode(String.self, forKey: .title)
        messages = try c.decode([ChatMessage].self, forKey: .messages); summary = try c.decode(String.self, forKey: .summary)
        summarizedMessageCount = try c.decodeIfPresent(Int.self, forKey: .summarizedMessageCount)
        pointCursor = try c.decodeIfPresent(Int.self, forKey: .pointCursor)
        processedClickedAnswerIDs = try c.decodeIfPresent([UUID].self, forKey: .processedClickedAnswerIDs) ?? []
        sources = try c.decodeIfPresent(ChatSources.self, forKey: .sources)
        draftUsesTickedSlides = try c.decodeIfPresent(Bool.self, forKey: .draftUsesTickedSlides)
        draft = try c.decode(String.self, forKey: .draft); draftAttachments = try c.decodeIfPresent([ChatAttachment].self, forKey: .draftAttachments) ?? []
        createdAt = try c.decode(Date.self, forKey: .createdAt); updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    public var id: UUID
    public var title: String
    public var messages: [ChatMessage]
    public var summary: String
    public var summarizedMessageCount: Int? = nil
    /// Messages before this index have been judged for learning points. Nil on chats from before
    /// per-concept extraction: their history is never re-extracted.
    public var pointCursor: Int? = nil
    /// Clicked-answer requests already handled, including requests that correctly produced no point.
    /// Missing from older files; decodes as empty for compatibility.
    public var processedClickedAnswerIDs: [UUID] = []
    public var sources: ChatSources? = nil
    public var draftUsesTickedSlides: Bool?
    public var draft: String
    public var draftAttachments: [ChatAttachment]
    public var createdAt: Date
    public var updatedAt: Date
    public init(id: UUID = UUID(), title: String = "New chat", messages: [ChatMessage] = [], summary: String = "", draft: String = "", draftAttachments: [ChatAttachment] = [], sources: ChatSources? = nil, createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id; self.title = title; self.messages = messages; self.summary = summary; self.draft = draft; self.draftAttachments = draftAttachments; self.sources = sources; self.createdAt = createdAt; self.updatedAt = updatedAt ?? createdAt
    }
    public static func migrating(_ threads: [SlideThread]) -> LectureChat {
        let messages = threads.flatMap { thread in thread.messages.map { message in
            var next = message; if next.context.isEmpty, thread.anchorPage > 0 { next.context = [.slide(thread.anchorPage)] }; return next
        }}.sorted { $0.at < $1.at }
        return LectureChat(title: messages.first(where: { $0.role == .user }).map { title(for: $0.text) } ?? "New chat", messages: messages, createdAt: messages.first?.at ?? Date(), updatedAt: messages.last?.at)
    }
    public static func title(for question: String) -> String { question.split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ") }
}

/// Draft state captured when a window submits a question. Only matching draft fields may be consumed.
public struct ChatDraftSubmission: Sendable {
    let persistedText: String
    let persistedAttachments: [ChatAttachment]
    let editorText: String
    let editorAttachments: [ChatAttachment]
    let remainingText: String
    let remainingAttachments: [ChatAttachment]
    let consumesDraft: Bool

    public init(persisted: LectureChat, editorText: String, editorAttachments: [ChatAttachment],
                remainingText: String, remainingAttachments: [ChatAttachment], consumesDraft: Bool = true) {
        persistedText = persisted.draft
        persistedAttachments = persisted.draftAttachments
        self.editorText = editorText
        self.editorAttachments = editorAttachments
        self.remainingText = remainingText
        self.remainingAttachments = remainingAttachments
        self.consumesDraft = consumesDraft
    }

    func consume(from chat: inout LectureChat) {
        guard consumesDraft else { return }
        if chat.draft == persistedText || chat.draft == editorText {
            chat.draft = remainingText
        }
        if chat.draftAttachments == persistedAttachments || chat.draftAttachments == editorAttachments {
            chat.draftAttachments = remainingAttachments
        }
    }

    func matches(_ chat: LectureChat) -> Bool {
        (chat.draft == persistedText || chat.draft == editorText) &&
            (chat.draftAttachments == persistedAttachments || chat.draftAttachments == editorAttachments)
    }
}




public enum ChatEditDisposition: String, Codable, Sendable { case proposed, applied, dismissed }

public struct ChatDeletionRequest: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable { case pending, deleted, kept }

    public let version: ChatCardVersion
    public let front: String
    public let back: String
    public internal(set) var state: State = .pending
    public var id: UUID { version.cardID }

    init(version: ChatCardVersion, card: Card) {
        self.version = version
        self.front = card.front
        self.back = card.back
    }
}

public struct ChatAttachment: Codable, Equatable, Identifiable, Sendable {
    public static let maximumImageBytes = 5 * 1_024 * 1_024
    public static let maximumSelectionBytes = 10 * 1_024 * 1_024
    public static let maximumTextBytes = 64 * 1_024
    public static let maximumTextSelectionBytes = 128 * 1_024
    public var id: UUID
    public var filename: String
    public var mediaType: String
    public var byteCount: Int
    public var sha256: String
    public var wordCount: Int?
    public var isText: Bool { mediaType == "text/plain" }
    public var relativePath: String {
        let ext = isText ? "txt" : (mediaType == "image/jpeg" ? "jpg" : "png")
        return "chat-attachments/\(id.uuidString).\(ext)"
    }

    public init(id: UUID = UUID(), filename: String, mediaType: String, byteCount: Int, sha256: String, wordCount: Int? = nil) {
        self.id = id; self.filename = filename; self.mediaType = mediaType
        self.byteCount = byteCount; self.sha256 = sha256; self.wordCount = wordCount
    }

    public static func validateSelection(_ attachments: [ChatAttachment]) throws {
        guard Set(attachments.map(\.id)).count == attachments.count else {
            throw LibraryError.invalid("A file is attached more than once.")
        }
        var imageBytes = 0
        var textBytes = 0
        for attachment in attachments {
            guard attachment.sha256.count == 64,
                  attachment.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw LibraryError.invalid("An attachment has invalid metadata.")
            }
            if attachment.isText {
                guard (1...maximumTextBytes).contains(attachment.byteCount),
                      let words = attachment.wordCount, (1...attachment.byteCount).contains(words) else {
                    throw LibraryError.invalid("Pasted text must be nonempty and at most 64 KiB per attachment.")
                }
                textBytes += attachment.byteCount
                guard textBytes <= maximumTextSelectionBytes else {
                    throw LibraryError.invalid("Pasted text must total at most 128 KiB per message.")
                }
            } else {
                guard ["image/png", "image/jpeg"].contains(attachment.mediaType),
                      (1...maximumImageBytes).contains(attachment.byteCount), attachment.wordCount == nil else {
                    throw LibraryError.invalid("Images must be PNG or JPEG, at most 5 MiB each, with valid attachment metadata.")
                }
                imageBytes += attachment.byteCount
                guard imageBytes <= maximumSelectionBytes else {
                    throw LibraryError.invalid("Attached images must total at most 10 MiB per message.")
                }
            }
        }
    }
}
