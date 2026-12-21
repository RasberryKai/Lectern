import Darwin
import Foundation

public struct LibraryMigrationReport: Codable, Sendable {
    public let modules: Int
    public let lectures: Int
    public let committedReviewEvents: Int
    public let retainedAssets: Int
    public let recoveredPaths: [String]
    public let ignoredJournalTailBytes: [String: Int]
}

/// Builds and validates an offline candidate. The original is never opened by LibraryStore.
public enum LibraryMigrationRehearsal {
    public static func run(from input: URL, to output: URL) async throws -> LibraryMigrationReport {
        try await run(from: input, to: output, sourceLocked: false)
    }

    /// Explicit conversion of a closed library. The old generation remains at retained/Library.
    public static func cutOver(from input: URL, retainingAt retained: URL) async throws -> LibraryMigrationReport {
        let root = input.standardizedFileURL.resolvingSymlinksInPath()
        let previous = try candidateDestination(retained, outside: root, allowExisting: true)
        guard try item(root) == S_IFDIR else {
            throw LibraryError.invalid("Choose an existing library directory.")
        }
        let session = try LibrarySessionLock(rootURL: root)
        defer { withExtendedLifetime(session) {} }
        let lock = root.appendingPathComponent(".library.lock")
        let descriptor = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var lockInfo = stat()
        guard fstat(descriptor, &lockInfo) == 0, lockInfo.st_mode & S_IFMT == S_IFREG,
              flock(descriptor, LOCK_EX) == 0 else {
            throw LibraryError.unavailable("Cannot lock the library for SQLite conversion.")
        }
        try rejectPendingRestore(root)
        let files = FileManager.default
        let live = try inode(root)
        let candidate = previous.appendingPathComponent("Library", isDirectory: true)
        let receiptName = "Cutover.json"
        if try item(previous) != nil {
            guard try item(previous) == S_IFDIR, try item(candidate) == S_IFDIR,
                  let receipt = try? JSONDecoder().decode(Cutover.self, from: Data(contentsOf: previous.appendingPathComponent(receiptName))),
                  receipt.path == root.path else {
                throw LibraryError.invalid("Choose a new retention directory.")
            }
            let other = try inode(candidate)
            if live == receipt.new, other == receipt.old {
                // Publication already happened. Never swap back over subsequent edits.
                _ = try LibrarySQLite(url: LibraryLayout.database(in: root), access: .readOnly)
                try LibraryLayout.synchronize(root.deletingLastPathComponent())
                try LibraryLayout.synchronize(previous)
                return receipt.report
            }
            guard live == receipt.old, other == receipt.new else {
                throw LibraryError.invalid("The interrupted migration no longer matches these directories.")
            }
            // A writer may have changed the original since interruption. Rebuild under lock.
            try files.moveItem(at: previous, to: previous.deletingLastPathComponent()
                .appendingPathComponent(".interrupted-\(UUID())"))
        }
        if LibraryLayout.usesSQLite(root) {
            let db = try LibrarySQLite(url: LibraryLayout.database(in: root), access: .upgrade)
            guard try db.rows("PRAGMA user_version", map: { $0.int(0) }).first != LibrarySQLite.schemaVersion else {
                throw LibraryError.invalid("This library is already using SQLite v3.")
            }
        }
        let work = previous.deletingLastPathComponent().appendingPathComponent(".cutover-\(UUID())")
        let report = try await run(from: root, to: work, sourceLocked: true)
        defer { try? files.removeItem(at: work) }
        let staged = work.appendingPathComponent("Library", isDirectory: true)
        // In-place upgrades retain local consent. Rehearsals and imported backups never inherit it.
        let consent = root.appendingPathComponent(LibraryMCPSettings.filename)
        if try item(consent) == S_IFREG {
            try files.copyItem(at: consent, to: staged.appendingPathComponent(LibraryMCPSettings.filename))
        }
        let receipt = Cutover(path: root.path, old: live, new: try inode(staged), report: report)
        try JSONEncoder().encode(receipt).write(to: work.appendingPathComponent(receiptName))
        try Task.checkCancellation()
        for name in [".library.lock", ".session.lock"] {
            let source = root.appendingPathComponent(name)
            let target = staged.appendingPathComponent(name)
            guard link(source.path, target.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        try LibraryLayout.synchronizeTree(work)
        guard renamex_np(work.path, previous.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try LibraryLayout.synchronize(previous.deletingLastPathComponent())
        // Publication and retention use one swap. Waiters on either path keep the same lock inodes.
        guard renamex_np(root.path, candidate.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try LibraryLayout.synchronize(root.deletingLastPathComponent())
        try LibraryLayout.synchronize(previous)
        return report
    }

    private struct Cutover: Codable {
        let path: String
        let old, new: UInt64
        let report: LibraryMigrationReport
    }

    private static func inode(_ url: URL) throws -> UInt64 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return info.st_ino
    }

    private static func run(from input: URL, to output: URL, sourceLocked: Bool) async throws -> LibraryMigrationReport {
        let source = input.standardizedFileURL.resolvingSymlinksInPath()
        let destination = try candidateDestination(output, outside: source)

        let files = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".lectern-rehearsal-\(UUID())", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }
        let (root, sourcePDFIdentities) = try prepareCopy(from: source, in: staging, sourceLocked: sourceLocked)
        if LibraryLayout.usesSQLite(root) {
            let index = root.appendingPathComponent("index")
            if try item(index) != nil { try files.removeItem(at: index) }
            let before = try inventory(root)
            try LibrarySQLite.upgradeStagedDatabase(in: root)
            let after = try inventory(root)
            guard before.filter({ $0.key != LibrarySQLite.filename }) == after.filter({ $0.key != LibrarySQLite.filename }) else {
                throw LibraryError.invalid("Assets changed while upgrading the staged database.")
            }
            _ = try LibrarySQLite.importSidecars(in: root)
            let store = LibraryStore(rootURL: root)
            try await store.recoverPendingExports()
            try await store.validateBackupLibrary()
            try files.removeItem(at: root.appendingPathComponent(".library.lock"))
            let db = try LibrarySQLite(url: LibraryLayout.database(in: root), access: .readOnly)
            let modules = try db.moduleIDs()
            let report = LibraryMigrationReport(modules: modules.count,
                lectures: try modules.reduce(0) { try $0 + db.lectureIDs(moduleID: $1).count },
                committedReviewEvents: try modules.reduce(0) { try $0 + db.reviewEventCount(moduleID: $1) },
                retainedAssets: try inventory(root).count - 1, recoveredPaths: [], ignoredJournalTailBytes: [:])
            return try publish(report, staging: staging, destination: destination)
        }
        let beforeRecovery = try inventory(root)
        let store = LibraryStore(rootURL: root)
        try await store.recoverPendingExports()
        try await store.validateBackupLibrary()
        let snapshot = try await store.migrationSnapshot()
        let afterRecovery = try inventory(root)
        let recovered = Set(beforeRecovery.keys).union(afterRecovery.keys).filter {
            beforeRecovery[$0] != afterRecovery[$0] && ($0 != ".library.lock") && ($0.split(separator: "/").last != "study.json") && !$0.contains(".corrupt-")
        }.sorted()

        let retained = afterRecovery.filter { !obsolete($0.key) }
        for path in afterRecovery.keys where obsolete(path) {
            try files.removeItem(at: root.appendingPathComponent(path))
        }
        guard try inventory(root) == retained else {
            throw LibraryError.invalid("The file-backed library assets changed during rehearsal.")
        }

        try LibraryLayout.moveModuleAssetsForSQLite(in: root)
        let candidate = LibraryLayout.database(in: root)
        var aliases: [String: (legacyIdentity: String, hash: String)] = [:]
        for (path, identity) in sourcePDFIdentities {
            if let hash = afterRecovery[path], hash == beforeRecovery[path] { aliases[path] = (identity, hash) }
        }
        try write(snapshot, to: candidate, aliases: aliases)
        let retired = try LibrarySQLite.importSidecars(in: root)
        let eventCount = try compare(snapshot, to: candidate)
        let report = LibraryMigrationReport(modules: snapshot.modules.count,
                                            lectures: snapshot.modules.reduce(0) { $0 + $1.lectures.count },
                                            committedReviewEvents: eventCount,
                                            retainedAssets: retained.count - retired,
                                            recoveredPaths: recovered,
                                            ignoredJournalTailBytes: snapshot.ignoredTailBytes)
        return try publish(report, staging: staging, destination: destination)
    }

    private static func publish(_ report: LibraryMigrationReport, staging: URL, destination: URL) throws -> LibraryMigrationReport {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: staging.appendingPathComponent("MigrationReport.json"), options: .atomic)
        try Task.checkCancellation()
        try LibraryLayout.synchronizeTree(staging)
        guard renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try LibraryLayout.synchronize(destination.deletingLastPathComponent())
        return report
    }

    private static func candidateDestination(_ output: URL, outside source: URL, allowExisting: Bool = false) throws -> URL {
        let destination = output.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(output.standardizedFileURL.lastPathComponent, isDirectory: true)
        guard destination.path != source.path && !destination.path.hasPrefix(source.path + "/") else {
            throw LibraryError.invalid("Choose a candidate directory outside the source library.")
        }
        guard try allowExisting || item(destination) == nil else {
            throw LibraryError.invalid("Choose a candidate directory that does not exist.")
        }

        return destination
    }

    private static func prepareCopy(from source: URL, in staging: URL, sourceLocked: Bool) throws -> (URL, [String: String]) {
        let files = FileManager.default
        let root = staging.appendingPathComponent("Library", isDirectory: true)
        var identities: [String: String] = [:]
        switch try item(source) {
        case S_IFDIR:
            try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let copy = {
                try copyDirectory(source, to: root, identities: &identities, excluding: [".library.lock", ".session.lock",
                                                                LibraryMCPSettings.filename, LibraryMCPActivity.directoryName])
            }
            if sourceLocked { try copy() }
            else { try withLegacyReadLock(source, copy) }
        case S_IFREG:
            let (payload, library, preferences) = try LibraryStore.extractLibraryBackup(from: source, in: staging)
            try files.moveItem(at: library, to: root)
            try files.moveItem(at: preferences, to: staging.appendingPathComponent("Preferences.plist"))
            try files.removeItem(at: payload.deletingLastPathComponent())
            try files.removeItem(at: staging.appendingPathComponent("Backup.zip"))
            for name in [LibraryMCPSettings.filename, LibraryMCPActivity.directoryName] {
                let local = root.appendingPathComponent(name)
                if try item(local) != nil { try files.removeItem(at: local) }
            }
        default:
            throw LibraryError.invalid("Choose a library folder or a Lectern backup ZIP.")
        }
        return (root, identities)
    }

    private static func withLegacyReadLock(_ root: URL, _ body: () throws -> Void) throws {
        let lock = root.appendingPathComponent(".library.lock")
        let descriptor = open(lock.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if descriptor < 0 && errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { if descriptor >= 0 { close(descriptor) } }
        if descriptor >= 0 {
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  flock(descriptor, LOCK_SH) == 0 else {
                throw LibraryError.unavailable("Cannot read-lock the legacy library.")
            }
        }
        try rejectPendingRestore(root)
        try body()
        if descriptor < 0, try item(lock) != nil {
            throw LibraryError.unavailable("The source library was opened while it was being copied. Rehearse a closed copy.")
        }
    }

    private static func rejectPendingRestore(_ root: URL) throws {
        let pending = root.deletingLastPathComponent().appendingPathComponent(".\(root.lastPathComponent)-backup-import")
        guard try item(pending) == nil else {
            throw LibraryError.unavailable("Finish the pending backup restore before rehearsing this library.")
        }
    }

    private static func copyDirectory(_ source: URL, to destination: URL,
            identities: inout [String: String], prefix: String = "", excluding: Set<String> = []) throws {
        let files = FileManager.default
        for child in try files.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
            where !excluding.contains(child.lastPathComponent) {
            let target = destination.appendingPathComponent(child.lastPathComponent)
            let path = prefix + child.lastPathComponent
            switch try item(child) {
            case S_IFDIR:
                try files.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                try copyDirectory(child, to: target, identities: &identities, prefix: path + "/")
            case S_IFREG:
                let components = path.split(separator: "/")
                if components.count == 5, components[0] == "Modules", components[2] == "Lectures",
                   components[4] == "source.pdf" {
                    identities[path] = try SourceSearchIndex.pdfIdentity(child)
                }
                try files.copyItem(at: child, to: target)
                try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            default:
                throw LibraryError.invalid("A legacy library may contain only regular files and directories.")
            }
        }
    }

    private static func inventory(_ root: URL, prefix: String = "") throws -> [String: String] {
        var result: [String: String] = [:]
        for child in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let path = prefix + child.lastPathComponent
            switch try item(child) {
            case S_IFDIR: result.merge(try inventory(child, prefix: path + "/")) { first, _ in first }
            case S_IFREG: result[path] = try LibraryLayout.assetHash(child)
            default: throw LibraryError.invalid("Unexpected file in staged library.")
            }
        }
        return result
    }

    private static func obsolete(_ path: String) -> Bool {
        let components = path.split(separator: "/")
        if components.first == "index" { return true }
        let filenames: [String]
        switch components.count {
        case 1: filenames = [".library.lock", ".session.lock", "study-preferences.json"]
        case 2 where components.first == "Exports": filenames = path.hasSuffix(".bak") ? [String(components[1])] : []
        case 3 where components.first == "Modules": filenames = ["module.json", "study-overrides.json", "study.json", "reviews.jsonl"]
        case 5 where components.first == "Modules" && components[2] == "Lectures": filenames = ["lecture.json"]
        default: return false
        }
        guard let last = components.last else { return false }
        return filenames.contains { last == $0 || last == $0 + ".bak" || last.hasPrefix($0 + ".corrupt-") }
    }

    private static func item(_ url: URL) throws -> mode_t? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info.st_mode & S_IFMT }
        if errno == ENOENT { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func write(_ snapshot: MigrationSnapshot, to candidate: URL,
                              aliases: [String: (legacyIdentity: String, hash: String)]) throws {
        let db = try LibrarySQLite(url: candidate, access: .create)
        try db.transaction {
            try db.savePreferences(snapshot.preferences)
            for record in snapshot.modules {
                try db.saveModuleSettings(record.module)
                for lecture in record.lectures {
                    try db.saveLecture(lecture)
                    let path = "Modules/\(record.module.id)/Lectures/\(lecture.id)/source.pdf"
                    if let alias = aliases[path] {
                        try db.saveMigratedPDFVersion(moduleID: record.module.id, lectureID: lecture.id,
                                                      legacyIdentity: alias.legacyIdentity, hash: alias.hash)
                    }
                }
                try db.saveModuleOrder(record.module)
                try db.saveOverrides(record.overrides, moduleID: record.module.id)
                try db.populateReviewHistory(record.committed, moduleID: record.module.id)
            }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: candidate.path)
    }

    private static func compare(_ snapshot: MigrationSnapshot, to candidate: URL) throws -> Int {
        let db = try LibrarySQLite(url: candidate, access: .readOnly)
        try db.validateIntegrity()
        guard try db.moduleIDs() == snapshot.modules.map(\.module.id).sorted(by: { $0.uuidString < $1.uuidString }),
              try db.preferences() == snapshot.preferences else {
            throw LibraryError.invalid("SQLite library settings differ from the legacy library.")
        }
        var eventCount = 0
        for record in snapshot.modules {
            let id = record.module.id
            let committed = try db.committedReviewHistory(moduleID: id)
            let rebuilt = try StudyJournal.replay(committed)
            let expected = try StudyJournal.replay(record.committed)
            let count = try StudyJournal.records(in: committed).count
            let stored = try db.projection(moduleID: id)
            guard try db.module(id) == record.module,
                  try db.overrides(moduleID: id) == record.overrides,
                  try record.module.lectureIDs.map({ try db.lecture(moduleID: id, id: $0) }) == record.lectures,
                  committed == record.committed, rebuilt == expected, stored?.state == expected, stored?.count == count else {
                throw LibraryError.invalid("SQLite records differ from the legacy library for module \(id).")
            }
            eventCount += count
        }
        return eventCount
    }
}

private struct MigrationSnapshot: Sendable {
    struct Record: Sendable {
        let module: Module
        let lectures: [Lecture]
        let overrides: StudyOverrides
        let committed: Data
    }

    let modules: [Record]
    let preferences: StudyPreferences
    let ignoredTailBytes: [String: Int]
}

extension LibraryStore {
    fileprivate func migrationSnapshot() throws -> MigrationSnapshot {
        let preferences = try studyPreferences()
        var tails: [String: Int] = [:]
        let records = try modules().map { module in
            let directory = moduleDirectory(module.id)
            let path = directory.appendingPathComponent(StudyJournal.journalName)
            let physical: Data
            do { physical = try Data(contentsOf: path) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { physical = Data() }
            let committed = StudyJournal.committedPrefix(of: physical)
            if physical.count != committed.count {
                tails["Modules/\(module.id)/\(StudyJournal.journalName)"] = physical.count - committed.count
            }
            let overrides: StudyOverrides = try readStudyPreferences(studyOverridesURL(in: directory)) ?? StudyOverrides()
            return MigrationSnapshot.Record(module: module, lectures: try lectureListUnlocked(in: module),
                                            overrides: overrides, committed: committed)
        }
        return MigrationSnapshot(modules: records, preferences: preferences, ignoredTailBytes: tails)
    }
}
