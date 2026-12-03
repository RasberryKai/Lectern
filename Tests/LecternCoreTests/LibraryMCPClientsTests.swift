import Foundation
import Testing
@testable import LecternCore

struct LibraryMCPClientsTests {
    private let launch = LibraryMCPLaunch(executable: "/Applications/Lectern.app/Contents/MacOS/lectern",
                                          root: "/Users/me/Library/Application Support/Lectern")

    @Test func codexTableIsDetectedAndCompared() {
        let added = """
        model = "gpt-5"

        [mcp_servers.other]
        command = "x"

        [mcp_servers.lectern]
        command = "/Applications/Lectern.app/Contents/MacOS/lectern"
        args = ["mcp-library", "--root", "/Users/me/Library/Application Support/Lectern"]
        """
        #expect(CodexMCPConfig.registration(toml: added, launch: launch) == .added)

        let multiline = """
        [mcp_servers."lectern"]
        command = '/Applications/Lectern.app/Contents/MacOS/lectern'
        args = [
          "mcp-library",
          "--root", # comment
          "/Users/me/Library/Application Support/Lectern",
        ]
        """
        #expect(CodexMCPConfig.registration(toml: multiline, launch: launch) == .added)

        let moved = added.replacingOccurrences(of: "/Applications/Lectern.app", with: "/Users/me/Downloads/Lectern.app")
        #expect(CodexMCPConfig.registration(toml: moved, launch: launch) == .outdated)
        #expect(CodexMCPConfig.registration(toml: "[mcp_servers.other]\ncommand = \"x\"", launch: launch) == .notAdded)
    }

    @Test func codexArgumentsAddTheLaunchLine() {
        #expect(CodexMCPConfig.addArguments(launch: launch) ==
                ["mcp", "add", "lectern", "--", launch.executable, "mcp-library", "--root", launch.root])
        #expect(launch.shellCommand.hasPrefix("'/Applications/Lectern.app/Contents/MacOS/lectern' 'mcp-library'"))
    }

    @Test func claudeDesktopInstallKeepsOtherEntriesAndBacksUp() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-mcp-home-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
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

        let moved = LibraryMCPLaunch(executable: "/tmp/lectern", root: launch.root)
        #expect(ClaudeDesktopMCPConfig.registration(home: home, launch: moved) == .outdated)

        try ClaudeDesktopMCPConfig.uninstall(home: home)
        #expect(ClaudeDesktopMCPConfig.registration(home: home, launch: launch) == .notAdded)
    }

    @Test func claudeDesktopLeavesInvalidJSONAlone() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-mcp-home-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = ClaudeDesktopMCPConfig.configURL(home: home)
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: config)
        if case .unreadable = ClaudeDesktopMCPConfig.registration(home: home, launch: launch) {} else { Issue.record("expected unreadable") }
        #expect(throws: LibraryError.self) { try ClaudeDesktopMCPConfig.install(launch: launch, home: home) }
        #expect(String(decoding: try Data(contentsOf: config), as: UTF8.self) == "{ not json")
    }

    @Test func activityStampsMapToClients() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-mcp-activity-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        LibraryMCPActivity.record(clientName: "codex-mcp-client", root: root, now: now)
        LibraryMCPActivity.record(clientName: "claude-ai", root: root, now: now.addingTimeInterval(-300))
        LibraryMCPActivity.record(clientName: "some editor", root: root, now: now)
        let reads = LibraryMCPActivity.lastRequests(root: root)
        #expect(reads[.codex] == now)
        #expect(reads[.claudeDesktop] == now.addingTimeInterval(-300))
        #expect(reads.count == 2)
        #expect(LibraryMCPActivity.slug("../Claude AI") == "claude-ai")
    }
}
