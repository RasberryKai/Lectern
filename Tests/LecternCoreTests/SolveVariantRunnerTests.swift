import Foundation
import Testing
@testable import LecternCore

@Suite struct SolveVariantRunnerTests {
    @Test func orderingDraftsDoNotRequestVariants() async throws {
        let items = ["Identify the contract", "Identify performance obligations"]
        let sample = SolveCaseContent(prompt: "Arrange the steps.", fields: [
            SolveField(prompt: "Order", order: SolveOrder(items: items, sequences: [items]))
        ], explanation: "Start by identifying the contract.", variance: nil)
        let draft = SolveDraft(skill: "Recall the workflow", reason: "Arrange the steps", variation: "", sample: sample)
        #expect(draft.validated != nil)
        let provider = FakeAIProvider(responses: [])
        let runner = JobRunner(store: LibraryStore(rootURL: FileManager.default.temporaryDirectory), providers: [provider])
        let cases = try await runner.prepareSolveVariants(draft: draft, existingCases: [], count: 4,
                                                          backend: .claudeCLI, model: "opus")
        #expect(cases.isEmpty)
        #expect(await provider.requests.isEmpty)
    }

    @Test func variantKeysNeedAgreementFromAnIndependentSolve() async throws {
        let sample = exercise("Bag A has two red balls and two blue balls. Find the probability of red.", key: "1/2")
        let repeated = exercise(sample.prompt, key: "9")
        let wrong = exercise("Bag B has one red ball and two blue balls. Find the probability of red.", key: "999951")
        let correct = exercise("Bag C has eight red balls and two blue balls. Find the probability of red.", key: "4/5")
        let draft = SolveDraft(skill: "Compute a discrete probability", reason: "Practice identifying a sample space.",
                               variation: "Change the colors and their quantities.", sample: sample)
        let generated = try JSONEncoder().encode(["cases": [repeated, wrong, correct]])
        let verified = """
        {"cases":[
          {"index":0,"explanation":"One of three balls is red.","fields":[{"answers":["1/3"],"rows":[],"optionReasons":[],"noneReason":""}]},
          {"index":1,"explanation":"Eight of ten balls are red, which simplifies to four fifths.","fields":[{"answers":["0.8"],"rows":[],"optionReasons":[],"noneReason":""}]}
        ]}
        """
        let provider = FakeAIProvider(responses: [
            AIResponse(content: String(decoding: generated, as: UTF8.self)), AIResponse(content: verified)
        ])
        let runner = JobRunner(store: LibraryStore(rootURL: FileManager.default.temporaryDirectory), providers: [provider])
        let cases = try await runner.prepareSolveVariants(draft: draft, existingCases: [], count: 3,
                                                          backend: .claudeCLI, model: "opus")
        #expect(cases.map(\.prompt) == [correct.prompt])
        #expect(cases.first?.explanation == "Eight of ten balls are red, which simplifies to four fifths.")
        let requests = await provider.requests
        #expect(requests.count == 2)
        #expect(requests[0].outputSchema == AIOutputSchema.solveVariants(for: sample))
        #expect(requests[1].outputSchema == AIOutputSchema.verifiedSolveVariants)
        #expect(!requests[1].prompt.contains("999951"))
        #expect(!requests[1].prompt.contains("UNVERIFIED_EXPLANATION"))
        #expect(requests[1].prompt.contains(wrong.prompt))
        for request in requests {
            let schema = try #require(request.outputSchema)
            _ = try JSONSerialization.jsonObject(with: Data(schema.utf8))
        }
    }

    @Test func dateTaggedExponentKeysUseApprovedNumericControlsBeforeValidation() async throws {
        var exponent = SolveInput(kind: .number, answers: ["2"], formats: [.decimalComma, .decimalPoint], tolerance: 0.01)
        exponent.decimalPlaces = 2
        let sample = SolveCaseContent(prompt: "Solve 2^x = 4.", fields: [SolveField(prompt: "x", input: exponent)],
                                      explanation: "2 squared is 4.", variance: nil)
        let draft = SolveDraft(skill: "Find the exponent", reason: "Practice powers", variation: "Change the power.", sample: sample)
        let proposals = ["3", "4", "5", "6", "2026-12-01"].enumerated().map { index, key in
            SolveCaseContent(prompt: "Solve 2^x = \(8 << index).", fields: [
                SolveField(prompt: "x", input: SolveInput(kind: .date, answers: [key], formats: [.isoDate]))
            ], explanation: "Proposed power", variance: nil)
        }
        let generated = try JSONEncoder().encode(["cases": proposals])
        let solutions = (0..<4).map { index in
            #"{"index":\#(index),"explanation":"Checked power","fields":[{"answers":["\#(index + 3)"],"rows":[],"optionReasons":[],"noneReason":""}]}"#
        }
        let provider = FakeAIProvider(responses: [
            AIResponse(content: String(decoding: generated, as: UTF8.self)),
            AIResponse(content: #"{"cases":[\#(solutions.joined(separator: ","))]}"#)
        ])
        let runner = JobRunner(store: LibraryStore(rootURL: FileManager.default.temporaryDirectory), providers: [provider])
        let cases = try await runner.prepareSolveVariants(draft: draft, existingCases: [], count: 5,
                                                          backend: .claudeCLI, model: "opus")
        let expected = ["3", "4", "5", "6"].map { key in
            var input = exponent
            input.answers = [key]
            return input
        }
        #expect(cases.compactMap { $0.fields.first?.input } == expected)
        let requests = await provider.requests
        try #require(requests.count == 2)
        let schema = try #require(requests[0].outputSchema)
        #expect(!schema.contains("kind") && !schema.contains("formats") && !schema.contains("choice"))
        #expect(!requests[1].prompt.contains("Solve 2^x = 128."))
        #expect(requests[1].prompt.contains("decimalComma"))
        #expect(!requests[1].prompt.contains("isoDate"))
    }

    @Test func mixedVariantUsesOnlyNewContentAndPreservesGridCellControls() async throws {
        let date = SolveInput(kind: .date, answers: ["2026-01-01"], formats: [.dayMonthYear])
        let amount = SolveInput(kind: .number, answers: ["10"], formats: [.decimalComma])
        let grid = SolveGrid(columns: ["Date", "Amount"], rows: [[date, amount]], rowLabels: ["A"],
                             options: [], rowOrderMatters: true, shuffle: false)
        let choice = SolveChoice(options: [.init(label: "A", reason: "First"), .init(label: "B", reason: "Second")],
                                 correct: ["A"], multiple: false, noneReason: nil, shuffle: true)
        let sample = SolveCaseContent(prompt: "Record the first sale.", fields: [
            SolveField(prompt: "Sale", grid: grid), SolveField(prompt: "Seller", choice: choice)
        ], explanation: "First sale", variance: nil)
        let draft = SolveDraft(skill: "Record sales", reason: "Practice", variation: "Change sales", sample: sample)
        let generated = """
        {"cases":[{"prompt":"Record the next sale.","explanation":"Next sale","fields":[
          {"prompt":"New sale","grid":{"rows":[[{"answers":["2026-02-01"]},{"answers":["15"]}]],"rowLabels":["C"],"options":[]}},
          {"prompt":"New seller","choice":{"options":[{"label":"C","reason":"Third"},{"label":"D","reason":"Fourth"}],"correct":["D"],"noneReason":null}}
        ]}]}
        """
        let verified = """
        {"cases":[{"index":0,"explanation":"Verified sale","fields":[
          {"answers":[],"rows":[["2026-02-01","15"]],"optionReasons":[],"noneReason":""},
          {"answers":["D"],"rows":[],"optionReasons":["Wrong","Right"],"noneReason":""}
        ]}]}
        """
        let provider = FakeAIProvider(responses: [AIResponse(content: generated), AIResponse(content: verified)])
        let runner = JobRunner(store: LibraryStore(rootURL: FileManager.default.temporaryDirectory), providers: [provider])
        let cases = try await runner.prepareSolveVariants(draft: draft, existingCases: [], count: 1,
                                                          backend: .claudeCLI, model: "opus")
        let result = try #require(cases.first)
        var expected = grid
        expected.rows[0][0].answers = ["2026-02-01"]
        expected.rows[0][1].answers = ["15"]
        expected.rowLabels = ["C"]
        #expect(result.fields[0].grid == expected)
        #expect(result.fields[1].choice?.correct == ["D"])
        #expect(result.fields[1].choice?.shuffle == true)
        let schema = try #require(await provider.requests.first?.outputSchema)
        _ = try JSONSerialization.jsonObject(with: Data(schema.utf8))
    }

    @Test func oldFrozenCardPromptsKeepTheirOutputContract() throws {
        let schema = #"{"type":"object","additionalProperties":false,"required":["cards","skipped"],"properties":{}}"#
        let request = AIRequest(jobID: UUID(), kind: .generate, model: "opus",
                                prompt: "Original request\n\nOUTPUT CONTRACT: return only JSON conforming to:\n" + schema,
                                pdf: nil, workingDirectory: FileManager.default.temporaryDirectory)
        #expect(request.outputSchema == schema)
    }

    @Test func withdrawingApprovalBeforeVerificationStopsTheSecondCall() async throws {
        let sample = exercise("Find the probability of red from two red and two blue balls.", key: "1/2")
        let draft = SolveDraft(skill: "Discrete probability", reason: "Practice finding favorable outcomes.",
                               variation: "Change the quantities.", sample: sample)
        let candidate = exercise("Find the probability of blue from five red and three blue balls.", key: "3/8")
        let generated = try JSONEncoder().encode(["cases": [candidate]])
        let provider = FakeAIProvider(responses: [AIResponse(content: String(decoding: generated, as: UTF8.self))])
        let runner = JobRunner(store: LibraryStore(rootURL: FileManager.default.temporaryDirectory), providers: [provider])
        let cases = try await runner.prepareSolveVariants(
            draft: draft, existingCases: [], count: 1, backend: .claudeCLI, model: "opus",
            isStillApproved: { await provider.requests.isEmpty }
        )
        #expect(cases.isEmpty)
        #expect(await provider.requests.count == 1)
    }

    private func exercise(_ prompt: String, key: String) -> SolveCaseContent {
        SolveCaseContent(prompt: prompt, fields: [
            SolveField(prompt: "Probability", input: SolveInput(kind: .number, answers: [key], formats: [.decimalPoint, .fraction]))
        ], explanation: "UNVERIFIED_EXPLANATION", variance: nil)
    }
}
