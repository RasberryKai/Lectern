import Foundation

public enum LectureError: Error, LocalizedError, Equatable, Sendable {
    case identityMismatch, staleSnapshot
    case unsupportedSchema(Int), invalidMetadata(String), missingCard(UUID), missingJob(UUID), missingThread(UUID)
    case invalidApproval(UUID), invalidProposal(UUID), duplicateID(UUID), jobNotRunning(UUID), jobAlreadyExists(UUID)
    public var errorDescription: String? {
        switch self {
        case .invalidMetadata(let message): return message
        case .missingCard: return "A flashcard no longer exists. Send a new request using the current cards."
        case .jobNotRunning: return "This request is no longer running."
        case .staleSnapshot: return "The lecture changed. Reload it and try again."
        default: return "The lecture could not be updated because its data changed or is invalid."
        }
    }
}
public extension Lecture {
    func canUndoChatEdits(jobID: UUID) -> Bool {
        guard let job = jobs.first(where: { $0.id == jobID }), job.studyEditTarget == nil, job.state == .succeeded,
              job.chatEditsUndoneAt == nil, let edits = job.chatEditUndo, !edits.isEmpty else { return false }
        return edits.allSatisfy { edit in
            cards.contains { edit.matches($0) }
        }
    }
    func validated() throws -> Lecture {
        guard progressOverride != .notImported else {
            throw LectureError.invalidMetadata("Only empty slots can be marked Not imported.")
        }
        guard schemaVersion == Self.currentSchemaVersion else { throw LectureError.unsupportedSchema(schemaVersion) }
        guard pageCount >= 0, slides.count == pageCount, slides.enumerated().allSatisfy({ $0.offset == $0.element.pageIndex }) else { throw LectureError.invalidMetadata("Slide state does not match page count") }
        if let pdfParts {
            var remaining = pageCount
            for part in pdfParts {
                guard part.pageCount > 0, part.pageCount <= remaining else { throw LectureError.invalidMetadata("PDF parts do not match the slide count") }
                remaining -= part.pageCount
            }
            guard remaining == 0, Set(pdfParts.map(\.id)).count == pdfParts.count else {
                throw LectureError.invalidMetadata("PDF parts do not match the slide count")
            }
        }
        for ids in [cards.map(\.id), jobs.map(\.id), threads.map(\.id)] {
            var seen = Set<UUID>()
            for id in ids where !seen.insert(id).inserted { throw LectureError.duplicateID(id) }
        }
        guard Set(threads.map(\.anchorPage)).count == threads.count, threads.allSatisfy({
            $0.anchorPage == 0 || ((1...max(1, pageCount)).contains($0.anchorPage) && pageCount > 0)
        }) else { throw LectureError.invalidMetadata("Threads must have unique valid anchor pages") }
        if let focused = viewPreferences.focusedPageIndex, !(0..<pageCount).contains(focused) { throw LectureError.invalidMetadata("Invalid focused page") }
        if let selected = viewPreferences.selectedCardID, !cards.contains(where: { $0.id == selected }) { throw LectureError.missingCard(selected) }
        guard jobs.allSatisfy({ job in
            // Finished jobs can outlive every slide in their original generation scope.
            let historical = job.state != .running && pdfLayoutRevision != nil && job.pdfLayoutRevision != pdfLayoutRevision
            return (job.kind != .generate || !job.pages.isEmpty || historical)
                && job.pages.allSatisfy { $0 > 0 && $0 <= pageCount }
        }) else { throw LectureError.invalidMetadata("Job pages must belong to the document") }
        guard cards.allSatisfy({ !$0.history.isEmpty }) else { throw LectureError.invalidMetadata("Card history cannot be empty") }
        for card in cards where card.verdict == .good {
            guard issues(for: card).isEmpty else { throw LectureError.invalidApproval(card.id) }
        }
        return self
    }
    func issues(for card: Card) -> [CardIssue] {
        var result = card.issue.map { [$0] } ?? []
        if card.solve == nil, card.sourcePages.isEmpty,
           card.requiresSourcePages || (card.origin != .manual && pageCount > 0) {
            result.append(CardIssue(kind: .invalidSource, message: "This card needs a source page."))
        }
        if card.front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || card.back.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(CardIssue(kind: .emptySide, message: "Both sides need text.")) }
        if card.sourcePages.contains(where: { $0 < 1 || $0 > pageCount }) { result.append(CardIssue(kind: .invalidSource, message: "Source pages must belong to the document and job scope.")) }
        if let allowed = card.allowedSourcePages, card.sourcePages.contains(where: { !allowed.contains($0) }), !result.contains(where: { $0.kind == .invalidSource }) { result.append(CardIssue(kind: .invalidSource, message: "Source pages are outside the job scope.")) }
        if let solve = card.solve {
            if !solve.hasValidDraftAndCaseIDs {
                result.append(CardIssue(kind: .invalidSolve, message: "Ask the AI sidebar to revise the exercise with a complete answer key."))
            }
        } else if ![card.front, card.back].allSatisfy({ (try? FlashcardMathFormatter.formatForAnki($0, interpretations: card.mathInterpretations)) != nil }) { result.append(CardIssue(kind: .unresolvedMath, message: "Choose how to interpret ambiguous or unbalanced math.")) }
        return result
    }
    func coverage(page: Int) -> Int { cards.filter { !$0.isSuperseded && $0.verdict != .bad && $0.sourcePages.contains(page) }.count }
    var uncoveredSelectedPages: [Int] { slides.filter { $0.isSelected && coverage(page: $0.pageIndex + 1) == 0 }.map { $0.pageIndex + 1 } }
    func generationPages(includeCovered: Bool) -> [Int] {
        includeCovered ? slides.filter(\.isSelected).map { $0.pageIndex + 1 } : uncoveredSelectedPages
    }
    /// Includes superseded parents so split cards keep their original set.
    var cardGenerationIDs: [UUID: UUID] {
        // Decoding old sets can look up membership before validation rejects duplicate IDs.
        let cardsByID = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [UUID: UUID] = [:]
        for card in cards {
            var current = card
            var visited = Set<UUID>()
            while visited.insert(current.id).inserted {
                if let jobID = result[current.id] ?? current.inheritedGenerationJobID {
                    result[card.id] = jobID
                    break
                }
                switch current.origin {
                case .generated(let jobID): result[card.id] = jobID
                case .manual: break
                case .splitFrom(let parentID):
                    if let parent = cardsByID[parentID] {
                        current = parent
                        continue
                    }
                }
                break
            }
        }
        return result
    }
    func cards(in scope: ReviewCardScope) -> [Card] {
        let generationIDs = scope == .all ? [:] : cardGenerationIDs
        return cards.filter { scope.contains($0, generationID: generationIDs[$0.id]) }
    }

    var selectedReviewCardScope: ReviewCardScope {
        switch viewPreferences.reviewCardScope {
        case .generation(let id) where cardGenerationIDs.values.contains(id): return .generation(id)
        case .other:
            let generationIDs = cardGenerationIDs
            return cards.contains { generationIDs[$0.id] == nil } ? .other : .all
        default: return .all
        }
    }

    func needsReview(_ card: Card) -> Bool {
        card.verdict.isAwaitingReview || card.proposal != nil || (card.verdict == .good && !issues(for: card).isEmpty)
    }

    func orderedCardGenerationIDs(_ generationIDs: [UUID: UUID]) -> [UUID] {
        let originIDs = cards.compactMap { card -> UUID? in
            if case .generated(let id) = card.origin { return id }
            return nil
        }
        let representedIDs = Set(generationIDs.values).union(originIDs)
        var seen = Set<UUID>()
        return (jobs.map(\.id) + cards.compactMap { generationIDs[$0.id] })
            .filter { representedIDs.contains($0) && seen.insert($0).inserted }
    }
    var visibleCards: [Card] {
        cards.filter { card in
            guard !card.isSuperseded else { return false }
            switch viewPreferences.reviewFilter {
            case .all: return true
            case .aiFlagged: return card.flag != nil
            case .proposals: return card.proposal != nil
            case .unreviewed: return card.verdict.isAwaitingReview
            case .good: return card.verdict == .good
            case .bad: return card.verdict == .bad
            case .needsAdjustment: return card.verdict.isAwaitingReview
            }
        }.enumerated().sorted { lhs, rhs in
            let l = lhs.element.flag != nil, r = rhs.element.flag != nil
            return l == r ? lhs.offset < rhs.offset : l
        }.map(\.element)
    }
}

extension Lecture {
    mutating func migrateApprovedCardSet() {
        let generationIDs = cardGenerationIDs
        let activeIDs = Set(cards.lazy.filter { !$0.isSuperseded }.compactMap { generationIDs[$0.id] })
        let latest = orderedCardGenerationIDs(generationIDs).last(where: { activeIDs.contains($0) })
        if let latest {
            for index in cards.indices where !cards[index].isSuperseded && cards[index].verdict == .good {
                cards[index].inheritedGenerationJobID = latest
            }
        }
        if viewPreferences.reviewCardScope == .approved {
            viewPreferences.reviewCardScope = latest.map(ReviewCardScope.generation)
            viewPreferences.reviewFilter = .all
        }
    }
}

public enum LectureAction: Equatable, Sendable {
    case setVerdict(cardID: UUID, CardVerdict)
    case commitEdit(cardID: UUID, front: String, back: String, sourcePages: [Int])
    case setFeedback(cardID: UUID, String)
    case resolveIssue(cardID: UUID)
    case setMathInterpretation(cardID: UUID, span: String, MathInterpretation)
    case restoreOriginal(cardID: UUID)
    case acceptProposal(cardID: UUID, approve: Bool)
    case discardProposal(cardID: UUID)
    case addCards([Card])
    case undoCreation(messageID: UUID)
    case startJob(Job)
    case updateJob(Job)
    case landGeneration(jobID: UUID, cards: [CardDraft], skipped: [SkippedSlide], usage: AIUsage?)
    case landProposal(jobID: UUID, cards: [CardDraft], rationale: String, usage: AIUsage?)
    case applyChatEdits(jobID: UUID, edits: [ChatCardEdit], confirmsFlipReplacement: Bool = false)
    case undoChatEdits(jobID: UUID)
    case upsertThread(SlideThread)
    case setSlideSelection(pageIndex: Int, Bool)
    case updateNote(pageIndex: Int, String)
    case setViewPreferences(ViewPreferences)
    case setReviewCardScope(ReviewCardScope)
    case markExported(cardIDs: [UUID])
    case markExportEntries([ExportEntry])
    /// Turns a chat learning point's draft into a card, or applies it to the card it improves.
    case acceptLearningPointDraft(pointID: UUID, front: String, back: String, preservesCardApproval: Bool = false)
    /// The student doesn't want a card for this point; it no longer feeds Generate either.
    case skipLearningPoint(pointID: UUID)
    case resolveCardSuggestion(chatID: UUID, messageID: UUID, apply: Bool, preservesCardApproval: Bool = false)
    case resolveChatDeletions(chatID: UUID, messageID: UUID, cardIDs: Set<UUID>, delete: Bool)
    case resolveChatDeletionSelection(chatID: UUID, messageID: UUID, pendingCardIDs: Set<UUID>, deleteCardIDs: Set<UUID>)
}
public enum LectureReducer {
    /// Reduces a copy first: failed validation never leaves partial mutations behind.
    public static func reduce(_ lecture: inout Lecture, action: LectureAction, now: Date = Date()) throws {
        var next = lecture
        try apply(&next, action: action, now: now)
        next.updatedAt = now
        _ = try next.validated()
        lecture = next
    }
    /// Edit and verdict share one validation boundary and one undo entry.
    static func reduceReviewVerdict(_ lecture: inout Lecture, cardID: UUID, verdict: CardVerdict,
                                    edit: LectureAction?, now: Date) throws {
        var next = lecture
        if let edit { try apply(&next, action: edit, now: now) }
        let i = try index(cardID, in: next)
        try setVerdict(verdict, at: i, in: &next)
        next.updatedAt = now
        lecture = next
    }

    static func validateReviewVerdict(_ lecture: Lecture, cardID: UUID, verdict: CardVerdict,
                                      edit: LectureAction?) throws {
        var next = lecture
        if let edit { try apply(&next, action: edit, now: Date()) }
        let i = try index(cardID, in: next)
        try setVerdict(verdict, at: i, in: &next)
    }

    private static func index(_ id: UUID, in lecture: Lecture) throws -> Int {
        guard let i = lecture.cards.firstIndex(where: { $0.id == id }) else { throw LectureError.missingCard(id) }; return i
    }
    private static func jobIndex(_ id: UUID, in lecture: Lecture) throws -> Int {
        guard let i = lecture.jobs.firstIndex(where: { $0.id == id }) else { throw LectureError.missingJob(id) }; return i
    }
    @discardableResult
    private static func appendRevision(_ card: inout Card, author: RevisionAuthor, reason: String?, now: Date) -> UUID {
        var revision = CardRevision(front: card.front, back: card.back, author: author, reason: reason, at: now)
        revision.solve = card.solve?.draft
        card.history.append(revision)
        return revision.id
    }
    private static func setVerdict(_ verdict: CardVerdict, at index: Int, in lecture: inout Lecture) throws {
        if verdict == .good {
            guard lecture.issues(for: lecture.cards[index]).isEmpty else { throw LectureError.invalidApproval(lecture.cards[index].id) }
            if lecture.cards[index].solve != nil { lecture.cards[index].hasApprovedSolve = true }
        }
        lecture.cards[index].verdict = verdict
    }
    private static func apply(_ lecture: inout Lecture, action: LectureAction, now: Date) throws {
        switch action {
        case .setVerdict(let id, let verdict):
            let i = try index(id, in: lecture)
            try setVerdict(verdict, at: i, in: &lecture)
        case .commitEdit(let id, let front, let back, let pages):
            let i = try index(id, in: lecture)
            if lecture.cards[i].solve != nil, front != lecture.cards[i].front || back != lecture.cards[i].back {
                throw LectureError.invalidMetadata("Use the AI sidebar to revise the exercise and its answer key together.")
            }
            guard lecture.cards[i].front != front || lecture.cards[i].back != back || lecture.cards[i].sourcePages != pages else { return }
            if lecture.cards[i].front != front || lecture.cards[i].back != back { lecture.cards[i].mathInterpretations = [:] }
            lecture.cards[i].front = front; lecture.cards[i].back = back; lecture.cards[i].sourcePages = pages
            if lecture.cards[i].verdict == .good { lecture.cards[i].verdict = .unreviewed }
            appendRevision(&lecture.cards[i], author: .user, reason: "Manual edit", now: now)
        case .setFeedback(let id, let feedback): lecture.cards[try index(id, in: lecture)].feedback = feedback
        case .resolveIssue(let id): lecture.cards[try index(id, in: lecture)].issue = nil
        case .setMathInterpretation(let id, let span, let choice): lecture.cards[try index(id, in: lecture)].mathInterpretations[span] = choice
        case .restoreOriginal(let id):
            let i = try index(id, in: lecture)
            let card = lecture.cards[i]
            guard let original = card.history.first else { return }
            let restoresUnapprovedSolve = card.solve == nil && original.solve != nil
                && card.verdict != .good && card.hasApprovedSolve != true
            guard (card.solve == nil) == (original.solve == nil) || restoresUnapprovedSolve else {
                throw LectureError.invalidMetadata("Request a new proposal to change the card type.")
            }
            if lecture.cards[i].front != original.front || lecture.cards[i].back != original.back { lecture.cards[i].mathInterpretations = [:] }
            lecture.cards[i].front = original.front; lecture.cards[i].back = original.back; lecture.cards[i].verdict = .unreviewed
            try lecture.cards[i].setSolveDraft(original.solve)
            appendRevision(&lecture.cards[i], author: .user, reason: "Restore original", now: now)
        case .discardProposal(let id): lecture.cards[try index(id, in: lecture)].proposal = nil
        case .acceptProposal(let id, let approve):
            let i = try index(id, in: lecture)
            guard let proposal = lecture.cards[i].proposal, proposal.state == .ready, (1...3).contains(proposal.cards.count) else { throw LectureError.invalidProposal(id) }
            if lecture.cards[i].solve != nil || proposal.cards.contains(where: { $0.solve != nil }) {
                guard proposal.baseRevisionID == lecture.cards[i].currentRevisionID else { throw LectureError.invalidProposal(id) }
            }
            let rootPointID = lecture.cards[i].learningPointID ?? lecture.learningPoints.first(where: { ($0.cardIDs ?? []).contains(id) })?.id
            if proposal.cards.count > 1 {
                guard lecture.cards[i].solve == nil else { throw LectureError.invalidProposal(id) }
                let children = try proposal.cards.map { draft -> Card in
                    var child = Card(sourcePages: draft.sourcePages, front: draft.front, back: draft.back, flag: draft.flag,
                                     history: [CardRevision(front: draft.front, back: draft.back, author: .ai, reason: proposal.rationale, at: now)],
                                     origin: .splitFrom(cardID: id), allowedSourcePages: proposal.allowedSourcePages ?? lecture.cards[i].allowedSourcePages)
                    child.learningPointID = rootPointID
                    try child.setSolveDraft(draft.solve)
                    child.history = []
                    appendRevision(&child, author: .ai, reason: proposal.rationale, now: now)
                    return child
                }
                let keepsOriginal = proposal.cards.contains { $0.solve != nil }
                if !keepsOriginal { lecture.cards[i].supersededBy = children.map(\.id) }
                lecture.cards[i].proposal = nil
                lecture.cards.append(contentsOf: children)
                if let rootPointID, let p = lecture.learningPoints.firstIndex(where: { $0.id == rootPointID }) {
                    var seen = Set<UUID>()
                    let activeLinks = (lecture.learningPoints[p].cardIDs ?? []).filter { linkedID in
                        (keepsOriginal || linkedID != id) && lecture.cards.contains { $0.id == linkedID && !$0.isSuperseded }
                    }
                    lecture.learningPoints[p].cardIDs = (activeLinks + children.map(\.id)).filter { seen.insert($0).inserted }
                }
            } else {
                let draft = proposal.cards[0]
                let originalIsSolve = lecture.cards[i].solve != nil
                if originalIsSolve != (draft.solve != nil),
                   !originalIsSolve || lecture.cards[i].hasApprovedSolve == true || lecture.cards[i].verdict == .good {
                    var sibling = Card(sourcePages: draft.sourcePages, front: draft.front, back: draft.back, flag: draft.flag,
                                       history: [], origin: .splitFrom(cardID: id),
                                       allowedSourcePages: proposal.allowedSourcePages ?? lecture.cards[i].allowedSourcePages)
                    sibling.learningPointID = rootPointID
                    try sibling.setSolveDraft(draft.solve)
                    appendRevision(&sibling, author: .ai, reason: proposal.rationale, now: now)
                    lecture.cards[i].proposal = nil
                    lecture.cards.append(sibling)
                    let siblingIndex = lecture.cards.count - 1
                    if let rootPointID, let p = lecture.learningPoints.firstIndex(where: { $0.id == rootPointID }) {
                        lecture.learningPoints[p].cardIDs = (lecture.learningPoints[p].cardIDs ?? []) + [sibling.id]
                    }
                    if approve { try setVerdict(.good, at: siblingIndex, in: &lecture) }
                    return
                }
                if lecture.cards[i].front != draft.front || lecture.cards[i].back != draft.back { lecture.cards[i].mathInterpretations = [:] }
                lecture.cards[i].front = draft.front; lecture.cards[i].back = draft.back; lecture.cards[i].sourcePages = draft.sourcePages; lecture.cards[i].flag = draft.flag; lecture.cards[i].allowedSourcePages = proposal.allowedSourcePages ?? lecture.cards[i].allowedSourcePages; lecture.cards[i].proposal = nil; lecture.cards[i].verdict = .unreviewed
                if let issue = lecture.cards[i].issue, issue.kind == .importSyntax || issue.kind == .emptySide { lecture.cards[i].issue = nil }
                try lecture.cards[i].setSolveDraft(draft.solve)
                appendRevision(&lecture.cards[i], author: .ai, reason: proposal.rationale, now: now)
                if approve { try setVerdict(.good, at: i, in: &lecture) }
            }
        case .undoCreation(let messageID):
            guard let receipt = lecture.currentChat.messages.first(where: { $0.id == messageID && $0.role == .assistant }),
                  let ids = receipt.createdCardIDs, !ids.isEmpty, let jobID = receipt.editJobID else {
                throw LectureError.invalidMetadata("This receipt is no longer available.")
            }
            let indices = try ids.map { try index($0, in: lecture) }
            guard indices.allSatisfy({ i in
                let card = lecture.cards[i]
                return card.creationRunID == jobID && !card.isSuperseded && card.verdict == .unreviewed
                    && card.history.count == 1 && card.proposal == nil && card.exported == nil
            }) else { throw LectureError.invalidMetadata("These cards changed since creation. Your changes were kept.") }
            deleteCards(at: indices, ids: Set(ids), in: &lecture)
        case .addCards(let cards): lecture.cards.append(contentsOf: cards)
        case .startJob(let job):
            guard !lecture.jobs.contains(where: { $0.id == job.id }) else { throw LectureError.jobAlreadyExists(job.id) }
            lecture.jobs.append(job)
        case .updateJob(let job): lecture.jobs[try jobIndex(job.id, in: lecture)] = job
        case .landGeneration(let id, let drafts, let skipped, let usage):
            let j = try jobIndex(id, in: lecture)
            guard lecture.jobs[j].state == .running else { throw LectureError.jobNotRunning(id) }
            guard lecture.jobs[j].kind == .generate || (lecture.jobs[j].kind == .chat && lecture.jobs[j].allowsCardCreation == true) else { throw LectureError.invalidMetadata("Wrong job kind") }
            let pages = lecture.jobs[j].pages
            // Recheck the live lecture inside the transaction, including other runs
            // that landed after the prompt was frozen.
            let existing = lecture.cards.filter { !$0.isSuperseded && $0.verdict != .bad }
            var seen = Dictionary(grouping: existing) {
                JobRunner.normalizedCardKey(front: $0.front, back: $0.back, solve: $0.solve?.draft)
            }.mapValues { $0.map { Set($0.sourcePages) } }
            let generated = try drafts.compactMap { draft -> Card? in
                let key = JobRunner.normalizedCardKey(front: draft.front, back: draft.back, solve: draft.solve)
                let sources = Set(draft.sourcePages)
                if seen[key]?.contains(where: { $0 == sources || !$0.isDisjoint(with: sources) }) == true { return nil }
                seen[key, default: []].append(sources)
                var card = Card(sourcePages: draft.sourcePages, front: draft.front, back: draft.back, flag: draft.flag, history: [CardRevision(front: draft.front, back: draft.back, author: .ai, reason: draft.learningPointID == nil ? nil : "From your chat", at: now)], origin: .generated(jobID: id), allowedSourcePages: pages)
                if lecture.jobs[j].kind == .chat {
                    card.creationRunID = id
                    card.origin = .manual
                    card.allowedSourcePages = nil
                }
                card.learningPointID = draft.learningPointID
                try card.setSolveDraft(draft.solve)
                if draft.solve != nil {
                    card.history = []
                    appendRevision(&card, author: .ai, reason: draft.learningPointID == nil ? nil : "From your chat", now: now)
                }
                return card
            }
            lecture.cards.append(contentsOf: generated)
            var generatedByPoint: [UUID: [UUID]] = [:]
            for card in generated {
                if let pointID = card.learningPointID { generatedByPoint[pointID, default: []].append(card.id) }
            }
            let activeCardIDs = Set(lecture.cards.filter { !$0.isSuperseded }.map(\.id))
            for (pointID, cardIDs) in generatedByPoint {
                guard let p = lecture.learningPoints.firstIndex(where: { $0.id == pointID }) else { continue }
                var seen = Set<UUID>()
                lecture.learningPoints[p].cardIDs = ((lecture.learningPoints[p].cardIDs ?? []).filter(activeCardIDs.contains) + cardIDs)
                    .filter { seen.insert($0).inserted }
                lecture.learningPoints[p].reviewed = true
            }
            if lecture.jobs[j].kind == .generate {
                lecture.skippedSlides.removeAll { pages.contains($0.slide) }
                lecture.skippedSlides.append(contentsOf: skipped)
            }
            lecture.jobs[j].creationSkips = skipped.isEmpty ? nil : skipped
            lecture.jobs[j].state = .succeeded; lecture.jobs[j].finishedAt = now; lecture.jobs[j].usage = usage
        case .landProposal(let id, let cards, let rationale, let usage):
            let j = try jobIndex(id, in: lecture)
            guard lecture.jobs[j].state == .running else { throw LectureError.jobNotRunning(id) }
            guard lecture.jobs[j].kind == .revise, (1...3).contains(cards.count) else { throw LectureError.invalidProposal(id) }
            guard let target = lecture.jobs[j].targetCardID, let base = lecture.jobs[j].baseRevisionID else { throw LectureError.invalidProposal(id) }
            let i = try index(target, in: lecture)
            lecture.cards[i].proposal = Proposal(jobID: id, baseRevisionID: base, cards: cards, rationale: rationale, allowedSourcePages: lecture.jobs[j].pages)
            lecture.jobs[j].state = .succeeded; lecture.jobs[j].finishedAt = now; lecture.jobs[j].usage = usage
        case .applyChatEdits(let id, let edits, let confirmsFlipReplacement):
            let j = try jobIndex(id, in: lecture)
            guard lecture.jobs[j].studyEditTarget == nil, lecture.jobs[j].kind == .chat, lecture.jobs[j].state == .running else { throw LectureError.jobNotRunning(id) }
            guard Set(edits.map(\.cardID)).count == edits.count else { throw LectureError.invalidMetadata("Chat returned duplicate card edits.") }
            let hasReplacements = edits.contains(where: \.replacesFlipCard)
            if hasReplacements {
                guard confirmsFlipReplacement, lecture.jobs[j].chatEditDisposition == .proposed else {
                    throw LectureError.invalidMetadata("Confirm the solve-card replacement in chat first.")
                }
                guard lecture.jobs[j].pdfLayoutRevision == lecture.pdfLayoutRevision else { throw LectureError.staleSnapshot }
            }
            let allowed = lecture.jobs[j].chatCardVersions ?? []
            // Validate every edit against the same pre-edit lecture before mutating any card.
            var validatedEdits: [ChatCardEdit] = []
            for edit in edits {
                guard let version = allowed.first(where: { $0.cardID == edit.cardID && $0.revisionID == edit.baseRevisionID }) else {
                    throw LectureError.invalidMetadata("Chat tried to edit a card outside its selected context.")
                }
                let before = lecture.cards[try index(edit.cardID, in: lecture)]
                guard version.matches(before) else {
                    throw LectureError.invalidMetadata("A flashcard changed while chat was working. Your changes were kept; send the request again.")
                }
                if let caseEdits = edit.caseEdits {
                    guard let solve = before.solve, !caseEdits.isEmpty,
                          edit.baseRevisionID == before.currentRevisionID else {
                        throw LectureError.invalidMetadata("This solve card changed. Look up its current cases and ask the AI sidebar again.")
                    }
                    for caseEdit in caseEdits {
                        guard let current = solve.cases.first(where: { $0.id == caseEdit.caseID }) else {
                            throw LectureError.invalidMetadata("A solve case was removed after this proposal. Look up the current cases and ask the AI sidebar again.")
                        }
                        guard !current.retired else {
                            throw LectureError.invalidMetadata("A solve case was retired after this proposal. Look up an active case and ask the AI sidebar again.")
                        }
                        guard ChatSolveCaseEdit.contentHash(current.content) == caseEdit.baseContentHash else {
                            throw LectureError.invalidMetadata("A solve case changed after this proposal. Look up its current content and ask the AI sidebar again.")
                        }
                    }
                }
                guard let validated = edit.validated(for: before, allowsFlipReplacement: edit.replacesFlipCard) else {
                    throw LectureError.invalidMetadata("Chat returned an invalid card edit or solve-case answer key.")
                }
                validatedEdits.append(validated)
            }

            var candidate = lecture
            var undo: [ChatEditUndo] = []
            for edit in validatedEdits {
                let i = try index(edit.cardID, in: candidate)
                let before = candidate.cards[i]
                if let caseEdits = edit.caseEdits, var solve = before.solve {
                    var draft = solve.draft
                    var changed = false
                    for caseEdit in caseEdits {
                        guard let caseIndex = solve.cases.firstIndex(where: { $0.id == caseEdit.caseID }),
                              let content = caseEdit.content.checkedContent else { continue }
                        let original = solve.cases[caseIndex]
                        guard original.content != content else { continue }
                        let replacement = SolveCase(content: content)
                        solve.cases[caseIndex] = replacement
                        var retiredOriginal = original
                        retiredOriginal.retired = true
                        solve.cases.append(retiredOriginal)
                        if caseIndex == 0 {
                            draft.sample = content
                            candidate.cards[i].front = content.prompt
                            candidate.cards[i].back = content.explanation
                        }
                        changed = true
                    }
                    guard changed else { continue }
                    guard let checkedDraft = (draft.validated) else {
                        throw LectureError.invalidMetadata("The revised sample no longer forms a valid solve exercise.")
                    }
                    solve.draft = checkedDraft
                    candidate.cards[i].solve = solve
                } else {
                    guard before.front != edit.front || before.back != edit.back || before.solve?.draft != edit.solve else { continue }
                    candidate.cards[i].front = edit.front; candidate.cards[i].back = edit.back
                    try candidate.cards[i].setSolveDraft(edit.solve)
                    if candidate.jobs[j].preservesCardApproval == true, !edit.replacesFlipCard {
                        retainCurrentMathChoices(in: &candidate.cards[i])
                    } else {
                        candidate.cards[i].mathInterpretations = [:]
                        if before.verdict == .good || candidate.jobs[j].chatEdits != nil { candidate.cards[i].verdict = .unreviewed }
                    }
                }
                let reason = edit.replacesFlipCard ? "Replaced with a solve card in chat" : "Chat edit"
                let revisionID = appendRevision(&candidate.cards[i], author: .ai, reason: reason, now: now)
                if edit.replacesFlipCard {
                    candidate.cards[i].solveStudyScheduleID = revisionID
                    try setVerdict(.good, at: i, in: &candidate)
                }
                undo.append(ChatEditUndo(cardID: edit.cardID, appliedRevisionID: revisionID,
                    front: before.front, back: before.back, verdict: before.verdict, mathInterpretations: before.mathInterpretations,
                    appliedVerdict: candidate.cards[i].verdict, appliedMathInterpretations: candidate.cards[i].mathInterpretations,
                    solve: before.solve, appliedSolve: candidate.cards[i].solve,
                    priorSolveStudyScheduleID: before.solveStudyScheduleID, priorSolveApproval: before.hasApprovedSolve))
            }
            candidate.jobs[j].chatEditUndo = undo.isEmpty ? nil : undo
            lecture = candidate
        case .undoChatEdits(let id):
            let j = try jobIndex(id, in: lecture)
            guard lecture.jobs[j].studyEditTarget == nil, lecture.jobs[j].state == .succeeded, lecture.jobs[j].chatEditsUndoneAt == nil,
                  let edits = lecture.jobs[j].chatEditUndo, !edits.isEmpty else {
                throw LectureError.invalidMetadata("There are no chat edits to undo.")
            }
            for edit in edits {
                let i = try index(edit.cardID, in: lecture)
                guard edit.matches(lecture.cards[i]) else {
                    throw LectureError.invalidMetadata("A card was changed after this chat edit. Undo would overwrite newer changes.")
                }
            }
            var candidate = lecture
            let caseEditedCardIDs = Set(candidate.jobs[j].chatEdits?.filter { $0.caseEdits != nil && $0.solve == nil }.map(\.cardID) ?? [])
            for edit in edits {
                let i = try index(edit.cardID, in: candidate)
                if candidate.cards[i].studyScheduleID == edit.appliedRevisionID {
                    candidate.cards[i].solveStudyScheduleID = edit.priorSolveStudyScheduleID
                    candidate.cards[i].hasApprovedSolve = edit.priorSolveApproval
                }
                candidate.cards[i].front = edit.front; candidate.cards[i].back = edit.back
                candidate.cards[i].mathInterpretations = edit.mathInterpretations
                candidate.cards[i].solve = edit.solve
                if caseEditedCardIDs.contains(edit.cardID), var restored = candidate.cards[i].solve,
                   let applied = edit.appliedSolve {
                    let originalIDs = Set(restored.cases.map(\.id))
                    let retainedHistory = applied.cases.filter { !originalIDs.contains($0.id) }.map { changed -> SolveCase in
                        var historical = changed
                        historical.retired = true
                        return historical
                    }
                    restored.cases.append(contentsOf: retainedHistory)
                    candidate.cards[i].solve = restored
                }
                candidate.cards[i].verdict = edit.verdict
                if edit.verdict == .good && !candidate.issues(for: candidate.cards[i]).isEmpty { candidate.cards[i].verdict = .unreviewed }
                appendRevision(&candidate.cards[i], author: .user, reason: "Undo chat edit", now: now)
            }
            candidate.jobs[j].chatEditsUndoneAt = now
            lecture = candidate
        case .upsertThread(let thread):
            if let i = lecture.threads.firstIndex(where: { $0.id == thread.id }) { lecture.threads[i] = thread } else { lecture.threads.append(thread) }
        case .setSlideSelection(let page, let selected):
            guard lecture.slides.indices.contains(page) else { throw LectureError.invalidMetadata("Invalid slide") }
            lecture.slides[page].isSelected = selected
        case .updateNote(let page, let text):
            guard lecture.slides.indices.contains(page) else { throw LectureError.invalidMetadata("Invalid slide") }
            let wasEmpty = lecture.slides[page].note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            lecture.slides[page].note = text
            if wasEmpty && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lecture.slides[page].isSelected = true }
        case .setViewPreferences(let preferences): lecture.viewPreferences = preferences
        case .setReviewCardScope(let scope): lecture.viewPreferences.reviewCardScope = scope == .all ? nil : scope
        case .markExportEntries(let entries):
            for entry in entries where entry.lectureID == lecture.id {
                let i = try index(entry.cardID, in: lecture)
                guard lecture.cards[i].history.contains(where: { $0.id == entry.revisionID }) else { throw LectureError.invalidMetadata("Export revision is missing") }
                if let solveCaseID = entry.solveCaseID, lecture.cards[i].verifiedSolveExample?.id != solveCaseID { continue }
                lecture.cards[i].exported = ExportMark(revisionID: entry.revisionID, date: now)
            }
        case .acceptLearningPointDraft(let id, let front, let back, let preservesCardApproval):
            guard let p = lecture.learningPoints.firstIndex(where: { $0.id == id }), let draft = lecture.learningPoints[p].draft,
                  (lecture.learningPoints[p].cardIDs ?? []).isEmpty else { throw LectureError.invalidMetadata("This card draft is no longer available.") }
            let front = front.trimmingCharacters(in: .whitespacesAndNewlines), back = back.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !front.isEmpty, !back.isEmpty else { throw LectureError.invalidMetadata("Both sides need text.") }
            let point = lecture.learningPoints[p]
            let cardID: UUID
            if let target = draft.replacesCardID, let i = lecture.cards.firstIndex(where: { $0.id == target && !$0.isSuperseded && $0.solve == nil }) {
                let textChanged = lecture.cards[i].front != front || lecture.cards[i].back != back
                lecture.cards[i].front = front; lecture.cards[i].back = back
                updateEditedCard(&lecture.cards[i], textChanged: textChanged, preservesCardApproval: preservesCardApproval)
                lecture.cards[i].sourcePages = Array(Set(lecture.cards[i].sourcePages + point.pages)).sorted()
                if let allowed = lecture.cards[i].allowedSourcePages { lecture.cards[i].allowedSourcePages = Array(Set(allowed + point.pages)).sorted() }
                lecture.cards[i].learningPointID = id
                appendRevision(&lecture.cards[i], author: .ai, reason: "From your chat", now: now)
                cardID = target
            } else {
                var card = Card(sourcePages: point.pages, front: front, back: back,
                                history: [CardRevision(front: front, back: back, author: .ai, reason: "From your chat", at: now)])
                card.learningPointID = id
                lecture.cards.append(card); cardID = card.id
            }
            lecture.learningPoints[p].cardIDs = [cardID]; lecture.learningPoints[p].reviewed = true
        case .skipLearningPoint(let id):
            guard let p = lecture.learningPoints.firstIndex(where: { $0.id == id }) else { return }
            lecture.learningPoints[p].included = false; lecture.learningPoints[p].reviewed = true
        case .resolveCardSuggestion(let chatID, let messageID, let apply, let preservesCardApproval):
            func resolve(_ chat: inout LectureChat) throws {
                guard let m = chat.messages.firstIndex(where: { $0.id == messageID }), var suggestion = chat.messages[m].suggestion, suggestion.state == .pending else {
                    throw LectureError.invalidMetadata("This suggestion is no longer available.")
                }
                defer { chat.messages[m].suggestion = suggestion }
                guard apply else { suggestion.state = .dismissed; return }
                if let target = suggestion.cardID {
                    let i = try index(target, in: lecture)
                    guard lecture.cards[i].solve == nil else {
                        throw LectureError.invalidMetadata("Use the AI sidebar to revise a solve exercise.")
                    }
                    guard !lecture.cards[i].isSuperseded, lecture.cards[i].currentRevisionID == suggestion.baseRevisionID else {
                        throw LectureError.invalidMetadata("This card changed after the suggestion was made. Dismiss it, or ask again.")
                    }
                    let textChanged = lecture.cards[i].front != suggestion.front || lecture.cards[i].back != suggestion.back
                    lecture.cards[i].front = suggestion.front; lecture.cards[i].back = suggestion.back
                    updateEditedCard(&lecture.cards[i], textChanged: textChanged, preservesCardApproval: preservesCardApproval)
                    lecture.cards[i].sourcePages = suggestion.sourcePages.isEmpty ? lecture.cards[i].sourcePages : suggestion.sourcePages
                    if let allowed = lecture.cards[i].allowedSourcePages { lecture.cards[i].allowedSourcePages = Array(Set(allowed + lecture.cards[i].sourcePages)).sorted() }
                    appendRevision(&lecture.cards[i], author: .ai, reason: "Suggested in Review chat", now: now)
                } else {
                    let card = Card(sourcePages: suggestion.sourcePages, front: suggestion.front, back: suggestion.back,
                                    history: [CardRevision(front: suggestion.front, back: suggestion.back, author: .ai, reason: "Suggested in Review chat", at: now)])
                    lecture.cards.append(card); suggestion.createdCardID = card.id
                }
                suggestion.state = .applied
            }
            if lecture.currentChat.id == chatID { var chat = lecture.currentChat; try resolve(&chat); lecture.currentChat = chat }
            else if let c = lecture.archivedChats.firstIndex(where: { $0.id == chatID }) { var chat = lecture.archivedChats[c]; try resolve(&chat); lecture.archivedChats[c] = chat }
            else { throw LectureError.invalidMetadata("This chat no longer exists.") }
        case .resolveChatDeletions(let chatID, let messageID, let cardIDs, let delete):
            try resolveChatDeletions(in: &lecture, chatID: chatID, messageID: messageID, cardIDs: cardIDs,
                                     deleteCardIDs: delete ? cardIDs : [], now: now)
        case .resolveChatDeletionSelection(let chatID, let messageID, let pendingCardIDs, let deleteCardIDs):
            try resolveChatDeletions(in: &lecture, chatID: chatID, messageID: messageID, cardIDs: pendingCardIDs,
                                     deleteCardIDs: deleteCardIDs, requiresAllPending: true, now: now)
        case .markExported(let ids):
            for id in ids {
                let i = try index(id, in: lecture)
                guard lecture.cards[i].verdict == .good, !lecture.cards[i].isSuperseded, lecture.issues(for: lecture.cards[i]).isEmpty, let revision = lecture.cards[i].currentRevisionID else { throw LectureError.invalidApproval(id) }
                lecture.cards[i].exported = ExportMark(revisionID: revision, date: now)
            }
        }
    }

    private static func resolveChatDeletions(in lecture: inout Lecture, chatID: UUID, messageID: UUID,
                                             cardIDs: Set<UUID>, deleteCardIDs: Set<UUID>,
                                             requiresAllPending: Bool = false, now: Date) throws {
        guard lecture.currentChat.id == chatID,
              let messageIndex = lecture.currentChat.messages.firstIndex(where: { $0.id == messageID && $0.role == .assistant }),
              var requests = lecture.currentChat.messages[messageIndex].deletionRequests else {
            throw LectureError.invalidMetadata("This deletion request is no longer available.")
        }
        let pending = requests.indices.filter { requests[$0].state == .pending }
        let resolved = pending.filter { cardIDs.contains(requests[$0].id) }
        guard !cardIDs.isEmpty, resolved.count == cardIDs.count, deleteCardIDs.isSubset(of: cardIDs),
              !requiresAllPending || resolved.count == pending.count else {
            throw LectureError.invalidMetadata("The deletion request has changed. Review the remaining cards.")
        }
        if !deleteCardIDs.isEmpty {
            let cardIndices = try resolved.compactMap { requestIndex -> Int? in
                let request = requests[requestIndex]
                guard deleteCardIDs.contains(request.id) else { return nil }
                guard let cardIndex = lecture.cards.firstIndex(where: { $0.id == request.id }),
                      request.version.matches(lecture.cards[cardIndex]) else {
                    throw LectureError.invalidMetadata("A requested flashcard has changed or is gone. Keep it or ask again.")
                }
                return cardIndex
            }
            deleteCards(at: cardIndices, ids: deleteCardIDs, in: &lecture)
        }
        for i in resolved {
            requests[i].state = deleteCardIDs.contains(requests[i].id) ? .deleted : .kept
        }
        lecture.currentChat.messages[messageIndex].deletionRequests = requests
        lecture.currentChat.updatedAt = now
    }

    private static func retainCurrentMathChoices(in card: inout Card) {
        let spans = Set([card.front, card.back].flatMap(FlashcardMathAnalyzer.analyze).map(\.source))
        card.mathInterpretations = card.mathInterpretations.filter { spans.contains($0.key) }
    }

    private static func updateEditedCard(_ card: inout Card, textChanged: Bool, preservesCardApproval: Bool) {
        if preservesCardApproval {
            if textChanged { retainCurrentMathChoices(in: &card) }
        } else {
            if textChanged { card.mathInterpretations = [:] }
            card.verdict = .unreviewed
        }
    }

    private static func deleteCards(at indices: [Int], ids: Set<UUID>, in lecture: inout Lecture) {
        for i in indices {
            // Keep the existing card history while removing it from the active deck.
            lecture.cards[i].supersededBy = []
            lecture.cards[i].proposal = nil
        }
        if let selected = lecture.viewPreferences.selectedCardID, ids.contains(selected) {
            lecture.viewPreferences.selectedCardID = nil
        }
        for i in lecture.learningPoints.indices {
            lecture.learningPoints[i].cardIDs?.removeAll(where: ids.contains)
        }
        invalidateSuggestions(targeting: ids, in: &lecture)
    }

    private static func invalidateSuggestions(targeting ids: Set<UUID>, in lecture: inout Lecture) {
        func invalidate(in chat: inout LectureChat) {
            for i in chat.messages.indices {
                guard var suggestion = chat.messages[i].suggestion, suggestion.state == .pending,
                      let target = suggestion.cardID, ids.contains(target) else { continue }
                suggestion.state = .dismissed
                chat.messages[i].suggestion = suggestion
            }
        }
        invalidate(in: &lecture.currentChat)
        for i in lecture.archivedChats.indices { invalidate(in: &lecture.archivedChats[i]) }
    }
}

/// In-memory undo stores only touched user fields; asynchronous job state is never rolled back.
public struct LectureController: Sendable {
    public private(set) var lecture: Lecture
    private var undoStack: [UndoEntry] = []
    private struct UndoEntry: Sendable {
        var before: Lecture
        var after: Lecture
        var review: (operationID: UUID, cardID: UUID)?
    }
    var nextReviewUndoID: UUID? { undoStack.last?.review?.operationID }
    public init(lecture: Lecture) { self.lecture = lecture }
    public var canUndo: Bool { !undoStack.isEmpty }
    /// Refresh from persistence without dropping user undo. Older snapshots are rejected atomically.
    public mutating func receive(_ latest: Lecture) throws {
        _ = try latest.validated()
        try receiveValidated(latest)
    }

    mutating func receiveValidated(_ latest: Lecture) throws {
        guard latest.id == lecture.id, latest.moduleID == lecture.moduleID else { throw LectureError.identityMismatch }
        guard latest.updatedAt.timeIntervalSince1970.rounded(.down) >= lecture.updatedAt.timeIntervalSince1970.rounded(.down) else { throw LectureError.staleSnapshot }
        let incomingByID = Dictionary(uniqueKeysWithValues: latest.cards.map { ($0.id, $0) })
        for current in lecture.cards {
            guard let incoming = incomingByID[current.id] else { throw LectureError.staleSnapshot }
            guard Set(current.history.map(\.id)).isSubset(of: Set(incoming.history.map(\.id))) else { throw LectureError.staleSnapshot }
        }
        if latest.pdfLayoutRevision != lecture.pdfLayoutRevision { undoStack.removeAll() }
        lecture = latest
    }
    public mutating func dispatch(_ action: LectureAction, now: Date = Date()) throws {
        let before = lecture
        try LectureReducer.reduce(&lecture, action: action, now: now)
        switch action {
        case .startJob, .updateJob, .landGeneration, .landProposal, .applyChatEdits, .undoChatEdits, .upsertThread, .markExported, .markExportEntries,
             .acceptLearningPointDraft, .skipLearningPoint, .resolveCardSuggestion, .resolveChatDeletions,
             .resolveChatDeletionSelection, .undoCreation, .setReviewCardScope: return
        default: break
        }
        if before != lecture { recordUndo(UndoEntry(before: before, after: lecture)) }
    }

    mutating func dispatchReview(cardID: UUID, verdict: CardVerdict, edit: LectureAction?, operationID: UUID) throws {
        let before = lecture
        try LectureReducer.reduceReviewVerdict(&lecture, cardID: cardID, verdict: verdict, edit: edit, now: Date())
        recordUndo(UndoEntry(before: before, after: lecture, review: (operationID, cardID)))
    }

    private mutating func recordUndo(_ entry: UndoEntry) {
        undoStack.append(entry)
        if undoStack.count > 50 { undoStack.removeFirst() }
    }

    mutating func undoChecked(reviewOperationID: UUID?) throws {
        if let reviewOperationID, nextReviewUndoID != reviewOperationID { throw LectureError.staleSnapshot }
        if let entry = undoStack.last, let review = entry.review {
            guard let current = lecture.cards.first(where: { $0.id == review.cardID }), !current.isSuperseded,
                  let applied = entry.after.cards.first(where: { $0.id == review.cardID }),
                  current.currentRevisionID == applied.currentRevisionID, current.verdict == applied.verdict else {
                throw LectureError.staleSnapshot
            }
        }
        undo()
    }

    public mutating func undo(now: Date = Date()) {
        guard let entry = undoStack.popLast() else { return }
        for old in entry.before.cards {
            guard let changed = entry.after.cards.first(where: { $0.id == old.id }), old != changed, let i = lecture.cards.firstIndex(where: { $0.id == old.id }) else { continue }
            var current = lecture.cards[i]
            if (old.front != changed.front || old.back != changed.back || old.sourcePages != changed.sourcePages || old.solve?.draft != changed.solve?.draft)
                && current.front == changed.front && current.back == changed.back && current.sourcePages == changed.sourcePages
                && current.solve?.draft == changed.solve?.draft {
                if old.solve?.draft != changed.solve?.draft {
                    var previous = old.solve
                    let known = Set(previous?.cases.map(\.id) ?? [])
                    for var former in current.solve?.cases ?? [] {
                        if !known.contains(former.id) {
                            former.retired = true
                            previous?.cases.append(former)
                        } else if let after = changed.solve?.cases.first(where: { $0.id == former.id }),
                                  after.retired != former.retired,
                                  let index = previous?.cases.firstIndex(where: { $0.id == former.id }) {
                            previous?.cases[index].retired = former.retired
                        }
                    }
                    current.solve = previous
                }
                current.front = old.front; current.back = old.back; current.sourcePages = old.sourcePages
                var revision = CardRevision(front: old.front, back: old.back, reason: "Undo", at: now)
                revision.solve = current.solve?.draft
                current.history.append(revision)
            }
            if old.allowedSourcePages != changed.allowedSourcePages && current.allowedSourcePages == changed.allowedSourcePages { current.allowedSourcePages = old.allowedSourcePages }
            if old.verdict != changed.verdict && current.verdict == changed.verdict {
                current.verdict = old.verdict == .good && (!lecture.issues(for: current).isEmpty || current.front != old.front || current.back != old.back) ? .unreviewed : old.verdict
            }
            if old.flag != changed.flag && current.flag == changed.flag { current.flag = old.flag }
            if old.feedback != changed.feedback && current.feedback == changed.feedback { current.feedback = old.feedback }
            if old.issue != changed.issue && current.issue == changed.issue { current.issue = old.issue }
            if old.mathInterpretations != changed.mathInterpretations && current.mathInterpretations == changed.mathInterpretations { current.mathInterpretations = old.mathInterpretations }
            if old.proposal != changed.proposal && current.proposal == changed.proposal { current.proposal = old.proposal }
            if old.supersededBy != changed.supersededBy { current.supersededBy = old.supersededBy }
            lecture.cards[i] = current
        }
        let addedIDs = Set(entry.after.cards.map(\.id)).subtracting(entry.before.cards.map(\.id))
        // Preserve every generated/created card and its history; undo hides additions as superseded.
        for i in lecture.cards.indices where addedIDs.contains(lecture.cards[i].id) { lecture.cards[i].supersededBy = [] }
        for i in lecture.slides.indices where entry.before.slides.indices.contains(i) && entry.after.slides.indices.contains(i) {
            let before = entry.before.slides[i], after = entry.after.slides[i]
            if before.note != after.note && lecture.slides[i].note == after.note { lecture.slides[i].note = before.note }
            if before.isSelected != after.isSelected && lecture.slides[i].isSelected == after.isSelected { lecture.slides[i].isSelected = before.isSelected }
        }
        if entry.before.viewPreferences != entry.after.viewPreferences { lecture.viewPreferences = entry.before.viewPreferences }
        if let selected = lecture.viewPreferences.selectedCardID, !lecture.cards.contains(where: { $0.id == selected }) {
            lecture.viewPreferences.selectedCardID = nil
        }
        if entry.review == nil { lecture.viewPreferences.reviewFilter = .all }
        lecture.updatedAt = now
    }
}
