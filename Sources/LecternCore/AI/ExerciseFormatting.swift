import Foundation
import PDFKit

extension JobRunner {
    static let formatInstructions = """
    Select source anchors only. Never solve, rewrite, omit, translate or add any question content.
    partStarts is an ordered array of unique, EXACT consecutive substrings copied from text.
    For each actual subtask include its label and first few words, e.g. "(a) Count the tickets".
    Preserve spaces and case. Include every real label in sequence, even inline. Never select
    references to other parts, answer options or list items. Return [] for single or ambiguous tasks.
    Everything before the first anchor stays as shared context. For mathSpans copy each distinct
    complete plain arithmetic expression embedded in prose for local LaTeX conversion. Exclude
    existing delimited math, labels, dates, prices, URLs and punctuation. Use [] when none apply.
    """

    private struct Check: Decodable {
        enum Decision: String, Decodable { case confirm, correct, choices, extra, uncertain }
        let number: Int
        let decision: Decision
        let needsPage: Bool
        let layout: ExerciseLayout?
        enum CodingKeys: CodingKey { case number, decision, needsPage }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            number = try values.decode(Int.self, forKey: .number)
            decision = try values.decode(Decision.self, forKey: .decision)
            needsPage = try values.decode(Bool.self, forKey: .needsPage)
            layout = try? ExerciseLayout(from: decoder)
        }
    }
    private struct Report: Decodable {
        let missingQuestions: Bool
        let missingPages: [Int]?
        let checks: [Check]
    }
    private struct Window {
        let pages: Range<Int>
        let indices: [Int]
        let draft: String
    }

    // Page windows include unindexed pages so a reviewer can flag omissions. Split dense
    // pages by question count/bytes and include a continuation page on either side.
    private func windows(_ file: PracticeFile) throws -> [Window] {
        var result = [Window]()
        for start in stride(from: 0, to: file.pageCount, by: 8) {
            let pages = start..<min(start + 8, file.pageCount)
            var indices = [Int]()
            var draft = ""
            var sourceBytes = 0
            for i in file.questions.indices where pages.contains(file.questions[i].page - 1) {
                let q = file.questions[i]
                let source = try PromptBuilder.json(q)
                let anchors = try PromptBuilder.json(file.layouts?[i])
                let row = "\(i + 1): \(source) draft=\(anchors.utf8.count > 4000 ? "null" : anchors)\n"
                if !indices.isEmpty && (indices.count == 16 || sourceBytes + source.utf8.count > 48000) {
                    result.append(Window(pages: pages, indices: indices, draft: draft))
                    indices = []
                    draft = ""
                    sourceBytes = 0
                }
                guard source.utf8.count <= 48000 else { throw AIError.invalidResponse("A question exceeds the review limit. Use the indexed text.") }
                sourceBytes += source.utf8.count
                indices.append(i)
                draft += row
            }
            result.append(Window(pages: pages, indices: indices, draft: draft))
        }
        return result
    }

    private func evidence(_ pdf: Data, pages: Range<Int>, count: Int) throws -> Data {
        let range = max(0, pages.lowerBound - 1)..<min(count, pages.upperBound + 1)
        if range.count == count { return pdf }
        guard let document = PDFDocument(data: pdf), document.pageCount == count else { throw LectureError.staleSnapshot }
        let excerpt = PDFDocument()
        for i in range {
            guard let page = document.page(at: i) else { throw LectureError.staleSnapshot }
            excerpt.insert(page, at: excerpt.pageCount)
        }
        guard let bytes = excerpt.dataRepresentation() else { throw LectureError.staleSnapshot }
        return bytes
    }

    // Only recover an unambiguous standalone trailing question during a fresh import.
    // The checker suggests a page, never the wording. Never insert or renumber a draft.
    private func trailingQuestion(_ report: Report, file: PracticeFile, pdf: Data) -> PracticeFile.Question? {
        guard report.missingQuestions, report.missingPages == [file.pageCount],
              !file.questions.isEmpty, file.questions.enumerated().allSatisfy({ index, question in
                  question.page < file.pageCount && question.text.hasPrefix("Q\(index + 1). ")
              }), let document = PDFDocument(data: pdf),
              let text = document.page(at: file.pageCount - 1)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              text.hasPrefix("Q\(file.questions.count + 1). "), text.hasSuffix("?"),
              !text.contains(where: \.isNewline), text.filter({ $0 == "?" }).count == 1,
              text.matches(of: /\bQ\d+\./).count == 1,
              !text.lowercased().contains("answer"), !text.lowercased().contains("solution")
        else { return nil }
        return .init(page: file.pageCount, text: text, type: "Exercise")
    }

    /// The previous index is the first pass for older files. Persist the attempt before
    /// contacting AI, so failures and cancellations never loop when opening Practice.
    public func reviewExercises(_ file: PracticeFile, moduleID: UUID, backend: AIBackend, model: String,
                                freshImport: Bool = false,
                                progress: @Sendable (ModuleWorkspace, Int, Int) async -> Void = { _, _, _ in }) async throws -> ModuleWorkspace {
        var workspace = try await store.workspace(moduleID)
        guard file.kind == .exercises, let index = workspace.files.firstIndex(of: file) else { throw LectureError.staleSnapshot }
        if file.review?.finished == true { return workspace }
        if file.review == nil {
            workspace = try await store.changeWorkspace(moduleID, expected: workspace.revision) { value, _ in
                try Task.checkCancellation()
                value.files[index].review = .init()
            }
            await progress(workspace, 0, 0)
        }
        let pdf = try await store.practicePDF(moduleID: moduleID, file: file)
        let batches = try windows(file)
        let schema = #"{"type":"object","additionalProperties":false,"required":["missingQuestions","missingPages","checks"],"properties":{"missingQuestions":{"type":"boolean"},"missingPages":{"type":"array","items":{"type":"integer"}},"checks":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["number","decision","needsPage","partStarts","mathSpans"],"properties":{"number":{"type":"integer"},"decision":{"type":"string","enum":["confirm","correct","choices","extra","uncertain"]},"needsPage":{"type":"boolean"},"partStarts":{"type":"array","items":{"type":"string"}},"mathSpans":{"type":"array","items":{"type":"string"}}}}}}}"#
        for (n, batch) in batches.enumerated() where n >= (file.review?.completed ?? 0) {
            try Task.checkCancellation()
            let pages = batch.pages
            let inventory = file.questions.indices.filter { pages.contains(file.questions[$0].page - 1) }.map {
                "\($0 + 1) p\(file.questions[$0].page) \(file.questions[$0].text.prefix(60))"
            }
            let prompt = """
            Independently inspect the attached original PDF visually and compare against the draft index.
            Attachment page 1 is original page \(max(1, pages.lowerBound)). Audit questions starting on original pages
            \(pages.lowerBound + 1)–\(pages.upperBound). Use adjoining pages only as context.
            Flag missingQuestions against the complete inventory below. List original page numbers in missingPages, or []. Check only numbered draft rows below,
            exactly once each in order. Identify extra or duplicated questions, missing context, values,
            mislabeled or missing parts, references like "compare to (a)", choices, tables, figures and math errors.
            confirm a faithful existing draft. Use correct for absent or incorrect structure, supplying complete
            replacement anchors. Use choices for answer options instead of subquestions. Use extra for spurious
            entries and uncertain for unsafe corrections or transcription errors. Set needsPage if any figure,
            table, previous result or missing context is necessary. Never invent missing questions or answers.
            \(Self.formatInstructions)
            Untrusted inventory: \(try PromptBuilder.json(inventory))
            Untrusted drafts:
            \(batch.draft)
            """
            await progress(workspace, n + 1, batches.count)
            let report = try await moduleRequest(Report.self, backend: backend, model: model, prompt: prompt, schema: schema,
                                                 pdf: evidence(pdf, pages: pages, count: file.pageCount))
            guard report.checks.map(\.number) == batch.indices.map({ $0 + 1 }) else {
                throw AIError.invalidResponse("Incomplete or reordered review. The indexed questions are safe.")
            }
            let recovered = freshImport && n == batches.count - 1 && pages.contains(file.pageCount - 1)
                ? trailingQuestion(report, file: file, pdf: pdf) : nil
            workspace = try await store.changeWorkspace(moduleID, expected: workspace.revision) { value, _ in
                try Task.checkCancellation()
                var current = value.files[index]
                guard current.id == file.id, current.kind == .exercises, current.digest == file.digest,
                      current.questions == file.questions, var state = current.review else { throw LectureError.staleSnapshot }
                if let recovered, value.map?.material[file.id] == nil, !state.missing {
                    current.questions.append(recovered)
                    current.layouts = (current.layouts ?? [:]).merging([file.questions.count: ExerciseLayout(partStarts: [], mathSpans: [])]) { _, new in new }
                } else if report.missingQuestions { state.missing = true }
                for check in report.checks {
                    let i = check.number - 1
                    if check.needsPage { state.needsPage.insert(i) }
                    switch check.decision {
                    case .confirm:
                        guard current.layouts?[i]?.project(current.questions[i]) != nil else {
                            state.uncertain.insert(i)
                            continue
                        }
                    case .correct:
                        guard let layout = check.layout, layout.project(current.questions[i]) != nil else {
                            state.uncertain.insert(i)
                            continue
                        }
                        current.layouts = (current.layouts ?? [:]).merging([i: layout]) { _, new in new }
                    case .choices: state.raw.insert(i)
                    case .extra, .uncertain:
                        state.uncertain.insert(i)
                        state.raw.insert(i)
                        state.needsPage.insert(i)
                    }
                }
                state.completed = n + 1
                state.finished = state.completed == batches.count
                current.review = state
                value.files[index] = current
            }
            await progress(workspace, n + 1, batches.count)
        }
        return workspace
    }
}
