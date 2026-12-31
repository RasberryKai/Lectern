import Foundation

enum ChatDistillationTrigger: Equatable, Sendable {
    case answer(jobID: UUID)
}

struct ChatDistillationRequest: Sendable {
    var moduleID: UUID
    var lectureID: UUID
    var chatID: UUID
    var backend: AIBackend
    var model: String
    var trigger: ChatDistillationTrigger
}

extension JobRunner {
    private static func distillationModel(_ backend: AIBackend, requested: String) -> String {
        switch backend {
        case .claudeCLI: AISettings.learningPointCLIModel
        case .messagesAPI: AISettings.learningPointAPIModel
        case .codexCLI: requested.isEmpty || requested == "opus" ? AISettings.defaultCodexModel : requested
        }
    }

    func enqueueChatDistillation(_ request: ChatDistillationRequest) {
        guard canStartJobs else {
            if !deferredStartupDistillations.contains(where: { $0.chatID == request.chatID && $0.trigger == request.trigger }) {
                deferredStartupDistillations.append(request)
            }
            return
        }
        let id = UUID()
        let previous = distilChains[request.moduleID]?.task
        let task = Task {
            await previous?.value
            await self.runChatDistillation(request, distilID: id)
            self.finishChatDistillation(id, moduleID: request.moduleID)
        }
        active[id] = task
        distilChains[request.moduleID] = (id, task)
    }
    private func finishChatDistillation(_ id: UUID, moduleID: UUID) {
        if distilChains[moduleID]?.id == id { distilChains.removeValue(forKey: moduleID) }
        finishDistil(id)
    }


    func runChatDistillation(_ input: ChatDistillationRequest, distilID: UUID) async {
        var failureHandled = false
        let parentJobID: UUID
        switch input.trigger { case .answer(let id): parentJobID = id }
        let warningJobID = parentJobID
        do {
            let lecture = try await store.loadLecture(moduleID: input.moduleID, lectureID: input.lectureID)
            guard let path = lecture.chatPath(input.chatID) else { return }
            let chat = lecture[keyPath: path]
            let olderCount = max(0, chat.messages.count - 20)
            let summarizedCount = min(olderCount, max(0, chat.summarizedMessageCount ?? 0))
            let older = chat.messages.dropFirst(summarizedCount).prefix(olderCount - summarizedCount)
            let correction = try await store.correction(input, jobID: parentJobID)
            guard correction != nil || !older.isEmpty else { return }
            let module = try await store.loadModule(moduleID: correction?.moduleID ?? input.moduleID)
            let directory = store.jobDirectory(moduleID: input.moduleID, lectureID: input.lectureID, jobID: distilID)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var prompt = try correction?.prompt(in: module.knowledge)
                ?? "Summarize older messages only. Return scope none, wish empty and earlierID null."
            let lines = older.map { ["role": $0.role.rawValue, "text": String($0.text.prefix(2400))] }
            prompt += """

            Return summary: at most THREE LINES, update PREVIOUS SUMMARY only with NEWLY OLDER MESSAGES.
            Never include the latest exchange. Retain the previous summary if there are no older messages.
            PREVIOUS SUMMARY:
            \(chat.summary)
            NEWLY OLDER MESSAGES:
            \(try PromptBuilder.json(lines))
            """
            prompt += try module.studyContext(rules: await store.loadRules())
            let schema = ChatInsight.schema
            let diagnosticContext = ["feature": "moduleKnowledge", "purpose": correction == nil ? "summary" : "correction",
                "parentJobID": parentJobID.uuidString, "trigger": "answer", "triggerID": parentJobID.uuidString,
                "moduleID": module.id.uuidString, "lectureID": input.lectureID.uuidString, "chatID": input.chatID.uuidString]
            let distilModel = Self.distillationModel(input.backend, requested: input.model)
            var request = AIRequest(jobID: distilID, kind: .distil, model: distilModel, prompt: prompt, pdf: nil, workingDirectory: directory)
            request.systemPrompt = PromptBuilder.systemPrompt(for: .distil)
            request.outputSchemaOverride = schema
            request.diagnosticContext = diagnosticContext
            let jobPages: [Int] = []
            var distilJob = Job(id: distilID, kind: .distil, pages: jobPages, backend: input.backend, threadID: input.chatID, prompt: request.prompt, model: request.model)
            distilJob.inputHash = try Self.inputHash(request)
            distilJob.pdfLayoutRevision = lecture.pdfLayoutRevision
            let frozenDistilJob = distilJob

            let windowCount = older.count
            try await AIDiagnostics.withTrace(request: request, backend: input.backend) { trace in
                trace.setMetadata(["trigger": "answer", "triggerID": parentJobID.uuidString,
                                   "windowMessages": windowCount, "promptCharacters": prompt.count])
                trace.record("background_distillation_started", ["parentJobID": parentJobID.uuidString,
                                                                  "trigger": "answer", "triggerID": parentJobID.uuidString])
                do {
                    trace.phase("snapshot_persistence")
                    try JSONEncoder().encode(Snapshot(request: request, learningPointIDs: [])).write(to: directory.appendingPathComponent("snapshot.json"), options: .atomic)
                    _ = try await store.updateLecture(moduleID: input.moduleID, lectureID: input.lectureID) {
                        guard $0.pdfLayoutRevision == frozenDistilJob.pdfLayoutRevision else { throw LectureError.staleSnapshot }
                        $0.jobs.append(frozenDistilJob)
                    }

                    trace.phase("provider_execution")
                    guard let provider = providers[input.backend] else { throw AIError.configuration("Provider unavailable.") }
                    let response = try await provider.execute(request) { event in trace.event(event) }
                    let usageReported = response.usage.inputTokens > 0 || response.usage.outputTokens > 0 || response.usage.costUSD != nil ||
                        response.usage.cacheReadInputTokens != nil || response.usage.cacheCreationInputTokens != nil
                    trace.record("provider_returned", ["usageReported": usageReported])
                    recordRunnerResponse(response, trace: trace)

                    trace.phase("response_validation")
                    let data = Data(response.content.utf8)

                    let result = try JSONDecoder().decode(ChatInsight.self, from: data)
                    trace.phase("lecture_persistence")
                    try Task.checkCancellation()
                    try await store.finishInsight(input, id: distilID, usage: response.usage, result: result,
                                                  chat: chat, olderCount: olderCount, correction: correction)
                    trace.record("background_distillation_landed", ["parentJobID": parentJobID.uuidString, "jobID": distilID.uuidString])
                    emit(moduleID: input.moduleID, lectureID: input.lectureID, jobID: warningJobID, event: .stage("Succeeded"))
                } catch let operationError {
                    failureHandled = true
                    var message = operationError.localizedDescription
                    if let logPath = diagnosticLogPath(trace) { message += "\nAI diagnostics: \(logPath)" }
                    trace.failure(operationError, event: "background_distillation_failed", fields: ["parentJobID": parentJobID.uuidString])
                    let persistedMessage = message
                    _ = try? await store.updateLecture(moduleID: input.moduleID, lectureID: input.lectureID) { latest in
                        if let j = latest.jobs.firstIndex(where: { $0.id == distilID }) { latest.jobs[j].state = .failed; latest.jobs[j].error = persistedMessage; latest.jobs[j].finishedAt = Date() }
                    }
                    emit(moduleID: input.moduleID, lectureID: input.lectureID, jobID: warningJobID, event: .stage("Succeeded"),
                         warning: "Answer saved. The background check failed: \(message)")
                    throw operationError
                }
            }
        } catch {
            guard !failureHandled else { return }
            let message = error.localizedDescription
            _ = try? await store.updateLecture(moduleID: input.moduleID, lectureID: input.lectureID) { latest in
                if let j = latest.jobs.firstIndex(where: { $0.id == distilID }) { latest.jobs[j].state = .failed; latest.jobs[j].error = message; latest.jobs[j].finishedAt = Date() }
            }
            emit(moduleID: input.moduleID, lectureID: input.lectureID, jobID: warningJobID, event: .stage("Succeeded"), warning: "Answer saved. The background check failed: \(message)")
        }
    }
}
