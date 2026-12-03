import CryptoKit
import Darwin
import Foundation

enum LibraryLayout {
    static func database(in root: URL) -> URL {
        root.appendingPathComponent(LibrarySQLite.filename)
    }

    /// Check for the item itself so malformed files or symlinks don't select the legacy reader.
    static func usesSQLite(_ root: URL) -> Bool {
        var info = stat()
        if lstat(database(in: root).path, &info) == 0 { return true }
        // A missing SQLite file in a converted library is an error, not permission to write legacy records.
        return lstat(root.appendingPathComponent("Modules").path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    static func moduleAssets(in root: URL) -> URL {
        root.appendingPathComponent(usesSQLite(root) ? "Assets/Modules" : "Modules", isDirectory: true)
    }

    static func source(in root: URL, moduleID: UUID, lectureID: UUID) -> URL {
        moduleAssets(in: root).appendingPathComponent("\(moduleID)/Lectures/\(lectureID)/source.pdf")
    }

    struct ManagedJob {
        let root: URL
        let moduleID: UUID
        let lectureID: UUID

        init?(_ jobDirectory: URL) {
            let jobs = jobDirectory.deletingLastPathComponent()
            let lecture = jobs.deletingLastPathComponent()
            let lectures = lecture.deletingLastPathComponent()
            let module = lectures.deletingLastPathComponent()
            let modules = module.deletingLastPathComponent()
            let parent = modules.deletingLastPathComponent()
            guard UUID(uuidString: jobDirectory.lastPathComponent) != nil, jobs.lastPathComponent == "jobs",
                  lectures.lastPathComponent == "Lectures", modules.lastPathComponent == "Modules",
                  let moduleID = UUID(uuidString: module.lastPathComponent),
                  let lectureID = UUID(uuidString: lecture.lastPathComponent) else { return nil }
            let candidate = parent.deletingLastPathComponent()
            root = parent.lastPathComponent == "Assets" && LibraryLayout.usesSQLite(candidate) ? candidate : parent
            self.moduleID = moduleID
            self.lectureID = lectureID
        }
    }

    /// An older executable cannot enumerate or create module and lecture records here.
    static func moveModuleAssetsForSQLite(in root: URL) throws {
        let files = FileManager.default
        let legacy = root.appendingPathComponent("Modules")
        let assets = root.appendingPathComponent("Assets", isDirectory: true)
        try files.createDirectory(at: assets, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let target = assets.appendingPathComponent("Modules", isDirectory: true)
        if files.fileExists(atPath: legacy.path) {
            try files.moveItem(at: legacy, to: target)
        } else {
            try files.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try Data("Lectern SQLite library. Open with a version of Lectern that supports SQLite.\n".utf8)
            .write(to: legacy, options: [.withoutOverwriting])
    }

    static func assetHash(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var digest = SHA256()
        while let block = try file.read(upToCount: 1_048_576), !block.isEmpty { digest.update(data: block) }
        return "sha256:" + digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func synchronize(_ url: URL) throws {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func synchronizeTree(_ url: URL) throws {
        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                try synchronizeTree(child)
            }
        }
        try synchronize(url)
    }
}
