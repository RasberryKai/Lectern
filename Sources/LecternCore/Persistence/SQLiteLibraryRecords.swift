import Foundation

/// Maps domain values to the library schema. Complex payloads use the default Foundation date
/// encoding, which round-trips the original precision of review events and future SQLite writes.
extension LibrarySQLite {
    func saveModuleSettings(_ module: Module) throws {
        try execute("""
            INSERT INTO modules (id, name, instructions, planned_count, exam_date, archived_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, instructions = excluded.instructions,
                planned_count = excluded.planned_count, exam_date = excluded.exam_date, archived_at = excluded.archived_at
            """, [
            .text(module.id.uuidString), .text(module.name), .text(module.instructions),
            .integer(module.plannedLectureCount),
            try module.examDate.map { .blob(try JSONEncoder().encode($0)) } ?? .null,
            module.archivedAt.map { .real($0.timeIntervalSinceReferenceDate) } ?? .null
        ])
    }

    func saveModuleOrder(_ module: Module) throws {
        let moduleID = Value.text(module.id.uuidString)
        try execute("DELETE FROM lecture_order WHERE module_id = ?", [moduleID])
        for (ordinal, id) in module.lectureIDs.enumerated() {
            try execute("INSERT INTO lecture_order (module_id, lecture_id, ordinal, slot) VALUES (?, ?, ?, ?)",
                        [moduleID, .text(id.uuidString), .integer(ordinal), module.lectureSlots[id].map(Value.integer) ?? .null])
        }
        try execute("DELETE FROM slot_overrides WHERE module_id = ?", [moduleID])
        for (slot, status) in module.slotStatusOverrides.sorted(by: { $0.key < $1.key }) {
            try execute("INSERT INTO slot_overrides (module_id, slot, status) VALUES (?, ?, ?)",
                        [moduleID, .integer(slot), .text(status.rawValue)])
        }
    }

    func saveLecture(_ lecture: Lecture) throws {
        try execute("""
            INSERT INTO lectures (module_id, id, payload_version, payload) VALUES (?, ?, 1, ?)
            ON CONFLICT(module_id, id) DO UPDATE SET payload_version = 1, payload = excluded.payload
            """, [.text(lecture.moduleID.uuidString), .text(lecture.id.uuidString), .blob(try JSONEncoder().encode(lecture))])
    }

    func moduleIDs() throws -> [UUID] {
        try rows("SELECT id FROM modules ORDER BY id", map: { try $0.id(0) })
    }

    func module(_ id: UUID) throws -> Module {
        let binding = [Value.text(id.uuidString)]
        guard var module = try rows("""
            SELECT name, instructions, planned_count, exam_date, archived_at FROM modules WHERE id = ?
            """, binding, map: { row in
            let exam = try row.isNull(3) ? nil : JSONDecoder().decode(ExamDate.self, from: row.data(3))
            return Module(id: id, name: try row.text(0), instructions: try row.text(1), plannedLectureCount: row.int(2),
                          examDate: exam, archivedAt: row.date(4))
        }).first else { throw LibraryError.unavailable("The module is missing from this library.") }
        let order = try rows("SELECT lecture_id, slot FROM lecture_order WHERE module_id = ? ORDER BY ordinal", binding) {
            (try $0.id(0), $0.isNull(1) ? nil : $0.int(1))
        }
        for (lectureID, slot) in order {
            module.lectureIDs.append(lectureID)
            module.lectureSlots[lectureID] = slot
        }
        let statuses = try rows("SELECT slot, status FROM slot_overrides WHERE module_id = ?", binding) { row in
            guard let status = LectureProgressStatus(rawValue: try row.text(1)) else {
                throw LibraryError.invalid("An empty lecture slot has an invalid status.")
            }
            return (row.int(0), status)
        }
        module.slotStatusOverrides = Dictionary(uniqueKeysWithValues: statuses)
        return module
    }

    func saveMigratedPDFVersion(moduleID: UUID, lectureID: UUID, legacyIdentity: String, hash: String) throws {
        try execute("INSERT INTO migrated_pdf_versions (module_id, lecture_id, legacy_identity, asset_hash) VALUES (?, ?, ?, ?)",
                    [.text(moduleID.uuidString), .text(lectureID.uuidString), .text(legacyIdentity), .text(hash)])
    }

    func migratedPDFHash(moduleID: UUID, lectureID: UUID, legacyIdentity: String) throws -> String? {
        try rows("""
            SELECT asset_hash FROM migrated_pdf_versions WHERE module_id = ? AND lecture_id = ? AND legacy_identity = ?
            """, [.text(moduleID.uuidString), .text(lectureID.uuidString), .text(legacyIdentity)], map: { try $0.text(0) }).first
    }

    func hasLecture(moduleID: UUID, id: UUID) throws -> Bool {
        try !rows("SELECT 1 FROM lectures WHERE module_id = ? AND id = ?",
                  [.text(moduleID.uuidString), .text(id.uuidString)], map: { _ in true }).isEmpty
    }

    func lectureIDs(moduleID: UUID) throws -> [UUID] {
        try rows("SELECT id FROM lectures WHERE module_id = ? ORDER BY id", [.text(moduleID.uuidString)],
                 map: { try $0.id(0) })
    }

    func appliedPDFEdit(moduleID: UUID, lectureID: UUID) throws -> UUID? {
        try rows("SELECT applied_pdf_edit FROM lectures WHERE module_id = ? AND id = ?",
                 [.text(moduleID.uuidString), .text(lectureID.uuidString)]) { row in
            try row.isNull(0) ? nil : row.id(0)
        }.first ?? nil
    }

    func markPDFEdit(_ editID: UUID, moduleID: UUID, lectureID: UUID) throws {
        try execute("UPDATE lectures SET applied_pdf_edit = ? WHERE module_id = ? AND id = ?",
                    [.text(editID.uuidString), .text(moduleID.uuidString), .text(lectureID.uuidString)])
    }

    func lecture(moduleID: UUID, id: UUID) throws -> Lecture {
        guard let lecture = try rows("SELECT payload, payload_version FROM lectures WHERE module_id = ? AND id = ?",
                                     [.text(moduleID.uuidString), .text(id.uuidString)], map: {
            try $0.decode(Lecture.self, column: 0, version: 1)
        }).first else { throw LibraryError.unavailable("The lecture is missing from this library.") }
        guard lecture.id == id, lecture.moduleID == moduleID else {
            throw LibraryError.invalid("Lecture payload identity does not match its stored identity.")
        }
        guard lecture.schemaVersion == Lecture.currentSchemaVersion else {
            throw LibraryError.unsupportedSchema(lecture.schemaVersion)
        }
        return lecture
    }

    func savePreferences(_ preferences: StudyPreferences) throws {
        try execute("""
            INSERT INTO study_preferences (singleton, payload_version, payload) VALUES (1, 1, ?)
            ON CONFLICT(singleton) DO UPDATE SET payload_version = 1, payload = excluded.payload
            """, [.blob(try JSONEncoder().encode(preferences))])
    }

    func preferences() throws -> StudyPreferences {
        try rows("SELECT payload, payload_version FROM study_preferences WHERE singleton = 1", map: {
            try $0.decode(StudyPreferences.self, column: 0, version: 1)
        }).first ?? StudyPreferences()
    }

    func saveOverrides(_ overrides: StudyOverrides, moduleID: UUID) throws {
        try execute("""
            INSERT INTO study_overrides (module_id, payload_version, payload) VALUES (?, 1, ?)
            ON CONFLICT(module_id) DO UPDATE SET payload_version = 1, payload = excluded.payload
            """, [.text(moduleID.uuidString), .blob(try JSONEncoder().encode(overrides))])
    }

    func overridesRecord(moduleID: UUID) throws -> StudyOverrides? {
        try rows("SELECT payload, payload_version FROM study_overrides WHERE module_id = ?", [.text(moduleID.uuidString)]) {
            try $0.decode(StudyOverrides.self, column: 0, version: 1)
        }.first
    }

    func overrides(moduleID: UUID) throws -> StudyOverrides {
        try overridesRecord(moduleID: moduleID) ?? StudyOverrides()
    }

    func populateReviewHistory(_ committed: Data, moduleID: UUID) throws {
        var state = StudyJournalState()
        let records = try StudyJournal.records(in: committed)
        for (offset, record) in records.enumerated() {
            try state.apply(record.event)
            try insertReviewEvent(record.payload, eventID: record.event.id, sequence: offset + 1, moduleID: moduleID)
        }
        try saveProjection(state, eventCount: records.count, moduleID: moduleID)
    }

    func insertReviewEvent(_ payload: Data, eventID: UUID, sequence: Int, moduleID: UUID) throws {
        try execute("INSERT INTO review_events (module_id, sequence, event_id, payload_version, payload) VALUES (?, ?, ?, 1, ?)",
                    [.text(moduleID.uuidString), .integer(sequence), .text(eventID.uuidString), .blob(payload)])
    }

    func committedReviewHistory(moduleID: UUID) throws -> Data {
        let rows = try rows("""
            SELECT sequence, event_id, payload, payload_version FROM review_events WHERE module_id = ? ORDER BY sequence
            """, [.text(moduleID.uuidString)]) { row in
            let event = try row.decode(StudyJournalEvent.self, column: 2, version: 3)
            guard event.id == (try row.id(1)) else { throw LibraryError.invalid("A review event has inconsistent identity.") }
            return (row.int(0), try row.data(2))
        }
        var result = Data()
        for (index, row) in rows.enumerated() {
            guard row.0 == index + 1 else { throw LibraryError.invalid("The review history has a gap in its event order.") }
            result.append(row.1)
            result.append(0x0a)
        }
        return result
    }

    func reviewEventCount(moduleID: UUID) throws -> Int {
        try rows("SELECT count(*) FROM review_events WHERE module_id = ?", [.text(moduleID.uuidString)], map: { $0.int(0) }).first ?? 0
    }

    func saveProjection(_ state: StudyJournalState, eventCount: Int, moduleID: UUID) throws {
        try execute("""
            INSERT INTO study_projection (module_id, event_count, payload_version, payload) VALUES (?, ?, 1, ?)
            ON CONFLICT(module_id) DO UPDATE SET event_count = excluded.event_count,
                payload_version = 1, payload = excluded.payload
            """, [.text(moduleID.uuidString), .integer(eventCount), .blob(try JSONEncoder().encode(state))])
    }

    func projection(moduleID: UUID) throws -> (count: Int, state: StudyJournalState)? {
        try rows("SELECT event_count, payload, payload_version FROM study_projection WHERE module_id = ?",
                 [.text(moduleID.uuidString)]) { (try ($0.int(0), $0.decode(StudyJournalState.self, column: 1, version: 2))) }.first
    }
}
