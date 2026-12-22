import Foundation

/// Keep the untouched database before changing its schema.
/// PDFs and other assets are not part of the upgrade and stay where they are.
enum LibraryUpgradeBackup {
    /// Next to the library, so ZIP exports and restores don't include it.
    static func directory(for root: URL) -> URL {
        root.deletingLastPathComponent().appendingPathComponent("Upgrade Backups", isDirectory: true)
    }

    /// Caller holds the library lock. Returns only once a verified copy is on disk.
    @discardableResult static func save(root: URL) throws -> URL {
        do {
            return try write(root: root)
        } catch {
            throw LibraryError.unavailable("Lectern couldn’t back up the library before upgrading it, so nothing was changed. \(error.localizedDescription)")
        }
    }

    private static func write(root: URL) throws -> URL {
        let files = FileManager.default
        let source = LibraryLayout.database(in: root)
        let hash = try LibraryLayout.assetHash(source)
        let folder = directory(for: root)
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Named by content: retrying a failed upgrade reuses its backup instead of adding another.
        let db = try LibrarySQLite(url: source, access: .upgrade)
        try db.validateIntegrity()
        guard let version = try db.rows("PRAGMA user_version", map: { $0.int(0) }).first else {
            throw LibraryError.invalid("Missing database version.")
        }
        let name = "library-schema-\(version)-\(hash.dropFirst("sha256:".count).prefix(12)).sqlite"
        let backup = folder.appendingPathComponent(name)
        if files.fileExists(atPath: backup.path), try LibraryLayout.assetHash(backup) == hash { return backup }

        let partial = folder.appendingPathComponent(".\(UUID().uuidString).partial")
        defer { try? files.removeItem(at: partial) }
        try files.copyItem(at: source, to: partial)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: partial.path)
        guard try LibraryLayout.assetHash(partial) == hash else {
            throw LibraryError.invalid("The copy doesn’t match the library.")
        }
        try LibraryLayout.synchronize(partial)
        guard rename(partial.path, backup.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try LibraryLayout.synchronize(folder)
        return backup
    }
}
