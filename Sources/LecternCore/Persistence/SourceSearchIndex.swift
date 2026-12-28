import Foundation
import Darwin
import NaturalLanguage
import PDFKit
import SQLite3

/// A per-library FTS5 index for extracted slide text and approved cards.
/// Each operation opens its own SQLite handle; SQLite WAL and busy_timeout coordinate
/// independent processes while this lock serializes one instance.
public final class SourceSearchIndex: @unchecked Sendable {
    public let rootURL: URL
    public let databaseURL: URL
    private let lock = NSLock()

    public init(rootURL: URL) {
        self.rootURL = rootURL.standardizedFileURL
        databaseURL = rootURL.appendingPathComponent("index/sources-v2.sqlite", isDirectory: false)
    }

    /// Reuses extracted text only while both the PDF layout revision and page count match.
    public func cachedSlideTexts(moduleID: UUID, lectureID: UUID, pdfLayoutRevision: UUID?, pageCount: Int) throws -> [Int: String]? {
        try withDatabase { db in
            guard let metadata = try Self.lectureMetadata(db, moduleID: moduleID, lectureID: lectureID),
                  metadata.moduleID == moduleID,
                  metadata.pdfLayoutRevision == pdfLayoutRevision,
                  metadata.pageCount == pageCount else { return nil }
            let pdfURL = LibraryLayout.source(in: rootURL, moduleID: moduleID, lectureID: lectureID)
            guard try Self.pdfIdentityIfPresent(pdfURL) == metadata.pdfIdentity else { return nil }
            let texts = try Self.slideTexts(db, moduleID: moduleID, lectureID: lectureID)
            return texts.count == pageCount ? texts : nil
        }
    }

    /// `nil` means the lecture has not been indexed for this exact layout key.
    public func hasSlideText(moduleID: UUID, lectureID: UUID, pdfLayoutRevision: UUID?, pageCount: Int) throws -> Bool? {
        try withDatabase { db in
            guard let metadata = try Self.lectureMetadata(db, moduleID: moduleID, lectureID: lectureID),
                  metadata.moduleID == moduleID,
                  metadata.pdfLayoutRevision == pdfLayoutRevision,
                  metadata.pageCount == pageCount else { return nil }
            let pdfURL = LibraryLayout.source(in: rootURL, moduleID: moduleID, lectureID: lectureID)
            guard try Self.pdfIdentityIfPresent(pdfURL) == metadata.pdfIdentity else { return nil }
            let statement = try prepare(db, "SELECT COUNT(*) FROM source_documents WHERE lecture_id=? AND module_id=? AND kind='slide'")
            defer { sqlite3_finalize(statement) }
            bind(lectureID.uuidString, to: statement, at: 1)
            bind(moduleID.uuidString, to: statement, at: 2)
            let status = sqlite3_step(statement)
            guard status == SQLITE_ROW else { throw SourceSearchIndexError.storage(String(cString: sqlite3_errmsg(db))) }
            guard Int(sqlite3_column_int64(statement, 0)) == pageCount else { return nil }
            return metadata.hasText
        }
    }

    /// Replace all indexed rows from already-extracted page strings. The caller must
    /// use the same `PDFPage.string` extraction that chat snapshots use.
    public func replaceLecture(moduleName: String, lectureNumber: Int, lecture: Lecture, slideTexts: [Int: String]) throws -> SourceLectureTextStatus {
        guard lectureNumber > 0 else { throw SourceSearchIndexError.invalid("Lecture number must be positive.") }
        guard slideTexts.keys.allSatisfy({ $0 > 0 && $0 <= lecture.pageCount }) else {
            throw SourceSearchIndexError.invalid("Slide text contains an invalid page number.")
        }
        let normalized = Dictionary(uniqueKeysWithValues: (0..<max(0, lecture.pageCount)).map { ($0 + 1, slideTexts[$0 + 1] ?? "") })
        let sourcePDF = LibraryLayout.source(in: rootURL, moduleID: lecture.moduleID, lectureID: lecture.id)
        let pdfIdentity = try Self.pdfIdentityIfPresent(sourcePDF)
        return try withDatabase { db in
            let eligible = Self.approvedCards(in: lecture)
            let cardsHash = try Self.cardsHash(eligible)
            let language = Self.detectLanguage(slides: normalized, cards: eligible)
            try Self.writeLecture(db, moduleName: moduleName, lectureNumber: lectureNumber, lecture: lecture,
                                  slideTexts: normalized, cards: eligible, cardsHash: cardsHash, language: language,
                                  replaceSlides: true, replaceCards: true, pdfIdentity: pdfIdentity)
            return SourceLectureTextStatus(lectureID: lecture.id, pageCount: lecture.pageCount,
                                           hasText: normalized.values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                                           language: language, pdfLayoutRevision: lecture.pdfLayoutRevision)
        }
    }

    /// Lazily builds or refreshes only the stale parts of one lecture. A changed
    /// layout rebuilds slides; changed approved-card content rebuilds cards.
    public func warmLecture(moduleName: String, lectureNumber: Int, lecture: Lecture, pdfURL: URL) throws -> SourceLectureTextStatus {
        guard lectureNumber > 0 else { throw SourceSearchIndexError.invalid("Lecture number must be positive.") }
        let sourcePDFIdentity = try Self.pdfIdentityIfPresent(pdfURL)
        guard lecture.pageCount == 0 || sourcePDFIdentity != nil else {
            throw SourceSearchIndexError.unavailable("The source PDF is missing. Start a new chat to refresh sources.")
        }
        let eligible = Self.approvedCards(in: lecture)
        let cardsHash = try Self.cardsHash(eligible)

        return try withDatabase { db in
            let old = try Self.lectureMetadata(db, moduleID: lecture.moduleID, lectureID: lecture.id)
            let samePDF = old?.moduleID == lecture.moduleID
                && old?.pdfLayoutRevision == lecture.pdfLayoutRevision
                && old?.pageCount == lecture.pageCount
                && old?.pdfIdentity == sourcePDFIdentity
            let cached = samePDF ? try Self.slideTexts(db, moduleID: lecture.moduleID, lectureID: lecture.id) : nil
            let slideTexts: [Int: String]
            if let cached, cached.count == lecture.pageCount {
                slideTexts = cached
            } else if lecture.pageCount == 0 {
                slideTexts = [:]
            } else {
                guard let sourcePDFIdentity else { throw SourceSearchIndexError.unavailable("The source PDF is missing.") }
                slideTexts = try Self.extractSlideTexts(pdfURL: pdfURL, expectedPageCount: lecture.pageCount,
                                                        expectedIdentity: sourcePDFIdentity)
            }
            let cardsAreStale = old?.moduleID != lecture.moduleID
                || old?.cardsHash != cardsHash
                || old.map { lecture.updatedAt > $0.cardsUpdatedAt } == true
            let metadataChanged = old?.moduleName != moduleName
                || old?.lectureName != lecture.name
                || old?.lectureNumber != lectureNumber
                || old?.updatedAt != lecture.updatedAt
            let replaceSlides = !samePDF || old == nil
            let language = (replaceSlides || cardsAreStale)
                ? Self.detectLanguage(slides: slideTexts, cards: eligible)
                : old?.language
            guard try Self.pdfIdentityIfPresent(pdfURL) == sourcePDFIdentity else {
                throw SourceSearchIndexError.unavailable("The source PDF changed while its slides were being indexed. Start a new chat to refresh sources.")
            }
            try Self.writeLecture(db, moduleName: moduleName, lectureNumber: lectureNumber, lecture: lecture,
                                  slideTexts: slideTexts, cards: eligible, cardsHash: cardsHash, language: language,
                                  replaceSlides: replaceSlides, replaceCards: cardsAreStale, pdfIdentity: sourcePDFIdentity,
                                  metadataChanged: metadataChanged || replaceSlides || cardsAreStale)
            return SourceLectureTextStatus(lectureID: lecture.id, pageCount: lecture.pageCount,
                                           hasText: slideTexts.values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                                           language: language, pdfLayoutRevision: lecture.pdfLayoutRevision)
        }
    }

    func removeLecture(moduleID: UUID, lectureID: UUID) throws {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return }
        try withDatabase { db in
            try execute(db, "BEGIN IMMEDIATE")
            do {
                try Self.deleteRows(db, moduleID: moduleID, lectureID: lectureID, kind: .slide)
                try Self.deleteRows(db, moduleID: moduleID, lectureID: lectureID, kind: .card)
                let statement = try prepare(db, "DELETE FROM source_lectures WHERE module_id=? AND lecture_id=?")
                defer { sqlite3_finalize(statement) }
                bind(moduleID.uuidString, to: statement, at: 1)
                bind(lectureID.uuidString, to: statement, at: 2)
                guard sqlite3_step(statement) == SQLITE_DONE else {
                    throw SourceSearchIndexError.storage("Could not remove lecture search metadata.")
                }
                try execute(db, "COMMIT")
            } catch {
                try? execute(db, "ROLLBACK")
                throw error
            }
        }
    }

    func metadata(for lectureID: UUID, moduleID: UUID) throws -> SourceLectureMetadata? {
        try withDatabase { try Self.lectureMetadata($0, moduleID: moduleID, lectureID: lectureID) }
    }

    func livePDFIdentity(moduleID: UUID, lectureID: UUID) throws -> String? {
        let url = LibraryLayout.source(in: rootURL, moduleID: moduleID, lectureID: lectureID)
        return try Self.pdfIdentityIfPresent(url)
    }

    func frozenPDFIdentity(moduleID: UUID, lectureID: UUID) throws -> String? {
        let source = LibraryLayout.source(in: rootURL, moduleID: moduleID, lectureID: lectureID)
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }
        return try LibraryLayout.usesSQLite(rootURL) ? LibraryLayout.assetHash(source) : Self.pdfIdentity(source)
    }

    func matchesFrozenPDF(_ expected: String?, moduleID: UUID, lectureID: UUID) throws -> Bool {
        let source = LibraryLayout.source(in: rootURL, moduleID: moduleID, lectureID: lectureID)
        let live = FileManager.default.fileExists(atPath: source.path) ? try Self.pdfIdentity(source) : nil
        guard let expected else { return live == nil }
        guard live != nil else { return false }
        if expected == live { return true }
        guard LibraryLayout.usesSQLite(rootURL) else { return false }
        if expected.hasPrefix("sha256:") { return try LibraryLayout.assetHash(source) == expected }
        let db = try LibrarySQLite(url: LibraryLayout.database(in: rootURL), access: .readOnly)
        guard let alias = try db.migratedPDFHash(moduleID: moduleID, lectureID: lectureID, legacyIdentity: expected) else { return false }
        return try LibraryLayout.assetHash(source) == alias
    }

    func cardMatches(reference: ChatSourceReference, lecture: Lecture) throws -> Bool {
        guard reference.kind == .card, reference.moduleID == lecture.moduleID,
              reference.lectureID == lecture.id,
              reference.pdfLayoutRevision == lecture.pdfLayoutRevision,
              let cardID = reference.cardID,
              let indexed = Self.approvedCards(in: lecture).first(where: { $0.card.id == cardID }) else { return false }
        return indexed.revisionID == reference.cardRevisionID && indexed.hash == reference.cardContentHash
    }

    func approvedCardVersions(moduleID: UUID, lectureID: UUID) throws -> [UUID: SourceCardVersion] {
        try withDatabase { db in
            let statement = try prepare(db, "SELECT card_id,card_revision_id,card_hash,card_number FROM source_documents WHERE lecture_id=? AND module_id=? AND kind='card' ORDER BY card_number")
            defer { sqlite3_finalize(statement) }
            bind(lectureID.uuidString, to: statement, at: 1)
            bind(moduleID.uuidString, to: statement, at: 2)
            var result: [UUID: SourceCardVersion] = [:]
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW, let id = UUID(uuidString: columnText(statement, 0) ?? "") else {
                    throw SourceSearchIndexError.storage("The approved-card index is invalid.")
                }
                result[id] = SourceCardVersion(revisionID: columnText(statement, 1).flatMap(UUID.init(uuidString:)),
                                               contentHash: columnText(statement, 2) ?? "",
                                               displayNumber: Int(sqlite3_column_int64(statement, 3)))
            }
            return result
        }
    }

    func search(terms: [String], scope: [String], cardVersions: [String: SourceCardVersion], limit: Int) throws -> [SourceIndexDocument] {
        guard !terms.isEmpty, !scope.isEmpty, limit > 0 else { return [] }
        let normalizedTerms = Array(Set(terms.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { $0.count >= 3 })).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !normalizedTerms.isEmpty else { return [] }
        let match = normalizedTerms.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }.joined(separator: " OR ")
        return try withDatabase { db in
            let sql = """
                SELECT d.id,d.module_id,d.lecture_id,d.module_name,d.lecture_name,d.lecture_number,d.language,
                       d.kind,d.page,d.card_id,d.card_number,d.text,d.source_pages,d.front,d.back,d.solve_sample,
                       d.pdf_revision,d.card_revision_id,d.card_hash
                FROM source_fts f JOIN source_documents d ON d.id=f.rowid
                WHERE source_fts MATCH ? AND (d.module_id||'_'||d.lecture_id) IN (SELECT value FROM json_each(?))
                  AND (d.kind='slide' OR (d.kind='card' AND d.card_hash=json_extract(?,'$.'||d.module_id||'_'||d.lecture_id||'_'||d.card_id)))
                ORDER BY bm25(source_fts),d.module_id,d.lecture_number,d.kind,d.page,d.card_number,d.card_id
                LIMIT ?
                """
            let statement = try prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            bind(match, to: statement, at: 1)
            let scopeJSON = try JSONEncoder.sourceSearchEncoder.encode(scope)
            bind(String(decoding: scopeJSON, as: UTF8.self), to: statement, at: 2)
            let versions = Dictionary(uniqueKeysWithValues: cardVersions.map { ($0.key, $0.value.contentHash) })
            let versionsJSON = try JSONEncoder.sourceSearchEncoder.encode(versions)
            bind(String(decoding: versionsJSON, as: UTF8.self), to: statement, at: 3)
            bind(Int64(limit), to: statement, at: 4)
            var results: [SourceIndexDocument] = []
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw SourceSearchIndexError.storage(String(cString: sqlite3_errmsg(db))) }
                results.append(try Self.readDocument(statement))
            }
            return results
        }
    }

    func slide(moduleID: UUID, lectureID: UUID, page: Int) throws -> SourceIndexDocument? {
        try document(moduleID: moduleID, lectureID: lectureID, kind: .slide, page: page, cardID: nil)
    }

    func card(moduleID: UUID, lectureID: UUID, cardID: UUID) throws -> SourceIndexDocument? {
        try document(moduleID: moduleID, lectureID: lectureID, kind: .card, page: nil, cardID: cardID)
    }

    private func document(moduleID: UUID, lectureID: UUID, kind: SourceDocumentKind, page: Int?, cardID: UUID?) throws -> SourceIndexDocument? {
        try withDatabase { db in
            let statement = try prepare(db, """
                SELECT d.id,d.module_id,d.lecture_id,d.module_name,d.lecture_name,d.lecture_number,d.language,
                       d.kind,d.page,d.card_id,d.card_number,d.text,d.source_pages,d.front,d.back,d.solve_sample,
                       d.pdf_revision,d.card_revision_id,d.card_hash
                FROM source_documents d WHERE d.lecture_id=? AND d.module_id=? AND d.kind=? AND \(kind == .slide ? "d.page=?" : "d.card_id=?")
                """)
            defer { sqlite3_finalize(statement) }
            bind(lectureID.uuidString, to: statement, at: 1)
            bind(moduleID.uuidString, to: statement, at: 2)
            bind(kind.rawValue, to: statement, at: 3)
            if let page { bind(Int64(page), to: statement, at: 4) }
            if let cardID { bind(cardID.uuidString, to: statement, at: 4) }
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return nil }
            guard status == SQLITE_ROW else { throw SourceSearchIndexError.storage(String(cString: sqlite3_errmsg(db))) }
            return try Self.readDocument(statement)
        }
    }

    private func withDatabase<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        let indexDirectory = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: indexDirectory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: indexDirectory.path)
        if !FileManager.default.fileExists(atPath: databaseURL.path) {
            let fd = Darwin.open(databaseURL.path, O_CREAT | O_EXCL | O_RDWR, S_IRUSR | S_IWUSR)
            if fd >= 0 { close(fd) }
        }
        _ = chmod(databaseURL.path, S_IRUSR | S_IWUSR)
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &database, flags, nil) == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite could not open the index."
            if let database { sqlite3_close(database) }
            throw SourceSearchIndexError.storage(message)
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 10_000)
        try execute(database, "PRAGMA journal_mode=WAL")
        try execute(database, "PRAGMA synchronous=FULL")
        try ensureSchema(database)
        return try body(database)
    }

    private func ensureSchema(_ db: OpaquePointer) throws {
        try execute(db, """
            CREATE TABLE IF NOT EXISTS source_lectures(
              lecture_id TEXT NOT NULL,module_id TEXT NOT NULL,module_name TEXT NOT NULL,lecture_name TEXT NOT NULL,
              lecture_number INTEGER NOT NULL,page_count INTEGER NOT NULL,pdf_revision TEXT,pdf_identity TEXT,updated_at REAL NOT NULL,
              cards_updated_at REAL NOT NULL,cards_hash TEXT NOT NULL,approved_card_count INTEGER NOT NULL,has_text INTEGER NOT NULL,language TEXT,PRIMARY KEY(module_id,lecture_id)
            )
            """)
        try execute(db, """
            CREATE TABLE IF NOT EXISTS source_documents(
              id INTEGER PRIMARY KEY AUTOINCREMENT,module_id TEXT NOT NULL,lecture_id TEXT NOT NULL,
              module_name TEXT NOT NULL,lecture_name TEXT NOT NULL,lecture_number INTEGER NOT NULL,language TEXT,
              kind TEXT NOT NULL,page INTEGER,card_id TEXT,card_number INTEGER,text TEXT NOT NULL,
              source_pages TEXT,front TEXT,back TEXT,solve_sample TEXT,pdf_revision TEXT,card_revision_id TEXT,card_hash TEXT
            )
            """)
        try execute(db, "CREATE INDEX IF NOT EXISTS source_documents_lecture ON source_documents(module_id,lecture_id,kind,page,card_number)")
        try execute(db, "CREATE VIRTUAL TABLE IF NOT EXISTS source_fts USING fts5(text,tokenize='trigram')")
    }

    private static func writeLecture(_ db: OpaquePointer, moduleName: String, lectureNumber: Int, lecture: Lecture,
                                     slideTexts: [Int: String], cards: [IndexedCard], cardsHash: String,
                                     language: String?, replaceSlides: Bool, replaceCards: Bool, pdfIdentity: String?, metadataChanged: Bool = true) throws {
        try execute(db, "BEGIN IMMEDIATE")
        do {
            if replaceSlides { try deleteRows(db, moduleID: lecture.moduleID, lectureID: lecture.id, kind: .slide) }
            if replaceCards { try deleteRows(db, moduleID: lecture.moduleID, lectureID: lecture.id, kind: .card) }
            if replaceSlides {
                for zeroBasedPage in 0..<lecture.pageCount {
                    let page = zeroBasedPage + 1
                    try insertDocument(db, moduleID: lecture.moduleID, lectureID: lecture.id, moduleName: moduleName,
                                       lectureName: lecture.name, lectureNumber: lectureNumber, language: language,
                                       kind: .slide, page: page, card: nil, text: slideTexts[page] ?? "",
                                       pdfRevision: lecture.pdfLayoutRevision, cardRevisionID: nil, cardHash: nil)
                }
            }
            if replaceCards {
                for card in cards {
                    try insertDocument(db, moduleID: lecture.moduleID, lectureID: lecture.id, moduleName: moduleName,
                                       lectureName: lecture.name, lectureNumber: lectureNumber, language: language,
                                       kind: .card, page: nil, card: card, text: card.searchText,
                                       pdfRevision: lecture.pdfLayoutRevision, cardRevisionID: card.revisionID, cardHash: card.hash)
                }
            }
            let hasText = slideTexts.values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let updatedAt = lecture.updatedAt.timeIntervalSince1970
            let cardsUpdatedAt = replaceCards ? updatedAt : (try Self.lectureMetadata(db, moduleID: lecture.moduleID, lectureID: lecture.id)?.cardsUpdatedAt.timeIntervalSince1970 ?? updatedAt)
            if metadataChanged || replaceSlides || replaceCards {
                let statement = try prepare(db, """
                    INSERT INTO source_lectures(lecture_id,module_id,module_name,lecture_name,lecture_number,page_count,pdf_revision,pdf_identity,updated_at,cards_updated_at,cards_hash,approved_card_count,has_text,language)
                    VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(module_id,lecture_id) DO UPDATE SET module_id=excluded.module_id,module_name=excluded.module_name,
                    lecture_name=excluded.lecture_name,lecture_number=excluded.lecture_number,page_count=excluded.page_count,
                    pdf_revision=excluded.pdf_revision,pdf_identity=excluded.pdf_identity,updated_at=excluded.updated_at,cards_updated_at=excluded.cards_updated_at,
                    cards_hash=excluded.cards_hash,approved_card_count=excluded.approved_card_count,has_text=excluded.has_text,language=excluded.language
                    """)
                defer { sqlite3_finalize(statement) }
                bind(lecture.id.uuidString, to: statement, at: 1); bind(lecture.moduleID.uuidString, to: statement, at: 2)
                bind(moduleName, to: statement, at: 3); bind(lecture.name, to: statement, at: 4)
                bind(Int64(lectureNumber), to: statement, at: 5); bind(Int64(lecture.pageCount), to: statement, at: 6)
                bind(lecture.pdfLayoutRevision?.uuidString, to: statement, at: 7); bind(pdfIdentity, to: statement, at: 8)
                bind(updatedAt, to: statement, at: 9); bind(cardsUpdatedAt, to: statement, at: 10)
                bind(cardsHash, to: statement, at: 11); bind(Int64(cards.count), to: statement, at: 12)
                bind(hasText ? Int64(1) : Int64(0), to: statement, at: 13); bind(language, to: statement, at: 14)
                try stepDone(db, statement)
                // Metadata changes must also be reflected on rows that did not need rebuilding.
                let updateRows = try prepare(db, "UPDATE source_documents SET module_name=?,lecture_name=?,lecture_number=?,language=?,pdf_revision=? WHERE lecture_id=? AND module_id=?")
                defer { sqlite3_finalize(updateRows) }
                bind(moduleName, to: updateRows, at: 1); bind(lecture.name, to: updateRows, at: 2)
                bind(Int64(lectureNumber), to: updateRows, at: 3); bind(language, to: updateRows, at: 4)
                bind(lecture.pdfLayoutRevision?.uuidString, to: updateRows, at: 5); bind(lecture.id.uuidString, to: updateRows, at: 6)
                bind(lecture.moduleID.uuidString, to: updateRows, at: 7)
                try stepDone(db, updateRows)
            }
            try execute(db, "COMMIT")
        } catch {
            try? execute(db, "ROLLBACK")
            throw error
        }
    }

    private static func insertDocument(_ db: OpaquePointer, moduleID: UUID, lectureID: UUID, moduleName: String,
                                       lectureName: String, lectureNumber: Int, language: String?, kind: SourceDocumentKind,
                                       page: Int?, card: IndexedCard?, text: String, pdfRevision: UUID?,
                                       cardRevisionID: UUID?, cardHash: String?) throws {
        let insert = try prepare(db, """
            INSERT INTO source_documents(module_id,lecture_id,module_name,lecture_name,lecture_number,language,kind,page,card_id,card_number,text,source_pages,front,back,solve_sample,pdf_revision,card_revision_id,card_hash)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """)
        defer { sqlite3_finalize(insert) }
        let sourcePages = try card.map { String(decoding: try JSONEncoder.sourceSearchEncoder.encode($0.card.sourcePages), as: UTF8.self) }
        let sample = try card?.card.solve.map { String(decoding: try JSONEncoder.sourceSearchEncoder.encode($0.draft.sample), as: UTF8.self) }
        bind(moduleID.uuidString, to: insert, at: 1); bind(lectureID.uuidString, to: insert, at: 2)
        bind(moduleName, to: insert, at: 3); bind(lectureName, to: insert, at: 4)
        bind(Int64(lectureNumber), to: insert, at: 5); bind(language, to: insert, at: 6)
        bind(kind.rawValue, to: insert, at: 7); bind(page.map(Int64.init), to: insert, at: 8)
        bind(card?.card.id.uuidString, to: insert, at: 9); bind(card.map { Int64($0.number) }, to: insert, at: 10)
        bind(text, to: insert, at: 11); bind(sourcePages, to: insert, at: 12)
        bind(card?.card.front, to: insert, at: 13); bind(card?.card.back, to: insert, at: 14)
        bind(sample, to: insert, at: 15); bind(pdfRevision?.uuidString, to: insert, at: 16)
        bind(cardRevisionID?.uuidString, to: insert, at: 17); bind(cardHash, to: insert, at: 18)
        try stepDone(db, insert)
        let rowID = sqlite3_last_insert_rowid(db)
        let fts = try prepare(db, "INSERT INTO source_fts(rowid,text) VALUES(?,?)")
        defer { sqlite3_finalize(fts) }
        let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        bind(rowID, to: fts, at: 1); bind(normalized, to: fts, at: 2)
        try stepDone(db, fts)
    }

    private static func deleteRows(_ db: OpaquePointer, moduleID: UUID, lectureID: UUID, kind: SourceDocumentKind) throws {
        let removeFTS = try prepare(db, "DELETE FROM source_fts WHERE rowid IN (SELECT id FROM source_documents WHERE lecture_id=? AND module_id=? AND kind=?)")
        bind(lectureID.uuidString, to: removeFTS, at: 1); bind(moduleID.uuidString, to: removeFTS, at: 2)
        bind(kind.rawValue, to: removeFTS, at: 3)
        try stepDone(db, removeFTS); sqlite3_finalize(removeFTS)
        let removeDocs = try prepare(db, "DELETE FROM source_documents WHERE lecture_id=? AND module_id=? AND kind=?")
        bind(lectureID.uuidString, to: removeDocs, at: 1); bind(moduleID.uuidString, to: removeDocs, at: 2)
        bind(kind.rawValue, to: removeDocs, at: 3)
        try stepDone(db, removeDocs); sqlite3_finalize(removeDocs)
    }

    private static func lectureMetadata(_ db: OpaquePointer, moduleID: UUID, lectureID: UUID) throws -> SourceLectureMetadata? {
        let statement = try prepare(db, "SELECT lecture_id,module_id,module_name,lecture_name,lecture_number,page_count,pdf_revision,pdf_identity,updated_at,cards_updated_at,cards_hash,approved_card_count,has_text,language FROM source_lectures WHERE lecture_id=? AND module_id=?")
        defer { sqlite3_finalize(statement) }
        bind(lectureID.uuidString, to: statement, at: 1)
        bind(moduleID.uuidString, to: statement, at: 2)
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw SourceSearchIndexError.storage(String(cString: sqlite3_errmsg(db))) }
        guard let lectureID = UUID(uuidString: columnText(statement, 0) ?? ""),
              let moduleID = UUID(uuidString: columnText(statement, 1) ?? "") else {
            throw SourceSearchIndexError.storage("The source index contains an invalid lecture identity.")
        }
        return SourceLectureMetadata(lectureID: lectureID, moduleID: moduleID,
                                     moduleName: columnText(statement, 2) ?? "", lectureName: columnText(statement, 3) ?? "",
                                     lectureNumber: Int(sqlite3_column_int64(statement, 4)), pageCount: Int(sqlite3_column_int64(statement, 5)),
                                     pdfLayoutRevision: columnText(statement, 6).flatMap(UUID.init(uuidString:)),
                                     pdfIdentity: columnText(statement, 7),
                                     updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 8)),
                                     cardsUpdatedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 9)),
                                     cardsHash: columnText(statement, 10) ?? "",
                                     approvedCardCount: Int(sqlite3_column_int64(statement, 11)),
                                     hasText: sqlite3_column_int(statement, 12) != 0, language: columnText(statement, 13))
    }

    private static func slideTexts(_ db: OpaquePointer, moduleID: UUID, lectureID: UUID) throws -> [Int: String] {
        let statement = try prepare(db, "SELECT page,text FROM source_documents WHERE lecture_id=? AND module_id=? AND kind='slide' ORDER BY page")
        defer { sqlite3_finalize(statement) }
        bind(lectureID.uuidString, to: statement, at: 1)
        bind(moduleID.uuidString, to: statement, at: 2)
        var result: [Int: String] = [:]
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw SourceSearchIndexError.storage("Could not load cached slide text.") }
            let page = Int(sqlite3_column_int64(statement, 0))
            result[page] = columnText(statement, 1) ?? ""
        }
        return result
    }

    private static func readDocument(_ statement: OpaquePointer) throws -> SourceIndexDocument {
        guard let moduleID = UUID(uuidString: columnText(statement, 1) ?? ""),
              let lectureID = UUID(uuidString: columnText(statement, 2) ?? ""),
              let kind = SourceDocumentKind(rawValue: columnText(statement, 7) ?? "") else {
            throw SourceSearchIndexError.storage("The source index contains an invalid document identity.")
        }
        let sourcePages: [Int]
        if let raw = columnText(statement, 12), let data = raw.data(using: .utf8) {
            sourcePages = (try? JSONDecoder().decode([Int].self, from: data)) ?? []
        } else { sourcePages = [] }
        return SourceIndexDocument(id: sqlite3_column_int64(statement, 0), moduleID: moduleID, lectureID: lectureID,
                                   moduleName: columnText(statement, 3) ?? "", lectureName: columnText(statement, 4) ?? "",
                                   lectureNumber: Int(sqlite3_column_int64(statement, 5)), language: columnText(statement, 6),
                                   kind: kind, page: sqlite3_column_type(statement, 8) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 8)),
                                   cardID: columnText(statement, 9).flatMap(UUID.init(uuidString:)),
                                   cardNumber: sqlite3_column_type(statement, 10) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 10)),
                                   text: columnText(statement, 11) ?? "", sourcePages: sourcePages,
                                   front: columnText(statement, 13), back: columnText(statement, 14), solveSampleJSON: columnText(statement, 15),
                                   pdfLayoutRevision: columnText(statement, 16).flatMap(UUID.init(uuidString:)),
                                   cardRevisionID: columnText(statement, 17).flatMap(UUID.init(uuidString:)), cardHash: columnText(statement, 18))
    }

    private static func extractSlideTexts(pdfURL: URL, expectedPageCount: Int, expectedIdentity: String) throws -> [Int: String] {
        guard expectedPageCount >= 0, FileManager.default.fileExists(atPath: pdfURL.path),
              let document = PDFDocument(url: pdfURL), document.pageCount == expectedPageCount else {
            throw SourceSearchIndexError.unavailable("The source PDF is missing or its slide layout changed. Start a new chat to refresh sources.")
        }
        var result: [Int: String] = [:]
        for index in 0..<expectedPageCount {
            guard let page = document.page(at: index) else {
                throw SourceSearchIndexError.unavailable("Slide \(index + 1) could not be read from its source PDF.")
            }
            result[index + 1] = page.string ?? ""
        }
        guard try pdfIdentityIfPresent(pdfURL) == expectedIdentity else {
            throw SourceSearchIndexError.unavailable("The source PDF changed while its slides were being indexed. Start a new chat to refresh sources.")
        }
        return result
    }

    // The original identity is part of frozen JSON receipts and migration aliases.
    static func pdfIdentity(_ url: URL) throws -> String {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.stringValue,
              let size = (attributes[.size] as? NSNumber)?.stringValue,
              let modificationDate = attributes[.modificationDate] as? Date else {
            throw SourceSearchIndexError.unavailable("The source PDF identity could not be verified.")
        }
        return "\(fileNumber):\(size):\(String(format: "%.6f", modificationDate.timeIntervalSince1970))"
    }

    private static func pdfIdentityIfPresent(_ url: URL) throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try PDFSourceVersion(at: url).description
    }

    private static func approvedCards(in lecture: Lecture) -> [IndexedCard] {
        lecture.cards.enumerated().compactMap { offset, card in
            guard card.verdict == .good, card.isVisibleFlashcard else { return nil }
            let content = IndexedCardContent(id: card.id, revisionID: card.currentRevisionID,
                                            front: card.front, back: card.back, sourcePages: card.sourcePages,
                                            solveSample: card.solve?.draft.sample)
            let data = (try? JSONEncoder.sourceSearchEncoder.encode(content)) ?? Data()
            return IndexedCard(card: card, number: offset + 1, revisionID: card.currentRevisionID,
                               hash: PromptBuilder.hash(data), searchText: [card.front, card.back, content.solveSampleText].compactMap { $0 }.joined(separator: "\n"))
        }
    }

    private static func cardsHash(_ cards: [IndexedCard]) throws -> String {
        PromptBuilder.hash(try JSONEncoder.sourceSearchEncoder.encode(cards.map {
            IndexedCardContent(id: $0.card.id, revisionID: $0.revisionID,
                               front: $0.card.front, back: $0.card.back, sourcePages: $0.card.sourcePages,
                               solveSample: $0.card.solve?.draft.sample)
        }))
    }

    private static func detectLanguage(slides: [Int: String], cards: [IndexedCard]) -> String? {
        let samples = Array(slides.keys.sorted().compactMap { slides[$0] }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.prefix(3))
            + Array(cards.prefix(3).map(\.searchText))
        let sample = samples.joined(separator: "\n").prefix(8_000)
        guard !sample.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(sample))
        return recognizer.dominantLanguage?.rawValue
    }

}

public struct SourceLectureTextStatus: Codable, Equatable, Sendable {
    public let lectureID: UUID
    public let pageCount: Int
    public let hasText: Bool
    public let language: String?
    public let pdfLayoutRevision: UUID?
}

struct SourceLectureMetadata: Codable, Equatable, Sendable {
    var lectureID: UUID
    var moduleID: UUID
    var moduleName: String
    var lectureName: String
    var lectureNumber: Int
    var pageCount: Int
    var pdfLayoutRevision: UUID?
    var pdfIdentity: String?
    var updatedAt: Date
    var cardsUpdatedAt: Date
    var cardsHash: String
    var approvedCardCount: Int
    var hasText: Bool
    var language: String?
}

struct SourceCardVersion: Codable, Equatable, Sendable {
    var revisionID: UUID?
    var contentHash: String
    var displayNumber: Int
}

enum SourceDocumentKind: String, Codable, Sendable { case slide, card }

struct SourceIndexDocument: Codable, Equatable, Sendable {
    var id: Int64
    var moduleID: UUID
    var lectureID: UUID
    var moduleName: String
    var lectureName: String
    var lectureNumber: Int
    var language: String?
    var kind: SourceDocumentKind
    var page: Int?
    var cardID: UUID?
    var cardNumber: Int?
    var text: String
    var sourcePages: [Int]
    var front: String?
    var back: String?
    var solveSampleJSON: String?
    var pdfLayoutRevision: UUID?
    var cardRevisionID: UUID?
    var cardHash: String?
}

private struct IndexedCard {
    var card: Card
    var number: Int
    var revisionID: UUID?
    var hash: String
    var searchText: String
}

private struct IndexedCardContent: Codable {
    var id: UUID
    var revisionID: UUID?
    var front: String
    var back: String
    var sourcePages: [Int]
    var solveSample: SolveCaseContent?

    var solveSampleText: String? {
        guard let solveSample, let data = try? JSONEncoder.sourceSearchEncoder.encode(solveSample) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

private extension JSONEncoder {
    static var sourceSearchEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

public enum SourceSearchIndexError: Error, LocalizedError, Equatable, Sendable {
    case storage(String)
    case invalid(String)
    case unavailable(String)

    public var errorDescription: String? {
        switch self {
        case .storage(let message): "The local source index failed: \(message)"
        case .invalid(let message), .unavailable(let message): message
        }
    }
}

private func execute(_ db: OpaquePointer, _ sql: String) throws {
    var error: UnsafeMutablePointer<CChar>?
    let status = sqlite3_exec(db, sql, nil, nil, &error)
    guard status == SQLITE_OK else {
        let message = error.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
        sqlite3_free(error)
        throw SourceSearchIndexError.storage(message)
    }
}
private func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
        throw SourceSearchIndexError.storage(String(cString: sqlite3_errmsg(db)))
    }
    return statement
}
private func stepDone(_ db: OpaquePointer, _ statement: OpaquePointer) throws {
    guard sqlite3_step(statement) == SQLITE_DONE else { throw SourceSearchIndexError.storage(String(cString: sqlite3_errmsg(db))) }
}
private func bind(_ value: String?, to statement: OpaquePointer, at index: Int32) {
    guard let value else { sqlite3_bind_null(statement, index); return }
    sqlite3_bind_text(statement, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
}
private func bind(_ value: Int64?, to statement: OpaquePointer, at index: Int32) {
    guard let value else { sqlite3_bind_null(statement, index); return }
    sqlite3_bind_int64(statement, index, value)
}
private func bind(_ value: Double, to statement: OpaquePointer, at index: Int32) { sqlite3_bind_double(statement, index, value) }
private func columnText(_ statement: OpaquePointer, _ index: Int32) -> String? {
    guard let text = sqlite3_column_text(statement, index) else { return nil }
    return String(cString: text)
}
