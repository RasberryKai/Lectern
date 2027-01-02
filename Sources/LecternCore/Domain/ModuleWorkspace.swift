import Foundation

public struct ModuleLook: Codable, Equatable, Sendable {
    public enum Colour: String, Codable, CaseIterable, Sendable {
        case indigo, teal, plum, clay, ochre, rose, slate, olive
    }
    public enum Icon: String, Codable, CaseIterable, Sendable {
        case ledger, curve, scales, circles, speech, globe, chart, flask, code, sigma, leaf, book
    }
    public enum Picture: String, Codable, CaseIterable, Sendable {
        case icon, book, notebook, binder, cards, stack, clipboard
    }
    public var colour: Colour
    public var icon: Icon
    public var picture: Picture = .icon

    public init(name: String) {
        let matches: [(String, Icon, Colour)] = [
            ("math", .curve, .indigo), ("accounting", .ledger, .teal),
            ("psychology", .circles, .plum), ("law", .scales, .clay),
            ("language", .speech, .ochre), ("geography", .globe, .rose), ("politics", .globe, .rose)
        ]
        let match = matches.first { name.localizedCaseInsensitiveContains($0.0) }
        icon = match?.1 ?? .book
        colour = match?.2 ?? .indigo
    }
}

public struct PracticeFile: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case exam = "Exam", exercises = "Exercises", other = "Other" }
    public struct Note: Codable, Equatable, Sendable {
        public let page: Int
        public let text: String
    }
    public struct Question: Codable, Equatable, Sendable {
        public let page: Int
        public let text, type: String
        public var marks: Int? = nil
    }
    public var id = UUID()
    public let name: String
    public var kind: Kind
    public internal(set) var questions: [Question]
    public let pageCount: Int
    public let digest: String
    // Optional indexes keep old workspaces readable and make switching back local.
    var notes: [Note]?
    var savedQuestions: [Question]?
    // Zero-based positions in the immutable question index. Kept out of question prompts and digests.
    var layouts: [Int: ExerciseLayout]?
    struct Review: Codable, Equatable, Sendable {
        var figures: [Int: [PracticeFigure]]?
        var version = 1
        var completed = 0
        var finished = false
        var missing = false
        var raw = Set<Int>()
        var needsPage = Set<Int>()
        var uncertain = Set<Int>()
    }
    var review: Review?
    public var needsPreparation: Bool { kind == .exercises && review == nil && !questions.isEmpty }
    public var interrupted: Bool { kind == .exercises && review?.finished == false }
    public var reviewLabel: String? {
        guard kind == .exercises, let review else { return nil }
        if !review.finished { return "Check incomplete" }
        if review.missing { return "Possible missing questions · check PDF" }
        if !review.uncertain.isEmpty { return "Check original PDF" }
        return "Practice ready"
    }
    public var formattedCount: Int {
        layouts?.filter { index, layout in
            questions.indices.contains(index) && layout.project(questions[index]) != nil
        }.count ?? 0
    }

    public var supplementalNotes: [Note] { kind == .other ? notes ?? [] : [] }
    var validIndex: Bool {
        guard pageCount > 0 else { return false }
        if kind == .other {
            return questions.isEmpty && !supplementalNotes.isEmpty && supplementalNotes.allSatisfy {
                (1...pageCount).contains($0.page) && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        return questions.allSatisfy { (1...pageCount).contains($0.page) && !$0.text.isEmpty }
    }
}

public struct ModuleWorkspace: Codable, Equatable, Sendable {
    package var batch: ImportBatch?
    public internal(set) var revision = 0
    public internal(set) var files: [PracticeFile] = []
    struct FileConversion: Codable, Equatable, Sendable {
        var lectureID: UUID
        var originalFile: PracticeFile
        var originalPosition: Int
        var originalSlot: Int?
    }
    var fileConversions: [UUID: FileConversion]?
    // Upload Undo retains indexes and PDF blobs for recovery; fresh imports use new IDs.
    var undoneUploadFiles: [UUID: PracticeFile]?
    public internal(set) var map: TopicMap?
    // Share the Ask AI transcript with the map without making an empty map appear generated.
    var unmappedChat: TopicMap?
    package var conversation: TopicMap {
        get { map ?? unmappedChat ?? TopicMap() }
        set {
            if map != nil { map = newValue }
            else { unmappedChat = newValue }
        }
    }

    mutating func installMap(_ next: TopicMap) {
        var next = next
        if let chat = unmappedChat, !chat.messages.isEmpty || !chat.earlierChats.isEmpty {
            // Undoing deletion restores the old map. Keep a conversation started in
            // the meantime active, with the old map's conversation in History.
            next.openChat(nil)
            next.messages = chat.messages
            next.savedChats = chat.earlierChats + next.earlierChats
            next.chatUpdatedAt = chat.chatUpdatedAt
            next.noteReceipts = chat.noteReceipts
            next.fileReceipts = chat.fileReceipts
            next.linkedSources = chat.linkedSources
            next.questionPrompt = chat.questionPrompt
            next.submittedAnswer = chat.submittedAnswer
            next.skippedAnswers = chat.skippedAnswers
        }
        unmappedChat = nil
        map = next
    }

    mutating func recordAnswer(_ question: String, _ answer: String, sources: ChatSources, prompt: ChatQuestion? = nil) {
        var chat = conversation
        chat.discardRedo()
        chat.appendTurn(question, reply: answer, prompt: prompt)
        chat.linkedSources = sources.isEmpty ? nil : sources
        conversation = chat
    }
    public internal(set) var practice: PracticeRecord?
    var partEdits: [UUID: PartOverlay]?
    var variants: [PracticeVariant]?
    var practiceOptions: PracticeSettings?
    package var practiceSettings: PracticeSettings { practiceOptions ?? PracticeSettings() }
    var cache: [String: [TopicMap.Skill]] = [:]
    // Exclusions keep future uploads selected without migrating existing libraries.
    var excludedLectures: Set<UUID>?
    public var excluded: Set<UUID> { excludedLectures ?? [] }

    struct DeletedMap: Codable, Equatable, Sendable {
        let map: TopicMap
        let cache: [String: [TopicMap.Skill]]
        let excluded: Set<UUID>
    }
    var deleted: DeletedMap?
    package func needsMatching(_ file: PracticeFile) -> Bool {
        map != nil && map?.material[file.id] == nil
    }
    public var canRestoreMap: Bool { deleted != nil }
    public init() {}

    public mutating func takeExplanation(for id: UUID, from result: ModuleWorkspace) {
        guard let source = result.map, let current = map,
              let i = current.topics.firstIndex(where: { $0.id == id }),
              current.sameInputs(current.topics[i], as: source) else { return }
        map?.contents.topics[i].detail = source.topics.first { $0.id == id }?.detail
    }
}
