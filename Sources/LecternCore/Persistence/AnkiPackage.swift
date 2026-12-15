import CryptoKit
import Foundation

extension LibraryStore {
    @concurrent public nonisolated func exportAnkiPackage(moduleID: UUID, to destination: URL) async throws {
        let staging = try makeZIPStagingDirectory(for: destination)
        defer { try? FileManager.default.removeItem(at: staging) }
        let payload = staging.appendingPathComponent("Package", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: false)
        let (name, lectures) = try await ankiSnapshot(moduleID)
        try AnkiPackage.write(moduleName: name, lectures: lectures, in: payload)
        try publishZIP(of: payload, in: staging, to: destination, keepParent: false)
    }

    private func ankiSnapshot(_ id: UUID) throws -> (String, [Lecture]) {
        try locked {
            let module = try moduleUnlocked(id)
            return (module.name, try lectureListUnlocked(in: module))
        }
    }
}

/// Anki's legacy .apkg format uses a schema 11 collection and a JSON media index.
private enum AnkiPackage {
    static func write(moduleName: String, lectures: [Lecture], in folder: URL) throws {
        try Data("{}".utf8).write(to: folder.appendingPathComponent("media"))
        let db = try LibrarySQLite(creatingExportAt: folder.appendingPathComponent("collection.anki2"))
        let now = Int(Date().timeIntervalSince1970)
        let base = now * 1000
        let root = component(moduleName)
        var decks = [String: Deck]()
        var used = Set<String>()
        var position = 0
        try db.transaction {
            try db.execute(schema)
            for lecture in lectures {
                let cards = lecture.cards.filter { !$0.isSuperseded && $0.solve == nil }
                guard !cards.isEmpty else { continue }
                let title = component(lecture.name)
                var name = title
                var suffix = 2
                while !used.insert(name.lowercased()).inserted {
                    name = "\(title) (\(suffix))"
                    suffix += 1
                }
                let deckID = base + decks.count
                decks[String(deckID)] = Deck(id: deckID, name: "\(root)::\(name)")
                for card in cards {
                    try Task.checkCancellation()
                    position += 1
                    let id = base + position
                    let front = field(card.front, card)
                    let back = field(card.back, card)
                    // Anki uses the first four SHA-1 bytes of the stripped first field for duplicate checks.
                    let checksum = Insecure.SHA1.hash(data: Data(front.utf8)).prefix(4).reduce(0) { $0 * 256 + Int($1) }
                    try db.execute("INSERT INTO notes VALUES (?, ?, 1724681234567, ?, -1, '', ?, ?, ?, 0, '')", [
                        .integer(id), .text(card.id.uuidString), .integer(now),
                        .text(AnkiExporter.html(front) + "\u{1f}" + AnkiExporter.html(back)), .text(front), .integer(checksum)
                    ])
                    // The only due value is the new-card position. No study records are read.
                    try db.execute("INSERT INTO cards VALUES (?, ?, ?, 0, ?, -1, 0, 0, ?, 0, 0, 0, 0, 0, 0, 0, 0, '')",
                                   [.integer(id), .integer(id), .integer(deckID), .integer(now), .integer(position)])
                }
            }
            guard position > 0 else {
                throw LibraryError.invalid("This module has no front and back cards to export.")
            }
            let json = try JSONEncoder().encode(decks)
            try db.execute("INSERT INTO col VALUES (1, ?, ?, ?, 11, 0, 0, 0, '{}', ?, ?, '{}', '{}')",
                           [.integer(now), .integer(base), .integer(base), .text(model), .text(String(decoding: json, as: UTF8.self))])
        }
    }

    private static func field(_ text: String, _ card: Card) -> String {
        // Unreviewed cards may still have unresolved math choices.
        let formatted = (try? FlashcardMathFormatter.formatForAnki(text, interpretations: card.mathInterpretations)) ?? text
        return formatted.replacingOccurrences(of: "\u{1f}", with: " ").replacingOccurrences(of: "\0", with: "")
    }

    private static func component(_ text: String) -> String {
        let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: #":""#))
        let clean = text.components(separatedBy: unsafe).joined(separator: " ").split(whereSeparator: \.isWhitespace)
        return clean.isEmpty ? "Untitled" : clean.joined(separator: " ")
    }

    private struct Deck: Encodable {
        let id: Int
        let name: String
        let mod = 0, usn = 0, dyn = 0, conf = 1
        let desc = ""
        let collapsed = false, browserCollapsed = false
        let newToday = [0, 0], revToday = [0, 0], lrnToday = [0, 0], timeToday = [0, 0]
    }

    private static let model = """
    {"1724681234567":{
      "id":1724681234567,"name":"Basic","type":0,"mod":0,"usn":0,"sortf":0,"did":null,
      "flds":[{"name":"Front","ord":0,"sticky":false,"rtl":false,"font":"Arial","size":20},
              {"name":"Back","ord":1,"sticky":false,"rtl":false,"font":"Arial","size":20}],
      "tmpls":[{"name":"Card 1","ord":0,"qfmt":"{{Front}}","afmt":"{{FrontSide}}<hr id=answer>{{Back}}","did":null}],
      "css":".card { font-family: Arial; font-size: 20px; text-align: center; }",
      "latexPre":"","latexPost":"","req":[[0,"any",[0]]],"tags":[],"vers":[]
    }}
    """

    private static let schema = """
    CREATE TABLE col (id integer primary key, crt integer, mod integer, scm integer, ver integer,
        dty integer, usn integer, ls integer, conf text, models text, decks text, dconf text, tags text);
    CREATE TABLE notes (id integer primary key, guid text, mid integer, mod integer, usn integer,
        tags text, flds text, sfld integer, csum integer, flags integer, data text);
    CREATE TABLE cards (id integer primary key, nid integer, did integer, ord integer, mod integer,
        usn integer, type integer, queue integer, due integer, ivl integer, factor integer, reps integer,
        lapses integer, left integer, odue integer, odid integer, flags integer, data text);
    CREATE TABLE revlog (id integer primary key, cid integer, usn integer, ease integer, ivl integer,
        lastIvl integer, factor integer, time integer, type integer);
    CREATE TABLE graves (usn integer, oid integer, type integer);
    """
}
