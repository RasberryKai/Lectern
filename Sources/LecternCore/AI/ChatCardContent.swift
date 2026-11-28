import Foundation

/// Model-facing content only. The complete Card remains in the local frozen snapshot.
struct ChatCardContent: Codable, Equatable, Sendable {
    let number: Int
    let front: String
    let back: String
    let sourcePages: [Int]
    let mathInterpretations: [String: MathInterpretation]?
    let cardID: UUID?
    let baseRevisionID: UUID?
    let solve: SolveDraft?
    /// Total frozen solve-case count; optional so older serialized card payloads still decode.
    let caseCount: Int?

    init(_ card: Card, number: Int, includeEditIDs: Bool = false) {
        self.number = number
        front = card.front
        back = card.back
        sourcePages = card.sourcePages
        mathInterpretations = card.mathInterpretations.isEmpty ? nil : card.mathInterpretations
        cardID = includeEditIDs ? card.id : nil
        baseRevisionID = includeEditIDs ? card.currentRevisionID : nil
        solve = card.solve?.draft
        caseCount = card.solve?.cases.count
    }

    static func deck(_ cards: [Card]) -> [Self] {
        cards.enumerated().map { Self($0.element, number: $0.offset + 1) }
    }
}

enum ChatContextJSON {
    static func encode<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}

extension ChatSnapshot {
    var citationCardIDs: [UUID] { lectureCardIDs ?? cards.map(\.id) }

    func cardNumber(at index: Int) -> Int {
        if let lectureCardIDs, let position = lectureCardIDs.firstIndex(of: cards[index].id) { return position + 1 }
        return index + 1
    }

    var cardDeck: [ChatCardContent] {
        cards.enumerated().map { ChatCardContent($0.element, number: cardNumber(at: $0.offset)) }
    }

    var allSetsCardDeck: [ChatCardContent] {
        (cardDeck + (otherSetCards ?? [])).sorted { $0.number < $1.number }
    }

    var allSetsCardPath: String? { otherSetCards == nil ? nil : "cards-all-sets.json" }

    /// Legacy retry assets keep UUID filenames; new jobs use short displayed card numbers.
    func cardPath(at index: Int) -> String {
        cardContextVersion == 1 ? "cards/C\(cardNumber(at: index)).json" : "cards/\(cards[index].id.uuidString).json"
    }

    func cardPath(for id: UUID) -> String? {
        cards.firstIndex(where: { $0.id == id }).map { cardPath(at: $0) }
    }

    /// New retries expose per-card case pools only when the frozen manifest version
    /// explicitly includes those files.
    func solveCasePath(at index: Int) -> String {
        "cases/C\(cardNumber(at: index)).json"
    }
}
