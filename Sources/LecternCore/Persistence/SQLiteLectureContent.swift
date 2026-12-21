import Foundation

extension LibrarySQLite {
  static let contentSchema = """
    CREATE TABLE lecture_details (
        module_id TEXT NOT NULL, lecture_id TEXT NOT NULL, schema_version INTEGER NOT NULL,
        name TEXT NOT NULL, filename TEXT NOT NULL, page_count INTEGER NOT NULL CHECK(page_count>=0),
        created REAL NOT NULL, archived REAL, progress TEXT, completed REAL, layout TEXT,
        parts_count INTEGER, skips_count INTEGER NOT NULL, chat_count INTEGER NOT NULL, thread_count INTEGER NOT NULL,
        PRIMARY KEY(module_id,lecture_id),
        FOREIGN KEY(module_id,lecture_id) REFERENCES lectures(module_id,id) ON DELETE CASCADE
    ) STRICT;
    CREATE TABLE lecture_preferences (
        module_id TEXT NOT NULL, lecture_id TEXT NOT NULL, payload_version INTEGER NOT NULL, payload BLOB NOT NULL,
        PRIMARY KEY(module_id,lecture_id),
        FOREIGN KEY(module_id,lecture_id) REFERENCES lectures(module_id,id) ON DELETE CASCADE
    ) STRICT;
    CREATE TABLE slides (
        module_id TEXT NOT NULL, lecture_id TEXT NOT NULL, page_index INTEGER NOT NULL CHECK(page_index>=0),
        selected INTEGER NOT NULL CHECK(selected IN (0,1)), note TEXT NOT NULL,
        PRIMARY KEY(module_id,lecture_id,page_index),
        FOREIGN KEY(module_id,lecture_id) REFERENCES lectures(module_id,id) ON DELETE CASCADE
    ) STRICT;
    CREATE TABLE skipped_slides (
        module_id TEXT NOT NULL, lecture_id TEXT NOT NULL, ordinal INTEGER NOT NULL,
        slide INTEGER NOT NULL, reason TEXT NOT NULL, PRIMARY KEY(module_id,lecture_id,ordinal),
        FOREIGN KEY(module_id,lecture_id) REFERENCES lectures(module_id,id) ON DELETE CASCADE
    ) STRICT;
    CREATE TABLE conversations (
        module_id TEXT NOT NULL, lecture_id TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('chat','thread','points')),
        id TEXT NOT NULL, ordinal INTEGER NOT NULL CHECK(ordinal>=0),
        message_count INTEGER NOT NULL, point_count INTEGER NOT NULL, payload_version INTEGER NOT NULL, payload BLOB NOT NULL,
        PRIMARY KEY(module_id,lecture_id,kind,id), UNIQUE(module_id,lecture_id,kind,ordinal),
        FOREIGN KEY(module_id,lecture_id) REFERENCES lectures(module_id,id) ON DELETE CASCADE
    ) STRICT;
    CREATE TABLE card_sets (
        module_id TEXT NOT NULL, lecture_id TEXT NOT NULL, generation TEXT NOT NULL, ordinal INTEGER NOT NULL,
        PRIMARY KEY(module_id,lecture_id,generation), UNIQUE(module_id,lecture_id,ordinal),
        FOREIGN KEY(module_id,lecture_id) REFERENCES lectures(module_id,id) ON DELETE CASCADE
    ) STRICT;
    CREATE TABLE card_membership (
        module_id TEXT NOT NULL, lecture_id TEXT NOT NULL, card_id TEXT NOT NULL, generation TEXT NOT NULL,
        PRIMARY KEY(module_id,lecture_id,card_id),
        FOREIGN KEY(module_id,lecture_id,card_id) REFERENCES cards(module_id,lecture_id,id) DEFERRABLE INITIALLY DEFERRED,
        FOREIGN KEY(module_id,lecture_id,generation) REFERENCES card_sets(module_id,lecture_id,generation) ON DELETE CASCADE
    ) STRICT;
    CREATE TABLE library_settings (
        singleton INTEGER PRIMARY KEY CHECK(singleton=1), rules_preset TEXT NOT NULL
    ) STRICT;
    CREATE TABLE usage_attempts (
        module_id TEXT NOT NULL, lecture_id TEXT NOT NULL, ordinal INTEGER NOT NULL, record BLOB NOT NULL,
        PRIMARY KEY(module_id,lecture_id,ordinal),
        FOREIGN KEY(module_id,lecture_id) REFERENCES lectures(module_id,id) ON DELETE CASCADE
    ) STRICT;
    """ + Entity.pdf_parts.schema
    + ["messages", "learning_points"].map { table in
      """
      CREATE TABLE \(table) (
          module_id TEXT NOT NULL, lecture_id TEXT NOT NULL, kind TEXT NOT NULL, owner TEXT NOT NULL,
          id TEXT NOT NULL, ordinal INTEGER NOT NULL CHECK(ordinal>=0),
          payload_version INTEGER NOT NULL, payload BLOB NOT NULL,
          PRIMARY KEY(module_id,lecture_id,kind,owner,id), UNIQUE(module_id,lecture_id,kind,owner,ordinal),
          FOREIGN KEY(module_id,lecture_id,kind,owner) REFERENCES conversations(module_id,lecture_id,kind,id) ON DELETE CASCADE
      ) STRICT;
      """
    }.joined()

  static let inconsistent = LibraryError.invalid("Inconsistent SQLite lecture content or ordering.")

  func writeContent(_ l: Lecture, _ old: Lecture?, _ key: [Value]) throws {
    func date(_ d: Date?) -> Value { d.map { .real($0.timeIntervalSinceReferenceDate) } ?? .null }
    try execute(
      """
      INSERT INTO lecture_details VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
      ON CONFLICT(module_id,lecture_id) DO UPDATE SET name=excluded.name,filename=excluded.filename,
      page_count=excluded.page_count,created=excluded.created,archived=excluded.archived,
      progress=excluded.progress,completed=excluded.completed,layout=excluded.layout,
      parts_count=excluded.parts_count,skips_count=excluded.skips_count,
      chat_count=excluded.chat_count,thread_count=excluded.thread_count
      """,
      key + [
        .integer(l.schemaVersion), .text(l.name), .text(l.sourceFilename), .integer(l.pageCount),
        date(l.createdAt), date(l.archivedAt),
        l.progressOverride.map { .text($0.rawValue) } ?? .null,
        date(l.cardMakingCompletedAt), l.pdfLayoutRevision.map { .text($0.uuidString) } ?? .null,
        l.pdfParts.map { .integer($0.count) } ?? .null, .integer(l.skippedSlides.count),
        .integer(l.archivedChats.count + 1), .integer(l.threads.count),
      ])
    if old?.viewPreferences != l.viewPreferences {
      try execute(
        "INSERT OR REPLACE INTO lecture_preferences VALUES (?,?,1,?)",
        key + [.blob(try JSONEncoder().encode(l.viewPreferences))])
    }
    if old?.slides != l.slides {
      guard l.slides.count == l.pageCount else { throw Self.inconsistent }
      try execute(
        "DELETE FROM slides WHERE module_id=? AND lecture_id=? AND page_index>=?",
        key + [.integer(l.pageCount)])
      for (i, slide) in l.slides.enumerated() {
        guard slide.pageIndex == i else { throw Self.inconsistent }
        if let old, old.slides.indices.contains(i), old.slides[i] == slide { continue }
        try execute(
          "INSERT OR REPLACE INTO slides VALUES (?,?,?,?,?)",
          key + [.integer(i), .integer(slide.isSelected ? 1 : 0), .text(slide.note)])
      }
    }
    if old?.skippedSlides != l.skippedSlides {
      try execute("DELETE FROM skipped_slides WHERE module_id=? AND lecture_id=?", key)
      for (i, skip) in l.skippedSlides.enumerated() {
        try execute(
          "INSERT INTO skipped_slides VALUES (?,?,?,?,?)",
          key + [.integer(i), .integer(skip.slide), .text(skip.reason)])
      }
    }
    try sync(.pdf_parts, key, old?.pdfParts ?? [], l.pdfParts ?? [])
    try writeConversations(l, old, key)
    let membership = l.cardGenerationIDs
    let generations = l.orderedCardGenerationIDs(membership)
    if let old, old.cardGenerationIDs == membership,
      old.orderedCardGenerationIDs(membership) == generations
    {
      return
    }
    try execute("DELETE FROM card_sets WHERE module_id=? AND lecture_id=?", key)
    for (i, id) in generations.enumerated() {
      try execute(
        "INSERT INTO card_sets VALUES (?,?,?,?)", key + [.text(id.uuidString), .integer(i)])
    }
    for (card, set) in membership {
      try execute(
        "INSERT INTO card_membership VALUES (?,?,?,?)",
        key + [.text(card.uuidString), .text(set.uuidString)])
    }
  }

  func lecture(moduleID: UUID, id: UUID) throws -> Lecture {
    let key = [Value.text(moduleID.uuidString), .text(id.uuidString)]
    guard
      let row = try rows(
        """
        SELECT schema_version,name,filename,page_count,created,archived,progress,completed,layout,
               parts_count,skips_count,chat_count,thread_count,updated_at,card_count,job_count,payload,payload_version
        FROM lecture_details JOIN lecture_headers USING(module_id,lecture_id)
        JOIN lecture_preferences USING(module_id,lecture_id) WHERE module_id=? AND lecture_id=?
        """, key,
        map: { r in
          guard r.int(0) == Lecture.currentSchemaVersion else {
            throw LibraryError.unsupportedSchema(r.int(0))
          }
          guard let created = r.date(4), let updated = r.date(13) else { throw Self.inconsistent }
          var l = Lecture(
            id: id, moduleID: moduleID, name: try r.text(1), sourceFilename: try r.text(2),
            pageCount: r.int(3), createdAt: created, updatedAt: updated, slides: [],
            viewPreferences: try r.decode(ViewPreferences.self, column: 16, version: 17))
          l.archivedAt = r.date(5)
          if !r.isNull(6) {
            guard let status = LectureProgressStatus(rawValue: try r.text(6)) else {
              throw Self.inconsistent
            }
            l.progressOverride = status
          }
          l.cardMakingCompletedAt = r.date(7)
          l.pdfLayoutRevision = try r.isNull(8) ? nil : r.id(8)
          return (
            l, r.isNull(9) ? nil : r.int(9), r.int(10), r.int(11), r.int(12), r.int(14), r.int(15)
          )
        }
      ).first
    else { throw LibraryError.unavailable("Missing lecture or header.") }
    var l = row.0
    l.slides = try rows(
      "SELECT page_index,selected,note FROM slides WHERE module_id=? AND lecture_id=? ORDER BY page_index",
      key
    ) {
      SlideState(pageIndex: $0.int(0), isSelected: $0.int(1) == 1, note: try $0.text(2))
    }
    var index = 0
    l.skippedSlides = try rows(
      "SELECT ordinal,slide,reason FROM skipped_slides WHERE module_id=? AND lecture_id=? ORDER BY ordinal",
      key
    ) {
      guard $0.int(0) == index else { throw Self.inconsistent }
      index += 1
      return SkippedSlide(slide: $0.int(1), reason: try $0.text(2))
    }
    guard l.slides.count == l.pageCount,
      l.slides.enumerated().allSatisfy({ $0.offset == $0.element.pageIndex }),
      l.skippedSlides.count == row.2
    else { throw Self.inconsistent }
    let parts: [LecturePDFPart] = try entities(.pdf_parts, key, count: row.1 ?? 0)
    l.pdfParts = row.1 == nil ? nil : parts
    l.cards = try entities(.cards, key, count: row.5)
    l.jobs = try entities(.jobs, key, count: row.6)
    try readConversations(&l, key, chats: row.3, threads: row.4)
    let sets = try rows(
      "SELECT generation,ordinal FROM card_sets WHERE module_id=? AND lecture_id=? ORDER BY ordinal",
      key
    ) {
      (try $0.id(0), $0.int(1))
    }
    let membership = try rows(
      "SELECT card_id,generation FROM card_membership WHERE module_id=? AND lecture_id=?", key
    ) {
      (try $0.id(0), try $0.id(1))
    }
    let expected = l.cardGenerationIDs
    guard sets.map(\.0) == l.orderedCardGenerationIDs(expected),
      sets.map(\.1) == Array(sets.indices),
      membership.count == expected.count, membership.allSatisfy({ expected[$0.0] == $0.1 })
    else { throw Self.inconsistent }
    lastLecture = l
    return l
  }
}
