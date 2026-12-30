import Foundation

extension LibraryStore {
    package func submitMapAnswer(_ answer: ChatQuestion.Answer, in id: UUID, revision: Int) throws -> ModuleWorkspace {
        try changeWorkspace(id, expected: revision) { workspace, _ in
            try Task.checkCancellation()
            guard workspace.conversation.pendingQuestion?.id == answer.questionID else { throw LectureError.staleSnapshot }
            workspace.conversation.submittedAnswer = answer
            workspace.conversation.chatUpdatedAt = Date()
        }
    }

    func saveModuleAnswer(_ id: UUID, revision: Int, question: String, answer: String,
                          sources: ChatSources, prompt: ChatQuestion? = nil, noteReceipt: ModuleNoteReceipt? = nil, noteEdits: [ModuleNoteEdit] = [], expectedNotes: [ModuleNote] = []) throws -> ModuleWorkspace {
        try changeWorkspace(id, expected: revision) { workspace, _ in
            try Task.checkCancellation()
            let noteReceipt = try applyTurnNotesUnlocked(moduleID: id, edits: noteEdits, expected: expectedNotes, evidence: [question]) ?? noteReceipt
            workspace.recordAnswer(question, answer, sources: sources, prompt: prompt)
            if let noteReceipt {
                var chat = workspace.conversation
                chat.noteReceipts = (chat.noteReceipts ?? [:]).merging([String(chat.messages.count - 1): noteReceipt]) { _, new in new }
                workspace.conversation = chat
            }
        }
    }

    func moduleLookup(_ id: UUID, revision: Int, linked: ChatSources) throws -> ModuleLookup {
        try locked {
            let module = try moduleUnlocked(id)
            try requireEditable(module)
            guard try sqlite?.workspace(id).revision == revision else { throw LectureError.staleSnapshot }

            // Resolve IDs under the library lock. An ordinary turn never loads another module.
            var scope = [ChatSourceLecture]()
            var states = [UUID: ModuleLookup.State]()
            let individual = Set(linked.lectureIDs)
            let whole = Set(linked.wholeModuleIDs)
            let others = linked.isEmpty ? [] : try modulesUnlocked().filter {
                $0.id != id && (whole.contains($0.id) || !individual.isDisjoint(with: $0.lectureIDs))
            }
            for owner in [module] + others {
                let slots = owner.lectureSlots.sorted { $0.value < $1.value }
                for (lectureID, number) in slots where owner.id == id || whole.contains(owner.id) || individual.contains(lectureID) {
                    try Task.checkCancellation()
                    let lecture = try readLecture(owner.id, lectureID)
                    guard !lecture.isArchived, lecture.moduleID == owner.id, lecture.id == lectureID else { throw LectureError.staleSnapshot }
                    scope.append(ChatSourceLecture(lecture, in: owner, number: number))
                    if owner.id == id {
                        states[lectureID] = .init(updatedAt: lecture.updatedAt, status: DashboardBuilder.lectureProgress(lecture).status,
                                                  manual: lecture.progressOverride)
                    }
                }
            }
            let selected = Set(scope.filter { $0.moduleID != id }.map(\.id))
            guard Set(scope.map(\.id)).count == scope.count, individual.isSubset(of: selected),
                  whole.isSubset(of: others.map(\.id)), Set(linked.fullLectures.keys).isSubset(of: selected) else {
                throw AIError.configuration("A linked source changed. Check Sources and try again.")
            }
            return try ModuleLookup(module: module, preferences: studyPreferencesUnlocked(),
                overrides: studyOverridesUnlocked(in: id), states: states, lectures: scope, linked: linked, revision: revision)
        }
    }

    func validateProposal(_ proposal: ModuleProposal, module: Module) throws {
        let snapshot = proposal.snapshot
        guard module == snapshot.module, try sqlite?.workspace(module.id).revision == snapshot.revision else {
            throw LectureError.staleSnapshot
        }
        let checkedIDs: [UUID]
        switch proposal.action {
        case .order(let order): checkedIDs = order
        case .settings:
            guard try studyPreferencesUnlocked() == snapshot.preferences,
                  try studyOverridesUnlocked(in: module.id) == snapshot.overrides else { throw LectureError.staleSnapshot }
            return
        default:
            guard let id = proposal.lectureID else { throw LectureError.staleSnapshot }
            checkedIDs = [id]
        }
        let names = Dictionary(uniqueKeysWithValues: snapshot.lectures.map { ($0.id, $0.name) })
        for id in checkedIDs {
            guard module.lectureSlots[id] != nil, let state = snapshot.states[id] else { throw LectureError.staleSnapshot }
            let lecture = try readLecture(module.id, id)
            guard !lecture.isArchived, lecture.id == id, lecture.moduleID == module.id,
                  lecture.updatedAt == state.updatedAt, lecture.name == names[id],
                  lecture.progressOverride == state.manual else { throw LectureError.staleSnapshot }
        }
    }

    /// Apply and the visible receipt commit in the same SQLite transaction.
    package func applyModuleProposal(_ proposal: ModuleProposal) throws -> ModuleWorkspace {
        let id = proposal.moduleID
        return try changeWorkspace(id, expected: proposal.snapshot.revision) { workspace, _ in
            var module = try moduleUnlocked(id)
            try validateProposal(proposal, module: module)
            switch proposal.action {
            case .remove:
                throw LibraryError.invalid("Confirm removal in the module overview.")
            case .settings(let next, let study):
                if next != module {
                    _ = try updateSettingsUnlocked(&module, name: next.name, plannedLectureCount: next.plannedLectureCount,
                        examDate: next.examDate, instructions: next.instructions, expectedInstructions: proposal.snapshot.module.instructions, look: next.look)
                }
                if study != proposal.snapshot.overrides { try saveStudyOverridesUnlocked(moduleID: id, study) }
            case .order(let order):
                try reorderLecturesUnlocked(&module, order: order)
            case .move(let lecture, let slot):
                _ = try moveLectureUnlocked(&module, lectureID: lecture, toSlot: slot)
            case .rename(let lecture, let name):
                _ = try transactionUnlocked(moduleID: id, lectureID: lecture) { $0.name = name }
            case .status(let lecture, let status):
                _ = try transactionUnlocked(moduleID: id, lectureID: lecture) { $0.progressOverride = status }
            }
            proposal.record(in: &workspace)
        }
    }
}
