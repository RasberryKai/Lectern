import Darwin
import Foundation
import os

/// A display projection with no slide notes, cards, chat messages, or review history.
public struct LectureRowSummary: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let moduleID: UUID
    public let name: String
    public let isArchived: Bool
    public let pageCount: Int
    public let pdfRevision: UUID?
    public let approvedCardCount: Int
    public let activeCardCount: Int
    public let progress: LectureProgress
    public let runningGenerationIDs: [UUID]
    let hasRunningJobs: Bool

    var estimatedBytes: Int {
        let reasons = progress.preparationReasons.reduce(0) { count, reason in
            switch reason {
            case .generateMissingCoverage(let pages): count + pages.count * MemoryLayout<Int>.stride
            case .waitingForJobs(let ids): count + ids.count * MemoryLayout<UUID>.stride
            default: count
            }
        }
        return MemoryLayout<Self>.stride + MemoryLayout<EntryOverhead>.stride + name.utf8.count
            + reasons + runningGenerationIDs.count * MemoryLayout<UUID>.stride
    }

    private typealias EntryOverhead = (URL, LibraryRowCache.FileVersion, Int)

    init(_ lecture: Lecture) {
        id = lecture.id
        moduleID = lecture.moduleID
        name = lecture.name
        isArchived = lecture.isArchived
        pageCount = lecture.pageCount
        pdfRevision = lecture.pdfLayoutRevision
        approvedCardCount = lecture.cards.filter({ $0.isVisibleFlashcard }).count { $0.verdict == .good }
        activeCardCount = lecture.cards.count { $0.isVisibleFlashcard }
        progress = DashboardBuilder.lectureProgress(lecture)
        runningGenerationIDs = lecture.jobs.filter { $0.runsCardCreation && $0.state == .running }.map(\.id)
        hasRunningJobs = lecture.jobs.contains { $0.state == .running }
    }
}

public struct LibraryRowsSnapshot: Equatable, Sendable {
    public let modules: [Module]
    public let rowsByModule: [UUID: [LectureRowSummary]]
    public let dashboard: DashboardSnapshot
}

/// The JSON adapter can reuse validated projections across reads in this process.
/// Atomic replacements change the inode. ctime also detects in-place external edits.
struct LibraryRowCache {
    struct FileVersion: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let changeSeconds: Int
        let changeNanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            changeSeconds = info.st_ctimespec.tv_sec
            changeNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private struct Entry {
        let version: FileVersion
        let row: LectureRowSummary
    }

    private var entries: [URL: Entry] = [:]
    private var recentlyUsed: [URL] = []
    private let capacity = 512
    private let byteLimit = 8 * 1024 * 1024
    private(set) var residentBytes = 0
    private(set) var hits = 0
    private(set) var decodes = 0
    private(set) var evictions = 0

    mutating func recordDecode() { decodes += 1 }

    mutating func get(_ url: URL, version: FileVersion) -> LectureRowSummary? {
        guard let entry = entries[url], entry.version == version else { return nil }
        hits += 1
        touch(url)
        return entry.row
    }

    mutating func put(_ row: LectureRowSummary, at url: URL, version: FileVersion) {
        let size = row.estimatedBytes
        guard size <= byteLimit else { return }
        if let old = entries.updateValue(Entry(version: version, row: row), forKey: url) {
            residentBytes -= old.row.estimatedBytes
        }
        residentBytes += size
        touch(url)
        while recentlyUsed.count > capacity || residentBytes > byteLimit {
            if let evicted = entries.removeValue(forKey: recentlyUsed.removeFirst()) {
                residentBytes -= evicted.row.estimatedBytes
                evictions += 1
            }
        }
    }

    private mutating func touch(_ url: URL) {
        recentlyUsed.removeAll { $0 == url }
        recentlyUsed.append(url)
    }
}

extension LibraryStore {
    private static let rowsPerformance = OSSignposter(subsystem: "com.lectern.mac", category: "Responsiveness")

    public func libraryRows(now: Date = Date(), timeZone: TimeZone = .current) throws -> LibraryRowsSnapshot {
        let signposter = Self.rowsPerformance
        let interval = signposter.beginInterval("Read library rows", id: signposter.makeSignpostID())
        let decodesBefore = libraryRowCache.decodes
        let hitsBefore = libraryRowCache.hits
        let evictionsBefore = libraryRowCache.evictions
        defer {
            let decodes = libraryRowCache.decodes - decodesBefore
            let hits = libraryRowCache.hits - hitsBefore
            let evictions = libraryRowCache.evictions - evictionsBefore
            let bytes = libraryRowCache.residentBytes
            signposter.endInterval("Read library rows", interval,
                                  "decoded=\(decodes) hits=\(hits) evictions=\(evictions) retainedBytes=\(bytes)")
        }
        return try locked {
            var modules: [Module] = []
            var rowsByModule: [UUID: [LectureRowSummary]] = [:]
            for id in try moduleIDsUnlocked() {
                let rows = try lectureFiles(id).map { try libraryRowUnlocked(moduleID: id, lectureID: $0) }
                let module = try sqlite?.module(id) ?? reconcileModule(id, rows: rows)
                let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
                rowsByModule[id] = module.lectureIDs.compactMap { byID[$0] }
                modules.append(module)
            }
            modules.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let progress = rowsByModule.mapValues { $0.filter { !$0.isArchived }.map(\.progress) }
            let dashboard = DashboardBuilder.build(modules: modules, activeProgressByModule: progress,
                                                   now: now, timeZone: timeZone)
            return LibraryRowsSnapshot(modules: modules, rowsByModule: rowsByModule, dashboard: dashboard)
        }
    }

    func libraryRowUnlocked(moduleID: UUID, lectureID: UUID) throws -> LectureRowSummary {
        let directory = lectureDirectory(moduleID, lectureID)
        let key = directory.appendingPathComponent("lecture.json")
        try finishPDFEdit(in: directory)
        // The SQLite adapter requires a rollback journal and opens the database under the
        // advisory lock. In this mode, commits and restore replacements change the main file.
        let versionURL = sqlite == nil ? key : LibraryLayout.database(in: rootURL)
        // Recovery can change this lecture inside the transaction before the main file changes.
        let canCache = completedPDFEdits.isEmpty
        let version = canCache ? LibraryRowCache.FileVersion(versionURL) : nil
        if let version, let cached = libraryRowCache.get(key, version: version) { return cached }
        libraryRowCache.recordDecode()
        let lecture = try readLecture(moduleID, lectureID)
        let row = LectureRowSummary(lecture)
        if let version, LibraryRowCache.FileVersion(versionURL) == version {
            libraryRowCache.put(row, at: key, version: version)
        }
        return row
    }
}
