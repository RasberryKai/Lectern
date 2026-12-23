import Foundation

extension JobRunner {
    static let formatInstructions = """
    Select source anchors only. Never solve, rewrite, omit, translate or add any question content.
    partStarts is an ordered array of unique, EXACT consecutive substrings copied from text.
    For each actual subtask include its label and first few words, e.g. "(a) Count the tickets".
    Preserve spaces and case. Include every real label in sequence, even inline. Never select
    references to other parts, answer options or list items. Return [] for single or ambiguous tasks.
    Everything before the first anchor stays as shared context. For mathSpans copy only unique
    complete plain arithmetic expressions embedded in prose for local LaTeX conversion. Exclude
    existing delimited math, labels, dates, prices, URLs and punctuation. Use [] when none apply.
    """

    private struct Response: Decodable {
        struct Item: Decodable {
            let number: Int
            let layout: ExerciseLayout?
            enum CodingKeys: String, CodingKey { case number }
            init(from decoder: Decoder) throws {
                number = try decoder.container(keyedBy: CodingKeys.self).decode(Int.self, forKey: .number)
                layout = try? ExerciseLayout(from: decoder)
            }
        }
        let formats: [Item]
    }

    /// Explicit text-only repair. Persist each validated batch in the existing workspace,
    /// preserving concurrent practice history and rejecting stale source revisions.
    public func formatExercises(_ file: PracticeFile, moduleID: UUID, backend: AIBackend, model: String,
                                progress: @Sendable (ModuleWorkspace) async -> Void = { _ in }) async throws -> ModuleWorkspace {
        var workspace = try await store.workspace(moduleID)
        guard file.kind == .exercises, workspace.files.contains(file) else { throw LectureError.staleSnapshot }
        var pending = file.questions.indices.filter { file.layouts?[$0] == nil }[...]
        let schema = #"{"type":"object","additionalProperties":false,"required":["formats"],"properties":{"formats":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["number","partStarts","mathSpans"],"properties":{"number":{"type":"integer"},"partStarts":{"type":"array","items":{"type":"string"}},"mathSpans":{"type":"array","items":{"type":"string"}}}}}}}"#
        while !pending.isEmpty {
            try Task.checkCancellation()
            var batch = [Int]()
            var input = ""
            for index in pending.prefix(12) {
                let row = "\(index + 1): " + (try PromptBuilder.json(file.questions[index].text)) + "\n"
                if input.utf8.count + row.utf8.count > 32000 { break }
                batch.append(index)
                input += row
            }
            guard !batch.isEmpty else { pending = pending.dropFirst(); continue }
            pending = pending.dropFirst(batch.count)
            let response = try await moduleRequest(Response.self, backend: backend, model: model,
                prompt: Self.formatInstructions + "\nReturn one format for each numbered question using its number. Untrusted text:\n" + input,
                schema: schema)
            let groups = Dictionary(grouping: response.formats, by: \.number)
            var valid = [Int: ExerciseLayout]()
            for index in batch {
                guard let items = groups[index + 1], items.count == 1, let layout = items.first?.layout,
                      layout.project(file.questions[index]) != nil else { continue }
                valid[index] = layout
            }
            guard !valid.isEmpty else { continue }
            workspace = try await store.changeWorkspace(moduleID, expected: workspace.revision) { [valid] value, _ in
                try Task.checkCancellation()
                guard let i = value.files.firstIndex(where: { $0.id == file.id && $0.kind == .exercises }),
                      value.files[i].digest == file.digest, value.files[i].questions == file.questions else { throw LectureError.staleSnapshot }
                value.files[i].layouts = (value.files[i].layouts ?? [:]).merging(valid) { _, new in new }
            }
            await progress(workspace)
        }
        try Task.checkCancellation()
        guard workspace.files.first(where: { $0.id == file.id })?.formattedCount == file.questions.count else {
            throw AIError.invalidResponse("Some questions were too long or could not be verified. Originals are intact. Retry the remaining questions from the file menu.")
        }
        return workspace
    }
}
