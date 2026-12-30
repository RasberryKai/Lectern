import Foundation

public struct Module: Codable, Equatable, Identifiable, Sendable {
    public static let maximumPlannedLectureCount = 10_000
    public var id: UUID
    public var name: String
    public var look: ModuleLook
    public var instructions: String
    var knowledge = ModuleKnowledge()
    public var lectureIDs: [UUID]
    /// One-based positions for imported lectures; gaps remain empty planned slots.
    public var lectureSlots: [UUID: Int] = [:]
    public var plannedLectureCount: Int
    /// Manual statuses for empty, one-based planned slots. Imported lectures own their override.
    public var slotStatusOverrides: [Int: LectureProgressStatus] = [:]
    public var examDate: ExamDate?
    public var archivedAt: Date?
    public var isArchived: Bool { archivedAt != nil }
    public init(id: UUID = UUID(), name: String, instructions: String = "", lectureIDs: [UUID] = [], plannedLectureCount: Int? = nil, examDate: ExamDate? = nil, archivedAt: Date? = nil) {
        self.look = ModuleLook(name: name)
        self.id = id; self.name = name; self.instructions = instructions; self.lectureIDs = lectureIDs
        self.plannedLectureCount = plannedLectureCount ?? lectureIDs.count; self.examDate = examDate; self.archivedAt = archivedAt
    }
    private enum CodingKeys: String, CodingKey { case id, name, look, instructions, knowledge, lectureIDs, lectureSlots, plannedLectureCount, slotStatusOverrides, examDate, archivedAt }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        look = try values.decodeIfPresent(ModuleLook.self, forKey: .look) ?? ModuleLook(name: name)
        instructions = try values.decode(String.self, forKey: .instructions)
        knowledge = try values.decodeIfPresent(ModuleKnowledge.self, forKey: .knowledge) ?? ModuleKnowledge()
        lectureIDs = try values.decode([UUID].self, forKey: .lectureIDs)
        lectureSlots = try values.decodeIfPresent([UUID: Int].self, forKey: .lectureSlots) ?? [:]
        plannedLectureCount = try values.decodeIfPresent(Int.self, forKey: .plannedLectureCount) ?? lectureIDs.count
        slotStatusOverrides = try values.decodeIfPresent([Int: LectureProgressStatus].self, forKey: .slotStatusOverrides) ?? [:]
        examDate = try values.decodeIfPresent(ExamDate.self, forKey: .examDate)
        archivedAt = try values.decodeIfPresent(Date.self, forKey: .archivedAt)
        guard (0...Self.maximumPlannedLectureCount).contains(plannedLectureCount) else { throw DecodingError.dataCorruptedError(forKey: .plannedLectureCount, in: values, debugDescription: "Planned lecture count must be between 0 and \(Self.maximumPlannedLectureCount).") }
        guard slotStatusOverrides.allSatisfy({ $0.key > 0 && $0.key <= plannedLectureCount && $0.value != .notImported }) else {
            throw DecodingError.dataCorruptedError(forKey: .slotStatusOverrides, in: values, debugDescription: "Manual statuses must refer to planned slots. Use Automatic for Not imported.")
        }
        guard Set(lectureSlots.keys).isSubset(of: Set(lectureIDs)),
              Set(lectureSlots.values).count == lectureSlots.count,
              lectureSlots.values.allSatisfy({ (1...Self.maximumPlannedLectureCount).contains($0) }) else {
            throw DecodingError.dataCorruptedError(forKey: .lectureSlots, in: values, debugDescription: "Imported lecture slots must be unique and within the lecture limit.")
        }
    }

    /// Older libraries used contiguous imported rows. Resolve those without moving explicit slots.
    public func resolvedLectureSlots(for activeIDs: [UUID]) -> [UUID: Int] {
        let active = Set(activeIDs)
        var slots = lectureSlots.filter { active.contains($0.key) }
        var occupied = Set(slots.values)
        var next = 1
        for id in activeIDs where slots[id] == nil {
            while occupied.contains(next) { next += 1 }
            slots[id] = next
            occupied.insert(next)
        }
        return slots
    }

    /// A permutation fills only the already occupied positions. Archived lectures stay
    /// in the identity list and planned gaps keep their own status overrides.
    func orderedSlots(for activeOrder: [UUID]) throws -> [UUID: Int] {
        let positions = lectureSlots.values.sorted()
        guard activeOrder.count == positions.count, Set(activeOrder) == Set(lectureSlots.keys),
              Set(positions).count == positions.count,
              positions.allSatisfy({ $0 > 0 && $0 <= plannedLectureCount && $0 <= Self.maximumPlannedLectureCount }) else {
            throw LibraryError.invalid("Include each imported lecture in this module exactly once.")
        }
        return Dictionary(uniqueKeysWithValues: zip(activeOrder, positions))
    }

    public var nextImportSlot: Int? {
        let occupied = Set(lectureSlots.values)
        return (1...Self.maximumPlannedLectureCount).first {
            !occupied.contains($0) && slotStatusOverrides[$0] != .done
        }
    }
}
public struct SlideState: Codable, Equatable, Identifiable, Sendable {
    public var pageIndex: Int
    public var isSelected: Bool
    public var note: String
    public var id: Int { pageIndex }
    public init(pageIndex: Int, isSelected: Bool = true, note: String = "") { self.pageIndex = pageIndex; self.isSelected = isSelected; self.note = note }
}
public enum SlideFilter: String, Codable, CaseIterable, Sendable { case all, selected }
public enum ThumbnailSize: String, Codable, CaseIterable, Sendable { case compact, regular, large }
public enum ReviewFilter: String, Codable, CaseIterable, Sendable { case all, unreviewed, good, bad, needsAdjustment, aiFlagged, proposals }
public enum LectureMode: String, Codable, Sendable { case prepare, coverage, review }
public struct ViewPreferences: Codable, Equatable, Sendable {
    public var focusedPageIndex: Int?
    public var inspectorVisible: Bool
    public var sidebarVisible: Bool
    public var thumbnailSize: ThumbnailSize
    public var filter: SlideFilter
    public var selectedCardID: UUID?
    public var reviewFilter: ReviewFilter
    public var mode: LectureMode
    /// Coverage shows each card's back under its front.
    public var coverageShowsBacks: Bool
    public init(focusedPageIndex: Int? = nil, inspectorVisible: Bool = true, sidebarVisible: Bool = true, thumbnailSize: ThumbnailSize = .regular, filter: SlideFilter = .all, selectedCardID: UUID? = nil, reviewFilter: ReviewFilter = .all, mode: LectureMode = .prepare, coverageShowsBacks: Bool = false) {
        self.focusedPageIndex = focusedPageIndex; self.inspectorVisible = inspectorVisible; self.sidebarVisible = sidebarVisible; self.thumbnailSize = thumbnailSize; self.filter = filter; self.selectedCardID = selectedCardID; self.reviewFilter = reviewFilter; self.mode = mode; self.coverageShowsBacks = coverageShowsBacks
    }
    private enum CodingKeys: String, CodingKey { case focusedPageIndex, inspectorVisible, sidebarVisible, thumbnailSize, filter, selectedCardID, reviewFilter, mode, coverageShowsBacks }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        focusedPageIndex = try c.decodeIfPresent(Int.self, forKey: .focusedPageIndex)
        inspectorVisible = try c.decode(Bool.self, forKey: .inspectorVisible)
        sidebarVisible = try c.decode(Bool.self, forKey: .sidebarVisible)
        thumbnailSize = try c.decode(ThumbnailSize.self, forKey: .thumbnailSize)
        filter = try c.decode(SlideFilter.self, forKey: .filter)
        selectedCardID = try c.decodeIfPresent(UUID.self, forKey: .selectedCardID)
        let savedReviewFilter = try c.decode(ReviewFilter.self, forKey: .reviewFilter)
        reviewFilter = savedReviewFilter == .needsAdjustment ? .unreviewed : savedReviewFilter
        // A mode this build doesn't know (written by a newer one) must not make the lecture unreadable.
        mode = (try? c.decode(LectureMode.self, forKey: .mode)) ?? .prepare
        // Lectures saved before Coverage existed have no key.
        coverageShowsBacks = try c.decodeIfPresent(Bool.self, forKey: .coverageShowsBacks) ?? false
    }
    public static let `default` = ViewPreferences()
}
public enum RevisionAuthor: String, Codable, Sendable { case ai, user }
public struct CardRevision: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var front: String
    public var back: String
    public var author: RevisionAuthor
    public var reason: String?
    public var solve: SolveDraft? = nil
    public var at: Date
    public init(id: UUID = UUID(), front: String, back: String, author: RevisionAuthor = .user, reason: String? = nil, at: Date = Date()) { self.id = id; self.front = front; self.back = back; self.author = author; self.reason = reason; self.at = at }
}
public enum CardOrigin: Codable, Equatable, Sendable { case generated(jobID: UUID), manual, splitFrom(cardID: UUID) }
public struct ExportMark: Codable, Equatable, Sendable {
    public var revisionID: UUID
    public var date: Date
    public init(revisionID: UUID, date: Date = Date()) { self.revisionID = revisionID; self.date = date }
}
public enum CardIssueKind: String, Codable, Sendable { case importSyntax, emptySide, invalidSource, unresolvedMath, invalidSolve }
public struct CardIssue: Codable, Equatable, Sendable {
    public var kind: CardIssueKind
    public var message: String
    public init(kind: CardIssueKind, message: String) { self.kind = kind; self.message = message }
}
public struct CardDraft: Codable, Equatable, Sendable {
    public var front: String
    public var back: String
    public var sourcePages: [Int]
    public var flag: String?
    public var learningPointID: UUID? = nil
    public var solve: SolveDraft? = nil
    public init(front: String, back: String, sourcePages: [Int] = [], flag: String? = nil, learningPointID: UUID? = nil, solve: SolveDraft? = nil) {
        self.front = front; self.back = back; self.sourcePages = sourcePages; self.flag = flag; self.learningPointID = learningPointID; self.solve = solve
    }
}
public enum ProposalState: String, Codable, Sendable { case pending, ready, failed }
public struct Proposal: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var jobID: UUID
    public var baseRevisionID: UUID
    public var cards: [CardDraft]
    public var rationale: String
    public var state: ProposalState
    public var allowedSourcePages: [Int]?
    public init(id: UUID = UUID(), jobID: UUID, baseRevisionID: UUID, cards: [CardDraft] = [], rationale: String = "", state: ProposalState = .ready, allowedSourcePages: [Int]? = nil) { self.allowedSourcePages = allowedSourcePages; self.id = id; self.jobID = jobID; self.baseRevisionID = baseRevisionID; self.cards = cards; self.rationale = rationale; self.state = state }
}
public struct Card: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var sourcePages: [Int]
    public var front: String
    public var back: String
    public var verdict: CardVerdict
    public var feedback: String
    public var flag: String?
    public var issue: CardIssue?
    public var mathInterpretations: [String: MathInterpretation]
    public var history: [CardRevision]
    public var proposal: Proposal?
    public var origin: CardOrigin
    /// Explicit set membership when it differs from, or cannot be recovered from, card origin.
    public var supersededBy: [UUID]?
    public var exported: ExportMark?
    /// Explicit job scope is retained so invalid model citations are never silently discarded.
    public var allowedSourcePages: [Int]?
    /// The chat learning point this card was written from.
    public var learningPointID: UUID? = nil
    public var solve: SolveCard? = nil
    var hasApprovedSolve: Bool? = nil
    /// A confirmed replacement keeps the card ID and selects a new history for Study.
    var solveStudyScheduleID: UUID? = nil
    public var studyScheduleID: UUID? { solve == nil ? nil : solveStudyScheduleID }
    public init(id: UUID = UUID(), sourcePages: [Int] = [], front: String, back: String, verdict: CardVerdict = .unreviewed, feedback: String = "", flag: String? = nil, issue: CardIssue? = nil, mathInterpretations: [String: MathInterpretation] = [:], history: [CardRevision]? = nil, proposal: Proposal? = nil, origin: CardOrigin = .manual, supersededBy: [UUID]? = nil, exported: ExportMark? = nil, allowedSourcePages: [Int]? = nil) {
        self.id = id; self.sourcePages = sourcePages; self.front = front; self.back = back; self.verdict = verdict; self.feedback = feedback; self.flag = flag; self.issue = issue; self.mathInterpretations = mathInterpretations; self.history = history ?? [CardRevision(front: front, back: back, author: origin == .manual ? .user : .ai)]; self.proposal = proposal; self.origin = origin; self.supersededBy = supersededBy; self.exported = exported; self.allowedSourcePages = allowedSourcePages
    }
    public var currentRevisionID: UUID? { history.last?.id }
    public var isVisibleFlashcard: Bool { solve == nil && !isSuperseded }
    public var isSuperseded: Bool { supersededBy != nil }
    public var changedSinceExport: Bool { exported.map { $0.revisionID != currentRevisionID } ?? false }
    public var proposalIsStale: Bool { proposal.map { $0.baseRevisionID != currentRevisionID } ?? false }
    /// Provenance for chat receipts, independent of whether the card cites a slide.
    public var creationRunID: UUID? = nil
    public var requiresSourcePages: Bool {
        // Earlier builds stored self-contained solve exercises without source slides.
        guard solve == nil else { return false }
        switch origin {
        case .manual: return false
        case .generated: return true
        case .splitFrom: return allowedSourcePages?.isEmpty != true
        }
    }
    public var canBeApproved: Bool {
        guard issue == nil, (!requiresSourcePages || !sourcePages.isEmpty),
              sourcePages.allSatisfy({ $0 > 0 && (allowedSourcePages?.contains($0) ?? true) }),
              !front.solveTrimmed.isEmpty, !back.solveTrimmed.isEmpty else { return false }
        if let solve { return solve.hasValidDraftAndCaseIDs }
        return [front, back].allSatisfy { (try? FlashcardMathFormatter.formatForAnki($0, interpretations: mathInterpretations)) != nil }
    }

    var verifiedSolveExample: SolveCase? {
        solve?.availableCases(excluding: []).first
    }

    mutating func setSolveDraft(_ draft: SolveDraft?) throws {
        guard let draft else { solve = nil; return }
        guard let validated = draft.validated else {
            throw LectureError.invalidMetadata("The solve exercise is missing a valid question, answer key, or explanation.")
        }
        front = validated.sample.prompt
        back = validated.sample.explanation
        guard solve?.draft != validated else { return }
        var replacement = SolveCard(draft: validated)
        let formerCases = solve?.cases ?? []
        let signature = validated.sample.signature
        let match = formerCases.firstIndex { $0.content.signature == signature }
        for (index, var former) in formerCases.enumerated() {
            if index == match {
                // A revised key or explanation does not make the same exercise unseen.
                var sample = replacement.cases[0]
                sample.id = former.id
                sample.retired = former.retired && former.content == sample.content
                replacement.cases[0] = sample
            } else {
                former.retired = true
                replacement.cases.append(former)
            }
        }
        solve = replacement
    }
}
public enum ThreadContext: Codable, Equatable, Hashable, Sendable { case none, slide, neighbours(Int), lecture }
public enum FlashcardContext: String, Codable, CaseIterable, Sendable { case none, all, current }
public enum MessageRole: String, Codable, Sendable { case user, assistant }

public struct ChatWebSource: Codable, Equatable, Sendable {
    public let url: URL
    public internal(set) var title: String?

    public init?(_ rawURL: String, title: String? = nil) {
        guard let url = URL(string: rawURL), Self.isWebURL(url) else { return nil }
        self.url = url
        self.title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var destination: URL? { Self.isWebURL(url) ? url : nil }
    public var host: String { url.host ?? "" }

    private static func isWebURL(_ url: URL) -> Bool {
        ["https", "http"].contains(url.scheme?.lowercased() ?? "")
            && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }
}

public struct ChatWebReceipt: Codable, Equatable, Sendable {
    public let searched: Bool
    public internal(set) var sources: [ChatWebSource]

    /// Answer links supply display labels only for destinations confirmed by the provider.
    func labeled(from answer: String) -> Self {
        guard !sources.isEmpty, let markdown = try? AttributedString(markdown: answer) else { return self }
        var labels: [URL: String] = [:]
        var previousURL: URL?
        for run in markdown.runs {
            if let url = run.link {
                let text = String(markdown.characters[run.range])
                if previousURL == url { labels[url, default: ""] += text }
                else if labels[url] == nil { labels[url] = text }
            }
            previousURL = run.link
        }
        var receipt = self
        for index in receipt.sources.indices where receipt.sources[index].title?.isEmpty != false {
            let url = receipt.sources[index].url
            let title = labels[url]?.trimmingCharacters(in: .whitespacesAndNewlines)
            if title?.isEmpty == false { receipt.sources[index].title = title }
        }
        return receipt
    }
}

public struct ChatMessage: Codable, Equatable, Identifiable, Sendable {
    private enum CodingKeys: String, CodingKey { case id, role, text, noteReceipt, questionPrompt, skippedQuestion, citedPages, at, editJobID, attachments, sourceLectures, sourceReceipt, studyFocusLabel, webReceipt, context, read, quiz, stopped, searchedLecture, pendingEdits, conflictingCardIDs, createdCardIDs, deletionRequests, clicked, suggestion }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); role = try c.decode(MessageRole.self, forKey: .role); text = try c.decode(String.self, forKey: .text)
        noteReceipt = try c.decodeIfPresent(ModuleNoteReceipt.self, forKey: .noteReceipt)
        questionPrompt = try c.decodeIfPresent(ChatQuestion.self, forKey: .questionPrompt)
        skippedQuestion = try c.decodeIfPresent(Bool.self, forKey: .skippedQuestion)
        citedPages = try c.decodeIfPresent([Int].self, forKey: .citedPages) ?? []; at = try c.decode(Date.self, forKey: .at); editJobID = try c.decodeIfPresent(UUID.self, forKey: .editJobID)
        attachments = try c.decodeIfPresent([ChatAttachment].self, forKey: .attachments) ?? []
        sourceLectures = try c.decodeIfPresent([ChatSourceLecture].self, forKey: .sourceLectures)
        sourceReceipt = try c.decodeIfPresent(ChatSourceReceipt.self, forKey: .sourceReceipt)
        studyFocusLabel = try c.decodeIfPresent(String.self, forKey: .studyFocusLabel)
        webReceipt = try c.decodeIfPresent(ChatWebReceipt.self, forKey: .webReceipt)
        context = try c.decodeIfPresent([ContextRef].self, forKey: .context) ?? []; read = try c.decodeIfPresent([ContextRef].self, forKey: .read) ?? []; quiz = try c.decodeIfPresent([QuizItem].self, forKey: .quiz) ?? []; stopped = try c.decodeIfPresent(Bool.self, forKey: .stopped) ?? false
        searchedLecture = try c.decodeIfPresent(Bool.self, forKey: .searchedLecture) ?? false
        createdCardIDs = try c.decodeIfPresent([UUID].self, forKey: .createdCardIDs)
        pendingEdits = try c.decodeIfPresent([ChatCardEdit].self, forKey: .pendingEdits) ?? []; conflictingCardIDs = try c.decodeIfPresent([UUID].self, forKey: .conflictingCardIDs) ?? []
        deletionRequests = try c.decodeIfPresent([ChatDeletionRequest].self, forKey: .deletionRequests)
        clicked = try c.decodeIfPresent(Bool.self, forKey: .clicked) ?? false
        suggestion = try c.decodeIfPresent(CardSuggestion.self, forKey: .suggestion)
    }

    public var id: UUID
    public var noteReceipt: ModuleNoteReceipt? = nil
    public var questionPrompt: ChatQuestion?
    public var skippedQuestion: Bool?
    public var role: MessageRole
    public var text: String
    public var citedPages: [Int]
    public var at: Date
    public var attachments: [ChatAttachment] = []
    public var sourceLectures: [ChatSourceLecture]? = nil
    public var sourceReceipt: ChatSourceReceipt? = nil
    public var studyFocusLabel: String? = nil
    public var webReceipt: ChatWebReceipt? = nil
    public var context: [ContextRef] = []
    public var read: [ContextRef] = []
    public var quiz: [QuizItem] = []
    public var stopped: Bool = false
    public var searchedLecture: Bool = false
    public var createdCardIDs: [UUID]? = nil
    public var pendingEdits: [ChatCardEdit] = []
    public internal(set) var deletionRequests: [ChatDeletionRequest]? = nil
    public var conflictingCardIDs: [UUID] = []
    public var editJobID: UUID? = nil
    /// The student marked this answer as the explanation that worked.
    public var clicked: Bool = false
    /// A Review-chat recommendation to change or add a card, judged after the student reacted.
    public var suggestion: CardSuggestion? = nil
    public init(id: UUID = UUID(), role: MessageRole, text: String, citedPages: [Int] = [], at: Date = Date()) { self.id = id; self.role = role; self.text = text; self.citedPages = citedPages; self.at = at }
}
public enum LearningPointKind: String, Codable, CaseIterable, Sendable {
    /// The student restated it and the AI confirmed it, or the student corrected the AI and was right.
    case ownWords
    /// The student believed something wrong and the chat corrected it.
    case misconception
    /// An explanation that landed: clicked, or followed by a move to something new.
    case understood
}
public struct LearningPointEvidence: Codable, Equatable, Sendable {
    public var messageID: UUID
    public var quote: String
    public init(messageID: UUID, quote: String) { self.messageID = messageID; self.quote = quote }
}
/// The card a learning point proposes. Sources are the point's pages.
public struct LearningPointDraft: Codable, Equatable, Sendable {
    public var front: String
    public var back: String
    /// Set when the point improves an existing card instead of adding a new one.
    public var replacesCardID: UUID? = nil
    public init(front: String, back: String, replacesCardID: UUID? = nil) { self.front = front; self.back = back; self.replacesCardID = replacesCardID }
}
public struct LearningPoint: Codable, Equatable, Identifiable, Sendable {
    public static let maximumWords = 30
    public static let maximumActivePerSlide = 3
    public var id: UUID
    public var text: String
    public var pages: [Int]
    public var included: Bool
    public var usedBy: [UUID]
    /// False while the point waits in the chat drawer for the student to keep or drop it.
    /// Points saved before the drawer existed decode as reviewed, so they don't all resurface at once.
    public var reviewed: Bool
    /// Nil on points extracted before per-concept extraction.
    public var kind: LearningPointKind? = nil
    /// Confused follow-ups before the explanation landed.
    public var difficulty: Int? = nil
    public var evidence: [LearningPointEvidence]? = nil
    public var draft: LearningPointDraft? = nil
    /// Cards that test this point, added from the drawer or written by Generate.
    public var cardIDs: [UUID]? = nil
    /// The last message of the discussion this point closed; the chat marks the end of the concept there.
    public var episodeEndMessageID: UUID? = nil
    public init(id: UUID = UUID(), text: String, pages: [Int] = [], included: Bool = true, usedBy: [UUID] = [], reviewed: Bool = false) { self.id = id; self.text = text; self.pages = pages; self.included = included; self.usedBy = usedBy; self.reviewed = reviewed }
    private enum CodingKeys: String, CodingKey { case id, text, pages, included, usedBy, reviewed, kind, difficulty, evidence, draft, cardIDs, episodeEndMessageID }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); text = try c.decode(String.self, forKey: .text); pages = try c.decode([Int].self, forKey: .pages)
        included = try c.decode(Bool.self, forKey: .included); usedBy = try c.decode([UUID].self, forKey: .usedBy)
        reviewed = try c.decodeIfPresent(Bool.self, forKey: .reviewed) ?? true
        kind = try? c.decodeIfPresent(LearningPointKind.self, forKey: .kind)
        difficulty = try c.decodeIfPresent(Int.self, forKey: .difficulty)
        evidence = try c.decodeIfPresent([LearningPointEvidence].self, forKey: .evidence)
        draft = try c.decodeIfPresent(LearningPointDraft.self, forKey: .draft)
        cardIDs = try c.decodeIfPresent([UUID].self, forKey: .cardIDs)
        episodeEndMessageID = try c.decodeIfPresent(UUID.self, forKey: .episodeEndMessageID)
    }
    /// Waiting in the drawer as a card draft the student hasn't added or skipped.
    public var isPendingDraft: Bool { included && !reviewed && draft != nil && (cardIDs ?? []).isEmpty }
    public static func wordCount(_ text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
}
public enum CardSuggestionState: String, Codable, Sendable { case pending, applied, dismissed }
/// A Review-chat recommendation: change the discussed card, or add one, because an explanation landed.
public struct CardSuggestion: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var reason: String
    /// Set for an edit; nil for a new card.
    public var cardID: UUID?
    public var baseRevisionID: UUID?
    public var front: String
    public var back: String
    public var sourcePages: [Int]
    public var state: CardSuggestionState
    public var createdCardID: UUID? = nil
    public init(id: UUID = UUID(), reason: String, cardID: UUID? = nil, baseRevisionID: UUID? = nil, front: String, back: String, sourcePages: [Int] = [], state: CardSuggestionState = .pending) {
        self.id = id; self.reason = reason; self.cardID = cardID; self.baseRevisionID = baseRevisionID; self.front = front; self.back = back; self.sourcePages = sourcePages; self.state = state
    }
    public var isEdit: Bool { cardID != nil }
}
public struct SlideThread: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var anchorPage: Int
    public var context: ThreadContext
    public var flashcardContext: FlashcardContext? = nil
    public var messages: [ChatMessage]
    public var learningPoints: [LearningPoint]
    public init(id: UUID = UUID(), anchorPage: Int, context: ThreadContext = .neighbours(1), messages: [ChatMessage] = [], learningPoints: [LearningPoint] = []) { self.id = id; self.anchorPage = anchorPage; self.context = context; self.messages = messages; self.learningPoints = learningPoints }
}
public enum JobKind: String, Codable, CaseIterable, Sendable { case generate, revise, ask, chat, distil }
public enum JobState: String, Codable, Sendable { case running, succeeded, failed, cancelled, interrupted }
public enum AIBackend: String, Codable, CaseIterable, Sendable { case claudeCLI, messagesAPI, codexCLI }
public struct AIUsage: Codable, Equatable, Sendable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var costUSD: Double?
    public var cacheCreationInputTokens: Int?
    public var cacheReadInputTokens: Int?
    public init(inputTokens: Int = 0, outputTokens: Int = 0, costUSD: Double? = nil, cacheCreationInputTokens: Int? = nil, cacheReadInputTokens: Int? = nil) { self.inputTokens = inputTokens; self.outputTokens = outputTokens; self.costUSD = costUSD; self.cacheCreationInputTokens = cacheCreationInputTokens; self.cacheReadInputTokens = cacheReadInputTokens }
}
public struct ChatCardVersion: Codable, Equatable, Sendable {
    public var cardID: UUID
    public var revisionID: UUID
    public var verdict: CardVerdict? = nil
    public var mathInterpretations: [String: MathInterpretation]? = nil
    public init(cardID: UUID, revisionID: UUID, verdict: CardVerdict? = nil,
                mathInterpretations: [String: MathInterpretation]? = nil) {
        self.cardID = cardID; self.revisionID = revisionID
        self.verdict = verdict; self.mathInterpretations = mathInterpretations
    }
    public func matches(_ card: Card) -> Bool {
        card.id == cardID && !card.isSuperseded && card.currentRevisionID == revisionID &&
            (verdict == nil || verdict == card.verdict) &&
            (mathInterpretations == nil || mathInterpretations == card.mathInterpretations)
    }
}
public struct ChatEditUndo: Codable, Equatable, Sendable {
    public var cardID: UUID
    public var appliedRevisionID: UUID
    public var front: String
    public var back: String
    public var verdict: CardVerdict
    public var mathInterpretations: [String: MathInterpretation]
    public var appliedVerdict: CardVerdict? = nil
    public var appliedMathInterpretations: [String: MathInterpretation]? = nil
    public var solve: SolveCard? = nil
    public var appliedSolve: SolveCard? = nil
    var priorSolveStudyScheduleID: UUID? = nil
    var priorSolveApproval: Bool? = nil
    public func matches(_ card: Card) -> Bool {
        let solveMatches: Bool
        if card.studyScheduleID == appliedRevisionID, let current = card.solve, let appliedSolve {
            // Background refill can append cases without changing the approved replacement.
            solveMatches = current.draft == appliedSolve.draft && current.cases.starts(with: appliedSolve.cases)
        } else {
            solveMatches = card.solve == appliedSolve
        }
        return card.id == cardID && !card.isSuperseded && card.currentRevisionID == appliedRevisionID &&
            card.verdict == (appliedVerdict ?? (verdict == .good ? .unreviewed : verdict)) &&
            card.mathInterpretations == (appliedMathInterpretations ?? [:]) &&
            solveMatches
    }
}
public struct Job: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: JobKind
    public var pages: [Int]
    public var inputHash: String
    public var rulesVersion: String
    public var backend: AIBackend
    public var state: JobState
    public var error: String?
    public var usage: AIUsage?
    public var startedAt: Date
    public var finishedAt: Date?
    public var targetCardID: UUID?
    public var threadID: UUID?
    public var baseRevisionID: UUID?
    public var prompt: String
    public var model: String
    public var isLectureChat: Bool? = nil
    /// Creation is available in both lecture modes. Preserve the mode for learning-point extraction.
    public var isPrepareChat: Bool? = nil
    public var allowsCardCreation: Bool? = nil
    public var isCardRun: Bool? = nil
    /// Drives progress presentation only. Authorization and validation remain in the provider contract.
    public static func requestsCards(_ question: String) -> Bool {
        let text = question.lowercased()
        return text.range(of: #"\b(make|add|generate|write|create|build|turn|erstelle|mach|schreib)\b.{0,100}\b(flash\s*cards?|cards?|karteikarten?|karten?)\b"#, options: .regularExpression) != nil
    }
    public var runsCardCreation: Bool { kind == .generate || isCardRun == true }
    public var creationSkips: [SkippedSlide]? = nil
    /// Study edits retain an approved card's review status when the job applies.
    var preservesCardApproval: Bool? = nil
    public internal(set) var studyEditTarget: StudyEditTarget? = nil
    public var chatEdits: [ChatCardEdit]? = nil
    public var chatEditDisposition: ChatEditDisposition? = nil
    public var chatCardVersions: [ChatCardVersion]? = nil
    /// One-based card numbering in the original chat request.
    public var chatCitationCardIDs: [UUID]? = nil
    public var chatDiagnosticAttemptID: String? = nil
    public var chatEditUndo: [ChatEditUndo]? = nil
    public var chatEditsUndoneAt: Date? = nil
    /// Page numbering used by the immutable request snapshot.
    public internal(set) var pdfLayoutRevision: UUID? = nil
    public init(id: UUID = UUID(), kind: JobKind, pages: [Int], inputHash: String = "", rulesVersion: String = "1", backend: AIBackend = .claudeCLI, state: JobState = .running, error: String? = nil, usage: AIUsage? = nil, startedAt: Date = Date(), finishedAt: Date? = nil, targetCardID: UUID? = nil, threadID: UUID? = nil, baseRevisionID: UUID? = nil, prompt: String = "", model: String = "opus") {
        self.id = id; self.kind = kind; self.pages = pages; self.inputHash = inputHash; self.rulesVersion = rulesVersion; self.backend = backend; self.state = state; self.error = error; self.usage = usage; self.startedAt = startedAt; self.finishedAt = finishedAt; self.targetCardID = targetCardID; self.threadID = threadID; self.baseRevisionID = baseRevisionID; self.prompt = prompt; self.model = model
    }
}
public struct SkippedSlide: Codable, Equatable, Sendable {
    public var slide: Int
    public var reason: String
    public init(slide: Int, reason: String) { self.slide = slide; self.reason = reason }
}
public struct Lecture: Codable, Equatable, Identifiable, Sendable {
    private enum CodingKeys: String, CodingKey { case schemaVersion,id,moduleID,name,sourceFilename,pageCount,createdAt,updatedAt,slides,cards,threads,currentChat,archivedChats,learningPoints,jobs,skippedSlides,archivedAt,progressOverride,cardMakingCompletedAt,viewPreferences,pdfParts,pdfLayoutRevision }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion); id = try c.decode(UUID.self, forKey: .id); moduleID = try c.decode(UUID.self, forKey: .moduleID); name = try c.decode(String.self, forKey: .name)
        sourceFilename = try c.decode(String.self, forKey: .sourceFilename); pageCount = try c.decode(Int.self, forKey: .pageCount); createdAt = try c.decode(Date.self, forKey: .createdAt); updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        slides = try c.decode([SlideState].self, forKey: .slides); cards = try c.decode([Card].self, forKey: .cards); threads = try c.decodeIfPresent([SlideThread].self, forKey: .threads) ?? []
        currentChat = try c.decodeIfPresent(LectureChat.self, forKey: .currentChat) ?? LectureChat.migrating(threads)
        if !c.contains(.currentChat) { currentChat.id = threads.first?.id ?? id }
        archivedChats = try c.decodeIfPresent([LectureChat].self, forKey: .archivedChats) ?? []
        learningPoints = try c.decodeIfPresent([LearningPoint].self, forKey: .learningPoints) ?? threads.flatMap(\.learningPoints)
        jobs = try c.decode([Job].self, forKey: .jobs); skippedSlides = try c.decode([SkippedSlide].self, forKey: .skippedSlides); archivedAt = try c.decodeIfPresent(Date.self, forKey: .archivedAt); progressOverride = try c.decodeIfPresent(LectureProgressStatus.self, forKey: .progressOverride); cardMakingCompletedAt = try c.decodeIfPresent(Date.self, forKey: .cardMakingCompletedAt)
        viewPreferences = try c.decode(ViewPreferences.self, forKey: .viewPreferences)
        pdfParts = try c.decodeIfPresent([LecturePDFPart].self, forKey: .pdfParts)
        pdfLayoutRevision = try c.decodeIfPresent(UUID.self, forKey: .pdfLayoutRevision)
        if decoder.userInfo[LegacyCardSelection.deferMigration] == nil {
            try LegacyCardSelection(from: decoder).apply(to: &self)
        }
    }

    public static let currentSchemaVersion = 1
    public var schemaVersion: Int
    public var id: UUID
    public var moduleID: UUID
    public var name: String
    public var sourceFilename: String
    public var pageCount: Int
    /// Nil for lectures imported before file boundaries were recorded.
    public internal(set) var pdfParts: [LecturePDFPart]? = nil
    public internal(set) var pdfLayoutRevision: UUID? = nil
    public var createdAt: Date
    public var updatedAt: Date
    public var slides: [SlideState]
    public var cards: [Card]
    public var threads: [SlideThread]
    public var currentChat: LectureChat
    public var archivedChats: [LectureChat]
    public var learningPoints: [LearningPoint]
    public var jobs: [Job]
    public var skippedSlides: [SkippedSlide]
    public var archivedAt: Date?
    public var isArchived: Bool { archivedAt != nil }
    public var progressOverride: LectureProgressStatus?
    /// The first time this lecture became complete for card making. Legacy records have no reliable event time.
    public var cardMakingCompletedAt: Date?
    public var viewPreferences: ViewPreferences
    public init(id: UUID = UUID(), moduleID: UUID, name: String, sourceFilename: String = "", pageCount: Int = 0, createdAt: Date = Date(), updatedAt: Date? = nil, slides: [SlideState]? = nil, cards: [Card] = [], threads: [SlideThread] = [], jobs: [Job] = [], skippedSlides: [SkippedSlide] = [], cardMakingCompletedAt: Date? = nil, viewPreferences: ViewPreferences = .default, schemaVersion: Int = 1) {
        self.schemaVersion = schemaVersion; self.id = id; self.moduleID = moduleID; self.name = name; self.sourceFilename = sourceFilename; self.pageCount = pageCount; self.createdAt = createdAt; self.updatedAt = updatedAt ?? createdAt; self.slides = slides ?? (0..<max(0, pageCount)).map { SlideState(pageIndex: $0) }; self.cards = cards; self.threads = threads; self.currentChat = LectureChat.migrating(threads); self.archivedChats = []; self.learningPoints = threads.flatMap(\.learningPoints); self.jobs = jobs; self.skippedSlides = skippedSlides; self.cardMakingCompletedAt = cardMakingCompletedAt; self.viewPreferences = viewPreferences
    }
}
