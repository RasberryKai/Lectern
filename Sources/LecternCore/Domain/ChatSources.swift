import Foundation

/// Extra read-only lectures. The open lecture is always available through the existing chat tools.
public struct ChatSources: Codable, Equatable, Sendable {
    public var lectureIDs: [UUID]
    public var wholeModuleIDs: [UUID]
    public var fullLectures: [UUID: ChatSourceFullSelection]

    public init(lectureIDs: [UUID] = [], wholeModuleIDs: [UUID] = [],
                fullLectures: [UUID: ChatSourceFullSelection] = [:]) {
        self.lectureIDs = lectureIDs
        self.wholeModuleIDs = wholeModuleIDs
        self.fullLectures = fullLectures
    }

    private enum CodingKeys: String, CodingKey { case lectureIDs, wholeModuleIDs, fullLectures }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lectureIDs = try container.decode([UUID].self, forKey: .lectureIDs)
        wholeModuleIDs = try container.decode([UUID].self, forKey: .wholeModuleIDs)
        fullLectures = try container.decodeIfPresent([UUID: ChatSourceFullSelection].self, forKey: .fullLectures) ?? [:]
    }

    public var isEmpty: Bool { lectureIDs.isEmpty && wholeModuleIDs.isEmpty }

    /// Recognized lecture ranges choose the lectures, while explicit per-lecture controls still apply.
    public func inheritingFullSelections(from existing: ChatSources?) -> Self {
        var result = self
        let ids = Set(lectureIDs)
        result.fullLectures = existing?.fullLectures.filter { ids.contains($0.key) } ?? [:]
        return result
    }

    public func selectedLectures(in catalog: [ChatSourceModule], excluding currentLectureID: UUID) -> [ChatSourceLecture] {
        let individual = Set(lectureIDs)
        let whole = Set(wholeModuleIDs)
        return catalog.flatMap { module in
            module.lectures.filter { $0.id != currentLectureID && (whole.contains(module.id) || individual.contains($0.id)) }
        }
    }
}

public struct ChatSourceFullSelection: Codable, Equatable, Sendable {
    public static let tokenLimit = 40_000
    public var includeSlides: Bool
    /// Nil includes every approved card. An empty set includes none.
    public var cardIDs: Set<UUID>?

    public init(includeSlides: Bool = true, cardIDs: Set<UUID>? = nil) {
        self.includeSlides = includeSlides
        self.cardIDs = cardIDs
    }

    func includesCard(_ id: UUID) -> Bool { cardIDs?.contains(id) ?? true }
}

public struct ChatSourceCardOption: Identifiable, Sendable {
    public let id: UUID
    public let number: Int
    public let front: String
    let tokens: Int
}

public struct ChatSourceDetail: Sendable {
    public let slideCount: Int
    public let slideTokens: Int
    public let cards: [ChatSourceCardOption]

    public func cardTokens(for selection: ChatSourceFullSelection) -> Int {
        cards.reduce(0) { $0 + (selection.includesCard($1.id) ? $1.tokens : 0) }
    }

    public func estimatedTokens(for selection: ChatSourceFullSelection) -> Int {
        (selection.includeSlides ? slideTokens : 0) + cardTokens(for: selection)
    }

    static func estimate(_ text: String) -> Int { (text.utf8.count + 3) / 4 }
}

public struct ChatSourceModule: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let isArchived: Bool
    public let plannedLectureCount: Int
    public let lectures: [ChatSourceLecture]

    public init(id: UUID, name: String, isArchived: Bool = false, plannedLectureCount: Int, lectures: [ChatSourceLecture]) {
        self.id = id
        self.name = name
        self.isArchived = isArchived
        self.plannedLectureCount = plannedLectureCount
        self.lectures = lectures
    }
}

public struct ChatSourceLecture: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let moduleID: UUID
    public let moduleName: String
    public let name: String
    public let number: Int
    public let slideCount: Int
    public let approvedCardCount: Int
    public var hasSearchableSlideText: Bool?

    public init(id: UUID, moduleID: UUID, moduleName: String, name: String, number: Int, slideCount: Int,
                approvedCardCount: Int, hasSearchableSlideText: Bool? = nil) {
        self.id = id
        self.moduleID = moduleID
        self.moduleName = moduleName
        self.name = name
        self.number = number
        self.slideCount = slideCount
        self.approvedCardCount = approvedCardCount
        self.hasSearchableSlideText = hasSearchableSlideText
    }

    public static func selectionLabel(_ lectures: [Self]) -> String {
        let byModule = Dictionary(grouping: lectures, by: \.moduleID)
        var seen = Set<UUID>()
        return lectures.compactMap { lecture in
            guard seen.insert(lecture.moduleID).inserted, let group = byModule[lecture.moduleID] else { return nil }
            return "\(lecture.moduleName) \(rangeLabel(group.map(\.number)))"
        }.joined(separator: ", ")
    }

    public static func rangeLabel(_ numbers: [Int]) -> String {
        var ranges: [ClosedRange<Int>] = []
        for number in Set(numbers).sorted() where number > 0 {
            if let last = ranges.last, last.upperBound == number - 1 {
                ranges[ranges.count - 1] = last.lowerBound...number
            } else {
                ranges.append(number...number)
            }
        }
        return ranges.map { range in
            let first = "L\(range.lowerBound)"
            return range.lowerBound == range.upperBound ? first : "\(first)–\(range.upperBound)"
        }.joined(separator: ", ")
    }
}

public enum ChatSourceRange: Equatable, Sendable {
    case resolved(ChatSources, NSRange)
    case unresolved

    private static let marker = try! NSRegularExpression(
        pattern: #"(?i)\b(?:lectures?\s+|L)(\d+)\s*(?:[-–—]|\bto\b)\s*(?:L\s*)?(\d+)\b"#
    )
    private static let followingModule = try! NSRegularExpression(
        pattern: #"(?i)^\s+(?:of|from|in)\s+(?:["“]([^"”\n]+)["”]|((?:\p{L}\.){2,}\p{L}?)|([^.!?;\n,]+))"#
    )

    private static let trailingInstruction = try! NSRegularExpression(
        pattern: #"(?i)\s+(?:(?:and\s+(?:then\s+)?)?(?:tell|explain|show|say|summarize|compare|identify|include|cover|teach|mention|discuss|miss|omit|contain|focus)|then)\b"#
    )
    private static let word = try! NSRegularExpression(pattern: #"[^\s]+"#)

    public static func parse(_ draft: String, catalog: [ChatSourceModule]) -> Self? {
        let text = draft as NSString
        let matches = marker.matches(in: draft, range: NSRange(location: 0, length: text.length))
        guard let match = matches.first else { return nil }
        guard matches.count == 1,
              let start = Int(text.substring(with: match.range(at: 1))),
              let end = Int(text.substring(with: match.range(at: 2))),
              start > 0, end >= start, end <= Module.maximumPlannedLectureCount else { return .unresolved }

        let markerEnd = NSMaxRange(match.range)
        let suffix = text.substring(from: markerEnd)
        var candidates: [ChatSourceModule]
        var recognized: NSRange
        if let following = followingModule.firstMatch(in: suffix, range: NSRange(location: 0, length: (suffix as NSString).length)) {
            let phraseRange = (1...3).map { following.range(at: $0) }.first { $0.location != NSNotFound } ?? following.range
            let phrase = (suffix as NSString).substring(with: phraseRange)
            let rawPhrase = phrase as NSString
            let trailing = matching(normalized(phrase), in: catalog).isEmpty
                ? trailingInstruction.firstMatch(in: phrase, range: NSRange(location: 0, length: rawPhrase.length)) : nil
            let end = trailing?.range.location ?? rawPhrase.length
            let modulePhrase = rawPhrase.substring(to: end).trimmingCharacters(in: .whitespacesAndNewlines)
            let moduleRange = NSRange(location: markerEnd + phraseRange.location, length: (modulePhrase as NSString).length)
            candidates = matching(normalized(modulePhrase), in: catalog)
            recognized = NSUnionRange(match.range, moduleRange)
        } else {
            // Also accept a module immediately before compact ranges, e.g. "compare Financial Accounting L1–6".
            let leadingRange = NSRange(location: 0, length: match.range.location)
            let words = word.matches(in: draft, range: leadingRange)
            let longestName = catalog.map { normalized($0.name).split(separator: " ").count }.max() ?? 0
            var found: ([ChatSourceModule], NSRange)?
            if let lastWord = words.last {
                for word in words.suffix(longestName) {
                    let range = NSUnionRange(word.range, lastWord.range)
                    let modules = matching(normalized(text.substring(with: range)), in: catalog)
                    if !modules.isEmpty {
                        found = (modules, NSUnionRange(match.range, range))
                        break
                    }
                }
            }
            candidates = found?.0 ?? []
            recognized = found?.1 ?? match.range
        }
        guard candidates.count == 1, let module = candidates.first else { return .unresolved }
        let lectures = module.lectures.filter { (start...end).contains($0.number) }
        guard Set(lectures.map(\.number)).count == end - start + 1 else { return .unresolved }
        return .resolved(ChatSources(lectureIDs: lectures.map(\.id)), recognized)
    }

    private static func matching(_ query: String, in catalog: [ChatSourceModule]) -> [ChatSourceModule] {
        guard !query.isEmpty else { return [] }
        let compactQuery = query.replacingOccurrences(of: " ", with: "")
        return catalog.filter { module in
            let name = normalized(module.name)
            let initials = name.split(separator: " ").compactMap(\.first).map(String.init)
            let withoutAnd = name.split(separator: " ").filter { $0 != "and" }.compactMap(\.first).map(String.init)
            return name.hasPrefix(query) || initials.joined() == compactQuery || withoutAnd.joined() == compactQuery
        }
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "&", with: " and ")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
}

