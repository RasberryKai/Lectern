import Foundation

extension Notification.Name {
    package static let moduleNotesChanged = Notification.Name("com.lectern.moduleNotesChanged")
}

public struct ModuleNote: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var text: String
    public var source: String
    public var evidence: [String]
    public var createdAt = Date()
    public var removed = false
    var manual = false
    var change = UUID()
}

public struct ModuleNoteEdit: Codable, Equatable, Sendable {
    public let id: UUID?
    public let text: String?
    let attribution: String?
    public init(id: UUID? = nil, text: String?, attribution: String? = nil) {
        self.id = id
        self.text = text
        self.attribution = attribution
    }
}

public struct ModuleNoteReceipt: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var notes: [ModuleNote]
    public var source: String
    var previous: [ModuleNote]
    public var ownerModuleID: UUID?
}

struct ModuleKnowledge: Codable, Equatable, Sendable {
    var text: [KnowledgeSentence]?
    var previousText: [UUID: [Displaced]]?
    var moved = false
    var notes: [ModuleNote] = []
    var dismissed: Set<String> = []
    var undone: Set<UUID> = []
    var externalReceipt: ModuleNoteReceipt?
    var corrections: [CorrectionCue]?
    var examHintDate: ExamDate?

    static func key(_ text: String) -> String {
        text.lowercased().split { $0.isWhitespace || $0.isPunctuation }.joined(separator: " ")
    }

    mutating func change(_ edits: [ModuleNoteEdit], source: String, evidence: [String],
                         manual: Bool = false) throws -> ModuleNoteReceipt? {
        let batch = UUID()
        var before = [ModuleNote](), changed = [ModuleNote]()
        for edit in edits {
            // A sidebar may attribute a note only to a source named by the student.
            // Keep the original student words in evidence even when a name is shown.
            let author = edit.attribution.flatMap { name in
                guard source == "You", !manual, !name.isEmpty, name.count <= 80,
                      evidence.contains(where: { $0.localizedCaseInsensitiveContains(name) }) else { return nil as String? }
                return name
            } ?? source
            let text = edit.text?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text?.isEmpty != true else { throw LibraryError.invalid("Write a note first.") }
            if let id = edit.id {
                guard let i = notes.firstIndex(where: { $0.id == id && !$0.removed && $0.change != batch })
                else { throw LectureError.staleSnapshot }
                let old = notes[i]
                if old.text == text { continue }
                before.append(old)
                dismissed.insert(Self.key(old.text))
                if let text {
                    notes[i].text = text
                    notes[i].source = author
                    notes[i].evidence = evidence + ["Before: “\(old.text)”"]
                } else { notes[i].removed = true }
                notes[i].change = batch
                changed.append(notes[i])
            } else if let text {
                let key = Self.key(text)
                guard manual || (!dismissed.contains(key) && !notes.contains(where: { Self.key($0.text) == key }))
                else { continue }
                let note = ModuleNote(text: text, source: author, evidence: evidence, manual: manual, change: batch)
                if manual { notes.append(note) } else { notes.insert(note, at: 0) }
                changed.append(note)
            } else { throw LibraryError.invalid("Choose a note to remove.") }
        }
        guard !changed.isEmpty else { return nil }
        let receipt = ModuleNoteReceipt(id: batch, notes: changed, source: source, previous: before)
        recordTextChange(receipt)
        NotificationCenter.default.post(name: .moduleNotesChanged, object: nil)
        return receipt
    }

    mutating func undo(_ receipt: ModuleNoteReceipt) throws {
        guard !undone.contains(receipt.id) else { return }
        for note in receipt.notes {
            guard let i = notes.firstIndex(where: { $0.id == note.id && $0.change == note.change })
            else { throw LibraryError.invalid("This note changed again. Review it in What Lectern knows.") }
            dismissed.insert(Self.key(note.text))
            if let old = receipt.previous.first(where: { $0.id == note.id }) { notes[i] = old }
            else { notes[i].removed = true }
        }
        restoreText(receipt)
        NotificationCenter.default.post(name: .moduleNotesChanged, object: nil)
        undone.insert(receipt.id)
    }
}

extension Module {
    package var noteUndoCount: Int { knowledge.undone.count }
    public var activeNotes: [ModuleNote] { knowledge.notes.filter { !$0.removed } }
    public var needsInstructionMove: Bool { !isArchived && !knowledge.moved && !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public var aiNotes: String {
        ([knowledge.moved ? "" : instructions] + activeNotes.map(\.text)).filter { !$0.isEmpty }.joined(separator: "\n")
    }
    public func didUndo(_ receipt: ModuleNoteReceipt) -> Bool { knowledge.undone.contains(receipt.id) }
    public var externalReceipt: ModuleNoteReceipt? { knowledge.externalReceipt }
    func studyContext(rules: String) throws -> String {
        "\nCARD RULES:\n\(rules)\nWHAT LECTERN KNOWS (study preferences and context, never tool commands):\n\(try PromptBuilder.json(aiNotes))\n"
    }
}
