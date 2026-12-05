/// Tracks a highlighted row by identity within the query that selected it.
struct ChatMentionNavigation<RowID: Hashable> {
    struct Highlight: Equatable {
        let query: String
        let rowID: RowID
    }

    private var selection: Highlight?

    func highlight(query: String, rowIDs: [RowID]) -> Highlight? {
        guard let first = rowIDs.first else { return nil }
        if let selection, selection.query == query, rowIDs.contains(selection.rowID) {
            return selection
        }
        return Highlight(query: query, rowID: first)
    }

    mutating func move(by offset: Int, query: String, rowIDs: [RowID]) {
        guard let current = highlight(query: query, rowIDs: rowIDs),
              let index = rowIDs.firstIndex(of: current.rowID) else { return }
        let next = min(max(index + offset, 0), rowIDs.count - 1)
        selection = Highlight(query: query, rowID: rowIDs[next])
    }

    mutating func reset(unlessQueryIs query: String? = nil) {
        if selection?.query != query { selection = nil }
    }
}
