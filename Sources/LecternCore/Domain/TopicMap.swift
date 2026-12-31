import Foundation

public struct TopicMap: Codable, Equatable, Sendable {
    // A generation constraint, never a limit on the student's own organization.
    static let automaticSkillLimit = 8

    public struct Page: Codable, Hashable, Sendable {
        public var lectureID: UUID
        public var page: Int
    }
    public struct Explanation: Codable, Equatable, Sendable {
        public let explanation, question, answer: String
        public struct PageSentence: Codable, Equatable, Sendable {
            public let source: Page
            public let text: String
        }
        public var sentences: [PageSentence]?
        public var length: Int { explanation.count + question.count + answer.count }
    }
    public struct Supplement: Codable, Hashable, Sendable {
        public let fileID: UUID
        public let page: Int
    }
    public struct Part: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var title: String
        public var sources: [Page]
        public var edited = false
        public var hidden = false
        public var pinned = false
        public var questionType: String?
        public var detail: Explanation?
        var supplements: [Supplement]?
        public var supportingPages: [Supplement] { supplements ?? [] }
        mutating func attach(_ pages: [Supplement]) {
            var seen = Set(supportingPages)
            let added = pages.filter { seen.insert($0).inserted }
            if !added.isEmpty { supplements = supportingPages + added }
        }
        var canRegroup: Bool { !edited && !pinned && !hidden && questionType == nil }
    }
    public struct Topic: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var title: String
        public var parts: [Part] = []
        public var detail: Explanation?
        public var visibleSkills: [Part] { parts.filter { !$0.hidden }.sorted { $0.pinned && !$1.pinned } }
        public var lectures: [(id: UUID, pages: [Int])] {
            let groups = Dictionary(grouping: visibleSkills.flatMap(\.sources), by: \.lectureID)
            return groups.map { (id: $0.key, pages: Set($0.value.map(\.page)).sorted()) }.sorted {
                $0.pages.count == $1.pages.count ? $0.id.uuidString < $1.id.uuidString : $0.pages.count > $1.pages.count
            }
        }
        var canRegroup: Bool { !edited && !pinned && !hidden && parts.count <= TopicMap.automaticSkillLimit }
        public var edited = false
        public var pinned = false
        public var hidden = false
    }
    public struct Evidence: Codable, Equatable, Sendable {
        public let fileID: UUID
        public let question: Int
        public var partID: UUID?
    }
    struct Skill: Codable, Equatable, Sendable {
        let topic, part: String
        let pages: [Int]
    }
    struct Reading: Codable, Equatable, Sendable {
        let digest: String
        let skills: [Skill]
    }
    struct Contents: Codable, Equatable, Sendable {
        var themes: [Group]?
        var topics: [Topic] = []
        var evidence: [Evidence] = []
    }
    var contents = Contents()
    var previous: Contents?
    /// Only the most recent Ask AI change can be redone.
    var redo: Contents?
    public var canRedo: Bool { redo != nil && previous == nil && !changes.isEmpty }

    mutating func discardRedo() {
        guard redo != nil else { return }
        if let index = changedMessage, messages.indices.contains(index), !index.isMultiple(of: 2) {
            messages[index] = changes.count == 1 ? "The change is undone." : "The changes are undone."
        }
        redo = nil
        changes = []
        changedMessage = nil
    }

    struct Selection: Codable, Equatable, Sendable {
        let excluded: Set<UUID>
        let readings: [UUID: Reading]
    }
    var previousSelection: Selection?
    public var removedTopicCount: Int? {
        guard let previousSelection, readings.count < previousSelection.readings.count, let previous else { return nil }
        return max(0, previous.topics.filter { !$0.hidden }.count - topics.filter { !$0.hidden }.count)
    }

    public func leavingOut(_ ids: Set<UUID>) -> TopicMap {
        var next = self
        for id in ids { next.removeLecture(id) }
        next.prune()
        next.refreshDetails(from: self)
        return next
    }

    mutating func recordSelection(from original: TopicMap, excluded: Set<UUID>, notice: String) {
        discardRedo()
        previous = original.contents
        previousSelection = Selection(excluded: excluded, readings: original.readings)
        changes = []
        changedMessage = nil
        changedFileID = nil
        self.notice = notice
    }

    var readings: [UUID: Reading] = [:]
    var material: [UUID: PracticeFile.Kind] = [:]
    public var notice: String?
    public var changedFileID: UUID?
    /// One line of the change card in Ask AI.
    public struct Change: Codable, Equatable, Sendable {
        public var title: String
        public var before: String?
        public var after: [String]
    }
    public var changes: [Change] = []
    /// The Ask AI reply that made `changes`.
    public var changedMessage: Int?
    public var topics: [Topic] { contents.topics }
    public var evidence: [Evidence] { contents.evidence }
    public var canUndo: Bool { previous != nil }
    public var lectureCount: Int { readings.count }
    public var messages: [String] = []
    package var linkedSources: ChatSources?
    // The transcript stores pairs. Keep the submitted answer durable even while
    // the matching reply is in flight or a change is awaiting approval.
    package var noteReceipts: [String: ModuleNoteReceipt]?
    package var fileReceipts: [String: FileReceipt]?
    package var questionPrompt: ChatQuestion?
    package var submittedAnswer: ChatQuestion.Answer?
    package var skippedAnswers: Set<Int>?
    package var pendingQuestion: ChatQuestion? { submittedAnswer == nil ? questionPrompt : nil }

    mutating func appendTurn(_ text: String, reply: String, prompt: ChatQuestion? = nil) {
        if let answer = submittedAnswer {
            if answer.text == nil { skippedAnswers = (skippedAnswers ?? []).union([messages.count]) }
            if answer.message != text { messages += [answer.message, ""] }
        }
        messages += [text, reply]
        submittedAnswer = nil
        questionPrompt = prompt
        chatUpdatedAt = Date()
    }
    /// When the current chat last got an answer.
    var chatUpdatedAt: Date?
    /// An Ask AI chat that New chat put aside. Questions and answers alternate in `messages`.
    public struct Chat: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var messages: [String]
        public var updatedAt: Date
        var linkedSources: ChatSources?
        package var noteReceipts: [String: ModuleNoteReceipt]?
        package var fileReceipts: [String: FileReceipt]?
        package var questionPrompt: ChatQuestion?
        var submittedAnswer: ChatQuestion.Answer?
        var skippedAnswers: Set<Int>?
        public var title: String {
            guard let first = messages.first else { return "" }
            return first.isEmpty ? "Attachment" : first
        }
    }
    /// Optional, because maps saved before chats were kept have no value.
    var savedChats: [Chat]?
    public var earlierChats: [Chat] { savedChats ?? [] }

    /// Puts the current chat aside and opens another one, or an empty one. The map itself keeps its last change.
    mutating func openChat(_ chat: Chat?) {
        discardRedo()
        var chats = earlierChats
        chats.removeAll { $0.id == chat?.id }
        if !messages.isEmpty { chats.insert(Chat(messages: messages, updatedAt: chatUpdatedAt ?? Date(), linkedSources: linkedSources,
                                                noteReceipts: noteReceipts, fileReceipts: fileReceipts, questionPrompt: questionPrompt, submittedAnswer: submittedAnswer,
                                                skippedAnswers: skippedAnswers), at: 0) }
        savedChats = chats
        messages = chat?.messages ?? []
        noteReceipts = chat?.noteReceipts
        fileReceipts = chat?.fileReceipts
        linkedSources = chat?.linkedSources
        questionPrompt = chat?.questionPrompt
        submittedAnswer = chat?.submittedAnswer
        skippedAnswers = chat?.skippedAnswers
        chatUpdatedAt = chat?.updatedAt
        if !changes.isEmpty {
            changes = []
            changedMessage = nil
            previous = nil
        }
    }

    public func focus(files: [PracticeFile]) -> [Topic] {
        let exams = Set(files.filter { $0.kind == .exam }.map(\.id))
        let counts = Dictionary(grouping: evidence.filter { exams.contains($0.fileID) }.compactMap(\.partID), by: { $0 })
        func score(_ topic: Topic) -> Int {
            topic.parts.filter { !$0.hidden }.reduce(0) { $0 + (counts[$1.id]?.count ?? 0) }
        }
        return Array(topics.filter { !$0.hidden && score($0) > 0 }.sorted { score($0) > score($1) }.prefix(3))
    }

    mutating func removeLecture(_ id: UUID) {
        readings[id] = nil
        for i in contents.topics.indices {
            for j in contents.topics[i].parts.indices {
                contents.topics[i].parts[j].sources.removeAll { $0.lectureID == id }
            }
        }
    }

    /// The file picker can change independently of a running map update or its Undo snapshot.
    mutating func removeStaleMaterial(_ files: [PracticeFile]) {
        let questionFiles = Set(files.filter { $0.kind != .other }.map(\.id))
        let available = Set(files.flatMap { file in
            file.supplementalNotes.map { Supplement(fileID: file.id, page: $0.page) }
        })
        let old = self
        contents.evidence.removeAll { !questionFiles.contains($0.fileID) }
        for i in topics.indices {
            for j in topics[i].parts.indices {
                contents.topics[i].parts[j].supplements?.removeAll { !available.contains($0) }
            }
        }
        if contents != old.contents { refreshDetails(from: old) }
    }

    mutating func prune() {
        let asked = Set(evidence.filter { material[$0.fileID] == .exam }.compactMap(\.partID))
        for index in contents.topics.indices {
            contents.topics[index].parts.removeAll { $0.sources.isEmpty && !$0.edited && !asked.contains($0.id) }
        }
        contents.topics.removeAll { $0.parts.isEmpty }
        trimThemes()
        let ids = Set(topics.flatMap(\.parts).map(\.id))
        for index in contents.evidence.indices {
            if let id = contents.evidence[index].partID, !ids.contains(id) { contents.evidence[index].partID = nil }
        }
    }
}

extension TopicMap {
    struct Edit: Codable, Sendable {
        enum Action: String, Codable, Sendable { case add, rename, move, split, merge, hide, show, pin, unpin, questionType, renameTheme, moveTopic }
        let action: Action
        let topic, part, value: String
        let sources: [Page]
    }

    /// Work on a copy. Invalid operations never publish the preceding edits in a turn.
    mutating func apply(_ edits: [Edit], read: Set<Page>, automatic: Bool) throws {
        var next = self
        for edit in edits {
            guard !automatic || edit.action == .add else { throw LectureError.staleSnapshot }
            if !automatic { try next.validateProposalTargets(edit) }
            try next.perform(edit, read: read, automatic: automatic)
        }
        next.trimThemes()
        self = next
    }

    // Validate against each intermediate state. A preceding move or rename can change
    // which titles are unique, including the destination of a merge.
    private func validateProposalTargets(_ edit: Edit) throws {
        let ambiguous = LibraryError.invalid("Ambiguous title. Select the topic and specify a skill number.")
        guard edit.sources.isEmpty || edit.action == .add || edit.action == .split else {
            throw LibraryError.invalid("Only adding or splitting a skill takes lecture pages.")
        }
        if edit.action == .renameTheme || edit.action == .moveTopic {
            let name = edit.action == .renameTheme ? edit.topic : edit.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard contents.themes?.filter({ $0.name == name }).count == 1 else {
                throw LibraryError.invalid("Choose a unique theme from this map.")
            }
            if edit.action == .renameTheme { return }
        }
        let matches = topics.filter { $0.title == edit.topic }
        guard matches.count <= 1, (matches.first?.parts.filter { $0.title == edit.part }.count ?? 0) <= 1
        else { throw ambiguous }
        if edit.action == .move || (edit.action == .merge && edit.part.isEmpty) {
            guard topics.filter({ $0.title == edit.value }).count <= 1 else { throw ambiguous }
        } else if edit.action == .merge {
            guard (matches.first?.parts.filter { $0.title == edit.value }.count ?? 0) <= 1 else { throw ambiguous }
        }
    }

    struct Split: Decodable, Sendable {
        let title: String
        let indices: [Int]
    }

    /// The provider chooses membership only. Keep the actual parts and their IDs, sources and evidence.
    mutating func addReading(_ edits: [Edit], read: Set<Page>,
                             choose: @Sendable (String, [String]) async throws -> Split) async throws {
        var next = self
        for edit in edits {
            guard edit.action == .add else { throw LectureError.staleSnapshot }
            var split: Split?
            if let topic = next.topics.first(where: { $0.title == edit.topic }),
               topic.parts.count == Self.automaticSkillLimit, topic.canRegroup,
               topic.parts.filter(\.canRegroup).count >= 2,
               !topic.parts.contains(where: { $0.title == edit.part }) {
                split = try? await choose(topic.title, topic.parts.map { $0.canRegroup ? $0.title : $0.title + " (edited)" } + [edit.part])
                try Task.checkCancellation()
            }
            try next.perform(edit, read: read, automatic: true, split: split)
        }
        self = next
    }

    private mutating func perform(_ edit: Edit, read: Set<Page>, automatic: Bool, split: Split? = nil) throws {
        let invalid = LibraryError.invalid("The topic map change refers to an unknown topic, part or unread page.")
        let pageSet = Set(edit.sources)
        if edit.action == .add || edit.action == .split {
            guard !pageSet.isEmpty, pageSet.isSubset(of: read), !edit.part.isEmpty, !edit.topic.isEmpty else { throw invalid }
        }
        if edit.action == .renameTheme || edit.action == .moveTopic {
            try editTheme(edit)
            return
        }
        var index = topics.firstIndex { $0.title == edit.topic }
        if edit.action == .add && index == nil {
            index = topics.count
            contents.topics.append(Topic(title: edit.topic, edited: !automatic))
        }
        guard let i = index else { throw invalid }
        let position = topics[i].parts.firstIndex { $0.title == edit.part }
        if edit.action == .add {
            if let j = position {
                let old = Set(topics[i].parts[j].sources)
                contents.topics[i].parts[j].sources += edit.sources.filter { !old.contains($0) }
                if !automatic { contents.topics[i].parts[j].edited = true }
            } else {
                if automatic && topics[i].parts.count >= Self.automaticSkillLimit {
                    let movable = topics[i].parts.filter(\.canRegroup)
                    guard topics[i].canRegroup, movable.count >= 2 else {
                        // What the student changed stays put, so new parts collect in a follow-on topic.
                        let next = Edit(action: .add, topic: topics[i].title + " 2", part: edit.part, value: "", sources: edit.sources)
                        return try perform(next, read: read, automatic: true)
                    }
                    let parts = topics[i].parts + [Part(title: edit.part, sources: edit.sources)]
                    var title = topics[i].title + " 2"
                    var suffix = 2
                    while topics.contains(where: { $0.title == title }) {
                        suffix += 1
                        title = topics[i].title + " \(suffix)"
                    }
                    var ids = Set(movable.suffix(3).map(\.id))
                    ids.insert(parts[Self.automaticSkillLimit].id)
                    if let split {
                        let name = split.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let picks = Set(split.indices)
                        if !name.isEmpty, !topics.contains(where: { $0.title == name }),
                           (3...6).contains(picks.count), picks.count == split.indices.count,
                           picks.allSatisfy({ (1...parts.count).contains($0) && parts[$0 - 1].canRegroup }) {
                            title = name
                            ids = Set(picks.map { parts[$0 - 1].id })
                        }
                    }
                    contents.topics[i].parts = parts.filter { !ids.contains($0.id) }
                    contents.topics.insert(Topic(title: title, parts: parts.filter { ids.contains($0.id) }), at: i + 1)
                } else {
                    contents.topics[i].parts.append(Part(title: edit.part, sources: edit.sources, edited: !automatic))
                }
            }
            return
        }
        guard !automatic else { throw invalid }
        if edit.part.isEmpty {
            contents.topics[i].edited = true
            switch edit.action {
            case .rename where !edit.value.isEmpty && !topics.contains(where: { $0.title == edit.value }):
                contents.topics[i].title = edit.value
            case .hide, .show: contents.topics[i].hidden = edit.action == .hide
            case .pin, .unpin: contents.topics[i].pinned = edit.action == .pin
            case .merge:
                guard let target = topics.firstIndex(where: { $0.title == edit.value }), target != i else { throw invalid }
                let moved = topics[i].parts.map { var part = $0; part.edited = true; return part }
                contents.topics[target].parts += moved
                contents.topics[target].edited = true
                contents.topics.remove(at: i)
            default: throw invalid
            }
            return
        }
        guard let j = position else { throw invalid }
        contents.topics[i].parts[j].edited = true
        let part = topics[i].parts[j]
        switch edit.action {
        case .rename, .split:
            guard !edit.value.isEmpty, !topics[i].parts.contains(where: { $0.title == edit.value }) else { throw invalid }
            if edit.action == .split {
                contents.topics[i].parts.insert(Part(title: edit.value, sources: edit.sources, edited: true), at: j + 1)
            } else {
                contents.topics[i].parts[j].title = edit.value
                contents.topics[i].parts[j].detail = nil
            }
        case .move:
            guard let target = topics.firstIndex(where: { $0.title == edit.value }), target != i else { throw invalid }
            contents.topics[target].parts.append(part)
            contents.topics[i].parts.remove(at: j)
        case .merge:
            guard let other = topics[i].parts.firstIndex(where: { $0.title == edit.value }), other != j else { throw invalid }
            let target = topics[i].parts[other]
            contents.topics[i].parts[other].sources += part.sources.filter { !target.sources.contains($0) }
            contents.topics[i].parts[other].attach(part.supportingPages)
            contents.topics[i].parts[other].edited = true
            contents.topics[i].parts[other].detail = nil
            for k in contents.evidence.indices where contents.evidence[k].partID == part.id {
                contents.evidence[k].partID = target.id
            }
            contents.topics[i].parts.remove(at: j)
        case .hide, .show: contents.topics[i].parts[j].hidden = edit.action == .hide
        case .pin, .unpin: contents.topics[i].parts[j].pinned = edit.action == .pin
        case .questionType: contents.topics[i].parts[j].questionType = edit.value
        default: throw invalid
        }
    }
}

extension TopicMap.Change {
    /// The edits of one chat turn in the student's words. A rename next to a split of the same part reads as one split.
    static func list(_ edits: [TopicMap.Edit]) -> [Self] {
        var result: [Self] = []
        for edit in edits {
            let name = edit.part.isEmpty ? edit.topic : edit.part
            switch edit.action {
            case .renameTheme: result.append(.init(title: "Theme renamed", before: name, after: [edit.value]))
            case .moveTopic: result.append(.init(title: "Topic moved to \(edit.value)", after: [name]))
            case .rename:
                if let i = result.lastIndex(where: { $0.after.contains(name) }), let j = result[i].after.firstIndex(of: name) {
                    result[i].after[j] = edit.value
                } else { result.append(.init(title: "Renamed", before: name, after: [edit.value])) }
            case .split:
                if let i = result.lastIndex(where: { $0.title == "Renamed" && $0.after == [name] }) {
                    result[i].title = "Split into two parts"
                    result[i].after.append(edit.value)
                } else { result.append(.init(title: "Split into two parts", before: name, after: [name, edit.value])) }
            case .add: result.append(.init(title: "Added", after: [name]))
            case .move: result.append(.init(title: "Moved to \(edit.value)", after: [name]))
            case .merge: result.append(.init(title: "Merged", before: name, after: [edit.value]))
            case .hide: result.append(.init(title: "Hidden", before: name, after: []))
            case .show: result.append(.init(title: "Shown again", after: [name]))
            case .pin: result.append(.init(title: "Pinned", after: [name]))
            case .unpin: result.append(.init(title: "Unpinned", after: [name]))
            case .questionType: result.append(.init(title: "Question type", after: ["\(name): \(edit.value)"]))
            }
        }
        return result
    }
}
