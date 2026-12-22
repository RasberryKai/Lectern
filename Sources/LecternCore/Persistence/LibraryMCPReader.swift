import Foundation
import Darwin

/// Explicit opt-in and scope for the local MCP reader. Missing or invalid settings fail closed.
public struct LibraryMCPSettings: Codable, Sendable {
    static let filename = ".mcp-connections.json"

    public var enabled: Bool
    public var moduleIDs: Set<UUID>
    public var pdfAccess: Bool
    public var moduleInstructionsAccess = false
    public var moduleSettingsWrites = false

    public init() {
        enabled = false
        moduleIDs = []
        pdfAccess = false
    }

    private enum CodingKeys: String, CodingKey { case enabled, moduleIDs, pdfAccess, moduleInstructionsAccess, moduleSettingsWrites }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        moduleIDs = try values.decode(Set<UUID>.self, forKey: .moduleIDs)
        pdfAccess = try values.decode(Bool.self, forKey: .pdfAccess)
        moduleInstructionsAccess = try values.decodeIfPresent(Bool.self, forKey: .moduleInstructionsAccess) ?? false
        moduleSettingsWrites = try values.decodeIfPresent(Bool.self, forKey: .moduleSettingsWrites) ?? false
    }

    public static func load(root: URL) throws -> Self {
        let url = root.appendingPathComponent(Self.filename)
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        try requireRegularNonSymlink(url)
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let decoded = try JSONDecoder().decode(Self.self, from: data)
            return decoded
        } catch {
            // Corrupt consent must never widen access.
            return Self()
        }
    }

    public func save(root: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        // Serialize revocation with settings patches, including their consent check.
        let fd = try LibraryMCPReader(root: root).acquireExclusiveLock(create: true)
        defer { close(fd) }
        let target = root.appendingPathComponent(Self.filename)
        if fm.fileExists(atPath: target.path) { try Self.requireRegularNonSymlink(target) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: target, options: .atomic)
        _ = chmod(target.path, S_IRUSR | S_IWUSR)
    }

    private static func requireRegularNonSymlink(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw LibraryError.unavailable("MCP settings are not a regular file.")
        }
    }
}

/// Reads committed library records without invoking LibraryStore recovery or repair paths.
public struct LibraryMCPReader {
    public let root: URL

    public init(root: URL) { self.root = root.standardizedFileURL.resolvingSymlinksInPath() }

    public func validateRootForLaunch() throws {
        try validateRoot(label: "Lectern library path \(root.path.debugDescription)")
    }

    public func withSnapshot<T>(moduleID: UUID? = nil,
        _ body: (LibraryMCPSettings, [Module], [Lecture], (UUID, UUID) throws -> URL?) throws -> T) throws -> T {
        try withStorageSnapshot(moduleID: moduleID) { settings, modules, lectures, _, pdf in
            try body(settings, modules, lectures, pdf)
        }
    }

    enum SnapshotStorage {
        case files([UUID: URL])
        case sqlite(LibrarySQLite)
    }

    typealias SnapshotBody<T> = (LibraryMCPSettings, [Module], [Lecture], SnapshotStorage,
                                 @escaping (UUID, UUID) throws -> URL?) throws -> T

    func withStorageSnapshot<T>(moduleID: UUID?, _ body: SnapshotBody<T>) throws -> T {
        try validateRoot(label: "The configured Lectern library")
        let descriptor = try acquireReadLock()
        defer { if descriptor >= 0 { _ = flock(descriptor, LOCK_UN); close(descriptor) } }
        try rejectPendingRecovery()

        let settings = try LibraryMCPSettings.load(root: root)
        guard settings.enabled else { return try body(settings, [], [], .files([:]), { _, _ in nil }) }
        if LibraryLayout.usesSQLite(root) {
            return try withSQLiteSnapshot(settings: settings, moduleID: moduleID, body)
        }
        let scope = settings.moduleIDs
        let moduleFolders = try directoryEntries(root.appendingPathComponent("Modules", isDirectory: true))
        var directories: [UUID: URL] = [:]
        var modules: [Module] = []
        var lectures: [Lecture] = []
        var identities = Set<String>()
        var seenModuleIDs = Set<UUID>()
        var seenLectureIDs = Set<String>()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        for folder in moduleFolders {
            guard let id = UUID(uuidString: folder.lastPathComponent), scope.contains(id), moduleID == nil || moduleID == id else { continue }
            guard seenModuleIDs.insert(id).inserted else { throw LibraryError.invalid("Duplicate module directory identity.") }
            let metadata = try readRegularJSON(folder.appendingPathComponent("module.json"), as: Module.self, decoder: decoder)
            guard metadata.id == id else { throw LibraryError.invalid("Module identity does not match its directory.") }
            guard !metadata.isArchived else { continue }
            var module = metadata
            let lectureRoot = folder.appendingPathComponent("Lectures", isDirectory: true)
            let lectureFolders = try directoryEntries(lectureRoot)
            var loaded: [Lecture] = []
            for lectureFolder in lectureFolders {
                guard let lectureID = UUID(uuidString: lectureFolder.lastPathComponent) else { continue }
                guard seenLectureIDs.insert("\(id.uuidString)/\(lectureID.uuidString)").inserted else {
                    throw LibraryError.invalid("Duplicate lecture directory identity.")
                }
                let pendingEdit = lectureFolder.appendingPathComponent(".pending-pdf-edit", isDirectory: true)
                var pendingInfo = stat()
                if lstat(pendingEdit.path, &pendingInfo) == 0 {
                    throw LibraryError.unavailable("A lecture PDF edit is being recovered in Lectern. Reopen Lectern before MCP access is available.")
                }
                let file = lectureFolder.appendingPathComponent("lecture.json")
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                let lecture = try readRegularJSON(file, as: Lecture.self, decoder: decoder)
                guard lecture.id == lectureID, lecture.moduleID == id else {
                    throw LibraryError.invalid("Lecture identity does not match its directory.")
                }
                guard lecture.schemaVersion == Lecture.currentSchemaVersion else { throw LibraryError.unsupportedSchema(lecture.schemaVersion) }
                if !lecture.isArchived { identities.insert("\(id.uuidString)/\(lecture.id.uuidString)") }
                loaded.append(lecture)
            }
            let ids = loaded.map(\.id)
            guard Set(metadata.lectureIDs).count == metadata.lectureIDs.count,
                  Set(metadata.lectureIDs).isSubset(of: Set(ids)) else {
                throw LibraryError.invalid("A module references duplicate or missing lecture metadata.")
            }
            module.lectureIDs += ids.filter { !module.lectureIDs.contains($0) }.sorted { $0.uuidString < $1.uuidString }
            let activeIDs = module.lectureIDs.filter { id in loaded.contains { $0.id == id && !$0.isArchived } }
            module.lectureSlots = module.resolvedLectureSlots(for: activeIDs)
            module.plannedLectureCount = max(module.plannedLectureCount, module.lectureSlots.values.max() ?? 0)
            let occupied = Set(module.lectureSlots.values)
            module.slotStatusOverrides = module.slotStatusOverrides.filter { !occupied.contains($0.key) }
            directories[id] = folder
            modules.append(module)
            lectures.append(contentsOf: loaded)
        }
        modules.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let pdf: (UUID, UUID) throws -> URL? = { requestedModule, requestedLecture in
            guard identities.contains("\(requestedModule.uuidString)/\(requestedLecture.uuidString)") else { return nil }
            let candidate = root.appendingPathComponent("Modules/\(requestedModule.uuidString)/Lectures/\(requestedLecture.uuidString)/source.pdf")
            guard Self.containedRegularFile(candidate, in: root) else { return nil }
            return candidate
        }
        return try body(settings, modules, lectures.map(Self.visibleLecture), .files(directories), pdf)
    }

    private func withSQLiteSnapshot<T>(settings: LibraryMCPSettings, moduleID: UUID?,
        _ body: SnapshotBody<T>) throws -> T {
        let database = LibraryLayout.database(in: root)
        var info = stat()
        if lstat(database.path, &info) != 0, errno == ENOENT {
            throw LibraryError.unavailable("The SQLite library is missing library.sqlite. Open Lectern to check the library.")
        }
        let db = try LibrarySQLite(url: database, access: .readOnly)
        let ids = try db.moduleIDs().filter { settings.moduleIDs.contains($0) && (moduleID == nil || moduleID == $0) }
        let modules = try ids.map { try db.module($0) }.filter { !$0.isArchived }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let lectures = try modules.flatMap { module in
            try module.lectureIDs.map { id in
                let source = LibraryLayout.source(in: root, moduleID: module.id, lectureID: id)
                let pending = source.deletingLastPathComponent().appendingPathComponent(".pending-pdf-edit")
                var info = stat()
                if lstat(pending.path, &info) == 0 {
                    throw LibraryError.unavailable("A lecture PDF edit must be recovered in Lectern before MCP access is available.")
                }
                return try db.lecture(moduleID: module.id, id: id)
            }
        }
        let active = Set(lectures.filter { !$0.isArchived }.map { "\($0.moduleID)/\($0.id)" })
        return try body(settings, modules, lectures.map(Self.visibleLecture), .sqlite(db)) { requestedModule, requestedLecture in
            guard active.contains("\(requestedModule)/\(requestedLecture)") else { return nil }
            let candidate = LibraryLayout.source(in: root, moduleID: requestedModule, lectureID: requestedLecture)
            return Self.containedRegularFile(candidate, in: root) ? candidate : nil
        }
    }

    private static func visibleLecture(_ lecture: Lecture) -> Lecture {
        var visible = lecture
        visible.cards.removeAll { $0.solve != nil }
        return visible
    }

    private func acquireReadLock() throws -> Int32 {
        let lockURL = root.appendingPathComponent(".library.lock")
        var info = stat()
        guard lstat(lockURL.path, &info) == 0 else { return -1 } // fixture or not-yet-initialized library
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw LibraryError.unavailable("Library lock is not a regular file.") }
        let fd = open(lockURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw LibraryError.unavailable("Cannot open library lock for reading.") }
        guard flock(fd, LOCK_SH) == 0 else { close(fd); throw LibraryError.unavailable("Cannot lock library for reading.") }
        return fd
    }

    func acquireExclusiveLock(create: Bool = false) throws -> Int32 {
        let path = root.appendingPathComponent(".library.lock").path
        let fd = open(path, O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | (create ? O_CREAT : 0), 0o600)
        guard fd >= 0 else { throw LibraryError.unavailable("Cannot open the library lock.") }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, flock(fd, LOCK_EX) == 0 else {
            close(fd)
            throw LibraryError.unavailable("Cannot lock the library for writing.")
        }
        return fd
    }

    func rejectPendingRecovery() throws {
        let sibling = root.deletingLastPathComponent().appendingPathComponent(".\(root.lastPathComponent)-backup-import", isDirectory: true)
        var info = stat()
        if lstat(sibling.path, &info) == 0 || errno != ENOENT {
            throw LibraryError.unavailable("A pending library restore must be completed in Lectern before MCP access is available.")
        }
    }

    private func validateRoot(label: String) throws {
        guard try Self.directoryExists(root, label: label) else {
            throw LibraryError.unavailable("\(label) does not exist.")
        }
    }

    private static func directoryExists(_ url: URL, label: String) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            let failure = errno
            if failure == ENOENT { return false }
            throw LibraryError.unavailable("Could not access \(label): \(String(cString: strerror(failure))).")
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return true
        case S_IFLNK: throw LibraryError.invalid("\(label) is a symbolic link. Choose a real directory.")
        case S_IFREG: throw LibraryError.invalid("\(label) is a file. Choose a directory.")
        default: throw LibraryError.invalid("\(label) must be a directory.")
        }
    }

    private func directoryEntries(_ url: URL) throws -> [URL] {
        guard try Self.directoryExists(url, label: "Library folder \(url.lastPathComponent.debugDescription)") else {
            return []
        }
        return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { entry in var child = stat(); return lstat(entry.path, &child) == 0 && (child.st_mode & S_IFMT) == S_IFDIR }
    }

    private func readRegularJSON<T: Decodable>(_ url: URL, as: T.Type, decoder: JSONDecoder) throws -> T {
        try Self.requireRegularNonSymlink(url)
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let version = object["schemaVersion"] as? Int, version != 1 {
            throw LibraryError.unsupportedSchema(version)
        }
        return try decoder.decode(T.self, from: data)
    }

    private static func requireRegularNonSymlink(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw LibraryError.invalid("Library metadata is not a regular file.")
        }
    }

    static func containedRegularFile(_ candidate: URL, in root: URL) -> Bool {
        let base = root.standardizedFileURL
        guard base.resolvingSymlinksInPath() == base else { return false }
        let target = candidate.standardizedFileURL
        guard target.path.hasPrefix(base.path + "/") else { return false }
        // Check every component to reject symlinks even when their target stays inside the root.
        var current = base
        for component in target.path.dropFirst(base.path.count + 1).split(separator: "/") {
            current.appendPathComponent(String(component))
            var info = stat()
            guard lstat(current.path, &info) == 0, (info.st_mode & S_IFMT) != S_IFLNK else { return false }
        }
        var info = stat()
        return lstat(target.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }
}
