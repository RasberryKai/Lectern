import PDFKit
import Testing
@testable import LecternApp
@testable import LecternCore

@MainActor struct PracticeVariantTests {
    let approved = #"{"key":{"kind":"number","value":"12"},"solution":"Combine the two groups: \\(7 + 5 = 12\\) tiles.","checks":{"correctWorkedSolution":true,"solvableAlone":true,"exactSkill":true,"groundedCitations":true,"matchesVariationGoal":true,"necessaryCoverage":true,"matchesPreferences":true,"noAnswerLeakage":true,"validInlineMath":true}}"#

    @Test func agreement() {
        let half = VariantAnswer(kind: .number, value: "1/2")
        #expect(half.agrees(with: .init(kind: .number, value: "0.5")))
        #expect(!half.agrees(with: .init(kind: .number, value: "0.5001")))
        #expect(!half.agrees(with: .init(kind: .written, value: "")))
        #expect(!VariantAnswer(kind: .date, value: "2027-02-29").valid)
        #expect(!VariantAnswer(kind: .written, value: "x + x").valid)
    }

    @Test func textChecks() {
        #expect(VariantDraft.validText(#"Find the slope at \(x=4\)."#))
        for text in [#"Compute \(x^3."#, #"Find \(x^{3\)."#, "Answer x^2 = 4", #"Click \(\href{foo}{x}\)."#] {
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
        let draft = #"{"skill":"\#(skill.id)","worthwhile":true,"variation":"drill","coverage":"combined quantities","question":"A tray has \\(7\\) red and \\(5\\) blue tiles. How many tiles are there in total?","key":{"kind":"number","value":"12"},"sources":[1]}"#
        let renumbered = #"{"skill":"\#(skill.id)","worthwhile":true,"variation":"drill","coverage":"new label","question":"9. Add 02 and 3.0!","key":{"kind":"number","value":"5"},"sources":[1]}"#
        for invalid in [renumbered, draft.replacingOccurrences(of: "drill", with: "unknown"),
                        draft.replacingOccurrences(of: "[1]", with: "[1,1]"),
                        draft.replacingOccurrences(of: "[1]", with: #"[1],"grade":true"#),
                        draft.replacingOccurrences(of: "[1]", with: "[2]"),
                        draft.replacingOccurrences(of: skill.id.uuidString, with: UUID().uuidString),
                        draft.replacingOccurrences(of: "true", with: "false"), "{}"] {
            let fake = FakeAIProvider(responses: [.init(content: invalid)])
            let job = JobRunner(store: store, providers: [fake])
            do {
                _ = try await job.practiceVariant(choice, backend: .claudeCLI, model: "opus") {}
                Issue.record("Accepted bad draft")
            } catch {}
            #expect(await fake.requests.count == 1)
        }
        let wrong = draft.replacingOccurrences(of: #""value":"12""#, with: #""value":"13""#)
        let blind = FakeAIProvider(responses: [.init(content: wrong), .init(content: approved)])
        do {
            _ = try await JobRunner(store: store, providers: [blind]).practiceVariant(choice, backend: .claudeCLI, model: "opus") {}
            Issue.record("Accepted a plausible wrong key")
        } catch VariantFailure.unsuitable {}
        let requestsBlind = await blind.requests
        try #require(requestsBlind.count == 2)
        #expect(!requestsBlind[1].prompt.contains(#""13""#))
        #expect(!requestsBlind[1].prompt.contains("combined quantities"))
        #expect(requestsBlind[1].prompt.contains("A tray has"))
        #expect(try await store.workspace(module.id) == ready)
        let canceled = FakeAIProvider(responses: [.init(content: draft)])
        let work = Task {
            try await JobRunner(store: store, providers: [canceled]).practiceVariant(choice, backend: .claudeCLI, model: "opus") {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { _ = try await work.value; Issue.record("Ignored stop") } catch is CancellationError {}
        #expect(await canceled.requests.count == 1)
        let cosmetic = approved.replacingOccurrences(of: #""matchesVariationGoal":true"#, with: #""matchesVariationGoal":false"#)
        let fake = FakeAIProvider(responses: [draft, cosmetic,
                                              draft, approved, draft].map { .init(content: $0) })
        let job = JobRunner(store: store, providers: [fake])
        do {
            _ = try await job.practiceVariant(choice, backend: .claudeCLI, model: "opus") {}
            Issue.record("Accepted failed check")
        } catch VariantFailure.unsuitable {}
        #expect(try await store.workspace(module.id) == ready)
        let (variant, saved) = try await job.practiceVariant(choice, backend: .claudeCLI, model: "opus", now: now) {}
        let requests = await fake.requests
        #expect(requests.count == 4)
        for request in requests.suffix(2) {
            #expect(request.pdf == nil && request.prompt.contains(preference))
            #expect(request.prompt.contains("Exam imminent") == near)
            #expect(request.prompt.contains("missed target skill") && request.prompt.contains("cosmetic rewrites"))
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
        session.skip()
        #expect(session.ended && session.finished.isEmpty)
        let reopened = try await store.workspace(module.id)
        let resume = try #require(scope(reopened))
        let (same, _) = try await job.practiceVariant(resume, backend: .claudeCLI, model: "opus") {}
        #expect(same == variant && reopened == saved)
        #expect(await fake.requests.count == 4)
        let next = try #require(PracticeSession.generated(same, workspace: reopened))
        await next.submit()
        #expect(next.feedback?.suggestion == nil && next.verdict == nil)
        next.verdict = .gotIt
        await next.advance { response in
            _ = try await store.savePracticeAttempt(response, moduleID: module.id, revision: saved.revision)
        }
        let finished = try await store.workspace(module.id)
        #expect(finished.practice?.attempts == [attempt] + next.finished)
        #expect(finished.practice?.attempts.last?.skills == [skill.id] && finished.practice?.attempts.last?.taskID == same.id)
        let again = try #require(scope(finished))
        let fresh = draft.replacingOccurrences(of: #"\\(7\\) red and \\(5\\)"#, with: #"\\(8\\) red and \\(4\\)"#)
        let drill = try JSONDecoder().decode(VariantDraft.self, from: Data(fresh.utf8))
        try drill.validate(again, originals: ["Add 2 and 3."])
        do {
            _ = try await job.practiceVariant(again, backend: .claudeCLI, model: "opus") {}
            Issue.record("Repeated a delivered question")
        } catch VariantFailure.unsuitable {}
        #expect(await fake.requests.count == 5)
        #expect(await fake.requests.last?.prompt.contains("combined quantities") == true)
        try await store.updateModuleSettings(moduleID: module.id, name: created.name, plannedLectureCount: 1,
                                             examDate: nil, instructions: "Different")
        do {
            _ = try await job.practiceVariant(again, backend: .claudeCLI, model: "opus") {}
            Issue.record("Stale instructions")
        } catch LectureError.staleSnapshot {}
        #expect(await fake.requests.count == 5)
        #expect(try await store.workspace(module.id) == finished)
    }
}
