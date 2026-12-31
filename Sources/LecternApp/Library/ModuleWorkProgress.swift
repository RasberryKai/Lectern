import LecternCore

/// Only consecutive calls of the same kind update a step in place. Keep the
/// current detail and the last completed label, never the whole provider trace.
struct ModuleWorkProgress {
    private(set) var current: ModuleAskActivity?
    private(set) var groups = 1
    private(set) var done: String?

    mutating func receive(_ next: ModuleAskActivity) {
        guard let previous = current else { current = next; return }
        switch (previous, next) {
        case (.reading(let previousIDs, let slides, let cards), .reading(let ids, let nextSlides, let nextCards)):
            current = .reading(lectures: Self.recent(previousIDs + ids), slides: slides || nextSlides, cards: cards || nextCards)
            return
        case (.overview, .overview), (.searching, .searching), (.topicMap, .topicMap), (.writing, .writing):
            break
        default:
            if previous != .writing {
                done = previous.finished
                groups = min(7, groups + 1)
            }
        }
        current = next
    }

    private static func recent(_ numbers: [Int]) -> [Int] {
        var recent = [Int]()
        for number in numbers {
            recent.removeAll { $0 == number }
            recent.append(number)
            if recent.count > 4 { recent.removeFirst() }
        }
        return recent
    }

    func hint(map: TopicMap) -> ChatWorkHint {
        guard let current else { return ChatWorkHint(doing: "Thinking about your question") }
        var hint = ChatWorkHint(doing: current.doing, done: done, groups: groups)
        switch current {
        case .overview(let count, let planned):
            hint.glyph = .moduleOverview
            hint.detail = planned > 0 ? "\(count) of \(Format.count(planned, "lecture")) added" : "\(Format.count(count, "lecture")) added"
        case .searching(let ideas):
            hint.glyph = .sourceSearch
            if !ideas.isEmpty { hint.detail = "“" + ideas.joined(separator: ", ") + "”" }
        case .reading(let lectures, let slides, let cards):
            hint.glyph = slides && cards ? .both : slides ? .slides : .deck
            hint.chips = Self.recent(lectures).map { "L\($0)" }
        case .topicMap:
            hint.glyph = .topicMap
            hint.detail = Self.mapDetail(map)
        case .noting: break
        case .writing:
            hint.glyph = .writing
        }
        return hint
    }

    static func mapDetail(_ map: TopicMap) -> String {
        let topics = Format.count(map.topics.count { !$0.hidden }, "topic")
        let themes = map.themes.count
        return themes == 0 ? topics : "\(topics) in \(Format.count(themes, "theme"))"
    }
}

private extension ModuleAskActivity {
    var object: String {
        switch self {
        case .overview: "your module overview"
        case .searching: "your sources"
        case .reading(_, let slides, let cards):
            slides && cards ? "your lectures and flashcards" : slides ? "your lectures" : "your flashcards"
        case .topicMap: "your topic map"
        case .noting: "your message"
        case .writing: "the answer"
        }
    }

    var doing: String {
        switch self {
        case .searching: "Searching " + object
        case .noting: "Noting this down"
        case .writing: "Writing " + object
        default: "Reading " + object
        }
    }

    var finished: String {
        switch self {
        case .searching: "Searched " + object
        case .writing: "Wrote " + object
        default: "Read " + object
        }
    }
}
