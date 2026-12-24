import Foundation

/// A separately signed preview must not inherit the installed app's library,
/// even when launched from a shell with a production library override.
package enum PreviewStorage {
    package static let identifier = "com.lectern.preview.skills"

    static func directory(identifier: String?, support: URL) -> URL? {
        if identifier == "com.lectern.preview.practice-screen" {
            return support.appendingPathComponent("Lectern Practice Screen Preview", isDirectory: true)
        }
        guard identifier == Self.identifier else { return nil }
        return support.appendingPathComponent("Lectern Skills Preview", isDirectory: true)
    }

    package static let root: URL? = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        guard let base = directory(identifier: Bundle.main.bundleIdentifier, support: support) else { return nil }
        for name in ["", "Library", "Logs", "Thumbnails", "Codex"] {
            let path = name.isEmpty ? base : base.appendingPathComponent(name, isDirectory: true)
            guard path.standardizedFileURL.path == path.resolvingSymlinksInPath().path else {
                FileHandle.standardError.write(Data("Lectern preview requires a separate data directory.\n".utf8))
                exit(78)
            }
        }
        return base
    }()
}
