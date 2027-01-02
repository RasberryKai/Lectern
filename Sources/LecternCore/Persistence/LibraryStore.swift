import Foundation
import PDFKit
import Darwin
import ImageIO

public enum LibraryError: Error, LocalizedError, Sendable {
    case unsupportedSchema(Int), invalid(String), unavailable(String), alreadyExists(UUID), archivedModule(UUID), studyCardChanged
    case studyEditConflict(Card)
    public var errorDescription: String? {
        switch self {
        case .unsupportedSchema(let version): "Unsupported library schema \(version)."
        case .invalid(let message), .unavailable(let message): message
        case .alreadyExists(let id): "Lecture \(id) already exists."
        case .archivedModule: "This module is archived and read-only. Unarchive it before making changes."
        case .studyCardChanged: "This card changed or is no longer eligible for study. Refresh the session."
        case .studyEditConflict: "This card was edited while your draft was open."
        }
    }
}

/// All read-modify-write operations hold a process-wide advisory lock in addition to actor isolation.
public actor LibraryStore {
    public nonisolated let rootURL: URL
    var libraryRowCache = LibraryRowCache()
    var studyCatalogCache = StudyCatalogCache()
    // Scoped to the advisory library lock. Clients cannot retain a database handle across a restore.
    var sqlite: LibrarySQLite?
    var completedPDFEdits: Set<URL> = []
    public init(rootURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Lectern/Library", isDirectory: true)) { self.rootURL = rootURL }
    public nonisolated func sourceURL(moduleID: UUID, lectureID: UUID) -> URL { lectureDirectory(moduleID, lectureID).appendingPathComponent("source.pdf") }
    public nonisolated func jobDirectory(moduleID: UUID, lectureID: UUID, jobID: UUID) -> URL { lectureDirectory(moduleID, lectureID).appendingPathComponent("jobs/\(jobID.uuidString)", isDirectory: true) }
    nonisolated func moduleDirectory(_ id: UUID) -> URL { LibraryLayout.moduleAssets(in: rootURL).appendingPathComponent(id.uuidString, isDirectory: true) }
    nonisolated func lectureDirectory(_ module: UUID, _ lecture: UUID) -> URL { moduleDirectory(module).appendingPathComponent("Lectures/\(lecture.uuidString)", isDirectory: true) }
    func locked<T>(openRecords: Bool = true, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let fd = open(rootURL.appendingPathComponent(".library.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw LibraryError.unavailable("Cannot open library lock.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw LibraryError.unavailable("Cannot lock library.") }
        defer { flock(fd, LOCK_UN) }
        return try openRecords ? withSQLiteRecords(body) : body()
    }

    /// The caller holds the library lock for both the SQLite transaction and any asset publication.
    func withSQLiteRecords<T>(_ body: () throws -> T) throws -> T {
        guard LibraryLayout.usesSQLite(rootURL) else { return try body() }
        let db: LibrarySQLite
        do {
            db = try LibrarySQLite(url: LibraryLayout.database(in: rootURL), access: .readWrite)
        } catch LibraryError.unsupportedSchema(let version) where (3...5).contains(version) {
            // The exclusive library lock covers the backup and the complete transactional upgrade.
            try LibraryUpgradeBackup.save(root: rootURL)
            try LibrarySQLite.upgradeStagedDatabase(in: rootURL)
            db = try LibrarySQLite(url: LibraryLayout.database(in: rootURL), access: .readWrite)
        }
        sqlite = db
        defer {
            sqlite = nil
            completedPDFEdits.removeAll()
        }
        try db.execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try db.execute("COMMIT")
            for pending in completedPDFEdits { try? FileManager.default.removeItem(at: pending) }
            return result
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
    }
    public func modules() throws -> [Module] { try locked { try modulesUnlocked() } }
    func modulesUnlocked() throws -> [Module] {
        try moduleIDsUnlocked().map { try moduleUnlocked($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func moduleIDsUnlocked() throws -> [UUID] {
        if let sqlite { return try sqlite.moduleIDs() }
        return try directories(LibraryLayout.moduleAssets(in: rootURL)).map { directory in
            guard let id = UUID(uuidString: directory.lastPathComponent) else { throw LibraryError.invalid("Invalid module directory identity.") }
            return id
        }
    }
    public func dashboard(now: Date = Date(), timeZone: TimeZone = .current) throws -> DashboardSnapshot {
        try libraryRows(now: now, timeZone: timeZone).dashboard
    }
    public func loadModule(moduleID: UUID) throws -> Module { try locked { try moduleUnlocked(moduleID) } }

    func readModule(_ id: UUID) throws -> Module {
        if let sqlite { return try sqlite.module(id) }
        return try read(moduleDirectory(id).appendingPathComponent("module.json"))
    }

    func moduleUnlocked(_ id: UUID) throws -> Module {
        if let sqlite { return try sqlite.module(id) }
        let rows = try lectureFiles(id).map { try libraryRowUnlocked(moduleID: id, lectureID: $0) }
        return try reconcileModule(id, rows: rows)
    }

    func reconcileModule(_ id: UUID, rows: [LectureRowSummary]) throws -> Module {
        let url = moduleDirectory(id).appendingPathComponent("module.json")
        var module = try readModule(id)
        let ids = Set(rows.map(\.id))
        guard Set(module.lectureIDs).count == module.lectureIDs.count,
              Set(module.lectureIDs).isSubset(of: ids) else { throw LibraryError.invalid("A module references duplicate or missing lecture metadata.") }
        let original = module
        module.lectureIDs += ids.filter { !module.lectureIDs.contains($0) }.sorted { $0.uuidString < $1.uuidString }
        let active = Set(rows.lazy.filter { !$0.isArchived }.map(\.id))
        let activeIDs = module.lectureIDs.filter { active.contains($0) }
        module.lectureSlots = module.resolvedLectureSlots(for: activeIDs)
        module.plannedLectureCount = max(module.plannedLectureCount, module.lectureSlots.values.max() ?? 0)
        let occupied = Set(module.lectureSlots.values)
        module.slotStatusOverrides = module.slotStatusOverrides.filter { !occupied.contains($0.key) }
        // Repair interrupted publication or pre-planning metadata without changing user order.
        if module != original { try write(module, to: url) }
        return module
    }
    func requireEditable(_ module: Module) throws {
        guard !module.isArchived else { throw LibraryError.archivedModule(module.id) }
    }
    /// An early guard for expensive job preparation; every durable mutation checks again under its lock.
    public func assertModuleEditable(moduleID: UUID) throws { try locked { try requireEditable(moduleUnlocked(moduleID)) } }
    private func validateModule(_ module: Module, activeLectureCount: Int = 0) throws {
        guard (0...Module.maximumPlannedLectureCount).contains(module.plannedLectureCount), module.plannedLectureCount >= activeLectureCount, Set(module.lectureIDs).count == module.lectureIDs.count else {
            throw LibraryError.invalid("Planned lectures cannot be fewer than imported lectures, and lecture order must contain unique identities.")
        }
        guard Set(module.lectureSlots.keys).isSubset(of: Set(module.lectureIDs)),
              Set(module.lectureSlots.values).count == module.lectureSlots.count,
              module.lectureSlots.values.allSatisfy({ $0 > 0 && $0 <= module.plannedLectureCount }) else {
            throw LibraryError.invalid("Planned lectures cannot be fewer than the highest imported lecture slot.")
        }
        let occupied = Set(module.lectureSlots.values)
        guard module.slotStatusOverrides.allSatisfy({ $0.key > 0 && !occupied.contains($0.key) && $0.key <= module.plannedLectureCount && $0.value != .notImported }) else {
            throw LibraryError.invalid("Manual statuses must refer to empty planned lecture slots.")
        }
    }
    public func createModule(name: String, instructions: String = "") throws -> Module { try createModule(Module(name: name, instructions: instructions)) }
    public func createModule(_ module: Module) throws -> Module { try locked {
        if try hasModule(module.id) { return try moduleUnlocked(module.id) }
        try validateModule(module)
        guard module.lectureIDs.isEmpty else { throw LibraryError.invalid("Create an empty module, then import its lectures.") }
        try saveModule(module); return module
    } }
    public func updateModule(_ module: Module) throws { try locked {
        let current = try moduleUnlocked(module.id)
        try requireEditable(current)
        guard module.archivedAt == current.archivedAt else { throw LibraryError.invalid("Use setModuleArchived to archive or unarchive a module.") }
        var updated = module
        guard Set(module.lectureIDs).count == module.lectureIDs.count, Set(module.lectureIDs).isSubset(of: Set(current.lectureIDs)) else { throw LibraryError.invalid("Lecture order contains duplicate or unknown identities.") }
        updated.lectureIDs = module.lectureIDs + current.lectureIDs.filter { !module.lectureIDs.contains($0) }
        // This compatibility API edits metadata/order. Planning belongs to the narrow
        // settings operation, so a cached pre-import Module cannot erase a newer plan.
        updated.plannedLectureCount = current.plannedLectureCount
        updated.look = current.look
        updated.knowledge = current.knowledge
        if current.knowledge.moved { updated.instructions = current.instructions }
        updated.examDate = current.examDate
        updated.slotStatusOverrides = current.slotStatusOverrides
        // Reordering imported lectures reuses their occupied positions, preserving gaps.
        let activeOrder = updated.lectureIDs.filter { current.lectureSlots[$0] != nil }
        updated.lectureSlots = try current.orderedSlots(for: activeOrder)
        try validateModule(updated)
        try saveModule(updated)
    } }
    func reorderLecturesUnlocked(_ module: inout Module, order: [UUID]) throws {
        let slots = try module.orderedSlots(for: order)
        let indices = module.lectureIDs.indices.filter { slots[module.lectureIDs[$0]] != nil }
        guard indices.count == order.count, slots != module.lectureSlots else { throw LectureError.staleSnapshot }
        for (index, id) in zip(indices, order) { module.lectureIDs[index] = id }
        module.lectureSlots = slots
        try validateModule(module)
        try saveModule(module)
    }

    /// Module settings are saved together. A stale instruction draft must not erase rules from Review.
    @discardableResult public func updateModuleSettings(moduleID: UUID, name: String, plannedLectureCount: Int, examDate: ExamDate?, instructions: String? = nil, expectedInstructions: String? = nil, look: ModuleLook? = nil) throws -> Module { try locked {
        var module = try moduleUnlocked(moduleID); try requireEditable(module)
        return try updateSettingsUnlocked(&module, name: name, plannedLectureCount: plannedLectureCount,
            examDate: examDate, instructions: instructions, expectedInstructions: expectedInstructions, look: look)
    } }

    func updateSettingsUnlocked(_ module: inout Module, name: String, plannedLectureCount: Int, examDate: ExamDate?,
                                instructions: String?, expectedInstructions: String?, look: ModuleLook?) throws -> Module {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw LibraryError.invalid("Give the module a name.") }
        if let instructions {
            guard !module.knowledge.moved || instructions == module.instructions else { throw LectureError.staleSnapshot }
            if let expectedInstructions, module.instructions != expectedInstructions {
                throw LibraryError.invalid("Module instructions changed in another window. Reopen settings to edit the latest version.")
            }
            module.instructions = instructions
        }
        if let look { module.look = look }
        module.name = name; module.plannedLectureCount = plannedLectureCount; module.examDate = examDate
        module.slotStatusOverrides = module.slotStatusOverrides.filter { $0.key <= plannedLectureCount }
        try validateModule(module, activeLectureCount: lectureListUnlocked(in: module).filter { !$0.isArchived }.count)
        try saveModule(module); return module
    }
    /// Changes a planned slot without creating a lecture or requiring a source PDF.
    public func setEmptySlotStatus(_ status: LectureProgressStatus?, slotID: LectureSlot.ID) throws { try locked {
        var module = try moduleUnlocked(slotID.moduleID); try requireEditable(module)
        guard slotID.index > 0, !module.lectureSlots.values.contains(slotID.index), slotID.index <= module.plannedLectureCount, status != .notImported else {
            throw LibraryError.invalid("This empty lecture slot changed. Refresh and try again.")
        }
        module.slotStatusOverrides[slotID.index] = status
        try saveModule(module)
    } }
    /// Renumber a lecture without changing its identity, content or file paths. Only
    /// module metadata changes, atomically, so active sessions and jobs stay valid.
    @discardableResult public func moveLecture(moduleID: UUID, lectureID: UUID, toSlot slot: Int) throws -> Module { try locked {
        var module = try moduleUnlocked(moduleID); try requireEditable(module)
        return try moveLectureUnlocked(&module, lectureID: lectureID, toSlot: slot)
    } }

    func moveLectureUnlocked(_ module: inout Module, lectureID: UUID, toSlot slot: Int) throws -> Module {
        guard module.lectureSlots[lectureID] != nil else {
            throw LibraryError.invalid("Restore this lecture before moving it.")
        }
        guard (1...Module.maximumPlannedLectureCount).contains(slot) else {
            throw LibraryError.invalid("Choose a lecture number between 1 and \(Module.maximumPlannedLectureCount).")
        }
        if module.lectureSlots[lectureID] == slot { return module }
        guard !module.lectureSlots.values.contains(slot) else {
            throw LibraryError.invalid("Lecture \(slot) already has a presentation. Choose an empty lecture slot.")
        }
        module.lectureSlots[lectureID] = slot
        // The lecture keeps its own progress override, like its cards and chats.
        module.slotStatusOverrides.removeValue(forKey: slot)
        module.plannedLectureCount = max(module.plannedLectureCount, slot)
        module.lectureIDs.removeAll { $0 == lectureID }
        let insertion = module.lectureIDs.firstIndex { (module.lectureSlots[$0] ?? 0) > slot } ?? module.lectureIDs.endIndex
        module.lectureIDs.insert(lectureID, at: insertion)
        try validateModule(module)
        try saveModule(module)
        return module
    }
    /// Archiving does not cancel or discard paid work. Wait/cancel and retry when idle.
    @discardableResult public func setModuleArchived(moduleID: UUID, archived: Bool, at: Date = Date()) throws -> Module { try locked {
        var module = try moduleUnlocked(moduleID)
        if module.isArchived == archived { return module }
        if archived {
            let hasJobs = try module.lectureIDs.contains { id in try readLecture(moduleID, id).jobs.contains { $0.state == .running } }
            guard !hasJobs else { throw LibraryError.invalid("Wait for this module's running jobs, or cancel them before archiving.") }
        }
        module.archivedAt = archived ? at : nil
        try saveModule(module); return module
    } }
    public func appendModuleInstruction(moduleID: UUID, text: String) throws { try locked {
        var module = try moduleUnlocked(moduleID); try requireEditable(module)
        if module.knowledge.moved {
            _ = try module.knowledge.change([.init(text: text)], source: "You", evidence: [], manual: true)
        } else {
            module.instructions += (module.instructions.isEmpty ? "" : "\n") + text
        }
        try saveModule(module)
    } }
    public func lectures(in moduleID: UUID, includingArchived: Bool = false) throws -> [Lecture] { try locked {
        try lectureListUnlocked(in: moduleUnlocked(moduleID)).filter { includingArchived || !$0.isArchived }
    } }

    func lectureListUnlocked(in module: Module) throws -> [Lecture] {
        try module.lectureIDs.map { try readLecture(module.id, $0) }
    }

    public func setLectureArchived(moduleID: UUID, lectureID: UUID, archived: Bool, at: Date = Date()) throws { try locked {
        var module = try moduleUnlocked(moduleID); try requireEditable(module)
        var lecture = try readLecture(moduleID, lectureID)
        guard lecture.isArchived != archived else { return }
        guard !archived || !lecture.jobs.contains(where: { $0.state == .running }) else {
            throw LibraryError.invalid("Wait for this lecture’s running jobs, or cancel them before archiving.")
        }
        lecture.archivedAt = archived ? at : nil
        if archived, let position = module.lectureSlots.removeValue(forKey: lectureID) {
            module.lectureSlots = module.lectureSlots.mapValues { $0 > position ? $0 - 1 : $0 }
            module.slotStatusOverrides = Dictionary(uniqueKeysWithValues: module.slotStatusOverrides.map { ($0.key > position ? $0.key - 1 : $0.key, $0.value) })
        } else if !archived {
            let activeIDs = try lectureListUnlocked(in: module).filter { !$0.isArchived || $0.id == lectureID }.map(\.id)
            let insertion = activeIDs.firstIndex(of: lectureID) ?? activeIDs.count
            let position = activeIDs.dropFirst(insertion + 1).compactMap { module.lectureSlots[$0] }.first
                ?? (module.lectureSlots.values.max() ?? 0) + 1
            module.lectureSlots = module.lectureSlots.mapValues { $0 >= position ? $0 + 1 : $0 }
            module.lectureSlots[lectureID] = position
            module.slotStatusOverrides = Dictionary(uniqueKeysWithValues: module.slotStatusOverrides.map { ($0.key >= position ? $0.key + 1 : $0.key, $0.value) })
        }
        module.plannedLectureCount = max(module.plannedLectureCount, module.slotStatusOverrides.keys.max() ?? 0)
        module.plannedLectureCount = max(module.plannedLectureCount, module.lectureSlots.values.max() ?? 0)
        try validateModule(module)
        try saveLecture(lecture)
        try saveModule(module)
    } }
    public func loadLecture(moduleID: UUID, lectureID: UUID) throws -> Lecture { try locked { try readLecture(moduleID, lectureID) } }
    func loadEditableLecture(moduleID: UUID, lectureID: UUID) throws -> Lecture {
        try locked {
            try requireEditable(readModule(moduleID))
            let lecture = try readLecture(moduleID, lectureID)
            guard !lecture.isArchived else { throw LibraryError.invalid("Restore this lecture before editing it.") }
            return lecture
        }
    }
    public func updateLecture(moduleID: UUID, lectureID: UUID, _ mutation: @Sendable (inout Lecture) throws -> Void) throws -> Lecture {
        try transaction(moduleID: moduleID, lectureID: lectureID, mutation).lecture
    }
    /// Returns caller-owned state alongside the durable lecture, under one read/modify/write lock.
    public func transaction<Result: Sendable>(moduleID: UUID, lectureID: UUID,
        _ mutation: @Sendable (inout Lecture) throws -> Result) throws -> (lecture: Lecture, result: Result) {
        try locked {
            try requireEditable(moduleUnlocked(moduleID))
            return try transactionUnlocked(moduleID: moduleID, lectureID: lectureID, mutation)
        }
    }

    /// Card and chat commands do not depend on sibling lecture membership or slots.
    func scopedLectureTransaction<Result: Sendable>(moduleID: UUID, lectureID: UUID,
        _ mutation: @Sendable (inout Lecture) throws -> Result) throws -> (lecture: Lecture, result: Result) {
        try locked {
            try requireEditable(readModule(moduleID))
            return try transactionUnlocked(moduleID: moduleID, lectureID: lectureID, mutation)
        }
    }

    func transactionUnlocked<Result: Sendable>(moduleID: UUID, lectureID: UUID,
        _ mutation: @Sendable (inout Lecture) throws -> Result) throws -> (lecture: Lecture, result: Result) {
        var lecture = try readLecture(moduleID, lectureID)
        guard !lecture.isArchived else { throw LibraryError.invalid("Restore this lecture before editing it.") }
        let previous = lecture
        let result = try mutation(&lecture)
        guard !lecture.isArchived else { throw LibraryError.invalid("Use setLectureArchived to archive a lecture.") }
        guard lecture.id == lectureID, lecture.moduleID == moduleID else { throw LibraryError.invalid("Lecture identity cannot change.") }
        guard lecture != previous else { return (lecture, result) }
        let now = Date()
        reconcileCardMakingCompletion(from: previous, to: &lecture, at: now)
        lecture.updatedAt = now
        try validate(lecture)
        if sqlite != nil {
            let alreadyRunning = Set(previous.jobs.filter { $0.state == .running }.map(\.id))
            for job in lecture.jobs where job.state == .running && !job.inputHash.isEmpty && !alreadyRunning.contains(job.id) {
                let directory = jobDirectory(moduleID: moduleID, lectureID: lectureID, jobID: job.id)
                try LibraryLayout.synchronizeTree(directory)
                try synchronizeAssetAncestors(from: directory)
            }
        }
        try saveLecture(lecture)
        return (lecture, result)
    }

    /// Timestamp only real effective-status transitions. Old complete records remain undated
    /// until they are reopened and completed again; `updatedAt` cannot identify completion.
    func reconcileCardMakingCompletion(from previous: Lecture, to updated: inout Lecture, at date: Date) {
        // Most writes leave the inputs to card-making completion unchanged.
        guard previous.cards == updated.cards,
              previous.progressOverride == updated.progressOverride,
              previous.pageCount == updated.pageCount,
              previous.slides.map(\.isSelected) == updated.slides.map(\.isSelected),
              previous.successfullyGeneratedPages == updated.successfullyGeneratedPages else {
            reconcileChangedCardMakingCompletion(from: previous, to: &updated, at: date)
            return
        }
        updated.cardMakingCompletedAt = previous.cardMakingCompletedAt
    }

    private func reconcileChangedCardMakingCompletion(from previous: Lecture, to updated: inout Lecture, at date: Date) {
        let wasComplete = DashboardBuilder.lectureProgress(previous).status.cardMakingStatus == .done
        let isComplete = DashboardBuilder.lectureProgress(updated).status.cardMakingStatus == .done
        switch (wasComplete, isComplete) {
        // Library JSON uses ISO 8601 at whole-second precision; canonicalize before returning
        // the in-memory lecture so a reload does not appear to change the event time.
        case (false, true): updated.cardMakingCompletedAt = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        case (true, true): updated.cardMakingCompletedAt = previous.cardMakingCompletedAt
        case (_, false): updated.cardMakingCompletedAt = nil
        }
    }
    public nonisolated func assertExternalDestination(_ url: URL) throws {
        func canonical(_ value: URL) -> String {
            var ancestor = value.standardizedFileURL
            var missing: [String] = []
            while !FileManager.default.fileExists(atPath: ancestor.path) && ancestor.path != "/" {
                missing.append(ancestor.lastPathComponent); ancestor.deleteLastPathComponent()
            }
            var resolved = ancestor.resolvingSymlinksInPath()
            for component in missing.reversed() { resolved.appendPathComponent(component) }
            return resolved.standardizedFileURL.path
        }
        let root = canonical(rootURL)
        let destination = canonical(url)
        guard url.isFileURL, destination != root, !destination.hasPrefix(root + "/") else {
            throw LibraryError.invalid("Choose an export destination outside Lectern's managed library.")
        }
    }
    public func createLecture(_ lecture: Lecture, sourceURL: URL? = nil, slot: Int? = nil) throws -> Lecture { try locked { try createLectureUnlocked(lecture, sourceURL: sourceURL, slot: slot) } }
    func createLectureUnlocked(_ lecture: Lecture, sourceURL: URL?, slot: Int? = nil) throws -> Lecture {
        try createLectureUnlocked(lecture, sourceData: sourceURL.map { try Data(contentsOf: $0) }, slot: slot)
    }
    func createLectureUnlocked(_ lecture: Lecture, sourceData: Data?, slot: Int? = nil) throws -> Lecture {
        var lecture = lecture
        try validate(lecture)
        var module = try moduleUnlocked(lecture.moduleID)
        try requireEditable(module)
        if !lecture.isArchived {
            let occupied = Set(module.lectureSlots.values)
            let slotIndex = slot ?? (1...Module.maximumPlannedLectureCount).first { !occupied.contains($0) } ?? 0
            guard (1...Module.maximumPlannedLectureCount).contains(slotIndex), !occupied.contains(slotIndex) else {
                throw LibraryError.invalid("This lecture slot is unavailable. Refresh and choose an empty slot.")
            }
            module.lectureSlots[lecture.id] = slotIndex
            if let status = module.slotStatusOverrides.removeValue(forKey: slotIndex), lecture.progressOverride == nil {
                lecture.progressOverride = status
            }
        }
        let directory = lectureDirectory(lecture.moduleID, lecture.id)
        guard try !hasLecture(moduleID: lecture.moduleID, id: lecture.id) else { throw LibraryError.alreadyExists(lecture.id) }
        guard module.lectureIDs.count < Module.maximumPlannedLectureCount else { throw LibraryError.invalid("This module has reached its lecture limit.") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = sourceData {
            guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount == lecture.pageCount else { throw LibraryError.invalid("PDF is unreadable or its page count differs from lecture metadata.") }
            try data.write(to: self.sourceURL(moduleID: lecture.moduleID, lectureID: lecture.id), options: .atomic)
        } else if lecture.pageCount > 0 && !FileManager.default.fileExists(atPath: self.sourceURL(moduleID: lecture.moduleID, lectureID: lecture.id).path) {
            throw LibraryError.invalid("A lecture with slides requires a source PDF.")
        }
        if sqlite != nil {
            try LibraryLayout.synchronizeTree(directory)
            try synchronizeAssetAncestors(from: directory)
        }
        try saveLecture(lecture)
        if !module.lectureIDs.contains(lecture.id) {
            if let slot = module.lectureSlots[lecture.id],
               let index = module.lectureIDs.firstIndex(where: { (module.lectureSlots[$0] ?? 0) > slot }) {
                module.lectureIDs.insert(lecture.id, at: index)
            } else {
                module.lectureIDs.append(lecture.id)
            }
        }
        module.plannedLectureCount = max(module.plannedLectureCount, module.lectureSlots.values.max() ?? 0)
        try saveModule(module); return lecture
    }
    public func importPDF(from url: URL, moduleID: UUID, slot: Int? = nil) throws -> Lecture {
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let pdf = PDFDocument(url: url), !pdf.isLocked, pdf.pageCount > 0 else { throw LibraryError.invalid("The selected PDF is empty, locked or unreadable.") }
        var lecture = Lecture(moduleID: moduleID, name: url.deletingPathExtension().lastPathComponent, sourceFilename: url.lastPathComponent, pageCount: pdf.pageCount)
        lecture.pdfParts = [LecturePDFPart(filename: url.lastPathComponent, pageCount: pdf.pageCount)]
        return try createLecture(lecture, sourceURL: url, slot: slot)
    }
    /// Imports several PDFs, in the given order, as ONE lecture whose `source.pdf` is their merge.
    /// A locked or unreadable file is named in the error, and nothing is imported.
    public func importPDFs(_ urls: [URL], name: String, moduleID: UUID, slot: Int? = nil) throws -> Lecture {
        guard let first = urls.first else { throw LibraryError.invalid("Choose at least one PDF.") }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let lectureName = trimmed.isEmpty ? PDFMerge.suggestedName(for: urls.map(\.lastPathComponent)) : trimmed
        if urls.count == 1 {
            // Left with one file in the sheet: keep the original bytes instead of a re-written copy.
            let scoped = first.startAccessingSecurityScopedResource(); defer { if scoped { first.stopAccessingSecurityScopedResource() } }
            let pageCount = try PDFMerge.pageCount(of: first)
            var lecture = Lecture(moduleID: moduleID, name: lectureName, sourceFilename: first.lastPathComponent, pageCount: pageCount)
            lecture.pdfParts = [LecturePDFPart(filename: first.lastPathComponent, pageCount: pageCount)]
            return try createLecture(lecture, sourceURL: first, slot: slot)
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-merge-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: temp) }
        let counts = try PDFMerge.assemble(urls.map { ($0, nil) }, to: temp)
        var lecture = Lecture(moduleID: moduleID, name: lectureName, sourceFilename: first.lastPathComponent, pageCount: counts.reduce(0, +))
        lecture.pdfParts = zip(urls, counts).map { LecturePDFPart(filename: $0.lastPathComponent, pageCount: $1) }
        return try createLecture(lecture, sourceURL: temp, slot: slot)
    }
    /// Appends PDFs, in the given order, after the lecture's last slide. Existing page numbers don't move,
    /// so cards, notes, chats and jobs stay valid. A locked or unreadable file is named in the error, and
    /// nothing changes. New slides start selected.
    public func appendPDFs(_ urls: [URL], moduleID: UUID, lectureID: UUID) throws -> Lecture { try locked {
        guard !urls.isEmpty else { throw LibraryError.invalid("Choose at least one PDF.") }
        try requireEditable(moduleUnlocked(moduleID))
        let lecture = try readLecture(moduleID, lectureID)
        guard lecture.pageCount > 0 else {
            throw LibraryError.invalid("This lecture has no slides. Import the PDFs as a new lecture instead.")
        }
        var offset = 0
        let existing = lecture.editablePDFParts.map { part in
            let start = offset
            offset += part.pageCount
            return LecturePDFEdit.existing(part, pages: start..<offset)
        }
        return try editPDFsUnlocked(lecture, edits: existing + urls.map(LecturePDFEdit.add))
    } }
    /// Raw source metadata preserves every legacy field, including import warnings and raw malformed lines.
    public func saveLegacyProvenance(_ data: Data, moduleID: UUID, lectureID: UUID) throws { try locked {
        try requireEditable(moduleUnlocked(moduleID))
        let url = lectureDirectory(moduleID, lectureID).appendingPathComponent("legacy-provenance.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) { try data.write(to: url, options: .atomic) }
    } }
    private struct Backup: Codable { var schemaVersion = 1; var module: Module; var lecture: Lecture; var sourcePDF: Data?; var provenance: Data?; var chatAttachments: [String: Data]? = nil }
    public func exportBackup(moduleID: UUID, lectureID: UUID, to url: URL) throws {
        try assertExternalDestination(url)
        try locked {
        let lecture = try readLecture(moduleID, lectureID)
        let source = sourceURL(moduleID: moduleID, lectureID: lectureID)
        let provenance = lectureDirectory(moduleID, lectureID).appendingPathComponent("legacy-provenance.json")
        var backup = Backup(module: try moduleUnlocked(moduleID), lecture: lecture, sourcePDF: FileManager.default.fileExists(atPath: source.path) ? try Data(contentsOf: source) : nil, provenance: FileManager.default.fileExists(atPath: provenance.path) ? try Data(contentsOf: provenance) : nil)
        backup.chatAttachments = try attachmentBlobs(for: lecture)
        if lecture.pageCount > 0 && backup.sourcePDF == nil { throw LibraryError.invalid("Source PDF is missing; backup would be incomplete.") }
        try Self.encoder().encode(backup).write(to: url, options: .atomic)
        }
    }
    public func restoreBackup(from url: URL) throws -> Lecture { try locked {
        let backup: Backup = try Self.decoder().decode(Backup.self, from: Data(contentsOf: url))
        guard backup.schemaVersion == 1 else { throw LibraryError.unsupportedSchema(backup.schemaVersion) }
        try validate(backup.lecture)
        try validateAttachmentBlobs(backup.chatAttachments ?? [:], lecture: backup.lecture)
        guard backup.lecture.moduleID == backup.module.id else { throw LibraryError.invalid("Backup module identity mismatch.") }
        guard !backup.module.isArchived || !backup.lecture.jobs.contains(where: { $0.state == .running }) else { throw LibraryError.invalid("An archived backup cannot contain running jobs.") }
        guard try !hasLecture(moduleID: backup.module.id, id: backup.lecture.id) else { throw LibraryError.alreadyExists(backup.lecture.id) }
        let createsModule = try !hasModule(backup.module.id)
        if !createsModule { try requireEditable(moduleUnlocked(backup.module.id)) }
        if let data = backup.sourcePDF {
            guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount == backup.lecture.pageCount else { throw LibraryError.invalid("Backup source PDF is invalid or has the wrong page count.") }
        } else if backup.lecture.pageCount > 0 { throw LibraryError.invalid("Backup source PDF is missing.") }
        if createsModule {
            // Stage the complete new module. Publishing an archived shell first would
            // make a failed restore impossible to retry without unarchiving it.
            var module = backup.module
            module.lectureIDs = [backup.lecture.id]
            module.lectureSlots = module.lectureSlots.filter { $0.key == backup.lecture.id && !backup.lecture.isArchived }
            if sqlite != nil, !backup.lecture.isArchived {
                module.lectureSlots = module.resolvedLectureSlots(for: module.lectureIDs)
                let slot = module.lectureSlots[backup.lecture.id] ?? 1
                module.slotStatusOverrides.removeValue(forKey: slot)
                module.plannedLectureCount = max(module.plannedLectureCount, slot)
            }
            try validateModule(module, activeLectureCount: backup.lecture.isArchived ? 0 : 1)
            let target = moduleDirectory(module.id)
            if sqlite == nil, FileManager.default.fileExists(atPath: target.path) { throw LibraryError.alreadyExists(module.id) }
            let staging = rootURL.appendingPathComponent(".restore-lecture-module-\(UUID())")
            defer { try? FileManager.default.removeItem(at: staging) }
            let directory = staging.appendingPathComponent("Lectures/\(backup.lecture.id)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let data = backup.sourcePDF { try data.write(to: directory.appendingPathComponent("source.pdf"), options: .atomic) }
            if let provenance = backup.provenance { try provenance.write(to: directory.appendingPathComponent("legacy-provenance.json"), options: .atomic) }
            try writeAttachmentBlobs(backup.chatAttachments ?? [:], lecture: backup.lecture, directory: directory)
            if let sqlite {
                try publishRestoredAssets(staged: staging, target: target)
                try sqlite.saveModuleSettings(module)
                try sqlite.saveLecture(backup.lecture)
                try sqlite.saveModuleOrder(module)
            } else {
                try write(backup.lecture, to: directory.appendingPathComponent("lecture.json"))
                try write(module, to: staging.appendingPathComponent("module.json"))
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: staging, to: target)
            }
            return backup.lecture
        }
        let temporary = rootURL.appendingPathComponent(".restore-\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        if let data = backup.sourcePDF { try data.write(to: temporary, options: .atomic) }
        let directory = lectureDirectory(backup.lecture.moduleID, backup.lecture.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Publish provenance before the lecture so a crash cannot produce an apparently complete restore without it.
        if let provenance = backup.provenance { try provenance.write(to: directory.appendingPathComponent("legacy-provenance.json"), options: .atomic) }
        try writeAttachmentBlobs(backup.chatAttachments ?? [:], lecture: backup.lecture, directory: directory)
        return try createLectureUnlocked(backup.lecture, sourceURL: backup.sourcePDF == nil ? nil : temporary)
    } }
    private struct ModuleBackup: Codable {
        var schemaVersion = 1
        var module: Module
        var lectures: [Backup]
        var studyJournal: Data? = nil
        var studyOverrides: StudyOverrides? = nil
    }
    public func exportModuleBackup(moduleID: UUID, to url: URL) throws {
        try assertExternalDestination(url)
        try locked {
            var module = try moduleUnlocked(moduleID)
            let ids = try lectureFiles(moduleID)
            guard Set(module.lectureIDs).isSubset(of: Set(ids)) else { throw LibraryError.invalid("Module references missing lectures.") }
            module.lectureIDs += ids.filter { !module.lectureIDs.contains($0) }.sorted { $0.uuidString < $1.uuidString }
            let backups = try module.lectureIDs.map { id -> Backup in
                let lecture = try readLecture(moduleID, id)
                let pdf = sourceURL(moduleID: moduleID, lectureID: id)
                let provenance = lectureDirectory(moduleID, id).appendingPathComponent("legacy-provenance.json")
                let data = FileManager.default.fileExists(atPath: pdf.path) ? try Data(contentsOf: pdf) : nil
                guard lecture.pageCount == 0 || data != nil else { throw LibraryError.invalid("Source PDF is missing; module backup would be incomplete.") }
                return Backup(module: module, lecture: lecture, sourcePDF: data,
                    provenance: FileManager.default.fileExists(atPath: provenance.path) ? try Data(contentsOf: provenance) : nil,
                    chatAttachments: try attachmentBlobs(for: lecture))
            }
            let journal = try studyJournal(moduleID: moduleID).committedHistory()
            let overrides: StudyOverrides?
            if let sqlite {
                overrides = try sqlite.overridesRecord(moduleID: moduleID)
            } else {
                overrides = try readStudyPreferences(studyOverridesURL(in: moduleDirectory(moduleID)))
            }
            let backup = ModuleBackup(module: module, lectures: backups,
                                      studyJournal: journal.isEmpty ? nil : journal, studyOverrides: overrides)
            try Self.encoder().encode(backup).write(to: url, options: .atomic)
        }
    }
    /// Publish a whole restored module with one directory rename, after validating every lecture/PDF.
    /// Existing module identities are refused; no current user data is replaced.
    public func restoreModuleBackup(from url: URL) throws -> Module { try locked {
        let backup = try Self.decoder().decode(ModuleBackup.self, from: Data(contentsOf: url))
        guard backup.schemaVersion == 1 else { throw LibraryError.unsupportedSchema(backup.schemaVersion) }
        let activeIDs = Set(backup.lectures.filter { !$0.lecture.isArchived }.map { $0.lecture.id })
        var module = backup.module
        if sqlite != nil {
            module.lectureSlots = module.resolvedLectureSlots(for: module.lectureIDs.filter { activeIDs.contains($0) })
            module.plannedLectureCount = max(module.plannedLectureCount, module.lectureSlots.values.max() ?? 0)
            let occupied = Set(module.lectureSlots.values)
            module.slotStatusOverrides = module.slotStatusOverrides.filter { !occupied.contains($0.key) }
        }
        try validateModule(module, activeLectureCount: activeIDs.count)
        guard Set(module.lectureIDs).count == module.lectureIDs.count,
              Set(backup.lectures.map { $0.lecture.id }) == Set(module.lectureIDs),
              backup.lectures.count == module.lectureIDs.count else { throw LibraryError.invalid("Module backup lecture identities do not match its order.") }
        let target = moduleDirectory(module.id)
        if try hasModule(module.id) { throw LibraryError.alreadyExists(module.id) }
        if sqlite == nil, FileManager.default.fileExists(atPath: target.path) { throw LibraryError.alreadyExists(module.id) }
        let staging = rootURL.appendingPathComponent(".restore-module-\(UUID())")
        defer { try? FileManager.default.removeItem(at: staging) }
        if let journal = backup.studyJournal { _ = try StudyJournal.replay(journal) }
        if let overrides = backup.studyOverrides { try overrides.applying(to: StudyPreferences().defaults).validated() }
        for entry in backup.lectures {
            guard entry.schemaVersion == 1, entry.module.id == module.id, entry.lecture.moduleID == module.id else { throw LibraryError.invalid("Mismatched module backup entry.") }
            guard !module.isArchived || !entry.lecture.jobs.contains(where: { $0.state == .running }) else { throw LibraryError.invalid("An archived backup cannot contain running jobs.") }
            try validate(entry.lecture)
            try validateAttachmentBlobs(entry.chatAttachments ?? [:], lecture: entry.lecture)
            if entry.lecture.pageCount > 0 {
                guard let data = entry.sourcePDF, let pdf = PDFDocument(data: data), !pdf.isLocked,
                      pdf.pageCount == entry.lecture.pageCount else { throw LibraryError.invalid("Module backup source PDF is missing or invalid.") }
            }
            let directory = staging.appendingPathComponent("Lectures/\(entry.lecture.id)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let pdf = entry.sourcePDF { try pdf.write(to: directory.appendingPathComponent("source.pdf"), options: .atomic) }
            if let provenance = entry.provenance { try provenance.write(to: directory.appendingPathComponent("legacy-provenance.json"), options: .atomic) }
            try writeAttachmentBlobs(entry.chatAttachments ?? [:], lecture: entry.lecture, directory: directory)
            if sqlite == nil { try write(entry.lecture, to: directory.appendingPathComponent("lecture.json")) }
        }
        if let sqlite {
            try publishRestoredAssets(staged: staging, target: target)
            try sqlite.saveModuleSettings(module)
            for entry in backup.lectures { try sqlite.saveLecture(entry.lecture) }
            try sqlite.saveModuleOrder(module)
            if let journal = backup.studyJournal { try sqlite.populateReviewHistory(journal, moduleID: module.id) }
            if let overrides = backup.studyOverrides { try sqlite.saveOverrides(overrides, moduleID: module.id) }
        } else {
            try write(module, to: staging.appendingPathComponent("module.json"))
            if let journal = backup.studyJournal { try journal.write(to: staging.appendingPathComponent(StudyJournal.journalName), options: .atomic) }
            if let overrides = backup.studyOverrides { try write(overrides, to: studyOverridesURL(in: staging)) }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: staging, to: target)
        }
        return module
    } }
    private struct ExportJournal: Codable {
        var schemaVersion = 1
        var moduleID: UUID
        var entries: [ExportEntry]
        var at: Date
    }
    /// A write-ahead record makes multi-lecture export marking replayable after a crash.
    public func commitExport(moduleID: UUID, entries: [ExportEntry]) throws { try locked {
        let journal = ExportJournal(moduleID: moduleID, entries: entries, at: Date())
        if sqlite != nil { try applyExport(journal); return }
        let url = rootURL.appendingPathComponent("Exports/\(UUID()).json")
        try write(journal, to: url)
        try applyExport(journal)
        try FileManager.default.removeItem(at: url)
    } }
    public func recoverPendingExports() throws { try locked {
        if sqlite != nil { return }
        let directory = rootURL.appendingPathComponent("Exports")
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter({ $0.pathExtension == "json" }) {
            let journal: ExportJournal = try read(url)
            guard journal.schemaVersion == 1 else { throw LibraryError.unsupportedSchema(journal.schemaVersion) }
            try applyExport(journal)
            try FileManager.default.removeItem(at: url)
        }
    } }
    private func applyExport(_ journal: ExportJournal) throws {
        for id in Set(journal.entries.map(\.lectureID)) {
            var lecture = try readLecture(journal.moduleID, id)
            let previousUpdatedAt = lecture.updatedAt
            try LectureReducer.reduce(&lecture, action: .markExportEntries(journal.entries), now: journal.at)
            lecture.updatedAt = max(previousUpdatedAt, journal.at)
            try saveLecture(lecture)
        }
    }
    private func directories(_ url: URL) throws -> [URL] {
        if !FileManager.default.fileExists(atPath: url.path) { return [] }
        return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]).filter { try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true }
    }
    func lectureFiles(_ moduleID: UUID) throws -> [UUID] {
        try recoverLectureRemovals(in: moduleID)
        if let sqlite { return try sqlite.lectureIDs(moduleID: moduleID) }
        return try directories(moduleDirectory(moduleID).appendingPathComponent("Lectures")).compactMap { directory in
            let url = directory.appendingPathComponent("lecture.json")
            guard FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: url.appendingPathExtension("bak").path) else { return nil } // unpublished partial copy
            guard let id = UUID(uuidString: directory.lastPathComponent) else { throw LibraryError.invalid("Invalid lecture directory: \(directory.lastPathComponent)") }
            return id
        }
    }
    func readLecture(_ module: UUID, _ id: UUID) throws -> Lecture {
        try recoverLectureRemoval(module, id)
        let directory = lectureDirectory(module, id)
        try finishPDFEdit(in: directory)
        let lecture: Lecture
        if let sqlite {
            lecture = try sqlite.lecture(moduleID: module, id: id)
        } else {
            lecture = try read(directory.appendingPathComponent("lecture.json"))
        }
        try validate(lecture)
        guard lecture.id == id, lecture.moduleID == module else { throw LibraryError.invalid("Lecture identity does not match its directory.") }
        return lecture
    }
    func hasModule(_ id: UUID) throws -> Bool {
        if let sqlite { return try sqlite.moduleIDs().contains(id) }
        return FileManager.default.fileExists(atPath: moduleDirectory(id).appendingPathComponent("module.json").path)
    }

    func hasLecture(moduleID: UUID, id: UUID) throws -> Bool {
        if let sqlite { return try sqlite.hasLecture(moduleID: moduleID, id: id) }
        return FileManager.default.fileExists(atPath: lectureDirectory(moduleID, id).appendingPathComponent("lecture.json").path)
    }

    func saveModule(_ module: Module) throws {
        if let sqlite {
            try sqlite.saveModuleSettings(module)
            try sqlite.saveModuleOrder(module)
        } else {
            try write(module, to: moduleDirectory(module.id).appendingPathComponent("module.json"))
        }
    }

    func saveLecture(_ lecture: Lecture) throws {
        if let sqlite {
            try sqlite.saveLecture(lecture)
        } else {
            try write(lecture, to: lectureDirectory(lecture.moduleID, lecture.id).appendingPathComponent("lecture.json"))
        }
    }

    func synchronizeAssetAncestors(from directory: URL) throws {
        let root = rootURL.standardizedFileURL.resolvingSymlinksInPath().path
        var parent = directory.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent()
        while parent.path.hasPrefix(root + "/") {
            try LibraryLayout.synchronize(parent)
            parent.deleteLastPathComponent()
        }
    }

    private func publishRestoredAssets(staged: URL, target: URL) throws {
        let files = FileManager.default
        try LibraryLayout.synchronizeTree(staged)
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if files.fileExists(atPath: target.path) {
            // The caller has verified the module has no committed record. Replace only orphaned assets.
            guard renamex_np(staged.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else {
            try files.moveItem(at: staged, to: target)
        }
        try synchronizeAssetAncestors(from: target)
    }

    func validate(_ lecture: Lecture) throws {
        guard lecture.schemaVersion == Lecture.currentSchemaVersion else { throw LibraryError.unsupportedSchema(lecture.schemaVersion) }
        guard !lecture.isArchived || !lecture.jobs.contains(where: { $0.state == .running }) else {
            throw LibraryError.invalid("An archived lecture cannot contain running jobs.")
        }
        _ = try lecture.validated()
        _ = try attachmentMetadata(for: lecture)
    }
    func read<T: Decodable>(_ url: URL) throws -> T {
        func decode(_ data: Data) throws -> T {
            if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let version = object["schemaVersion"] as? Int, version != 1 { throw LibraryError.unsupportedSchema(version) }
            let result = try Self.decoder().decode(T.self, from: data)
            if let lecture = result as? Lecture {
                try validate(lecture)
                let directory = url.deletingLastPathComponent()
                guard directory.lastPathComponent == lecture.id.uuidString,
                      directory.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == lecture.moduleID.uuidString else { throw LibraryError.invalid("Lecture identity does not match its directory.") }
            }
            if let module = result as? Module, url.deletingLastPathComponent().lastPathComponent != module.id.uuidString { throw LibraryError.invalid("Module identity does not match its directory.") }
            return result
        }
        do { return try decode(Data(contentsOf: url)) }
        catch LibraryError.unsupportedSchema(let version) { throw LibraryError.unsupportedSchema(version) }
        catch {
            let primaryError = error
            let backupURL = url.appendingPathExtension("bak")
            guard FileManager.default.fileExists(atPath: backupURL.path) else { throw primaryError }
            let backup = try Data(contentsOf: backupURL); let result = try decode(backup)
            // Keep the damaged primary for diagnosis; never rotate it over the valid backup.
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.copyItem(at: url, to: url.appendingPathExtension("corrupt-\(UUID())")) }
            try backup.write(to: url, options: .atomic); return result
        }
    }
    func write<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try Self.encoder().encode(value)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) { try Data(contentsOf: url).write(to: url.appendingPathExtension("bak"), options: .atomic) }
        try data.write(to: url, options: .atomic)
    }
    static func encoder() -> JSONEncoder { let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601; return encoder }
    static func decoder() -> JSONDecoder { let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder }
}

extension LibraryStore {
    public nonisolated func chatAttachmentURL(moduleID: UUID, lectureID: UUID, attachment: ChatAttachment) -> URL {
        lectureDirectory(moduleID, lectureID).appendingPathComponent(attachment.relativePath)
    }
    public func importChatAttachment(moduleID: UUID, lectureID: UUID, data: Data, filename: String, mediaType: String) throws -> ChatAttachment { try locked {
        try requireEditable(moduleUnlocked(moduleID))
        guard !(try readLecture(moduleID, lectureID)).isArchived else { throw LibraryError.invalid("This lecture is archived and read-only.") }
        let wordCount: Int?
        if mediaType == "text/plain" {
            guard data.count <= ChatAttachment.maximumTextBytes, let text = String(data: data, encoding: .utf8) else {
                throw LibraryError.invalid("Pasted text must be UTF-8 and at most 64 KiB per attachment.")
            }
            wordCount = LearningPoint.wordCount(text)
        } else {
            guard !data.isEmpty, data.count <= ChatAttachment.maximumImageBytes else { throw LibraryError.invalid("Images must be at most 5 MiB each.") }
            wordCount = nil
        }
        let attachment = ChatAttachment(filename: URL(fileURLWithPath: filename).lastPathComponent, mediaType: mediaType,
                                        byteCount: data.count, sha256: PromptBuilder.hash(data), wordCount: wordCount)
        try Self.validateAttachmentData(data, attachment: attachment)
        let root = lectureDirectory(moduleID, lectureID).standardizedFileURL.resolvingSymlinksInPath()
        let destination = root.appendingPathComponent(attachment.relativePath)
        guard destination.resolvingSymlinksInPath() == destination else { throw LibraryError.invalid("The attachment folder is outside this lecture.") }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: destination.deletingLastPathComponent().path)
        try data.write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        if sqlite != nil {
            try LibraryLayout.synchronize(destination)
            try synchronizeAssetAncestors(from: destination)
        }
        return attachment
    } }
    public func loadChatAttachment(moduleID: UUID, lectureID: UUID, attachment: ChatAttachment) throws -> Data { try locked {
        _ = try readLecture(moduleID, lectureID)
        return try loadChatAttachmentUnlocked(moduleID: moduleID, lectureID: lectureID, attachment: attachment)
    } }
    private func loadChatAttachmentUnlocked(moduleID: UUID, lectureID: UUID, attachment: ChatAttachment) throws -> Data {
        try ChatAttachment.validateSelection([attachment])
        let root = lectureDirectory(moduleID, lectureID).standardizedFileURL.resolvingSymlinksInPath()
        let url = root.appendingPathComponent(attachment.relativePath)
        guard url.resolvingSymlinksInPath() == url else { throw LibraryError.invalid("The attachment file is outside this lecture.") }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular, (attributes[.size] as? NSNumber)?.intValue == attachment.byteCount else { throw LibraryError.invalid("The attachment has changed or is incomplete.") }
        let data = try Data(contentsOf: url)
        try Self.validateAttachmentData(data, attachment: attachment)
        return data
    }
    private static func validateAttachmentData(_ data: Data, attachment: ChatAttachment) throws {
        try ChatAttachment.validateSelection([attachment])
        guard data.count == attachment.byteCount, PromptBuilder.hash(data) == attachment.sha256 else { throw LibraryError.invalid("The attachment has changed or is incomplete.") }
        if attachment.isText {
            guard let text = String(data: data, encoding: .utf8), LearningPoint.wordCount(text) == attachment.wordCount else {
                throw LibraryError.invalid("The text attachment does not match its metadata.")
            }
            return
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              type == (attachment.mediaType == "image/png" ? "public.png" : "public.jpeg"),
              CGImageSourceGetStatus(source) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary), image.width > 0, image.height > 0 else {
            throw LibraryError.invalid("The attachment is not a readable PNG or JPEG matching its image type.")
        }
    }
    private func attachmentMetadata(for lecture: Lecture) throws -> [String: ChatAttachment] {
        var result: [String: ChatAttachment] = [:]
        let chats = [lecture.currentChat] + lecture.archivedChats
        let selections = chats.map(\.draftAttachments) + chats.flatMap(\.messages).map(\.attachments) + lecture.threads.flatMap(\.messages).map(\.attachments)
        var identities: [UUID: ChatAttachment] = [:]
        for selection in selections {
            try ChatAttachment.validateSelection(selection)
            for attachment in selection {
                if let existing = identities[attachment.id], existing != attachment { throw LibraryError.invalid("An attachment has inconsistent metadata.") }
                identities[attachment.id] = attachment; result[attachment.relativePath] = attachment
            }
        }
        return result
    }
    func validateAttachmentFiles(for lecture: Lecture) throws {
        for attachment in try attachmentMetadata(for: lecture).values {
            _ = try loadChatAttachmentUnlocked(moduleID: lecture.moduleID, lectureID: lecture.id, attachment: attachment)
        }
    }
    private func attachmentBlobs(for lecture: Lecture) throws -> [String: Data] {
        try attachmentMetadata(for: lecture).mapValues { try loadChatAttachmentUnlocked(moduleID: lecture.moduleID, lectureID: lecture.id, attachment: $0) }
    }
    private func validateAttachmentBlobs(_ blobs: [String: Data], lecture: Lecture) throws {
        let metadata = try attachmentMetadata(for: lecture)
        guard Set(blobs.keys) == Set(metadata.keys) else { throw LibraryError.invalid("Backup attachments are missing or do not match this lecture.") }
        for (path, attachment) in metadata { try Self.validateAttachmentData(blobs[path]!, attachment: attachment) }
    }
    private func writeAttachmentBlobs(_ blobs: [String: Data], lecture: Lecture, directory: URL) throws {
        try validateAttachmentBlobs(blobs, lecture: lecture)
        guard !blobs.isEmpty else { return }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let folder = root.appendingPathComponent("chat-attachments")
        guard folder.resolvingSymlinksInPath() == folder else { throw LibraryError.invalid("The attachment folder is outside this lecture.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (relativePath, data) in blobs {
            let destination = root.appendingPathComponent(relativePath)
            guard destination.resolvingSymlinksInPath() == destination else { throw LibraryError.invalid("The attachment file is outside this lecture.") }
            try data.write(to: destination, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        }
    }
}

extension LibraryStore {
    /// Keep the conversation and receipt in the anchor. Only the card belongs to the owner.
    /// Both writes share the library lock and the SQLite transaction.
    func resolveStudyEdit(moduleID: UUID, lectureID: UUID, jobID: UUID, messageID: UUID, undo: Bool) throws -> Lecture {
        try locked {
            try requireEditable(readModule(moduleID))
            var anchor = try readLecture(moduleID, lectureID)
            guard !anchor.isArchived,
                  let m = anchor.currentChat.messages.firstIndex(where: {
                      $0.id == messageID && $0.role == .assistant && $0.editJobID == jobID
                  }),
                  let j = anchor.jobs.firstIndex(where: { $0.id == jobID }),
                  anchor.jobs[j].threadID == anchor.currentChat.id, anchor.jobs[j].state == .succeeded,
                  let target = anchor.jobs[j].studyEditTarget, target.lectureID != lectureID,
                  let edits = anchor.jobs[j].chatEdits, edits.count == 1, edits[0].cardID == target.card.id,
                  anchor.jobs[j].chatEditDisposition == (undo ? .applied : .proposed)
            else { throw LectureError.staleSnapshot }
            try requireEditable(readModule(target.moduleID))
            let previous = try readLecture(target.moduleID, target.lectureID)
            guard !previous.isArchived, previous.pdfLayoutRevision == target.layout,
                  !previous.jobs.contains(where: { $0.id == jobID }),
                  let card = previous.cards.first(where: { $0.id == target.card.id }),
                  card.verdict == .good, !card.isSuperseded else { throw LectureError.staleSnapshot }

            // Give the reducer the frozen version and undo record without copying the
            // conversation, asset references or job history to the other lecture.
            var owner = previous
            var command = anchor.jobs[j]
            command.studyEditTarget = nil
            command.pages = []
            command.pdfLayoutRevision = target.layout
            if undo {
                guard command.chatEditUndo?.map(\.cardID) == [card.id] else { throw LectureError.staleSnapshot }
            } else {
                guard card == target.card else { throw LectureError.staleSnapshot }
                command.state = .running
            }
            owner.jobs.append(command)
            try LectureReducer.reduce(&owner, action: undo ? .undoChatEdits(jobID: jobID)
                : .applyChatEdits(jobID: jobID, edits: edits, confirmsFlipReplacement: true),
                now: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)))
            let receipt = owner.jobs.removeLast()
            anchor.jobs[j].chatEditUndo = receipt.chatEditUndo
            anchor.jobs[j].chatEditsUndoneAt = receipt.chatEditsUndoneAt
            anchor.jobs[j].chatEditDisposition = .applied
            anchor.currentChat.messages[m].pendingEdits = []
            anchor.updatedAt = owner.updatedAt
            reconcileCardMakingCompletion(from: previous, to: &owner, at: owner.updatedAt)
            try validate(anchor)
            try validate(owner)
            try saveLecture(owner)
            do { try saveLecture(anchor) }
            catch {
                if sqlite == nil { try saveLecture(previous) }
                throw error
            }
            return owner
        }
    }
}
