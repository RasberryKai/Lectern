import Darwin
import Foundation

/// Only aggregate facts leave the snapshot. No card text, file locations, or preferences.
public struct LibraryStudyOverview: Encodable, Sendable {
    public struct Counts: Encodable, Sendable {
        public fileprivate(set) var activeFlashcards = 0
        public fileprivate(set) var activeSolveCards = 0
        public fileprivate(set) var eligible = 0
        public fileprivate(set) var dueNow = 0
        public fileprivate(set) var overdueFromPriorDays = 0
        public fileprivate(set) var newAvailable = 0
        public fileprivate(set) var unseenBacklog = 0
        public fileprivate(set) var unfinishedPrepSlots = 0
        public fileprivate(set) var notImportedSlots = 0
        public fileprivate(set) var cardsAwaitingReview = 0

        fileprivate mutating func add(_ other: Counts) {
            activeFlashcards += other.activeFlashcards
            activeSolveCards += other.activeSolveCards
            eligible += other.eligible
            dueNow += other.dueNow
            overdueFromPriorDays += other.overdueFromPriorDays
            newAvailable += other.newAvailable
            unseenBacklog += other.unseenBacklog
            unfinishedPrepSlots += other.unfinishedPrepSlots
            notImportedSlots += other.notImportedSlots
            cardsAwaitingReview += other.cardsAwaitingReview
        }
    }

    public struct Entry: Encodable, Sendable {
        public let moduleID: UUID
        public let name: String
        public let examDate: String?
        public let counts: Counts
    }

    public let scope: String
    public let asOf: String
    public let timeZone: String
    public let studyDay: String
    public let totals: Counts
    public let modules: [Entry]
    public let definitions = """
        Active flashcards are non-rejected, non-superseded flip cards in active lectures across all sets. Solve cards are counted separately.
        Eligible cards include both types allowed by the scoped Practice configuration, using approved cards in selected sets with available solve cases where needed.
        Due now includes prior-day overdue cards and is measured at as_of. Unseen backlog includes new available after daily limits, before session stops.
        Limits use only introductions in scope, so other modules may reduce actual availability. With shuffled new cards, the per-module allocation is illustrative.
        Unfinished prep uses effective preparation status. Not imported counts every empty slot regardless of its manual status. Exam dates are local calendar dates.
        """

    public func dictionary() throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard let value = try JSONSerialization.jsonObject(with: encoder.encode(self)) as? [String: Any] else {
            throw LibraryError.invalid("Could not encode the study overview.")
        }
        return value
    }
}

extension LibraryMCPReader {
    public func studyOverview(moduleID: UUID? = nil, now: Date = Date(),
                              timeZone: TimeZone = .current) throws -> LibraryStudyOverview {
        try withStorageSnapshot(moduleID: moduleID) { settings, modules, lectures, storage, _ in
            guard settings.enabled else { throw LibraryError.unavailable("Enable MCP Connections in Lectern Settings.") }
            guard moduleID == nil || !modules.isEmpty else {
                throw LibraryError.unavailable("This module is unavailable or has not been shared.")
            }
            let day = StudyCatalog.studyDay(at: now, timeZone: timeZone)
            let dashboard = DashboardBuilder.build(modules: modules, lectures: lectures, now: now, timeZone: timeZone)
            let catalog: StudyCatalog
            do {
                catalog = try storage.catalog(root: root, modules: modules, lectures: lectures, day: day)
            } catch {
                throw LibraryError.unavailable("Cannot read study history or configuration. Check the library in Lectern.")
            }
            let scope = moduleID.map(StudyScope.module) ?? .all
            let options = catalog.configuration(moduleID: moduleID).session
            let plan = catalog.plan(scope: scope, options: options, now: now)
            let queued = Dictionary(grouping: plan.cards, by: \.moduleID)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let start = calendar.startOfDay(for: now)
            var totals = LibraryStudyOverview.Counts()
            var entries: [LibraryStudyOverview.Entry] = []
            for (progress, deck) in zip(dashboard.modules, catalog.decks) {
                var counts = LibraryStudyOverview.Counts()
                for lecture in deck.lectures {
                    for card in lecture.cards where !card.isSuperseded && card.verdict != .bad {
                        if card.solve == nil { counts.activeFlashcards += 1 }
                        else { counts.activeSolveCards += 1 }
                    }
                }
                // Use the same filter as the combined session. Only the combined queue allocates the global limit.
                let local = StudyCatalog(decks: [deck], preferences: catalog.preferences)
                    .plan(options: options, limitNewInSession: 0, now: now)
                counts.eligible = local.approvedCount - local.deferredSolveCount
                counts.unseenBacklog = local.totalUnseen
                counts.dueNow = local.dueCount
                for card in queued[deck.id, default: []] {
                    if let memory = card.memory {
                        if memory.due < start { counts.overdueFromPriorDays += 1 }
                    } else { counts.newAvailable += 1 }
                }
                counts.unfinishedPrepSlots = progress.slots.count - progress.cardMakingDoneCount
                counts.notImportedSlots = progress.slots.count { $0.lectureID == nil }
                counts.cardsAwaitingReview = progress.totals.reviewCardCount
                totals.add(counts)
                let exam = deck.module.examDate.map { String(format: "%04d-%02d-%02d", $0.year, $0.month, $0.day) }
                entries.append(.init(moduleID: deck.id, name: deck.module.name, examDate: exam, counts: counts))
            }
            return LibraryStudyOverview(scope: moduleID == nil ? "all_active_shared_modules" : "one_active_shared_module",
                                        asOf: now.ISO8601Format(.init(includingFractionalSeconds: true)),
                                        timeZone: timeZone.identifier, studyDay: day, totals: totals, modules: entries)
        }
    }
}

private extension LibraryMCPReader.SnapshotStorage {
    func catalog(root: URL, modules: [Module], lectures: [Lecture], day: String) throws -> StudyCatalog {
        guard !modules.isEmpty else { return StudyCatalog() }
        let preferences: StudyPreferences
        switch self {
        case .sqlite(let database): preferences = try database.preferences()
        case .files: preferences = try read(root, "study-preferences.json") ?? StudyPreferences()
        }
        try preferences.validated()
        let grouped = Dictionary(grouping: lectures.filter { !$0.isArchived }, by: \.moduleID)
        let decks = try modules.map { module in
            let overrides: StudyOverrides
            let state: StudyJournalState
            switch self {
            case .sqlite(let database):
                overrides = try database.overrides(moduleID: module.id)
                state = try StudyJournal(database: database, moduleID: module.id).state
            case .files(let directories):
                guard let directory = directories[module.id] else { throw LibraryError.invalid("Missing module.") }
                overrides = try read(directory, "study-overrides.json") ?? StudyOverrides()
                // The normal file journal initializer refreshes the projection on disk.
                let data = try regularData(directory.appendingPathComponent(StudyJournal.journalName)) ?? Data()
                state = try StudyJournal.replay(StudyJournal.committedPrefix(of: data))
            }
            try overrides.applying(to: preferences.defaults).validated()
            let byID = Dictionary(uniqueKeysWithValues: grouped[module.id, default: []].map { ($0.id, $0) })
            let ordered = module.lectureIDs.compactMap { byID[$0] }
            return StudyDeck(module: module, lectures: ordered, memory: LibraryStore.studyMemory(in: ordered, journal: state),
                             overrides: overrides, introducedToday: state.introductions[day, default: 0],
                             seenSolveCases: state.seenSolveCases ?? [:])
        }
        return StudyCatalog(decks: decks, preferences: preferences, introducedToday: decks.reduce(0) { $0 + $1.introducedToday })
    }

    func read<T: Decodable>(_ directory: URL, _ name: String) throws -> T? {
        let url = directory.appendingPathComponent(name)
        if let data = try regularData(url) { return try JSONDecoder().decode(T.self, from: data) }
        guard try regularData(url.appendingPathExtension("bak")) == nil else {
            throw LibraryError.unavailable("Study settings need recovery.")
        }
        return nil
    }

    func regularData(_ url: URL) throws -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if descriptor < 0 && errno == ENOENT { return nil }
        guard descriptor >= 0 else { throw LibraryError.invalid("Unreadable study file.") }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw LibraryError.invalid("Invalid study file.")
        }
        return try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).readToEnd() ?? Data()
    }
}
