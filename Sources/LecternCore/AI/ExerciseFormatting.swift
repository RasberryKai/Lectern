import Foundation
import PDFKit

extension JobRunner {
    static let formatInstructions = """
    Preserve the original text verbatim. Never solve, rewrite, omit, translate or add content.
    partStarts must cover ALL actual subquestions in order, inline or multiline. Copy unique exact
    consecutive substrings including the printed label and opening words, e.g. "(a) Count the tickets".
    Keep case and spacing. Leave the entire shared stem before the first anchor. Never select
    references, choices or list items. Return [] for a single or ambiguous task.
    For the shared stem and every part, encode EVERY mathematical expression as display-ready
    LaTeX, including inline notation embedded in prose, symbols, signed values, point coordinates,
    derivatives, subscripts, nested roots, powers, logarithms, functions and domain conditions.
    For each distinct expression in mathSpans, copy its complete exact source substring into source
    and give its faithful LaTeX in latex with \\(...\\) delimiters. Preserve existing delimited LaTeX.
    Keep surrounding prose, sentence punctuation, labels, references, prices, dates and URLs outside.
    Check balanced groups and preserve signs, argument order and scope. Never guess unclear notation.
    Use [] when no expressions occur.
    """

    static let mathSchema = #"{"type":"array","items":{"type":"object","additionalProperties":false,"required":["source","latex"],"properties":{"source":{"type":"string"},"latex":{"type":"string"}}}}"#

    static let figureSchema = #"{"type":"array","items":{"type":"object","additionalProperties":false,"required":["page","part","x","y","width","height"],"properties":{"page":{"type":"integer"},"part":{"type":"integer"},"x":{"type":"number"},"y":{"type":"number"},"width":{"type":"number"},"height":{"type":"number"}}}}"#
    static let figureCoordinates = """
    figures uses original 1-based PDF page numbers and fractions of the visible rotated CropBox,
    x,y from TOP LEFT, width,height in (0,1]. part=0 means shared question, 1=A, 2=B etc.
    At most one diagram or table per owner. Include axes, labels, legends, avoid adjacent questions,
    solutions or unrelated content. Never redraw or describe a figure in place of original evidence.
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

    private struct Evidence {
        let pdf: Data
        var shown: [Int: [FigureBox]]
        var manifest: String
    }

    private func evidence(_ pdf: Data, batch: Window, file: PracticeFile) throws -> Evidence {
        let range = max(0, batch.pages.lowerBound - 1)..<min(file.pageCount, batch.pages.upperBound + 1)
        var shown = [Int: [FigureBox]](), manifest = ""
        let excerpt = PDFDocument()
        guard let document = PDFDocument(data: pdf), document.pageCount == file.pageCount else { throw LectureError.staleSnapshot }
        for i in range {
            guard let page = document.page(at: i) else { throw LectureError.staleSnapshot }
            excerpt.insert(page, at: excerpt.pageCount)
        }
        if let provider = CGDataProvider(data: pdf as CFData), let source = CGPDFDocument(provider) {
            for i in batch.indices {
                try Task.checkCancellation()
                guard let layout = file.layouts?[i], let boxes = layout.figures else { continue }
                let parts = layout.project(file.questions[i]) == nil ? 0 : layout.partStarts.count
                for box in boxes where excerpt.pageCount - range.count < 12 {
                    guard box.valid, box.part <= parts, box.page > 0, box.page <= file.pageCount,
                          abs(box.page - file.questions[i].page) <= 1, range.contains(box.page - 1),
                          boxes.filter({ $0.part == box.part }).count == 1,
                          let image = box.image(in: source, limit: 640),
                          let candidate = PDFPage(image: NSImage(cgImage: image, size: .zero)) else { continue }
                    excerpt.insert(candidate, at: excerpt.pageCount)
                    shown[i, default: []].append(box)
                    manifest += "Attachment page \(excerpt.pageCount): candidate for question \(i + 1), \(try PromptBuilder.json(box))\n"
                }
            }
        }
        if range.count == file.pageCount && shown.isEmpty { return Evidence(pdf: pdf, shown: [:], manifest: "") }
        guard let bytes = excerpt.dataRepresentation() else { throw LectureError.staleSnapshot }
        return Evidence(pdf: bytes, shown: shown, manifest: manifest)
    }

    private func checkedFigures(_ check: Check, _ shown: [FigureBox], file: PracticeFile, pdf: Data) -> [PracticeFigure] {
        let i = check.number - 1
        guard check.decision == .confirm || check.decision == .correct,
              !shown.isEmpty, let layout = file.layouts?[i], let boxes = check.layout?.figures,
              let provider = CGDataProvider(data: pdf as CFData), let source = CGPDFDocument(provider) else { return [] }
        return shown.compactMap { original in
            let matches = boxes.filter { $0.part == original.part }
            guard matches.count == 1, let box = matches.first, box.matches(original),
                  box.part <= layout.partStarts.count, box.image(in: source, limit: 640) != nil else { return nil }
            return PracticeFigure(file: file, index: i, box: box, adjusted: box != original)
        }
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
        let schema = #"{"type":"object","additionalProperties":false,"required":["missingQuestions","missingPages","checks"],"properties":{"missingQuestions":{"type":"boolean"},"missingPages":{"type":"array","items":{"type":"integer"}},"checks":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["number","decision","needsPage","partStarts","mathSpans","figures"],"properties":{"number":{"type":"integer"},"decision":{"type":"string","enum":["confirm","correct","choices","extra","uncertain"]},"needsPage":{"type":"boolean"},"partStarts":{"type":"array","items":{"type":"string"}},"mathSpans":\#(Self.mathSchema),"figures":\#(Self.figureSchema)}}}}}"#
        for (n, batch) in batches.enumerated() where n >= (file.review?.completed ?? 0) {
            try Task.checkCancellation()
            let pages = batch.pages
            let inventory = file.questions.indices.filter { pages.contains(file.questions[$0].page - 1) }.map {
                "\($0 + 1) p\(file.questions[$0].page) \(file.questions[$0].text.prefix(60))"
            }
            let attachment = try evidence(pdf, batch: batch, file: file)
            let prompt = """
            Independently inspect the attached original PDF visually and compare against the draft index.
            Attachment page 1 is original page \(max(1, pages.lowerBound)). Audit questions starting on original pages
            \(pages.lowerBound + 1)–\(pages.upperBound). Use adjoining pages only as context.
            Flag missingQuestions against the complete inventory below. List original page numbers in missingPages, or []. Check only numbered draft rows below,
            exactly once each in order. Identify extra or duplicated questions, missing context, values,
            mislabeled or missing parts, references like "compare to (a)", choices, tables, figures and math errors.
            confirm a faithful existing draft. Use correct for absent or incorrect structure, supplying complete
            replacement anchors and mathSpans for every part. Check inline LaTeX against the original
            even when the labels are correct. Set needsPage for unclear notation. Use choices for answer options instead of subquestions. Use extra for spurious
            entries and uncertain for unsafe corrections or transcription errors. Set needsPage if any figure,
            table, previous result or missing context is necessary. Never invent missing questions or answers.
            \(Self.formatInstructions)
            \(Self.figureCoordinates)
            Appended candidate pages below are crops, NEVER additional questions. Compare each to its
            original page. Return figures only for listed candidates with correct ownership. Repeat the
            exact box if complete or adjust its bounds slightly to fix clipping. Never change owner or page.
            Omit uncertain or irrelevant crops. Set needsPage for missing or uncertain visuals.
            \(attachment.manifest)
            Untrusted inventory: \(try PromptBuilder.json(inventory))
            Untrusted drafts:
            \(batch.draft)
            """
            await progress(workspace, n + 1, batches.count)
            let report = try await moduleRequest(Report.self, backend: backend, model: model, prompt: prompt, moduleID: moduleID, schema: schema,
                                                 pdf: attachment.pdf)
            guard report.checks.map(\.number) == batch.indices.map({ $0 + 1 }) else {
                throw AIError.invalidResponse("Incomplete or reordered review. The indexed questions are safe.")
            }
            let recovered = freshImport && n == batches.count - 1 && pages.contains(file.pageCount - 1)
                ? trailingQuestion(report, file: file, pdf: pdf) : nil
            try Task.checkCancellation()
            let accepted = Dictionary(uniqueKeysWithValues: report.checks.map { check in
                (check.number - 1, checkedFigures(check, attachment.shown[check.number - 1] ?? [], file: file, pdf: pdf))
            })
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
                    let draft = current.layouts?[i]
                    if draft?.figures != nil || check.layout?.figures != nil || check.needsPage { state.needsPage.insert(i) }
                    switch check.decision {
                    case .confirm:
                        guard current.layouts?[i]?.project(current.questions[i]) != nil else {
                            state.uncertain.insert(i)
                            continue
                        }
                    case .correct:
                        guard var layout = check.layout, layout.project(current.questions[i]) != nil else {
                            state.uncertain.insert(i)
                            continue
                        }
                        layout.figures = draft?.figures
                        current.layouts = (current.layouts ?? [:]).merging([i: layout]) { _, new in new }
                    case .choices: state.raw.insert(i)
                    case .extra, .uncertain:
                        state.uncertain.insert(i)
                        state.raw.insert(i)
                        state.needsPage.insert(i)
                    }
                    guard !state.raw.contains(i) else { continue }
                    let images = (accepted[i] ?? []).filter { $0.belongs(to: current, question: i) }
                    if !images.isEmpty { state.figures = (state.figures ?? [:]).merging([i: images]) { _, new in new } }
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
