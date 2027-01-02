import CryptoKit
import Foundation
import LecternCore
import PDFKit

func require(_ condition: Bool, _ message: String) throws {
    guard condition else { throw LibraryError.invalid(message) }
}

func encoded(_ value: some Encodable) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(value)
}

func load<T: Decodable>(_ type: T.Type, _ file: URL) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: file))
}

func save(_ value: some Encodable, _ file: URL) throws {
    try encoded(value).write(to: file, options: .atomic)
}

func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func directory(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
}

func log(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

struct Manifest: Codable, Equatable {
    struct Lecture: Codable, Equatable {
        let slot, pages: Int
        let file, sha256: String
    }
    struct Course: Codable, Equatable {
        let id, rubric: String
        let lectures: [Lecture]

        func validate(in root: URL) throws {
            try require(id.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil &&
                        !lectures.isEmpty && Set(lectures.map(\.sha256)).count == lectures.count, "Invalid course or duplicate PDF")
            var prior = 0
            for lecture in lectures {
                let url = root.appending(path: lecture.file)
                let bytes = try Data(contentsOf: url)
                try require(lecture.slot > prior && lecture.pages > 0 && digest(bytes) == lecture.sha256 &&
                            PDFDocument(data: bytes)?.pageCount == lecture.pages, "Order, hash or page mismatch for \(lecture.file)")
                prior = lecture.slot
            }
        }
    }
    let courses: [Course]
}

struct Prompts: Codable, Equatable {
    var extract = MapExperiment.extract
    var verify = MapExperiment.verify
}

enum Variant: String, Codable, CaseIterable {
    case A, B, C
}

struct Plan: Codable, Equatable {
    let revision, model: String
    let prompts: Prompts
    let course: Manifest.Course
    let trial: Int
    var variant: Variant
    let provider: String
    var rubricHash: String?
    var service = "standard"
    var effort = "medium"

    var key: String { "\(course.id)-\(trial)-\(variant.rawValue)" }
}

struct Options {
    let action: String
    let root, output: URL
    let courses: [Manifest.Course]
    let model, judge: String
    let prompts: Prompts
    let variants: [Variant]
    let repeats: Int

    init(_ args: [String]) throws {
        guard let command = args.first, ["validate", "generate", "grade", "report"].contains(command),
              args.count % 2 == 1 else { throw LibraryError.invalid(Self.help) }
        action = command
        var flags = [String: String]()
        for i in stride(from: 1, to: args.count, by: 2) {
            try require(["--manifest", "--output", "--courses", "--variants", "--model", "--judge",
                         "--repeats", "--prompts"].contains(args[i]) && flags[args[i]] == nil, Self.help)
            flags[args[i]] = args[i + 1]
        }
        guard let path = flags["--manifest"], command == "validate" || flags["--output"] != nil else {
            throw LibraryError.invalid(Self.help)
        }
        let manifest = URL(fileURLWithPath: path)
        root = manifest.deletingLastPathComponent()
        output = URL(fileURLWithPath: flags["--output"] ?? ".")
        let all = try load(Manifest.self, manifest).courses
        let ids = flags["--courses"]?.components(separatedBy: ",") ?? all.map(\.id)
        courses = all.filter { ids.contains($0.id) }
        try require(!courses.isEmpty && courses.count == ids.count && Set(courses.map(\.id)).count == ids.count,
                    "Unknown or duplicate course")
        model = flags["--model"] ?? "gpt-6.2-sol"
        judge = flags["--judge"] ?? model
        try require([model, judge].allSatisfy { $0.hasPrefix("gpt-") }, "Supply exact Codex model IDs")
        let selected = (flags["--variants"] ?? "A,B,C").components(separatedBy: ",")
        variants = Variant.allCases.filter { selected.contains($0.rawValue) }
        repeats = Int(flags["--repeats"] ?? "1") ?? 0
        try require(variants.count == selected.count && (1...100).contains(repeats), Self.help)
        prompts = try flags["--prompts"].map { try load(Prompts.self, URL(fileURLWithPath: $0)) } ?? Prompts()
    }

    static let help = """
    topic-map-benchmark validate|generate|grade|report --manifest PATH --output DIR
        [--courses id1,id2] [--variants A,B,C] [--repeats 1] [--model ID] [--judge ID] [--prompts PATH]
    """
}
