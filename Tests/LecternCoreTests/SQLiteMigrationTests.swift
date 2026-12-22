import Foundation
import PDFKit
import Testing
@testable import LecternCore

struct SQLiteMigrationTests {
    private let time = Date(timeIntervalSince1970: 1_767_312_000.125)
    private let utc = TimeZone(secondsFromGMT: 0)!

    @Test(arguments: ["selected", "other", "all", "unset", "missing", "approved"])
    func removingSetsIsAtomicAndPreservesHistory(selection: String) async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Library")
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let module = try await store.createModule(name: "Migration")
        let a = UUID(), b = UUID()
        let old = Card(sourcePages: [1], front: "A", back: "1", verdict: .good, origin: .generated(jobID: a))
        let new = Card(sourcePages: [1], front: "B", back: "2", verdict: .good, origin: .generated(jobID: b))
        let child = Card(sourcePages: [1], front: "Child", back: "3", origin: .splitFrom(cardID: new.id))
        let other = Card(front: "Manual", back: "4", verdict: .good)
        // Its manual parent was deleted, so it belongs to no set.
        let orphan = Card(front: "Orphan", back: "5", origin: .splitFrom(cardID: UUID()))
        let source = folder.appendingPathComponent("Fixture.pdf")
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        try #require(pdf.write(to: source))
        let lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Example", pageCount: 1,
            cards: [old, new, child, other, orphan]), sourceURL: source)
        let retained = selection == "other" ? other : new
        let entries = try await store.studyCatalog(now: time, timeZone: utc).decks.flatMap(\.approvedCards)
        let entry = try #require(entries.first { $0.id == retained.id })
        let grade = try await store.gradeStudyCard(entry, rating: .good, eventID: UUID(), now: time,
            answeringTime: 2, permitEarly: false, extraNewPerModule: 0, timeZone: utc)
        // Study history of a card in another set must not get in the way.
        let removable = try #require(entries.first { $0.id == old.id })
        _ = try await store.gradeStudyCard(removable, rating: .good, eventID: UUID(), now: time,
            answeringTime: 2, permitEarly: false, extraNewPerModule: 0, timeZone: utc)
        let file = LibraryLayout.database(in: root)
        do {
            let db = try LibrarySQLite(url: file, access: .readWrite)
            try db.execute("""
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
                PRAGMA user_version=3
                """)
            let key: [LibrarySQLite.Value] = [.text(module.id.uuidString), .text(lecture.id.uuidString)]
            for (i, id) in [a, b].enumerated() {
                try db.execute("INSERT INTO card_sets VALUES (?,?,?,?)", key + [.text(id.uuidString), .integer(i)])
            }
            for (card, id) in [(old,a), (new,b), (child,b)] {
                try db.execute("INSERT INTO card_membership VALUES (?,?,?,?)", key + [.text(card.id.uuidString), .text(id.uuidString)])
            }
            let choice: LegacyCardSelection.Choice? = switch selection {
            case "selected": .generation(b)
            case "missing": .generation(UUID())
            case "approved": .approved
            case "other": .other
            case "unset": nil
            default: .all
            }
            if let choice {
                var prefs = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(lecture.viewPreferences)) as? [String: Any])
                prefs["reviewCardScope"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(choice))
                try db.execute("UPDATE lecture_preferences SET payload=?", [.blob(try JSONSerialization.data(withJSONObject: prefs))])
            }
        }
        let original = try Data(contentsOf: file)
        #expect(throws: CancellationError.self) {
            try LibrarySQLite.upgradeStagedDatabase(in: root) { throw CancellationError() }
        }
        #expect(try Data(contentsOf: file) == original)
        let expected = selection == "selected" ? [new, child] : selection == "other" ? [other, orphan] : lecture.cards
        // Without a backup there is no upgrade.
        let backups = LibraryUpgradeBackup.directory(for: root)
        try Data().write(to: backups)
        await #expect(throws: LibraryError.self) { try await store.loadLecture(moduleID: module.id, lectureID: lecture.id) }
        #expect(try Data(contentsOf: file) == original)
        try FileManager.default.removeItem(at: backups)
        // A retry after an interrupted upgrade reuses the first backup.
        let backup = try LibraryUpgradeBackup.save(root: root)
        let loaded = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(loaded.cards == expected)
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path) == [backup.lastPathComponent])
        #expect(try Data(contentsOf: backup) == original)
        try LibrarySQLite.upgradeStagedDatabase(in: root)
        let reopened = LibraryStore(rootURL: root)
        #expect(try await reopened.loadLecture(moduleID: module.id, lectureID: lecture.id) == loaded)
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path).count == 1)
        let current = try await reopened.studyCatalog(now: time, timeZone: utc).decks.flatMap(\.approvedCards)
        #expect(current.first { $0.id == retained.id }?.memory == grade)
        let db = try LibrarySQLite(url: file, access: .readOnly)
        try db.validateIntegrity()
        #expect(try db.rows("SELECT COUNT(*) FROM cards", map: { $0.int(0) }) == [expected.count])
        #expect(try db.rows("SELECT COUNT(*) FROM sqlite_master WHERE name IN ('card_sets','card_membership')", map: { $0.int(0) }) == [0])
    }

    @Test func freshLibraryAndScopedContentChanges() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Library")
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        try await store.initializeEmptyLibrary()
        #expect(try await store.modules().isEmpty)
        #expect(try !LibraryMCPSettings.load(root: root).enabled)
        let module = try await store.createModule(name: "New library")
        var card = Card(front: "First", back: "Answer")
        card.origin = .generated(jobID: UUID())
        var lecture = Lecture(moduleID: module.id, name: "Sets", cards: [card])
        lecture.currentChat.messages = [ChatMessage(role: .user, text: "Keep")]
        lecture.archivedChats = [LectureChat(title: "Old"), LectureChat(title: "Older")]
        let created = try await store.createLecture(lecture)
        let db = try LibrarySQLite(url: LibraryLayout.database(in: root), access: .readWrite)
        #expect(try db.rows("SELECT COUNT(*) FROM sqlite_master WHERE name IN ('card_sets','card_membership')", map: { $0.int(0) }) == [0])
        try db.transaction {
            var value = try db.lecture(moduleID: module.id, id: created.id)
            try db.execute("CREATE TEMP TRIGGER no_message BEFORE UPDATE ON messages BEGIN SELECT RAISE(ABORT,'message rewritten'); END")
            value.cards[0].feedback = "Review"
            value.archivedChats.reverse()
            try db.saveLecture(value)
            #expect(try db.lecture(moduleID: module.id, id: created.id) == value)
        }
        try db.execute("DELETE FROM messages")
        #expect(throws: LibraryError.self) { try db.lecture(moduleID: module.id, id: created.id) }
    }

    @Test(arguments: [1, 2]) func upgradeRollsBackBeforeRetryAndRetainsPostCutoverGrades(version: Int) async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Library")
        let store = try await emptySQLite(at: root, folder: folder)
        let module = try await store.createModule(name: "Scoped")
        let card = Card(front: "Question", back: "Answer", verdict: .good)
        var job = Job(kind: .chat, pages: [], state: .failed, prompt: "Immutable prompt")
        job.isLectureChat = true
        job.chatCitationCardIDs = [card.id]
        var source = Lecture(moduleID: module.id, name: "Original",
            cards: [card, Card(front: "B", back: "C")], jobs: [job, Job(kind: .chat, pages: [], state: .succeeded)])
        let ids = (0..<12).map { _ in UUID() }
        var selection = ChatSources(lectureIDs: ids)
        for (i, id) in ids.enumerated() {
            selection.fullLectures[id] = .init(cardIDs: i.isMultiple(of: 2) ? [card.id] : nil)
        }
        source.currentChat.sources = selection
        source.currentChat.messages = [ChatMessage(role: .user, text: "A"), ChatMessage(role: .assistant, text: "B")]
        source.archivedChats = [LectureChat(messages: [ChatMessage(role: .user, text: "Earlier")], draft: "Keep")]
        source.learningPoints = [LearningPoint(text: "Point", pages: [])]
        let lecture = try await store.createLecture(source)
        let directory = store.jobDirectory(moduleID: module.id, lectureID: lecture.id, jobID: job.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let snapshot = directory.appendingPathComponent("snapshot.json")
        let frozen = Data("frozen retry bytes".utf8)
        try frozen.write(to: snapshot)
        let file = LibraryLayout.database(in: root)
        do {
            // Recreate each historical envelope independently of the current adapter.
            var body = lecture
            if version == 2 { body.cards = []; body.jobs = []; body.updatedAt = .distantPast }
            let db = try LibrarySQLite(url: file, access: .readWrite)
            try db.execute("""
                DROP TABLE messages; DROP TABLE learning_points;
                DROP TABLE conversations; DROP TABLE lecture_preferences; DROP TABLE slides; DROP TABLE skipped_slides;
                DROP TABLE lecture_details; DROP TABLE pdf_parts; DROP TABLE library_settings; DROP TABLE usage_attempts;
                \(version == 1 ? "DROP TABLE cards; DROP TABLE jobs; DROP TABLE lecture_headers;" : "")
                ALTER TABLE lectures ADD COLUMN payload_version INTEGER;
                ALTER TABLE lectures ADD COLUMN payload BLOB;
                PRAGMA user_version=\(version)
                """)
            try db.execute("UPDATE lectures SET payload_version=?,payload=?", [.integer(version), .blob(try JSONEncoder().encode(body))])
            try JSONEncoder().encode(CardRulesPreset.v2Solve).write(to: root.appendingPathComponent("card-rules-preset.json"))
            try Data("torn".utf8).write(to: directory.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ai-usage.jsonl"))
        }
        let original = try Data(contentsOf: file)
        #expect(throws: LibraryError.self) { try LibrarySQLite(url: file, access: .readWrite) }
        #expect(throws: CancellationError.self) {
            try LibrarySQLite.upgradeStagedDatabase(in: root) { throw CancellationError() }
        }
        #expect(try Data(contentsOf: file) == original)
        let retained = folder.appendingPathComponent("Prior")
        _ = try await LibraryMigrationRehearsal.cutOver(from: root, retainingAt: retained)
        #expect(try Data(contentsOf: retained.appendingPathComponent("Library/library.sqlite")) == original)
        #expect(try Data(contentsOf: snapshot) == frozen)
        let loaded = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(loaded == lecture)
        #expect(try await store.loadCardRules().preset == .v3)
        let current = try LibrarySQLite(url: file, access: .readOnly)
        #expect(try current.preset() == .v2Solve)
        #expect(try current.usage(module: module.id, lecture: lecture.id) == Data("torn".utf8))
        try AIUsageLedger.append(.init(jobID: job.id, backend: job.backend, model: "fixture", kind: .chat), workingDirectory: directory)
        #expect(try await store.usageRecords(moduleID: module.id, lectureID: lecture.id).count == 1)
        #expect(try current.rows("SELECT COUNT(*) FROM messages", map: { $0.int(0) }) == [3])
        #expect(try current.rows("SELECT COUNT(*) FROM learning_points", map: { $0.int(0) }) == [1])
        #expect(loaded.chatCitationCardID(number: 1, jobID: job.id) == card.id)
        let entry = try #require(try await store.studyCatalog(now: time, timeZone: utc).decks.first?.approvedCards.first)
        let grade = try await store.gradeStudyCard(entry, rating: .good, eventID: UUID(), now: time,
            answeringTime: 1, permitEarly: false, extraNewPerModule: 0, timeZone: utc)
        _ = try await LibraryMigrationRehearsal.cutOver(from: root, retainingAt: retained)
        #expect(try await store.studyCatalog(now: time, timeZone: utc).decks.first?.approvedCards.first?.memory == grade)
        let prefs = try PropertyListSerialization.data(fromPropertyList: ["test": "yes"], format: .xml, options: 0)
        let zip = folder.appendingPathComponent("Post.zip")
        try await store.exportLibraryBackup(to: zip, preferences: prefs)
        // Simulate a historical backup by archiving the retained generation, omitting locks.
        let payload = folder.appendingPathComponent("Lectern")
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: false)
        let copy = payload.appendingPathComponent("Library")
        try FileManager.default.copyItem(at: retained.appendingPathComponent("Library"), to: copy)
        for name in [".library.lock", ".session.lock"] { try FileManager.default.removeItem(at: copy.appendingPathComponent(name)) }
        try prefs.write(to: payload.appendingPathComponent("Preferences.plist"))
        let before = folder.appendingPathComponent("Before.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", "--norsrc", payload.path, before.path]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        for (archive, count) in [(before, 0), (zip, 1)] {
            try await store.stageLibraryBackupImport(from: archive)
            try await restorePending(store, prefs: prefs)
            let db = try LibrarySQLite(url: file, access: .readOnly)
            #expect(try db.reviewEventCount(moduleID: module.id) == count)
            #expect(try db.lecture(moduleID: module.id, id: lecture.id) == lecture)
            #expect(try Data(contentsOf: snapshot) == frozen)
        }
    }

    @Test func entityWritesAreScopedOrderedAndGuarded() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Library")
        let store = try await emptySQLite(at: root, folder: folder)
        let a = try await store.createModule(name: "A")
        let b = try await store.createModule(name: "B")
        var value = Lecture(moduleID: a.id, name: "Shared", cards: [Card(front: "A", back: "1"), Card(front: "B", back: "2")],
                            jobs: [Job(kind: .chat, pages: [], state: .failed, prompt: "Keep"), Job(kind: .chat, pages: [], state: .failed)])
        let first = try await store.createLecture(value)
        value.moduleID = b.id
        let second = try await store.createLecture(value)
        let db = try LibrarySQLite(url: LibraryLayout.database(in: root), access: .readWrite)
        try db.transaction {
            var changed = try db.lecture(moduleID: a.id, id: first.id)
            changed.cards[0].feedback = "Only this card"
            try db.execute("CREATE TEMP TRIGGER no_job BEFORE UPDATE ON jobs BEGIN SELECT RAISE(ABORT,'job rewritten'); END")
            try db.execute("CREATE TEMP TRIGGER no_body BEFORE UPDATE ON lectures BEGIN SELECT RAISE(ABORT,'body rewritten'); END")
            try db.saveLecture(changed)
            try db.execute("DROP TRIGGER no_job")
            changed.jobs.reverse()
            changed.cards.reverse()
            try db.saveLecture(changed)
            #expect(try db.lecture(moduleID: a.id, id: first.id) == changed)
            #expect(try db.lecture(moduleID: b.id, id: first.id) == second)
        }
        try db.execute("UPDATE jobs SET payload_version=9")
        #expect(throws: LibraryError.self) { try db.lecture(moduleID: a.id, id: first.id) }
        try db.execute("UPDATE jobs SET payload_version=1; DELETE FROM cards WHERE ordinal=1")
        #expect(throws: LibraryError.self) { try db.lecture(moduleID: b.id, id: first.id) }
        try db.execute("PRAGMA user_version=99")
        #expect(throws: LibraryError.self) { try LibrarySQLite.upgradeStagedDatabase(in: root) }
    }

    @Test func rehearsalRecoversACopyAndPreservesOrderedHistoryAndAssets() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Legacy")
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(Module(name: "Statistics", plannedLectureCount: 6))
        try await store.setEmptySlotStatus(.done, slotID: .init(moduleID: module.id, index: 2))
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        let input = folder.appendingPathComponent("Slide.pdf")
        try #require(pdf.write(to: input))
        let lecture = try await store.importPDF(from: input, moduleID: module.id, slot: 4)
        let card = Card(front: "Question", back: "Answer", verdict: .good)
        let edited = try await store.updateLecture(moduleID: module.id, lectureID: lecture.id) {
            $0.cards = [card]
            $0.slides[0].note = "Handwritten note"
        }
        let archived = try await store.createLecture(Lecture(moduleID: module.id, name: "Archived lecture"))
        try await store.setLectureArchived(moduleID: module.id, lectureID: archived.id, archived: true)
        var preferences = StudyPreferences()
        preferences.overallNewLimit = 12
        try await store.saveStudyPreferences(preferences)
        var overrides = StudyOverrides()
        overrides.newCardLimit = 4
        try await store.saveStudyOverrides(moduleID: module.id, overrides)
        let catalog = try await store.studyCatalog(now: time, timeZone: utc)
        let entry = try #require(catalog.decks.first?.approvedCards.first)
        let gradeID = UUID()
        let memory = try await store.gradeStudyCard(entry, rating: .good, eventID: gradeID, now: time,
                                                    answeringTime: 1.25, permitEarly: false, extraNewPerModule: 0, timeZone: utc)
        #expect(memory.lastReview == time)
        let later = memory.due.addingTimeInterval(0.375)
        let due = try await store.studyCatalog(now: later, timeZone: utc)
        let changed = try #require(due.decks.first?.approvedCards.first)
        let missID = UUID()
        _ = try await store.gradeStudyCard(changed, rating: .again, eventID: missID, now: later,
                                           answeringTime: 0.125, permitEarly: false, extraNewPerModule: 0, timeZone: utc)
        try await store.undoStudyGrade(moduleID: module.id, eventID: missID)
        let finalCatalog = try await store.studyCatalog(now: later, timeZone: utc)
        let expectedModule = try await store.loadModule(moduleID: module.id)
        var expectedLecture = try await store.loadLecture(moduleID: module.id, lectureID: lecture.id)
        #expect(expectedLecture.slides == edited.slides)
        struct PendingExport: Encodable {
            let schemaVersion = 1
            let moduleID: UUID
            let entries: [ExportEntry]
            let at: Date
        }
        let exports = root.appendingPathComponent("Exports")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: false)
        let revisionID = try #require(card.currentRevisionID)
        let export = ExportEntry(lectureID: lecture.id, cardID: card.id, revisionID: revisionID)
        let exportTime = Date(timeIntervalSince1970: time.timeIntervalSince1970.rounded(.down))
        try LibraryStore.encoder().encode(PendingExport(moduleID: module.id, entries: [export], at: exportTime))
            .write(to: exports.appendingPathComponent("pending.json"))
        let editedAt = expectedLecture.updatedAt
        try LectureReducer.reduce(&expectedLecture, action: .markExportEntries([export]), now: exportTime)
        expectedLecture.updatedAt = max(editedAt, exportTime)

        let moduleFolder = store.moduleDirectory(module.id)
        let journal = moduleFolder.appendingPathComponent(StudyJournal.journalName)
        let committed = try Data(contentsOf: journal)
        let tail = Data("{\"uncommitted\"".utf8)
        try (committed + tail).write(to: journal)
        let md = moduleFolder.appendingPathComponent("module.json")
        try Data(contentsOf: md).write(to: md.appendingPathExtension("bak"))
        try Data("damaged primary".utf8).write(to: md)
        let lectureFolder = store.lectureDirectory(module.id, lecture.id)
        let pending = lectureFolder.appendingPathComponent(".pending-pdf-edit")
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: false)
        let source = store.sourceURL(moduleID: module.id, lectureID: lecture.id)
        let pdfBytes = try Data(contentsOf: source)
        try FileManager.default.moveItem(at: source, to: pending.appendingPathComponent("source.pdf"))
        try Data("private fixture setting".utf8).write(to: root.appendingPathComponent(LibraryMCPSettings.filename))
        let originals = try treeContents(root)

        for name in ["Candidate One", "Candidate Two"] {
            let output = folder.appendingPathComponent(name)
            let report = try await LibraryMigrationRehearsal.run(from: root, to: output)
            #expect(report.modules == 1)
            #expect(report.lectures == 2)
            #expect(report.committedReviewEvents == 3)
            #expect(report.recoveredPaths.contains("Exports/pending.json"))
            #expect(report.recoveredPaths.contains("Modules/\(module.id)/module.json"))
            #expect(report.recoveredPaths.contains("Modules/\(module.id)/Lectures/\(lecture.id)/source.pdf"))
            #expect(report.ignoredJournalTailBytes.values.first == tail.count)
            #expect(try treeContents(root) == originals)

            let candidate = output.appendingPathComponent("Library")
            let database = try LibrarySQLite(url: candidate.appendingPathComponent(LibrarySQLite.filename), access: .readOnly)
            #expect(try database.module(module.id) == expectedModule)
            #expect(try database.lecture(moduleID: module.id, id: lecture.id) == expectedLecture)
            #expect(try database.preferences() == preferences)
            #expect(try database.overrides(moduleID: module.id) == overrides)
            let history = try database.committedReviewHistory(moduleID: module.id)
            #expect(history == committed)
            let events = try StudyJournal.records(in: history).map(\.event)
            #expect(events.first?.at == time)
            #expect(events[1].at == later)
            #expect(events.first?.id == gradeID)
            #expect(events[1].id == missID)
            let state = try StudyJournal.replay(history)
            #expect(try database.projection(moduleID: module.id)?.state == state)
            #expect(state.memory(for: card.id, studyScheduleID: nil) == memory)
            #expect(state.introductions.values.reduce(0, +) == finalCatalog.introducedToday)
            #expect(state.undoneGrades.contains(missID))
            let files = try treeContents(candidate)
            #expect(files["Assets/Modules/\(module.id)/Lectures/\(lecture.id)/source.pdf"] == pdfBytes)
            #expect(files.keys.allSatisfy { !["lecture.json", "module.json", "study.json", "reviews.jsonl",
                                             LibraryMCPSettings.filename].contains(URL(fileURLWithPath: $0).lastPathComponent) })
        }
    }

    @Test func rehearsesOfflineZIPWithoutPublishingIntoTheOriginal() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(rootURL: folder.appendingPathComponent("Legacy"))
        let module = try await store.createModule(name: "Archive fixture")
        let zip = folder.appendingPathComponent("Legacy.zip")
        let preferences = try PropertyListSerialization.data(fromPropertyList: ["test": "yes"], format: .xml, options: 0)
        try await store.exportLibraryBackup(to: zip, preferences: preferences)
        let zipped = try Data(contentsOf: zip)
        let output = folder.appendingPathComponent("Candidate")
        let report = try await LibraryMigrationRehearsal.run(from: zip, to: output)
        #expect(report.modules == 1)
        #expect(try Data(contentsOf: zip) == zipped)
        #expect(try Data(contentsOf: output.appendingPathComponent("Preferences.plist")) == preferences)
        let db = try LibrarySQLite(url: output.appendingPathComponent("Library/library.sqlite"), access: .readOnly)
        #expect(try db.module(module.id) == module)
        await #expect(throws: LibraryError.self) {
            try await LibraryMigrationRehearsal.run(from: zip, to: output)
        }
    }

    @Test func explicitCutoverKeepsOriginalAndSerializesSQLiteClients() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Library")
        let first = LibraryStore(rootURL: root)
        let module = try await first.createModule(name: "Statistics")
        let card = Card(front: "Question", back: "Answer", verdict: .good)
        let lecture = try await first.createLecture(Lecture(moduleID: module.id, name: "Lecture", cards: [card]))
        var sharing = LibraryMCPSettings()
        sharing.enabled = true
        sharing.moduleIDs = [module.id]
        try sharing.save(root: root)
        let retained = folder.appendingPathComponent("Previous")
        do {
            let session = try LibrarySessionLock(rootURL: root)
            defer { withExtendedLifetime(session) {} }
            await #expect(throws: LibraryError.self) {
                try await LibraryMigrationRehearsal.cutOver(from: root, retainingAt: retained)
            }
        }
        let legacy = try treeContents(root).filter { ![".session.lock", ".library.lock"].contains($0.key) }
        _ = try await LibraryMigrationRehearsal.cutOver(from: root, retainingAt: retained)
        #expect(try treeContents(retained.appendingPathComponent("Library")).filter {
            ![".session.lock", ".library.lock"].contains($0.key)
        } == legacy)
        let preserved = try LibraryMCPSettings.load(root: root)
        #expect(preserved.enabled && preserved.moduleIDs == [module.id])
        #expect(!preserved.moduleSettingsWrites && !preserved.pdfAccess && !preserved.moduleInstructionsAccess)

        let second = LibraryStore(rootURL: root)
        let before = try await first.libraryRows(now: time, timeZone: utc)
        #expect(before.rowsByModule[module.id]?.map(\.name) == ["Lecture"])
        #expect(try await first.libraryRows(now: time, timeZone: utc) == before)
        async let rename = first.updateModuleSettings(moduleID: module.id, name: "New name", plannedLectureCount: 4, examDate: nil)
        async let edit = second.updateLecture(moduleID: module.id, lectureID: lecture.id) { $0.name = "Edited lecture" }
        _ = try await (rename, edit)
        let after = try await first.libraryRows(now: time, timeZone: utc)
        #expect(after.modules.first?.name == "New name")
        #expect(after.rowsByModule[module.id]?.map(\.name) == ["Edited lecture"])
        #expect(try await first.libraryRows(now: time, timeZone: utc) == after)
        #expect(try await second.libraryRows(now: time, timeZone: utc) == after)
        let current = try await first.studyCatalog(now: time, timeZone: utc)
        let entry = try #require(current.decks.first?.approvedCards.first)
        let eventID = UUID()
        func grade(on client: LibraryStore) async throws -> StudyMemoryState {
            try await client.gradeStudyCard(entry, rating: .good, eventID: eventID, now: time,
                                            answeringTime: 0.125, permitEarly: false, extraNewPerModule: 0, timeZone: utc)
        }
        try await second.setLectureArchived(moduleID: module.id, lectureID: lecture.id, archived: true)
        await #expect(throws: LibraryError.self) { try await grade(on: first) }
        try await second.setLectureArchived(moduleID: module.id, lectureID: lecture.id, archived: false)
        async let gradeOne = grade(on: first)
        async let gradeTwo = grade(on: second)
        let (one, two) = try await (gradeOne, gradeTwo)
        #expect(one == two)
        #expect(try await second.loadModule(moduleID: module.id).name == "New name")
        #expect(try await first.loadLecture(moduleID: module.id, lectureID: lecture.id).name == "Edited lecture")
        let reviewed = try await second.studyCatalog(now: time, timeZone: utc)
        #expect(reviewed.introducedToday == 1)
        let db = try LibrarySQLite(url: LibraryLayout.database(in: root), access: .readWrite)
        #expect(try db.reviewEventCount(moduleID: module.id) == 1)
        try db.execute("DELETE FROM study_projection")
        #expect(try await first.studyCatalog(now: time, timeZone: utc) == reviewed)
        try await second.undoStudyGrade(moduleID: module.id, eventID: eventID)
        #expect(try await first.studyCatalog(now: time, timeZone: utc).introducedToday == 0)
        #expect(try db.reviewEventCount(moduleID: module.id) == 2)

        let mcp = LibraryMCPReader(root: root)
        try sharing.save(root: root)
        #expect(try mcp.withSnapshot { _, modules, lectures, _ in [modules.first?.name, lectures.first?.name] } ==
                ["New name", "Edited lecture"])
        sharing.moduleIDs = []
        try sharing.save(root: root)
        #expect(try mcp.withSnapshot { _, modules, lectures, _ in modules.isEmpty && lectures.isEmpty })
        #expect(try treeContents(root).keys.allSatisfy {
            !["module.json", "lecture.json", "reviews.jsonl", "study.json"].contains(URL(fileURLWithPath: $0).lastPathComponent)
        })
    }

    @Test func SQLitePDFRecoveryAndBothBackupFormatsKeepAssetsAndHistory() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let legacy = LibraryStore(rootURL: folder.appendingPathComponent("Legacy"))
        let module = try await legacy.createModule(name: "Statistics")
        let input = folder.appendingPathComponent("Source.pdf")
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        try #require(pdf.write(to: input))
        let lecture = try await legacy.importPDF(from: input, moduleID: module.id)
        let notes = Data("Fixture attachment".utf8)
        let attachment = try await legacy.importChatAttachment(moduleID: module.id, lectureID: lecture.id,
                                                               data: notes, filename: "Notes.txt", mediaType: "text/plain")
        _ = try await legacy.updateLecture(moduleID: module.id, lectureID: lecture.id) {
            $0.currentChat.draftAttachments = [attachment]
            $0.cards = [Card(sourcePages: [1], front: "Question", back: "Answer", verdict: .good)]
        }
        let originalZIP = folder.appendingPathComponent("Old Backup.zip")
        let prefs = try PropertyListSerialization.data(fromPropertyList: ["test": "yes"], format: .xml, options: 0)
        try await legacy.exportLibraryBackup(to: originalZIP, preferences: prefs)

        let firstRoot = folder.appendingPathComponent("SQLite")
        let first = try await emptySQLite(at: firstRoot, folder: folder)
        try await first.stageLibraryBackupImport(from: originalZIP)
        try await restorePending(first, prefs: prefs)
        let entry = try #require(try await first.studyCatalog(now: time, timeZone: utc).decks.first?.approvedCards.first)
        let reviewed = try await first.gradeStudyCard(entry, rating: .good, eventID: UUID(), now: time,
                                                      answeringTime: 1.25, permitEarly: false, extraNewPerModule: 0, timeZone: utc)
        let appended = try await first.appendPDFs([input], moduleID: module.id, lectureID: lecture.id)
        #expect(appended.pageCount == 2)

        // Simulate interruption after publishing the PDF file but before committing its metadata.
        var edited = appended
        edited.name = "Recovered edit"
        let source = first.sourceURL(moduleID: module.id, lectureID: lecture.id)
        let directory = source.deletingLastPathComponent()
        let pending = directory.appendingPathComponent(".pending-pdf-edit")
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: false)
        struct Edit: Encodable { let id: UUID; let lecture: Lecture }
        let edit = try JSONEncoder().encode(Edit(id: UUID(), lecture: edited))
        try edit.write(to: pending.appendingPathComponent("edit.json"))
        try FileManager.default.copyItem(at: source, to: pending.appendingPathComponent("source.pdf"))
        var settings = LibraryMCPSettings()
        settings.enabled = true
        settings.pdfAccess = true
        settings.moduleIDs = [module.id]
        try settings.save(root: firstRoot)
        let mcp = LibraryMCPReader(root: firstRoot)
        #expect(throws: LibraryError.self) { try mcp.withSnapshot { _, _, _, _ in true } }
        let reopened = LibraryStore(rootURL: firstRoot)
        #expect(try await reopened.loadLecture(moduleID: module.id, lectureID: lecture.id).name == "Recovered edit")
        #expect(try mcp.withSnapshot(moduleID: module.id) { _, _, _, pdfURL in
            try pdfURL(module.id, lecture.id)?.lastPathComponent == "source.pdf"
        })

        let sqliteZIP = folder.appendingPathComponent("New Backup.zip")
        try await reopened.exportLibraryBackup(to: sqliteZIP, preferences: prefs)
        let second = LibraryStore(rootURL: folder.appendingPathComponent("Restored SQLite"))
        try await second.stageLibraryBackupImport(from: sqliteZIP)
        try await restorePending(second, prefs: prefs)
        #expect(try await second.loadLecture(moduleID: module.id, lectureID: lecture.id).name == "Recovered edit")
        #expect(try await second.studyCatalog(now: time, timeZone: utc).decks.first?.approvedCards.first?.memory == reviewed)
        #expect(try await second.loadChatAttachment(moduleID: module.id, lectureID: lecture.id, attachment: attachment) == notes)
        #expect(try Data(contentsOf: second.sourceURL(moduleID: module.id, lectureID: lecture.id)) == Data(contentsOf: source))
        #expect(try LibraryMCPSettings.load(root: second.rootURL).enabled == false)

        let portable = folder.appendingPathComponent("Module.json")
        try await second.exportModuleBackup(moduleID: module.id, to: portable)
        let third = try await emptySQLite(at: folder.appendingPathComponent("Portable SQLite"), folder: folder)
        _ = try await third.restoreModuleBackup(from: portable)
        #expect(try await third.loadLecture(moduleID: module.id, lectureID: lecture.id).name == "Recovered edit")
        #expect(try await third.studyCatalog(now: time, timeZone: utc).decks.first?.approvedCards.first?.memory == reviewed)
        #expect(try await third.loadChatAttachment(moduleID: module.id, lectureID: lecture.id, attachment: attachment) == notes)
    }

    private func emptySQLite(at root: URL, folder: URL) async throws -> LibraryStore {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        _ = try await LibraryMigrationRehearsal.cutOver(from: root, retainingAt: folder.appendingPathComponent("Empty-\(UUID())"))
        return LibraryStore(rootURL: root)
    }

    private func restorePending(_ store: LibraryStore, prefs: Data) async throws {
        let session = try LibrarySessionLock(rootURL: store.rootURL)
        defer { withExtendedLifetime(session) {} }
        let restored = try await store.restorePendingLibraryBackup(previousPreferences: prefs)
        #expect(restored?.preferences == prefs)
        try await store.finishPendingLibraryBackupImport()
    }

    enum InvalidFixture: CaseIterable { case committedEvent, unsupportedSchema, missingPDF }

    @Test(arguments: InvalidFixture.allCases)
    func invalidLegacyDataLeavesNoCandidate(_ problem: InvalidFixture) async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("Legacy")
        let store = LibraryStore(rootURL: root)
        let module = try await store.createModule(name: "Fixture")
        let lecture: Lecture
        if problem == .missingPDF {
            let pdf = PDFDocument()
            pdf.insert(PDFPage(), at: 0)
            let input = folder.appendingPathComponent("Source.pdf")
            try #require(pdf.write(to: input))
            lecture = try await store.importPDF(from: input, moduleID: module.id)
        } else {
            lecture = try await store.createLecture(Lecture(moduleID: module.id, name: "Lecture"))
        }
        switch problem {
        case .committedEvent:
            try Data("invalid-event\n".utf8).write(to: store.moduleDirectory(module.id).appendingPathComponent(StudyJournal.journalName))
        case .unsupportedSchema:
            let path = store.lectureDirectory(module.id, lecture.id).appendingPathComponent("lecture.json")
            var newer = lecture
            newer.schemaVersion = 999
            try Data(contentsOf: path).write(to: path.appendingPathExtension("bak"))
            try LibraryStore.encoder().encode(newer).write(to: path)
        case .missingPDF:
            try FileManager.default.removeItem(at: store.sourceURL(moduleID: module.id, lectureID: lecture.id))
        }
        let before = try treeContents(root)
        let output = folder.appendingPathComponent("Candidate")
        await #expect(throws: (any Error).self) {
            try await LibraryMigrationRehearsal.run(from: root, to: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(try treeContents(root) == before)
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Lectern SQLite \(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func treeContents(_ root: URL) throws -> [String: Data] {
        let files = FileManager.default
        let paths = try files.subpathsOfDirectory(atPath: root.path)
        var result: [String: Data] = [:]
        for path in paths {
            let file = root.appendingPathComponent(path)
            if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                result[path] = try Data(contentsOf: file)
            }
        }
        return result
    }
}
