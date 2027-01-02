import Foundation
import LecternCore

@main
struct Command {
    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args == ["--help"] { print(Options.help); return }
            let options = try Options(args)
            try await CodexCLIProvider.$standardService.withValue(true) {
                try await run(options, provider: CodexCLIProvider())
            }
        } catch {
            log("\(error.localizedDescription) (\(error))")
            exit(1)
        }
    }

    static func revision() throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["rev-parse", "HEAD"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        try require(process.terminationStatus == 0, "Run from the checkout used to build this binary.")
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func run(_ options: Options, provider: any AIProvider) async throws {
        for course in options.courses {
            try course.validate(in: options.root)
            let rubric = try Rubric.read(course, in: options.root)
            if options.action == "validate" {
                print("\(course.id) \(rubric.objectives.count) objectives, \(rubric.objectives.filter { $0.support == .confirmed }.count) confirmed")
                print("\(course.id) \(course.lectures.count) PDFs, \(course.lectures.map(\.pages).reduce(0,+)) pages")
            }
        }
        if options.action == "grade" || options.action == "report" {
            try await assess(options, provider: provider)
            return
        }
        guard options.action == "generate" else { return }
        let revision = try revision()
        for trial in 1...options.repeats {
            for course in options.courses {
                let rubric = try digest(encoded(Rubric.read(course, in: options.root)))
                for variant in options.variants {
                    let plan = Plan(revision: revision, model: options.model, prompts: options.prompts, course: course,
                                    trial: trial, variant: variant, provider: provider is CodexCLIProvider ? "codexCLI" : "simulation",
                                    rubricHash: rubric)
                    _ = try await generate(plan, input: options.root, output: options.output, provider: provider)
                }
            }
        }
    }
}
