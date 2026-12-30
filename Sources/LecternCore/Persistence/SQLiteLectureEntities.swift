import Foundation

extension LibrarySQLite {
    enum Entity: String {
        case cards, jobs, pdf_parts, messages, learning_points

        var scope: String {
            "module_id=? AND lecture_id=?" + (self == .messages || self == .learning_points ? " AND kind=? AND owner=?" : "")
        }

        var schema: String {
            """
            CREATE TABLE \(rawValue) (
                module_id TEXT NOT NULL, lecture_id TEXT NOT NULL, id TEXT NOT NULL,
                ordinal INTEGER NOT NULL CHECK(ordinal >= 0),
                payload_version INTEGER NOT NULL, payload BLOB NOT NULL,
                PRIMARY KEY(module_id, lecture_id, id),
                UNIQUE(module_id, lecture_id, ordinal),
                FOREIGN KEY(module_id, lecture_id) REFERENCES lectures(module_id, id) ON DELETE CASCADE
            ) STRICT;
            """
        }
    }

    static let entitySchema = """
        CREATE TABLE lecture_headers (
            module_id TEXT NOT NULL, lecture_id TEXT NOT NULL,
            updated_at REAL NOT NULL, card_count INTEGER NOT NULL, job_count INTEGER NOT NULL,
            PRIMARY KEY(module_id, lecture_id),
            FOREIGN KEY(module_id, lecture_id) REFERENCES lectures(module_id, id) ON DELETE CASCADE
        ) STRICT;
        """ + [Entity.cards, .jobs].map(\.schema).joined(separator: "\n") + """
        -- Study event identity includes module and card but no lecture.
        CREATE UNIQUE INDEX study_card_owner ON cards(module_id, id);
        """

    // Keep the domain and portable DTO intact. The residual uses empty collections and
    // a fixed date placeholder. Only the header owns updatedAt.
    private func residual(_ lecture: Lecture) -> Lecture {
        var value = lecture
        value.cards = []
        value.jobs = []
        value.updatedAt = .distantPast
        return value
    }

    func saveLecture(_ lecture: Lecture) throws {
        let old: Lecture?
        if lastLecture?.moduleID == lecture.moduleID, lastLecture?.id == lecture.id {
            old = lastLecture
        } else if try hasLecture(moduleID: lecture.moduleID, id: lecture.id) {
            old = try self.lecture(moduleID: lecture.moduleID, id: lecture.id)
        } else {
            old = nil
        }
        try writeLecture(lecture, replacing: old)
    }

    private func writeLecture(_ lecture: Lecture, replacing old: Lecture?) throws {
        guard lecture.schemaVersion == Lecture.currentSchemaVersion else {
            throw LibraryError.unsupportedSchema(lecture.schemaVersion)
        }
        let key = [Value.text(lecture.moduleID.uuidString), .text(lecture.id.uuidString)]
        if old == nil {
            try execute("INSERT INTO lectures(module_id,id) VALUES (?,?)",key)
        }
        try execute("""
            INSERT INTO lecture_headers VALUES (?,?,?,?,?)
            ON CONFLICT(module_id,lecture_id) DO UPDATE SET updated_at=excluded.updated_at,
                card_count=excluded.card_count,job_count=excluded.job_count
            """, key + [.real(lecture.updatedAt.timeIntervalSinceReferenceDate),
                        .integer(lecture.cards.count), .integer(lecture.jobs.count)])
        try sync(.cards, key, old?.cards ?? [], lecture.cards)
        try sync(.jobs, key, old?.jobs ?? [], lecture.jobs)
        try writeContent(lecture,old,key)
        lastLecture = lecture
    }

    func sync<T: Identifiable & Encodable & Equatable>(_ table: Entity, _ key: [Value],
        _ old: [T], _ new: [T]) throws where T.ID == UUID {
        guard Set(new.map(\.id)).count == new.count else {
            throw LibraryError.invalid("Duplicate identity in \(table.rawValue).")
        }
        let identity = key.count == 2 ? "module_id,lecture_id,id" : "module_id,lecture_id,kind,owner,id"
        let placeholders = Array(repeating: "?", count: key.count).joined(separator: ",")
        // Vacate changed positions first so swaps never violate ordinal uniqueness.
        for (i, item) in old.enumerated() where i >= new.count || new[i].id != item.id {
            try execute("DELETE FROM \(table.rawValue) WHERE \(table.scope) AND id=?",
                        key + [.text(item.id.uuidString)])
        }
        for (i, item) in new.enumerated() where i >= old.count || old[i] != item {
            try execute("""
                INSERT INTO \(table.rawValue) VALUES (\(placeholders),?,?,1,?)
                ON CONFLICT(\(identity)) DO UPDATE SET payload=excluded.payload
                """, key + [.text(item.id.uuidString), .integer(i), .blob(try JSONEncoder().encode(item))])
        }
    }

    func entities<T: Identifiable & Decodable>(_ table: Entity, _ key: [Value], count: Int) throws -> [T]
        where T.ID == UUID {
        var ordinal = 0
        let result = try rows("""
            SELECT id,ordinal,payload,payload_version FROM \(table.rawValue)
            WHERE \(table.scope) ORDER BY ordinal
            """, key) { row in
            let item = try row.decode(T.self, column: 2, version: 3)
            guard try row.id(0) == item.id, row.int(1) == ordinal else {
                throw LibraryError.invalid("Inconsistent \(table.rawValue) identity or order.")
            }
            ordinal += 1
            return item
        }
        guard result.count == count else { throw LibraryError.invalid("Missing or extra \(table.rawValue).") }
        return result
    }

    private func v2Lecture(moduleID: UUID, id: UUID) throws -> Lecture {
        let key = [Value.text(moduleID.uuidString), .text(id.uuidString)]
        guard let (body, date, cards, jobs) = try rows("""
            SELECT l.payload,l.payload_version,h.updated_at,h.card_count,h.job_count
            FROM lectures l JOIN lecture_headers h ON h.module_id=l.module_id AND h.lecture_id=l.id
            WHERE l.module_id=? AND l.id=?
            """, key, map: { row in
            guard row.int(1) == 2 else { throw LibraryError.unsupportedSchema(row.int(1)) }
            let bytes = try row.data(0)
            let lecture = try LegacyCardSelection.decodeBody(bytes)
            try Self.checkFields(JSONSerialization.jsonObject(with: bytes),
                                 against: JSONSerialization.jsonObject(with: JSONEncoder().encode(lecture)))
            return (lecture, row.date(2), row.int(3), row.int(4))
        }).first, let date else { throw LibraryError.unavailable("Missing lecture or header.") }
        guard body.moduleID == moduleID, body.id == id, body == residual(body) else {
            throw LibraryError.invalid("Inconsistent lecture identity or residual.")
        }
        guard body.schemaVersion == Lecture.currentSchemaVersion else {
            throw LibraryError.unsupportedSchema(body.schemaVersion)
        }
        var result = body
        result.updatedAt = date
        result.cards = try entities(.cards, key, count: cards)
        result.jobs = try entities(.jobs, key, count: jobs)
        lastLecture = result
        return result
    }

    // Codable silently ignores unknown fields. Refuse an upgrade that would drop data.
    private static func checkFields(_ original: Any, against encoded: Any) throws {
        if let source = original as? [String: Any], let output = encoded as? [String: Any] {
            for (key, value) in source where !(value is NSNull) {
                if ["keepsApprovedCardsInSets", "reviewCardScope", "inheritedGenerationJobID"].contains(key) { continue }
                guard let next = output[key] else {
                    throw LibraryError.invalid("Unrecognized field in the original lecture: \(key).")
                }
                if key == "fullLectures", let oldPairs = value as? [Any], let newPairs = next as? [Any] {
                    // Codable writes UUID-keyed dictionaries as alternating keys and values.
                    // Dictionary iteration order can change when re-encoding a frozen selection.
                    try checkFields(selectionMap(oldPairs), against: selectionMap(newPairs))
                } else {
                    try checkFields(value, against: next)
                }
            }
        } else if let source = original as? [Any], let output = encoded as? [Any] {
            for (left, right) in zip(source, output) { try checkFields(left, against: right) }
        }
    }

    private static func selectionMap(_ pairs: [Any]) throws -> [String: Any] {
        var result: [String: Any] = [:]
        for i in stride(from: 0, to: pairs.count, by: 2) {
            guard i + 1 < pairs.count, let key = pairs[i] as? String, let id = UUID(uuidString: key),
                  result.updateValue(pairs[i + 1], forKey: id.uuidString) == nil else {
                throw LibraryError.invalid("Invalid or duplicate lecture selection.")
            }
        }
        return result
    }

    /// Caller holds the library lock or owns an unpublished candidate.
    static func upgradeStagedDatabase(in root: URL, afterLecture: () throws -> Void = {}) throws {
        let db = try LibrarySQLite(url: LibraryLayout.database(in: root), access: .upgrade)
        try db.validateIntegrity()
        let version = try db.rows("PRAGMA user_version", map: { $0.int(0) }).first
        guard version != schemaVersion else { return }
        try db.transaction {
            try db.execute(workspaceSchema)
            for id in try db.moduleIDs() {
                let module = try db.module(id)
                try db.saveLook(module.look, id: id)
                if version == 4 {
                    for lectureID in try db.lectureIDs(moduleID: id) {
                        _ = try db.lecture(moduleID: id, id: lectureID)
                        try afterLecture()
                    }
                }
            }
            if version != 4 && version != 5 {
                if version == 1 { try db.execute(entitySchema) }
                if version != 3 { try db.execute(contentSchema) }
                for module in try db.moduleIDs() {
                    for id in try db.lectureIDs(moduleID: module) {
                        let key = [Value.text(module.uuidString), .text(id.uuidString)]
                        let original: Lecture
                        let legacy: LegacyCardSelection
                        if version == 1 {
                            guard let (value, bytes) = try db.rows("SELECT payload,payload_version FROM lectures WHERE module_id=? AND id=?",
                                key, map: { try (LegacyCardSelection.decodeBody($0.data(0), version: $0.int(1)), $0.data(0)) }).first,
                                value.id == id, value.moduleID == module else { throw Self.inconsistent }
                            original = value
                            legacy = try JSONDecoder().decode(LegacyCardSelection.self, from: bytes)
                            try checkFields(JSONSerialization.jsonObject(with: bytes),
                                            against: JSONSerialization.jsonObject(with: JSONEncoder().encode(value)))
                            try db.execute("INSERT INTO lecture_headers VALUES (?,?,?,?,?)",
                                key + [.real(value.updatedAt.timeIntervalSinceReferenceDate),.integer(value.cards.count),.integer(value.jobs.count)])
                            try db.sync(.cards,key,[],value.cards)
                            try db.sync(.jobs,key,[],value.jobs)
                        } else {
                            let isV3 = version == 3
                            original = try isV3 ? db.lecture(moduleID: module, id: id) : db.v2Lecture(moduleID: module, id: id)
                            legacy = try db.legacySelection(key: key, normalized: isV3)
                        }
                        var migrated = original
                        try legacy.apply(to: &migrated, expected: version == 3 ? db.legacyMembership(key) : nil)
                        if version == 3 {
                            try db.writeLecture(migrated, replacing: original)
                            // Preferences and inherited assignments can differ only in removed fields.
                            try db.execute("UPDATE lecture_preferences SET payload=? WHERE module_id=? AND lecture_id=?",
                                [.blob(try JSONEncoder().encode(migrated.viewPreferences))] + key)
                        } else {
                            try db.sync(.cards, key, original.cards, migrated.cards)
                            try db.execute("UPDATE lecture_headers SET card_count=? WHERE module_id=? AND lecture_id=?",
                                [.integer(migrated.cards.count)] + key)
                            try db.writeContent(migrated,nil,key)
                        }
                        let inherited = legacy.inherited
                        for card in migrated.cards where inherited[card.id] != nil {
                            try db.execute("UPDATE cards SET payload=? WHERE module_id=? AND lecture_id=? AND id=?",
                                [.blob(try JSONEncoder().encode(card))] + key + [.text(card.id.uuidString)])
                        }
                        guard try db.lecture(moduleID:module,id:id) == migrated else { throw Self.inconsistent }
                        try afterLecture()
                    }
                }
                if version == 3 {
                    try db.execute("DROP TABLE card_membership; DROP TABLE card_sets")
                } else {
                    try db.execute("ALTER TABLE lectures DROP COLUMN payload; ALTER TABLE lectures DROP COLUMN payload_version")
                }
            }
            try db.validateIntegrity()
            try db.execute("PRAGMA user_version = \(schemaVersion)")
        }
    }
}
