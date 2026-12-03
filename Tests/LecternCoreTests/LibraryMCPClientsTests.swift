import Foundation
import Testing
@testable import LecternCore

struct LibraryMCPClientsTests {
    @Test func installedCopyAndBuildCanUseTheSameLibrary() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let installed = try fixture.makeApp(at: "Applications/Lectern.app", withHelper: true)
        let build = try fixture.makeApp(at: ".build/Lectern.app", withHelper: true)
        let libraryAlias = fixture.directory.appendingPathComponent("Library Alias")
        try FileManager.default.createSymbolicLink(at: libraryAlias, withDestinationURL: fixture.library)
        let launcherAlias = fixture.directory.appendingPathComponent("Launcher Alias")
        try FileManager.default.createSymbolicLink(at: launcherAlias, withDestinationURL: installed.launcher)
        let preferred = fixture.launch(build.launcher)
        let codex = fixture.directory.appendingPathComponent("codex.toml")

        try """
        [mcp_servers."lectern"] # local config
        command = '\(launcherAlias.path)'
        args = [
          "mcp-library",
          "--root", # comment
          "\(libraryAlias.path)/./",
        ]
        """.write(to: codex, atomically: true, encoding: .utf8)
        #expect(CodexMCPConfig.registration(configURL: codex, launch: preferred) == .added)

        try ClaudeDesktopMCPConfig.install(launch: fixture.launch(installed.helper), home: fixture.directory)
        #expect(ClaudeDesktopMCPConfig.registration(home: fixture.directory, launch: preferred) == .added)

        let legacy = try fixture.makeApp(at: "Old Install/Lectern.app", withHelper: false)
        #expect(CodexMCPConfig.registration(toml: codexEntry(fixture.launch(legacy.launcher)), launch: preferred) == .added)
        #expect(CodexMCPConfig.registration(toml: codexEntry(fixture.launch(build.launcher)),
                                            launch: fixture.launch(installed.launcher)) == .added)
    }

    @Test func missingHostsBrokenLaunchersAndDifferentLibrariesStillNeedAttention() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let installed = try fixture.makeApp(at: "Applications/Lectern.app", withHelper: true)
        let preferred = fixture.launch(installed.launcher)
        let beforeLibraryMCP = try fixture.makeApp(at: "Pre-MCP/Lectern.app", withHelper: false, supportsLibraryMCP: false)
        #expect(CodexMCPConfig.registration(toml: codexEntry(fixture.launch(beforeLibraryMCP.launcher)),
                                            launch: preferred) == .outdated)
        let otherLibrary = fixture.directory.appendingPathComponent("Other Library")
        try FileManager.default.createDirectory(at: otherLibrary, withIntermediateDirectories: false)
        let wrongLibrary = LibraryMCPLaunch(executable: installed.launcher.path, root: otherLibrary.path)
        let missingLibrary = LibraryMCPLaunch(executable: installed.launcher.path, root: otherLibrary.path + "-moved")
        let foreign = fixture.directory.appendingPathComponent("Foreign Tool")
        try fixture.makeExecutable(foreign, contents: "#!/bin/sh\n")
        for configured in [wrongLibrary, missingLibrary, fixture.launch(foreign)] {
            #expect(CodexMCPConfig.registration(toml: codexEntry(configured), launch: preferred) == .outdated)
            let json = Data(ClaudeDesktopMCPConfig.snippet(launch: configured).utf8)
            #expect(ClaudeDesktopMCPConfig.registration(data: json, launch: preferred) == .outdated)
        }

        try FileManager.default.removeItem(at: installed.helper)
        #expect(CodexMCPConfig.registration(toml: codexEntry(preferred), launch: preferred) == .outdated)
        let missingHelper = Data(ClaudeDesktopMCPConfig.snippet(launch: fixture.launch(installed.helper)).utf8)
        #expect(ClaudeDesktopMCPConfig.registration(data: missingHelper, launch: preferred) == .outdated)
        try FileManager.default.removeItem(at: installed.launcher)
        #expect(CodexMCPConfig.registration(toml: codexEntry(preferred), launch: preferred) == .outdated)
    }

    @Test func missingInvalidAndDisabledEntriesStayDistinct() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let build = try fixture.makeApp(at: ".build/Lectern.app", withHelper: true)
        let launch = fixture.launch(build.launcher)
        let entry = codexEntry(launch)
        #expect(CodexMCPConfig.registration(toml: "[mcp_servers.other]\ncommand = \"x\"", launch: launch) == .notAdded)
        let similarlyNamed = entry.replacingOccurrences(of: "[mcp_servers.lectern]", with: "[mcp_servers.\"lect ern\"]")
        #expect(CodexMCPConfig.registration(toml: similarlyNamed, launch: launch) == .notAdded)
        #expect(CodexMCPConfig.registration(toml: entry + "\nenabled = false", launch: launch) == .disabled)
        for invalid in [entry + "\nargs = []", entry + "\nurl = \"https://example.com\"", String(entry.dropLast()) + ", 123]"] {
            if case .unreadable = CodexMCPConfig.registration(toml: invalid, launch: launch) {} else {
                Issue.record("Expected an invalid Codex entry")
            }
        }
        let empty = Data(#"{"mcpServers":{}}"#.utf8)
        #expect(ClaudeDesktopMCPConfig.registration(data: empty, launch: launch) == .notAdded)
        let invalid = Data(#"{"mcpServers":{"lectern":true}}"#.utf8)
        if case .unreadable = ClaudeDesktopMCPConfig.registration(data: invalid, launch: launch) {} else {
            Issue.record("Expected an invalid Claude Desktop entry")
        }
    }

    @Test func codexArgumentsAddTheLaunchLine() {
        let launch = LibraryMCPLaunch(executable: "/Applications/Lectern.app/Contents/MacOS/lectern", root: "/Library")
        #expect(CodexMCPConfig.addArguments(launch: launch) ==
                ["mcp", "add", "lectern", "--", launch.executable, "mcp-library", "--root", launch.root])
        #expect(launch.shellCommand.hasPrefix("'/Applications/Lectern.app/Contents/MacOS/lectern' 'mcp-library'"))
    }

    @Test func claudeDesktopInstallKeepsOtherEntriesAndBacksUp() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let build = try fixture.makeApp(at: ".build/Lectern.app", withHelper: true)
        let launch = fixture.launch(build.launcher)
        let home = fixture.directory
        let config = ClaudeDesktopMCPConfig.configURL(home: home)
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = #"{"globalShortcut":"Cmd+Space","mcpServers":{"files":{"command":"npx","args":["fs"]}}}"#
        try Data(original.utf8).write(to: config)
        #expect(ClaudeDesktopMCPConfig.registration(home: home, launch: launch) == .notAdded)

        try ClaudeDesktopMCPConfig.install(launch: launch, home: home)
        #expect(ClaudeDesktopMCPConfig.registration(home: home, launch: launch) == .added)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any])
        #expect(object["globalShortcut"] as? String == "Cmd+Space")
        let servers = try #require(object["mcpServers"] as? [String: Any])
        #expect(servers["files"] != nil)
        #expect(String(decoding: try Data(contentsOf: ClaudeDesktopMCPConfig.backupURL(home: home)), as: UTF8.self) == original)

        try ClaudeDesktopMCPConfig.uninstall(home: home)
        #expect(ClaudeDesktopMCPConfig.registration(home: home, launch: launch) == .notAdded)
    }

    @Test func claudeDesktopLeavesInvalidJSONAlone() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let home = fixture.directory
        let launch = fixture.launch(home.appendingPathComponent("lectern"))
        let config = ClaudeDesktopMCPConfig.configURL(home: home)
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: config)
        if case .unreadable = ClaudeDesktopMCPConfig.registration(home: home, launch: launch) {} else { Issue.record("expected unreadable") }
        #expect(throws: LibraryError.self) { try ClaudeDesktopMCPConfig.install(launch: launch, home: home) }
        #expect(String(decoding: try Data(contentsOf: config), as: UTF8.self) == "{ not json")
    }

    @Test func activityDistinguishesAttributedUnattributedAndLegacyCalls() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let root = fixture.library
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let older = now.addingTimeInterval(-300)
        LibraryMCPActivity.recordSuccess(client: .codex, root: root, now: now)
        LibraryMCPActivity.recordSuccess(client: .claudeDesktop, root: root, now: older)
        LibraryMCPActivity.recordSuccess(client: nil, root: root, now: older)
        let legacy = root.appendingPathComponent(".mcp-activity/codex-mcp-client")
        let legacyDate = now.addingTimeInterval(30)
        let isoDate = ISO8601DateFormatter().string(from: legacyDate)
        try Data("""
        {"client":"codex-mcp-client","at":"\(isoDate)"}
        """.utf8).write(to: legacy)
        let history = LibraryMCPActivity.history(root: root.resolvingSymlinksInPath())
        #expect(history.lastReads == [.codex: now, .claudeDesktop: older])
        #expect(history.lastUnattributedRead == older)
        #expect(history.lastLegacyCall == legacyDate)
        #expect(LibraryMCPClient.matching(clientName: "codex-mcp-client") == .codex)
        #expect(LibraryMCPClient.matching(clientName: "claude-ai") == .claudeDesktop)
        #expect(LibraryMCPClient.matching(clientName: "Claude Code") == nil)
        #expect(LibraryMCPClient.matching(clientName: "proxy-for-codex") == nil)
    }

    @Test func activityIgnoresAReceiptDirectoryPointingOutsideTheLibrary() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let external = fixture.directory.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: false)
        let activity = fixture.library.appendingPathComponent(LibraryMCPActivity.directoryName)
        try FileManager.default.createSymbolicLink(at: activity, withDestinationURL: external)

        LibraryMCPActivity.recordSuccess(client: .codex, root: fixture.library)
        #expect(try FileManager.default.contentsOfDirectory(atPath: external.path).isEmpty)
        #expect(LibraryMCPActivity.history(root: fixture.library) == .init())
    }

    private func codexEntry(_ launch: LibraryMCPLaunch) -> String {
        """
        [mcp_servers.lectern]
        command = '\(launch.executable)'
        args = ["mcp-library", "--root", '\(launch.root)']
        """
    }
}

private struct Fixture {
    let directory: URL
    let library: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-mcp-\(UUID())", isDirectory: true)
        library = directory.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    }

    func launch(_ executable: URL) -> LibraryMCPLaunch {
        LibraryMCPLaunch(executable: executable.path, root: library.path)
    }

    func makeApp(at subpath: String, withHelper: Bool, supportsLibraryMCP: Bool = true) throws -> (launcher: URL, helper: URL) {
        let app = directory.appendingPathComponent(subpath, isDirectory: true)
        let helperApp = app.appendingPathComponent("Contents/Helpers/LecternMCP.app", isDirectory: true)
        let launcher = app.appendingPathComponent("Contents/MacOS/lectern")
        let helper = helperApp.appendingPathComponent("Contents/MacOS/lectern")
        let marker = !withHelper && supportsLibraryMCP ? "# mcp-library --root PATH" : ""
        try makeExecutable(launcher, contents: "#!/bin/sh\n\(marker)\n")
        try writeInfo(for: app, identifier: "com.lectern.mac", executable: "LecternApp")
        if withHelper {
            try makeExecutable(helper, contents: "#!/bin/sh\n")
            try writeInfo(for: helperApp, identifier: "com.lectern.mac.mcp", executable: "lectern")
        }
        return (launcher, helper)
    }

    private func writeInfo(for app: URL, identifier: String, executable: String) throws {
        let metadata = ["CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL", "CFBundleExecutable": executable]
        let data = try PropertyListEncoder().encode(metadata)
        try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
    }

    func makeExecutable(_ url: URL, contents: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}
