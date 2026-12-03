import Foundation

/// A QA bundle never uses the production library, even when opened outside its launcher.
public enum QAFixture {
    private static let appNames = [
        "com.lectern.qa.a": "Lectern QA A.app",
        "com.lectern.qa.b": "Lectern QA B.app"
    ]

    public static let isQA = Bundle.main.bundleIdentifier.flatMap { appNames[$0] } != nil

    public static let root: URL? = {
        guard let identifier = Bundle.main.bundleIdentifier, let appName = appNames[identifier] else {
            return nil
        }
        let bundle = Bundle.main.bundleURL.standardizedFileURL
        let slot = String(identifier.suffix(1))
        guard getpid() == getpgrp(),
              bundle.lastPathComponent == appName,
              bundle.deletingLastPathComponent().lastPathComponent == slot,
              let path = ProcessInfo.processInfo.environment["LECTERN_QA_FIXTURE_ROOT"],
              path.hasPrefix("/") else {
            exitWithFixtureError()
        }

        let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        let token = root.lastPathComponent
        let leases = bundle.deletingLastPathComponent().appendingPathComponent("fixtures", isDirectory: true)
        guard token.count == 64, token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              root.deletingLastPathComponent().path == leases.path,
              [bundle.deletingLastPathComponent(), leases, root,
               root.appendingPathComponent("Library"), root.appendingPathComponent("Thumbnails"),
               root.appendingPathComponent("Logs")].allSatisfy(isPrivateDirectory) else {
            exitWithFixtureError()
        }
        return root
    }()

    private static func isPrivateDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 &&
            info.st_mode & S_IFMT == S_IFDIR && info.st_mode & 0o077 == 0 && info.st_uid == getuid() &&
            url.resolvingSymlinksInPath().path == url.path
    }

    private static func exitWithFixtureError() -> Never {
        FileHandle.standardError.write(Data("Lectern QA requires a valid fixture and a slot launcher. Use scripts/qa-slot.py run.\n".utf8))
        exit(78)
    }
}
