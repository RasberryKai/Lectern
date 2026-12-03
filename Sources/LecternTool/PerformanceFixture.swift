import CoreGraphics
import CoreText
import CryptoKit
import Darwin
import Foundation
import LecternCore

struct PerformanceFixture: Codable, Sendable {
    enum Size: String, Codable, Sendable {
        case small, large

        var modules: Int { self == .small ? 2 : 12 }
        var lecturesPerModule: Int { self == .small ? 4 : 15 }
        var pagesPerLecture: Int { self == .small ? 20 : 80 }
        var cardsPerLecture: Int { self == .small ? 30 : 120 }
        var studyEvents: Int { self == .small ? 30 : 10_000 }
    }

    static let revision = 1
    static let clock = Date(timeIntervalSince1970: 1_767_225_600)
    static let timeZone = TimeZone(secondsFromGMT: 0)!
    static let manifestName = "lectern-performance-fixture.json"

    let revision: Int
    let size: Size
    let moduleID: UUID
    let reviewLectureID: UUID
    let chatLectureID: UUID

    static func read(from directory: URL) throws -> Self {
        let manifest = directory.appendingPathComponent(manifestName)
        guard FileManager.default.fileExists(atPath: manifest.path) else {
            throw LibraryError.invalid("Use a directory created by 'lectern benchmark prepare'.")
        }
        let fixture = try JSONDecoder().decode(Self.self, from: Data(contentsOf: manifest))
        guard fixture.revision == revision else { throw LibraryError.invalid("Recreate the benchmark fixture for this revision.") }
        return fixture
    }

    static func prepare(at directory: URL, size: Size) async throws {
        // Exclusive creation protects existing directories, including a real library.
        guard mkdir(directory.path, 0o700) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: directory) } }
        let store = LibraryStore(rootURL: directory)
        let textPDF = directory.appendingPathComponent("text-fixture.pdf")
        let imagePDF = directory.appendingPathComponent("image-fixture.pdf")
        try writePDF(to: textPDF, pages: size.pagesPerLecture, illustrated: false)
        try writePDF(to: imagePDF, pages: size.pagesPerLecture, illustrated: true)
        let fixture = Self(revision: revision, size: size, moduleID: identifier("module/0"),
                           reviewLectureID: identifier("module/0/lecture/0"),
                           chatLectureID: identifier("module/0/lecture/1"))
        for moduleIndex in 0..<size.modules {
            let module = try await store.createModule(Module(id: identifier("module/\(moduleIndex)"),
                name: "Fixture Module \(moduleIndex + 1)", plannedLectureCount: size.lecturesPerModule + 2))
            for lectureIndex in 0..<size.lecturesPerModule {
                let lecture = try makeLecture(module: module, moduleIndex: moduleIndex, lectureIndex: lectureIndex, size: size)
                let source = lectureIndex.isMultiple(of: 2) ? textPDF : imagePDF
                _ = try await store.createLecture(lecture, sourceURL: source, slot: lectureIndex + 1)
            }
            if moduleIndex == size.modules - 1 {
                _ = try await store.setModuleArchived(moduleID: module.id, archived: true, at: clock)
            }
        }
        try await seedStudyHistory(in: store, fixture: fixture)
        try FileManager.default.removeItem(at: textPDF)
        try FileManager.default.removeItem(at: imagePDF)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(fixture).write(to: directory.appendingPathComponent(manifestName), options: .atomic)
        complete = true
    }

    private static func makeLecture(module: Module, moduleIndex: Int, lectureIndex: Int, size: Size) throws -> Lecture {
        let key = "module/\(moduleIndex)/lecture/\(lectureIndex)"
        let generationIDs = (0..<2).map { identifier("\(key)/generation/\($0)") }
        let pageCount = size.pagesPerLecture
        let pages = Array(1...pageCount)
        let jobs = generationIDs.map { id in
            Job(id: id, kind: .generate, pages: pages, state: .succeeded, startedAt: clock, finishedAt: clock)
        }
        let cards = try (0..<size.cardsPerLecture).map { index in
            let cardKey = "\(key)/card/\(index)"
            let front = index == 11 ? "What is eight divided by two?" : "Which value follows sample \(index)?"
            let back = index == 11 ? "Four. Dividing splits eight into two equal parts." : "Sample \(index + 1) follows sample \(index)."
            let initial = CardRevision(id: identifier("\(cardKey)/initial"), front: front, back: back, author: .ai, at: clock)
            let history = index.isMultiple(of: 5)
                ? [initial, CardRevision(id: identifier("\(cardKey)/revision"), front: front, back: back, at: clock)]
                : [initial]
            let verdict: CardVerdict = index < 10 || index.isMultiple(of: 3) ? .unreviewed : .good
            var card = Card(id: identifier(cardKey), sourcePages: [index % pageCount + 1], front: front,
                            back: back, verdict: verdict, history: history,
                            origin: .generated(jobID: generationIDs[index < 16 ? 0 : index % 2]))
            if index == 11 { card.solve = try solveCard(id: identifier("\(cardKey)/case"), prompt: front, explanation: back) }
            return card
        }
        let id = identifier(key)
        let name = "Fixture Lecture \(lectureIndex + 1)"
        var lecture = Lecture(id: id, moduleID: module.id, name: name, sourceFilename: "Fixture.pdf",
                              pageCount: pageCount, createdAt: clock, cards: cards, jobs: jobs)
        let messageCount = size == .large && moduleIndex == 0 && lectureIndex == 0 ? 250 : 0
        let messages = (0..<messageCount).map { index in
            ChatMessage(id: identifier("\(key)/message/\(index)"), role: index.isMultiple(of: 2) ? .user : .assistant,
                        text: "Synthetic discussion item \(index) about comparing values on the sample chart.",
                        at: clock.addingTimeInterval(Double(index)))
        }
        lecture.currentChat = LectureChat(id: identifier("\(key)/chat"), title: "Synthetic discussion",
                                          messages: messages, createdAt: clock)
        lecture.currentChat.summarizedMessageCount = messageCount
        lecture.currentChat.pointCursor = messageCount
        if lectureIndex == size.lecturesPerModule - 1 { lecture.archivedAt = clock }
        return lecture
    }

    private static func solveCard(id: UUID, prompt: String, explanation: String) throws -> SolveCard {
        let sample: [String: Any] = ["prompt": prompt, "explanation": explanation, "fields": [
            ["prompt": "Enter the result", "input": ["kind": "number", "answers": ["4"], "formats": ["decimalPoint"]]]
        ]]
        let object: [String: Any] = [
            "draft": ["skill": "Divide whole numbers", "reason": "Practise computing the result",
                      "variation": "Change the dividend and divisor", "sample": sample],
            "cases": [["id": id.uuidString, "content": sample, "retired": false]]
        ]
        return try JSONDecoder().decode(SolveCard.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private static func seedStudyHistory(in store: LibraryStore, fixture: Self) async throws {
        let catalog = try await store.studyCatalog(now: clock, timeZone: timeZone)
        let approved = catalog.decks.first(where: { $0.id == fixture.moduleID })?.approvedCards.filter { $0.card.solve == nil } ?? []
        guard let first = approved.first else { throw LibraryError.invalid("Fixture has no study cards.") }
        let start = clock.addingTimeInterval(-365 * 86_400)
        _ = try await store.gradeStudyCard(first, rating: .good, eventID: identifier("review/0"), now: start,
                                          answeringTime: 3, permitEarly: false, extraNewPerModule: 0, timeZone: timeZone)
        // Use the writer's actual event shape and configuration. Bulk generation avoids
        // 10,000 fsyncs and derived snapshot rewrites during fixture creation only.
        let directory = store.rootURL.appendingPathComponent("Modules/\(fixture.moduleID.uuidString)")
        let journal = directory.appendingPathComponent("reviews.jsonl")
        var bytes = try Data(contentsOf: journal)
        guard var event = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw LibraryError.invalid("The fixture could not read its generated review event.")
        }
        for index in 1..<fixture.size.studyEvents {
            let at = start.addingTimeInterval(Double(index * 1_800))
            event["id"] = identifier("review/\(index)").uuidString
            event["cardID"] = approved[index % approved.count].id.uuidString
            event["at"] = at.timeIntervalSinceReferenceDate
            event["studyDay"] = StudyCatalog.studyDay(at: at, timeZone: timeZone)
            bytes.append(try JSONSerialization.data(withJSONObject: event, options: [.sortedKeys]))
            bytes.append(0x0a)
        }
        try bytes.write(to: journal, options: .atomic)
        let snapshot = directory.appendingPathComponent("study.json")
        if FileManager.default.fileExists(atPath: snapshot.path) { try FileManager.default.removeItem(at: snapshot) }
    }

    private static func identifier(_ label: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data("lectern-performance-v\(revision)/\(label)".utf8)))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                          bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static func writePDF(to url: URL, pages: Int, illustrated: Bool) throws {
        var media = CGRect(x: 0, y: 0, width: 720, height: 480)
        guard let context = CGContext(url as CFURL, mediaBox: &media, nil) else {
            throw LibraryError.invalid("Cannot make a fixture PDF.")
        }
        let image = illustrated ? try illustration() : nil
        let font = CTFontCreateWithName("Helvetica" as CFString, 22, nil)
        for page in 1...pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(media)
            if let image { context.draw(image, in: CGRect(x: 30, y: 38, width: 660, height: 315)) }
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: 30, y: 408)
            let title = NSAttributedString(string: "Sample slide \(page). Inspect the relative values.",
                                           attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            CTLineDraw(CTLineCreateWithAttributedString(title), context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    private static func illustration() throws -> CGImage {
        let width = 512
        let height = 288
        var state: UInt32 = 0x7a1211
        let bytes = Data((0..<(width * height * 3)).map { _ -> UInt8 in
            state = 1_664_525 &* state &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: state >> 24)
        })
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
                                  bytesPerRow: width * 3, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: [],
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw LibraryError.invalid("Cannot make the image-heavy fixture.")
        }
        return image
    }
}
