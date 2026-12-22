import Darwin
import Foundation

extension LibraryStore {
    /// Export the saved library tree and the app's preferences as a single ZIP.
    @concurrent public nonisolated func exportLibraryBackup(to destination: URL, preferences: Data) async throws {
        let files = FileManager.default
        let staging = try makeZIPStagingDirectory(for: destination)
        defer { try? files.removeItem(at: staging) }

        let snapshot = staging.appendingPathComponent("Lectern", isDirectory: true)
        let library = snapshot.appendingPathComponent("Library", isDirectory: true)
        try files.createDirectory(at: library, withIntermediateDirectories: true)
        try await copyLibraryForBackup(to: library)
        try preferences.write(to: snapshot.appendingPathComponent("Preferences.plist"))
        try publishZIP(of: snapshot, in: staging, to: destination, keepParent: true)
    }

    nonisolated func makeZIPStagingDirectory(for destination: URL) throws -> URL {
        try assertExternalDestination(destination)
        let files = FileManager.default
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: destination, create: true)
        do {
            try assertExternalDestination(staging)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)
            return staging
        } catch {
            try? files.removeItem(at: staging)
            throw error
        }
    }

    nonisolated func publishZIP(of payload: URL, in staging: URL, to destination: URL, keepParent: Bool) throws {
        try Task.checkCancellation()
        let zip = staging.appendingPathComponent("Export.zip")
        let archiver = Process()
        let errors = Pipe()
        archiver.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        archiver.arguments = ["-c", "-k", "--norsrc"] + (keepParent ? ["--keepParent"] : []) + [payload.path, zip.path]
        archiver.standardError = errors
        try archiver.run()
        let diagnostics = errors.fileHandleForReading.readDataToEndOfFile()
        archiver.waitUntilExit()
        guard archiver.terminationStatus == 0 else {
            let detail = String(decoding: diagnostics, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw LibraryError.unavailable(detail.isEmpty ? "Lectern couldn’t create the ZIP archive." : detail)
        }

        try Task.checkCancellation()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: zip.path)
        try assertExternalDestination(destination)
        // The staging directory is on the destination volume, so publication is atomic.
        guard rename(zip.path, destination.path) == 0 else {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path])
        }
    }

    private func copyLibraryForBackup(to destination: URL) throws {
        try locked(openRecords: false) {
            // Complete PDF publications before copying, and close the writer before taking the snapshot.
            try withSQLiteRecords {
                if sqlite != nil {
                    for module in try modulesUnlocked() { _ = try lectureListUnlocked(in: module) }
                }
            }
            let files = FileManager.default
            let entries = try files.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil)
            var localOnly = [".library.lock", ".session.lock", LibraryMCPSettings.filename, LibraryMCPActivity.directoryName]
            if LibraryLayout.usesSQLite(rootURL) { localOnly.append("index") }
            for entry in entries where !localOnly.contains(entry.lastPathComponent) {
                try files.copyItem(at: entry, to: destination.appendingPathComponent(entry.lastPathComponent))
            }
        }
    }
}
