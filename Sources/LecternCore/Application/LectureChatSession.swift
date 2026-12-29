import Foundation

extension LectureSession {
    @discardableResult
    public func chat(question: String, contextRefs: [ContextRef], attachments: [ChatAttachment] = [], sources: ChatSources? = nil, messageID: UUID = UUID(), expectedChatID: UUID? = nil, draftSubmission: ChatDraftSubmission? = nil, backend: AIBackend = .claudeCLI, model: String = "opus", allowsCardCreation: Bool = false, isPrepareChat: Bool = false, studyExerciseContext: String? = nil, preservesCardApproval: Bool = false, studyFocus: StudyChatFocus? = nil, answer: ChatQuestion.Answer? = nil) async throws -> UUID {
        try await flushEdits()
        let id = try await runner.chat(moduleID: lecture.moduleID, lectureID: lecture.id, question: question, contextRefs: contextRefs, attachments: attachments, sources: sources, messageID: messageID, expectedChatID: expectedChatID, draftSubmission: draftSubmission, backend: backend, model: model, allowsCardCreation: allowsCardCreation, isPrepareChat: isPrepareChat, studyExerciseContext: studyExerciseContext, preservesCardApproval: preservesCardApproval, studyFocus: studyFocus, answer: answer)
        try await refresh(); return id
    }
    public func setSlideDraft(_ text: String, enabled: Bool, chatID: UUID) async throws {
        try await commitChatChanges { latest in
            guard latest.currentChat.id == chatID, !latest.hasRunningAnswer(in: chatID) else { throw LectureError.staleSnapshot }
            latest.currentChat.draftUsesTickedSlides = enabled ? true : nil
            latest.currentChat.draft = text
        }
        try await refresh()
    }

    public func setChatDraft(_ text: String, attachments: [ChatAttachment]? = nil, chatID expectedChatID: UUID? = nil) async throws {
        if let attachments { try ChatAttachment.validateSelection(attachments) }
        let chatID = expectedChatID ?? lecture.currentChat.id
        try await commitChatChanges { latest in
            try Task.checkCancellation()
            guard latest.currentChat.id == chatID else { return }
            latest.currentChat.draft = text
            if let attachments { latest.currentChat.draftAttachments = attachments }
        }
    }
    public func restoreUnsentQuestion(_ text: String, attachments: [ChatAttachment], chatID: UUID, messageID: UUID,
                                      submission: ChatDraftSubmission) async throws -> Bool {
        try ChatAttachment.validateSelection(attachments)
        return try await commitChatChanges { latest in
            guard latest.currentChat.id == chatID, submission.matches(latest.currentChat),
                  !latest.currentChat.messages.contains(where: { $0.id == messageID }) else { return false }
            latest.currentChat.draft = text
            latest.currentChat.draftAttachments = attachments
            return true
        }
    }
    public func setChatSources(_ sources: ChatSources?, chatID expectedChatID: UUID? = nil) async throws {
        let chatID = expectedChatID ?? lecture.currentChat.id
        try await commitChatChanges { latest in
            guard latest.currentChat.id == chatID else { return }
            latest.currentChat.sources = sources?.isEmpty == false ? sources : nil
        }
    }
    public func newChat(backend: AIBackend = .claudeCLI, model: String = "opus") async throws {
        let leaving = lecture.currentChat.id
        _ = try await commitNewChat(leavingChatID: leaving, nextChatID: UUID())
        try? await runner.endChatDiscussions(moduleID: lecture.moduleID, lectureID: lecture.id, chatID: leaving, reason: .newChat, backend: backend, model: model)
    }
    /// Commits the outgoing draft and new identity together. Reusing the new ID is an idempotent retry.
    @discardableResult
    public func commitNewChat(leavingChatID: UUID, nextChatID: UUID, draft: String? = nil,
                              attachments: [ChatAttachment]? = nil) async throws -> Bool {
        if let attachments { try ChatAttachment.validateSelection(attachments) }
        return try await commitChatChanges { latest in
            if latest.currentChat.id != nextChatID {
                guard latest.currentChat.id == leavingChatID,
                      !latest.archivedChats.contains(where: { $0.id == nextChatID }) else {
                    throw AIError.configuration("The active chat changed while creating this conversation.")
                }
                if let draft { latest.currentChat.draft = draft }
                if let attachments { latest.currentChat.draftAttachments = attachments }
                let outgoing = latest.currentChat
                if !outgoing.messages.isEmpty || !outgoing.draft.isEmpty || !outgoing.draftAttachments.isEmpty || outgoing.sources != nil {
                    latest.archivedChats.insert(outgoing, at: 0)
                }
                latest.currentChat = LectureChat(id: nextChatID)
            }
            guard let outgoing = latest.archivedChats.first(where: { $0.id == leavingChatID }),
                  let cursor = outgoing.pointCursor else { return false }
            return cursor < outgoing.messages.count
        }
    }
    public func openChat(id: UUID, backend: AIBackend = .claudeCLI, model: String = "opus") async throws {
        let leaving = lecture.currentChat.id
        _ = try await store.updateLecture(moduleID: lecture.moduleID, lectureID: lecture.id) { latest in
            guard let index = latest.archivedChats.firstIndex(where: { $0.id == id }) else { return }
            let chat = latest.archivedChats.remove(at: index)
            if !latest.currentChat.messages.isEmpty || !latest.currentChat.draft.isEmpty || !latest.currentChat.draftAttachments.isEmpty || latest.currentChat.sources != nil { latest.archivedChats.insert(latest.currentChat, at: 0) }
            latest.currentChat = chat
        }; try await refresh()
        if leaving != lecture.currentChat.id {
            try? await runner.endChatDiscussions(moduleID: lecture.moduleID, lectureID: lecture.id, chatID: leaving, reason: .switchChat, backend: backend, model: model)
        }
    }
    /// A chat left untouched for 15 minutes has ended its last discussion.
    public func endIdleChatDiscussions(backend: AIBackend = .claudeCLI, model: String = "opus") async {
        try? await runner.endChatDiscussions(moduleID: lecture.moduleID, lectureID: lecture.id, chatID: lecture.currentChat.id, idleFor: 15 * 60, reason: .idle, backend: backend, model: model)
    }
    public func setAnswerClicked(messageID: UUID, clicked: Bool, backend: AIBackend = .claudeCLI, model: String = "opus") async throws {
        try await runner.setChatAnswerClicked(moduleID: lecture.moduleID, lectureID: lecture.id, messageID: messageID, clicked: clicked, backend: backend, model: model)
        try await refresh()
    }
    public func deleteArchivedChat(id: UUID) async throws {
        _ = try await store.updateLecture(moduleID: lecture.moduleID, lectureID: lecture.id) { latest in
            guard !latest.hasRunningAnswer(in: id) else {
                throw AIError.configuration("Stop the answer before deleting this chat.")
            }
            latest.archivedChats.removeAll { $0.id == id }
        }
        try await refresh()
    }
    public func stopChat() async throws {
        for job in lecture.jobs where (job.kind == .chat || job.isLectureChat == true) && job.state == .running && job.threadID == lecture.currentChat.id {
            if job.isLectureChat == true {
                try await runner.stopLectureChat(moduleID: lecture.moduleID, lectureID: lecture.id, jobID: job.id)
            } else {
                try await runner.cancel(moduleID: lecture.moduleID, lectureID: lecture.id, jobID: job.id)
            }
        }; try await refresh()
    }
    public func retryChat(messageID: UUID, backend: AIBackend = .claudeCLI, model: String = "opus") async throws {
        guard let message = lecture.currentChat.messages.first(where: { $0.id == messageID }), let jobID = message.editJobID else { throw AIError.configuration("The original request is unavailable.") }
        try await runner.retryLectureChat(moduleID: lecture.moduleID, lectureID: lecture.id, jobID: jobID)
        try await refresh()
    }
    public func resolveStudyEdit(jobID: UUID, messageID: UUID, undo: Bool) async throws -> Lecture {
        let owner = try await store.resolveStudyEdit(moduleID: lecture.moduleID, lectureID: lecture.id,
                                                     jobID: jobID, messageID: messageID, undo: undo)
        try await refresh()
        return owner
    }

    public func resolveChatEdits(messageID: UUID, apply: Bool, force: Bool = false, preservesCardApproval: Bool = false) async throws {
        _ = try await store.updateLecture(moduleID: lecture.moduleID, lectureID: lecture.id) { latest in
            guard let m = latest.currentChat.messages.firstIndex(where: { $0.id == messageID && $0.role == .assistant }),
                  let id = latest.currentChat.messages[m].editJobID,
                  let j = latest.jobs.firstIndex(where: { $0.id == id }),
                  latest.jobs[j].chatEditDisposition == .proposed else { return }
            if apply {
                guard latest.jobs[j].studyEditTarget == nil else { throw LectureError.staleSnapshot }
                var edits = latest.jobs[j].chatEdits ?? []
                let hasReplacements = edits.contains(where: \.replacesFlipCard)
                if force {
                    guard !hasReplacements else {
                        throw LectureError.invalidMetadata("A card changed after this replacement was proposed. Ask chat for a fresh proposal.")
                    }
                    for i in edits.indices {
                        guard let card = latest.cards.first(where: { $0.id == edits[i].cardID && !$0.isSuperseded }),
                              let revision = card.currentRevisionID else { throw LectureError.missingCard(edits[i].cardID) }
                        if edits[i].caseEdits != nil {
                            guard edits[i].baseRevisionID == revision else {
                                throw LectureError.invalidMetadata("A solve card changed after its case proposal. Request a fresh case edit instead of force-applying it.")
                            }
                        } else {
                            edits[i].baseRevisionID = revision
                        }
                    }
                    if latest.jobs[j].chatCitationCardIDs == nil {
                        latest.jobs[j].chatCitationCardIDs = latest.jobs[j].chatCardVersions?.map(\.cardID)
                    }
                    latest.jobs[j].chatCardVersions = latest.cards.compactMap { c in c.currentRevisionID.map { ChatCardVersion(cardID: c.id, revisionID: $0, verdict: c.verdict, mathInterpretations: c.mathInterpretations) } }
                }
                latest.jobs[j].state = .running
                if preservesCardApproval { latest.jobs[j].preservesCardApproval = true }
                try LectureReducer.reduce(&latest, action: .applyChatEdits(jobID: id, edits: edits,
                    confirmsFlipReplacement: hasReplacements))
                latest.jobs[j].state = .succeeded; latest.jobs[j].chatEditDisposition = .applied
            } else { latest.jobs[j].chatEditDisposition = .dismissed }
            latest.currentChat.messages[m].pendingEdits = []; latest.currentChat.messages[m].conflictingCardIDs = []
        }; try await refresh()
    }
    public func sendFeedback(cardID: UUID, feedback: String, backend: AIBackend = .claudeCLI, model: String = "opus") async throws -> UUID {
        try await revise(cardID: cardID, feedback: feedback, backend: backend, model: model)
    }
}
