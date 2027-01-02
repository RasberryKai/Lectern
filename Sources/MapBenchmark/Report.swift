import Foundation
import LecternCore

struct Summary: Codable {
    let course, variant, section: String
    let trial: Int
    let before, after: [String: Rating]
    let losses, gains, regressions, improvements: [String]
    let confirmed: [String]
    let duplicates, unsupported, uncertain, reviewFailures: Int
    let review: String
    let comparisonAvailable: Bool
    let seconds: Double
    let tokens: Int?
    let cost: Double?

    static let header = "Course/trial Section Arm Before → Full (%) Partial Missing Confirmed (%) Lost Regress Dup/Unsupported/? Seconds Tokens USD"

    private func percent(_ n: Int, _ total: Int) -> String {
        total == 0 ? "-" : "\(n)/\(total) " + String(format: "%.1f%%", 100 * Double(n) / Double(total))
    }

    var description: String {
        let n = after.values.filter { $0 == .full }.count
        let p = after.values.filter { $0 == .partial }.count
        let m = after.count - n - p
        let b = before.values.filter { $0 == .full }.count
        let supported = confirmed.filter { after[$0] == .full }.count
        let usage = tokens.map(String.init) ?? "?"
        let usd = cost.map { String(format: "%.3f", $0) } ?? "?"
        let invalid = reviewFailures > 0 ? " [\(reviewFailures) failed calls]" : ""
        let compared = comparisonAvailable ? String(regressions.count) : "-"
        return "\(course)/\(trial) \(section) \(variant) \(b) → \(percent(n, after.count)) \(p) \(m) " +
            "\(percent(supported, confirmed.count)) \(losses.count) \(compared) " +
            "\(duplicates)/\(unsupported)/\(uncertain) \(Int(seconds)) \(usage) \(usd) \(review)" + invalid
    }
}

extension Assessment {
    func summarize(_ run: Generation, rubric: Rubric, baseline: [String: Rating]?, calls: [Call], review: String) -> [Summary] {
        let pre = Set(pool.counts(final: false).keys)
        let counts = pool.counts(final: true)
        let post = Set(counts.keys)
        let duplicates = counts.values.reduce(0) { $0 + $1 - 1 } + audit.duplicates.reduce(0) {
            $0 + max(0, post.intersection($1).count - 1)
        }
        let usage = calls.compactMap(\.response?.usage)
        let tokens = usage.map { $0.inputTokens + $0.outputTokens }
        let costs = usage.compactMap(\.costUSD)
        return Set(rubric.objectives.map(\.section)).sorted().map { section in
            let rows = rubric.objectives.filter { $0.section == section }
            let ids = Set(rows.map(\.id))
            let sectionMatches = matches.filter { ids.contains($0.objective) }
            let before = Dictionary(uniqueKeysWithValues: sectionMatches.map { ($0.objective, $0.rating(in: pre)) })
            let after = Dictionary(uniqueKeysWithValues: sectionMatches.map { ($0.objective, $0.rating(in: post)) })
            let full = Set(after.filter { $0.value == .full }.keys)
            let draft = Set(before.filter { $0.value == .full }.keys)
            let control = Set((baseline ?? after).filter { $0.value == .full && ids.contains($0.key) }.keys)
            return Summary(course: run.plan.course.id, variant: run.plan.variant.rawValue, section: section,
                           trial: run.plan.trial, before: before, after: after,
                           losses: draft.subtracting(full).sorted(), gains: full.subtracting(draft).sorted(),
                           regressions: control.subtracting(full).sorted(), improvements: full.subtracting(control).sorted(),
                           confirmed: rows.filter { $0.support == .confirmed }.map(\.id),
                           duplicates: duplicates, unsupported: audit.unsupported.filter { post.contains($0.id) }.count,
                           uncertain: audit.uncertain.filter { post.contains($0.id) }.count,
                           reviewFailures: calls.filter { $0.failure != nil }.count, review: review,
                           comparisonAvailable: baseline != nil, seconds: run.seconds,
                           tokens: tokens.count == calls.count && !tokens.contains(0) ? tokens.reduce(0,+) : nil,
                           cost: costs.count == calls.count ? costs.reduce(0,+) : nil)
        }
    }
}

extension Command {
    static func assess(_ options: Options, provider: any AIProvider) async throws {
        print(Summary.header)
        for course in options.courses {
            let rubric = try Rubric.read(course, in: options.root)
            let fingerprint = try digest(encoded(rubric))
            for trial in 1...options.repeats {
                var baseline: [String: Rating]?
                var revision: String?
                for variant in options.variants {
                    let root = options.output.appending(path: "\(course.id)-\(trial)-\(variant.rawValue)")
                    let run = try load(Generation.self, root.appending(path: "generation.json"))
                    let plan = run.plan
                    try require(plan.course == course && plan.trial == trial && plan.variant == variant &&
                                (plan.rubricHash == nil || plan.rubricHash == fingerprint) &&
                                plan.model == options.model && plan.prompts == options.prompts &&
                                (revision == nil || revision == plan.revision) &&
                                plan.provider == (provider is CodexCLIProvider ? "codexCLI" : "simulation"),
                                "Mixed run settings, course, provider or generator revisions")
                    revision = plan.revision
                    if variant == .C {
                        let paired = try Data(contentsOf: options.output.appending(path: "\(course.id)-\(trial)-B/generation.json"))
                        try require(digest(paired) == run.pairedHash, "Paired B changed")
                    }
                    try require(run.callCount > 0, "Empty run")
                    let gradeRoot = root.appending(path: "judge-\(fingerprint)")
                    if options.action == "grade" {
                        try directory(gradeRoot)
                        try save(rubric, gradeRoot.appending(path: "rubric.json"))
                    }
                    let calls = try (1...run.callCount).map { try load(Call.self, root.appending(path: "call-\($0).json")) }
                    try require(calls.compactMap(\.pdfHash) == course.lectures.map(\.sha256) &&
                                calls.compactMap(\.pages) == course.lectures.map(\.pages), "Unexpected page delivery")
                    let lineage = try Lineage(run: run, root: root, calls: calls)
                    let judge = Judge(provider: provider, model: options.judge, root: gradeRoot, replay: options.action == "report")
                    let result = try await judge.evaluate(run, rubric: rubric, input: options.root)
                    let rows = result.summarize(run, rubric: rubric, baseline: baseline, calls: calls, review: lineage.review)
                    if variant == .A {
                        baseline = Dictionary(uniqueKeysWithValues: rows.flatMap { $0.after.map { ($0.key, $0.value) } })
                    }
                    if options.action == "grade" {
                        try save(lineage, gradeRoot.appending(path: "lineage.json"))
                        try save(result, gradeRoot.appending(path: "assessment.json"))
                        try save(rows, gradeRoot.appending(path: "summary.json"))
                    }
                    for row in rows {
                        print(row.description)
                        let misses = row.confirmed.filter { row.after[$0] == .missing }
                        let top = Array((row.regressions + misses.filter { !row.regressions.contains($0) }).prefix(3))
                        if !top.isEmpty {
                            print("  " + top.compactMap { id in
                                rubric.objectives.first { $0.id == id }.map { "\(id) \($0.objective)" }
                            }.joined(separator: " · "))
                        }
                    }
                }
            }
        }
    }
}
