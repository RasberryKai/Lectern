import PDFKit
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor struct PracticeVariantTests {
    nonisolated static func tiles(_ skill: UUID, source: Int = 1) -> String {
        #"{"skill":"\#(skill)","coverage":"combined quantities","question":"A tray has \\(7\\) red and \\(5\\) blue tiles. How many tiles are there in total?","key":{"kind":"number","value":"12"},"sources":[\#(source)],"solution":"Combine the two groups: \\(7 + 5 = 12\\) tiles.","rubrics":[{"skill":"\#(skill)","step":"How many tiles","criterion":"Combine both groups to find the total.","source":\#(source)}]}"#
    }

    @Test func advisoryCoverage() throws {
        for backend in AIBackend.allCases {
            let schema = try JSONSerialization.jsonObject(with: Data(VariantDraft.schema(for: backend).utf8))
            let fields = try #require(schema as? [String: Any])
            let required = try #require(fields["required"] as? [String])
            #expect(required.contains("coverage") == (backend == .codexCLI))
            #expect(Set(required).subtracting(["coverage", "context"]) == ["skill", "sources", "parts"])
            if backend == .codexCLI {
                let properties = try #require(fields["properties"] as? [String: [String: Any]])
                #expect(properties["coverage"]?["type"] as? [String] == ["string", "null"])
            }
        }
        let draft = Self.tiles(UUID())
        func decode(_ field: String) throws -> VariantDraft {
            let text = draft.replacingOccurrences(of: #""coverage":"combined quantities","#, with: field)
            return try JSONDecoder().decode(VariantDraft.self, from: Data(text.utf8))
        }
        for field in ["", #""coverage":"  ","#, #""coverage":"456 + !","#, #""coverage":null,"#,
                      #""coverage":{"method":"Count"},"#, #""coverage":123,"#] {
            let decoded = try decode(field)
            #expect(decoded.coverageLabel(for: "  Add  ") == "Add")
            #expect(decoded.coverageLabel(for: String(repeating: "é", count: 120)) == String(repeating: "é", count: 96))
            #expect(decoded.coverageLabel(for: " ") == "Practice")
        }
        #expect(try decode(#""coverage":"  Count  ","#).coverageLabel(for: "Add") == "Count")
        #expect(throws: (any Error).self) { try decode(#""unexpected":true,"#) }
    }

    @Test func legacyPromptsRequirePairedSolutionsAndDistinctRubrics() throws {
        let id = UUID(), skill = UUID(), other = UUID()
        let prompt = #"Given \(x=2\): (a) Add three to x. (b) Double that result."#
        func variant(_ solution: String, step: String = "Double that") -> PracticeVariant {
            PracticeVariant(id: id, topicID: UUID(), skillID: skill, title: "Add", preferences: "",
                inventory: [], references: [], question: prompt, solution: solution, coverage: "Arithmetic",
                rubrics: [.init(task: id, part: 0, skill: skill, title: "Add", step: "Add three", criterion: "Add correctly."),
                          .init(task: id, part: 0, skill: other, title: "Double", step: step, criterion: "Multiply by two.")])
        }
        let solution = "(a) The sum is five. (b) The product is ten."
        let paired = variant(solution)
        let old = try JSONEncoder().encode(paired)
        let decoded = try JSONDecoder().decode(PracticeVariant.self, from: old)
        #expect(decoded == paired && decoded.parts == nil && decoded.task.id == id)
        #expect(decoded.task.parts.map(\.solution) == ["The sum is five.", "The product is ten."])
        #expect(decoded.task.parts.last?.rubrics?.first?.id == "\(id)/1/\(other)")
        for ambiguous in [variant("Five then ten."), variant(solution, step: "Both"), variant("(b) Five. (a) Ten.")] {
            #expect(ambiguous.task.parts.count == 1 && ambiguous.task.parts.first?.prompt == prompt)
        }
    }

    @Test func keyFormat() {
        #expect(VariantAnswer(kind: .number, value: "1/2").valid)
        #expect(!VariantAnswer(kind: .date, value: "2027-02-29").valid)
        #expect(!VariantAnswer(kind: .written, value: "x + x").valid)
    }

    @Test func textChecks() {
        #expect(VariantDraft.validText(#"Find the slope at \(x=4\)."#))
        #expect(VariantDraft.validText(#"Find the change for \(5\%\) growth."#))
        #expect(VariantDraft.validText(#"Evaluate \(\displaystyle \frac{1}{2}\)."#))
        for text in [#"Avoid \(5% hidden\)."#, #"Compute \(x^3."#, #"Find \(x^{3\)."#, "Answer x^2 = 4", #"Click \(\href{foo}{x}\)."#] {
            #expect(!VariantDraft.validText(text))
        }
    }

    @Test(arguments: [true, false])
    func delivery(near: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let created = try await store.createModule(name: "Workshop")
        let preference = near ? "Use minimal distinct applications." : "Use playful stories."
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let module = try await store.updateModuleSettings(moduleID: created.id, name: created.name, plannedLectureCount: 1,
            examDate: near ? try ExamDate(date: now) : nil, instructions: preference)
        let doc = PDFDocument()
        doc.insert(PDFPage(), at: 0)
        let pdf = try #require(doc.dataRepresentation())
        let file = PracticeFile(name: "Source", kind: .exercises, questions: [
            .init(page: 1, text: "Add 2 and 3.", type: "Exercise"),
            .init(page: 1, text: "Unrelated sentinel", type: "Exercise")
        ], pageCount: 1, digest: PromptBuilder.hash(pdf))
        let skill = TopicMap.Part(title: "Add", sources: [])
        let topic = TopicMap.Topic(title: "Arithmetic", parts: [skill])
        _ = try await store.addPractice([(file, pdf)], moduleID: module.id)
        let start = try await store.changeWorkspace(module.id) { @Sendable value, _ in
            var map = TopicMap()
            map.contents.topics = [topic]
            map.contents.evidence = [.init(fileID: file.id, question: 1, partID: skill.id)]
            value.map = map
        }
        func scope(_ value: ModuleWorkspace) -> VariantScope? {
            VariantScope(module: module, workspace: value, catalog: PracticeCatalog(value), topicID: topic.id, skillID: skill.id)
        }
        #expect(scope(start) == nil)
        let sheet = try #require(PracticePilot.template(topicID: topic.id, file: file, workspace: start))
        let original = try #require(try sheet.material(in: start).first)
        let attempt = PracticeAttempt(sessionID: UUID(), scope: .topic(topic.id), task: original,
                                      responses: [.init(answers: [.text("Private sentinel")], verdict: .missed, helped: false)])
        let ready = try await store.savePracticeAttempt(attempt, moduleID: module.id, revision: start.revision, pilot: sheet)
        let choice = try #require(scope(ready))
        let normal = Self.tiles(skill.id)
        let draft = near ? normal : normal.replacingOccurrences(of: "combined quantities", with: String(repeating: "x", count: 150))
        let expectedLabel = near ? "combined quantities" : skill.title
        for invalid in [draft.replacingOccurrences(of: "number", with: "unknown"),
                        draft.replacingOccurrences(of: "12", with: "NaN"),
                        draft.replacingOccurrences(of: "Combine the two groups", with: "https://example.org"),
                        draft.replacingOccurrences(of: "[1]", with: "[1,1]"),
                        draft.replacingOccurrences(of: "[1]", with: #"[1],"grade":true"#),
                        draft.replacingOccurrences(of: "[1]", with: "[2]"),
                        draft.replacingOccurrences(of: skill.id.uuidString, with: UUID().uuidString),
                        draft.replacingOccurrences(of: "rubrics", with: "missing"), "{}"] {
            let fake = FakeAIProvider(responses: [.init(content: invalid)])
            let job = JobRunner(store: store, providers: [fake])
            do {
                _ = try await job.practiceVariant(choice, backend: .claudeCLI, model: "opus")
                Issue.record("Accepted bad draft")
            } catch {}
            #expect(await fake.requests.count == 1)
        }
        #expect(try await store.workspace(module.id) == ready)
        let fake = FakeAIProvider(responses: [.init(content: draft), .init(content: draft)])
        let job = JobRunner(store: store, providers: [fake])
        let (variant, saved) = try await job.practiceVariant(choice, backend: .claudeCLI, model: "opus", now: now)
        let requests = await fake.requests
        try #require(requests.count == 1)
        #expect(variant.matchedKey == nil && variant.solution.contains("7 + 5"))
        #expect(variant.coverage == expectedLabel)
        let schema = VariantDraft.schema(for: .claudeCLI)
        #expect(!schema.contains("worthwhile") && !schema.contains("variation"))
        for request in requests {
            #expect(request.pdf == nil && request.prompt.contains(preference))
            #expect(request.prompt.contains("Exam imminent") == near)
            #expect(request.prompt.contains("Prefer weak and untested"))
            #expect(!request.prompt.contains("\"due\"") && !request.prompt.contains("\"retained\""))
            #expect(request.prompt.contains("missed target skill") && request.prompt.contains("different exercise") && !request.prompt.contains("worthwhile"))
            #expect(request.prompt.contains("Add 2 and 3.") && !request.prompt.contains("sentinel"))
        }
        #expect(saved.files == ready.files && saved.practice == ready.practice)
        var relabeled = saved
        relabeled.files[0].kind = .exam
        #expect(scope(relabeled) == nil)
        var hidden = saved
        hidden.map?.contents.topics[0].parts[0].hidden = true
        #expect(scope(hidden) == nil)
        let session = try #require(PracticeSession.generated(variant, workspace: saved))
        #expect(session.current?.part.prompt == variant.question)
        await session.skipEmptyQuestion()
        #expect(session.ended && session.finished.isEmpty)
        let reopened = try await store.workspace(module.id)
        let resume = try #require(scope(reopened))
        let (same, _) = try await job.practiceVariant(resume, backend: .claudeCLI, model: "opus")
        #expect(same == variant && reopened == saved)
        #expect(await fake.requests.count == 1)
        let next = try #require(PracticeSession.generated(same, workspace: reopened))
        next.answers = [.text("12")]
        await next.submit()
        #expect(next.feedback?.suggestion == nil && next.verdict == nil)
        next.verdict = .gotIt
        await next.advance { response in
            _ = try await store.savePracticeAttempt(response, moduleID: module.id, revision: saved.revision)
        }
        let finished = try await store.workspace(module.id)
        #expect(finished.practice?.attempts == [attempt] + next.finished)
        #expect(finished.practice?.attempts.last?.skills == [skill.id] && finished.practice?.attempts.last?.taskID == same.id)
        #expect(PracticeSession.generated(same, workspace: finished) == nil)
        let again = try #require(scope(finished))
        #expect(again.pending == nil)
        let fresh = draft.replacingOccurrences(of: #"\\(7\\) red and \\(5\\)"#, with: #"\\(8\\) red and \\(4\\)"#)
        let drill = try JSONDecoder().decode(VariantDraft.self, from: Data(fresh.utf8))
        try drill.validate(again, originals: ["Add 2 and 3."])
        let repeated = try await job.prepareVariant(again, workspace: finished, backend: .claudeCLI, model: "opus")
        #expect(repeated.question == variant.question && repeated.coverage == variant.coverage && repeated.id != variant.id)
        #expect(await fake.requests.count == 2)
        #expect(await fake.requests.last?.prompt.contains(expectedLabel) == true)
        try await store.updateModuleSettings(moduleID: module.id, name: created.name, plannedLectureCount: 1,
                                             examDate: nil, instructions: "Different")
        do {
            _ = try await job.practiceVariant(again, backend: .claudeCLI, model: "opus")
            Issue.record("Stale instructions")
        } catch LectureError.staleSnapshot {}
        #expect(await fake.requests.count == 2)
        #expect(try await store.workspace(module.id) == finished)
    }
}
