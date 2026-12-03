import Foundation

/// The `lectern mcp-library` launch line that MCP clients run.
public struct LibraryMCPLaunch: Equatable, Sendable {
    public let executable: String
    public let root: String

    public init(executable: String, root: String) {
        self.executable = executable
        self.root = root
    }

    public var arguments: [String] { ["mcp-library", "--root", root] }

    /// A single shell line for clients configured by hand.
    public var shellCommand: String { ([executable] + arguments).map(Self.shellQuote).joined(separator: " ") }

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Where a client's configuration stands relative to this Lectern.
public enum LibraryMCPRegistration: Equatable, Sendable {
    /// The client is not installed on this Mac.
    case clientMissing
    case notAdded
    case added
    /// A `lectern` entry exists but launches another executable or library.
    case outdated
    /// The configuration file exists but could not be read.
    case unreadable(String)
}

public enum LibraryMCPClient: String, CaseIterable, Sendable {
    case codex, claudeDesktop

    public var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claudeDesktop: "Claude Desktop"
        }
    }

    /// Matches the `clientInfo.name` an MCP client sends in `initialize`.
    public static func matching(clientName: String) -> Self? {
        let name = clientName.lowercased()
        if name.contains("codex") { return .codex }
        if name == "claude-ai" || name.contains("claude desktop") || name == "claude_desktop" { return .claudeDesktop }
        return nil
    }
}

// MARK: - Codex (~/.codex/config.toml, changed through the codex CLI)

public enum CodexMCPConfig {
    public static func configURL(environment: [String: String] = ProcessInfo.processInfo.environment,
                                 home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        if let custom = environment["CODEX_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
                .appendingPathComponent("config.toml")
        }
        return home.appendingPathComponent(".codex/config.toml")
    }

    public static func registration(configURL: URL, launch: LibraryMCPLaunch) -> LibraryMCPRegistration {
        guard FileManager.default.fileExists(atPath: configURL.path) else { return .notAdded }
        guard let text = try? String(contentsOf: configURL, encoding: .utf8) else {
            return .unreadable("Codex's config.toml could not be read.")
        }
        return registration(toml: text, launch: launch)
    }

    /// Reads only the `[mcp_servers.lectern]` table. Anything it cannot parse counts as outdated, so Update rewrites it.
    public static func registration(toml: String, launch: LibraryMCPLaunch) -> LibraryMCPRegistration {
        var inTable = false, found = false
        var command: String?, args: [String]?
        var pendingArray: String?
        for rawLine in toml.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if var pending = pendingArray {
                pending += "\n" + line
                if line.contains("]") { args = parseStringArray(pending); pendingArray = nil } else { pendingArray = pending }
                continue
            }
            if line.hasPrefix("[") {
                let header = line.replacingOccurrences(of: " ", with: "")
                inTable = ["[mcp_servers.lectern]", "[mcp_servers.\"lectern\"]", "[mcp_servers.'lectern']"].contains(header)
                found = found || inTable
                continue
            }
            guard inTable, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if key == "command" { command = parseString(value) }
            if key == "args" {
                if value.contains("]") { args = parseStringArray(value) } else { pendingArray = value }
            }
        }
        guard found else { return .notAdded }
        return command == launch.executable && args == launch.arguments ? .added : .outdated
    }

    static func parseString(_ value: String) -> String? {
        let scanner = TOMLStringScanner(value)
        return scanner.next()
    }

    static func parseStringArray(_ value: String) -> [String]? {
        guard let open = value.firstIndex(of: "["), let close = value.lastIndex(of: "]"), open < close else { return nil }
        let scanner = TOMLStringScanner(String(value[value.index(after: open)..<close]))
        var result: [String] = []
        while let item = scanner.next() { result.append(item) }
        return result
    }

    public static func addArguments(launch: LibraryMCPLaunch) -> [String] {
        ["mcp", "add", "lectern", "--", launch.executable] + launch.arguments
    }

    public static let removeArguments = ["mcp", "remove", "lectern"]

    /// Runs the user's codex CLI (their own CODEX_HOME, not Lectern's private one) and throws its error output on failure.
    public static func run(executable: URL, arguments: [String]) async throws {
        try await Task.detached {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            let errors = Pipe()
            process.standardError = errors
            try process.run()
            let output = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let detail = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw LibraryError.unavailable(detail.isEmpty ? "Codex exited with status \(process.terminationStatus)." : "Codex: \(String(detail.prefix(300)))")
            }
        }.value
    }
}

/// Scans TOML basic ("…") and literal ('…') strings in order, skipping everything between them.
private final class TOMLStringScanner {
    private let characters: [Character]
    private var index = 0

    init(_ text: String) { characters = Array(text) }

    func next() -> String? {
        while index < characters.count, characters[index] != "\"", characters[index] != "'" {
            if characters[index] == "#" {
                while index < characters.count, characters[index] != "\n" { index += 1 }
                continue
            }
            index += 1
        }
        guard index < characters.count else { return nil }
        let quote = characters[index]
        index += 1
        var result = ""
        while index < characters.count {
            let character = characters[index]
            index += 1
            if character == quote { return result }
            if quote == "\"", character == "\\", index < characters.count {
                let escaped = characters[index]
                index += 1
                switch escaped {
                case "n": result.append("\n")
                case "t": result.append("\t")
                case "\\": result.append("\\")
                case "\"": result.append("\"")
                case "u", "U":
                    let length = escaped == "u" ? 4 : 8
                    guard index + length <= characters.count,
                          let code = UInt32(String(characters[index..<index + length]), radix: 16),
                          let scalar = Unicode.Scalar(code) else { return nil }
                    result.unicodeScalars.append(scalar)
                    index += length
                default: result.append(escaped)
                }
            } else {
                result.append(character)
            }
        }
        return nil
    }
}

// MARK: - Claude Desktop (claude_desktop_config.json, edited in place)

public enum ClaudeDesktopMCPConfig {
    public static let serverName = "lectern"

    public static func supportDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/Claude", isDirectory: true)
    }

    public static func configURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        supportDirectory(home: home).appendingPathComponent("claude_desktop_config.json")
    }

    public static func isInstalled(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let files = FileManager.default
        return files.fileExists(atPath: supportDirectory(home: home).path)
            || files.fileExists(atPath: "/Applications/Claude.app")
            || files.fileExists(atPath: home.appendingPathComponent("Applications/Claude.app").path)
    }

    public static func registration(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                    launch: LibraryMCPLaunch) -> LibraryMCPRegistration {
        let url = configURL(home: home)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return isInstalled(home: home) ? .notAdded : .clientMissing
        }
        guard let data = try? Data(contentsOf: url) else { return .unreadable("Claude Desktop's config could not be read.") }
        return registration(data: data, launch: launch)
    }

    public static func registration(data: Data, launch: LibraryMCPLaunch) -> LibraryMCPRegistration {
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return .notAdded }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .unreadable("Claude Desktop's config is not valid JSON. Fix it in Claude Desktop, or copy the JSON instead.")
        }
        guard let servers = object["mcpServers"] as? [String: Any], let entry = servers[serverName] as? [String: Any] else {
            return .notAdded
        }
        let command = entry["command"] as? String
        let args = entry["args"] as? [String]
        return command == launch.executable && args == launch.arguments ? .added : .outdated
    }

    /// The `mcpServers` snippet for configuring by hand.
    public static func snippet(launch: LibraryMCPLaunch) -> String {
        let object: [String: Any] = ["mcpServers": [serverName: entry(launch)]]
        return string(object)
    }

    /// Adds or replaces only `mcpServers.lectern`, keeping every other key. The previous file is kept as a backup beside it.
    public static func install(launch: LibraryMCPLaunch, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        try edit(home: home) { servers in servers[serverName] = entry(launch) }
    }

    public static func uninstall(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        try edit(home: home) { servers in servers[serverName] = nil }
    }

    public static func backupURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        configURL(home: home).appendingPathExtension("lectern-backup")
    }

    private static func edit(home: URL, _ change: (inout [String: Any]) -> Void) throws {
        let files = FileManager.default
        let url = configURL(home: home)
        var object: [String: Any] = [:]
        if files.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            let blank = data.allSatisfy { $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }
            if !blank {
                guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw LibraryError.invalid("Claude Desktop's config is not valid JSON, so Lectern left it alone. Copy the JSON and add it by hand.")
                }
                object = parsed
            }
            let backup = backupURL(home: home)
            if files.fileExists(atPath: backup.path) { try files.removeItem(at: backup) }
            try files.copyItem(at: url, to: backup)
        } else {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        if object["mcpServers"] != nil, !(object["mcpServers"] is [String: Any]) {
            throw LibraryError.invalid("Claude Desktop's mcpServers is not an object, so Lectern left the config alone.")
        }
        var servers = object["mcpServers"] as? [String: Any] ?? [:]
        change(&servers)
        object["mcpServers"] = servers
        try Data((string(object) + "\n").utf8).write(to: url, options: .atomic)
    }

    private static func entry(_ launch: LibraryMCPLaunch) -> [String: Any] {
        ["command": launch.executable, "args": launch.arguments]
    }

    private static func string(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Last request per client

/// One small stamp file per client, written by `mcp-library` when it handles a tool call.
public enum LibraryMCPActivity {
    public static let directoryName = ".mcp-activity"
    private static let minimumInterval: TimeInterval = 20

    public static func record(clientName: String, root: URL, now: Date = Date()) {
        let slug = slug(clientName)
        guard !slug.isEmpty else { return }
        let directory = root.appendingPathComponent(directoryName, isDirectory: true)
        let url = directory.appendingPathComponent(slug)
        if let previous = date(at: url), now.timeIntervalSince(previous) < minimumInterval, previous <= now { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let payload = ["client": clientName, "at": ISO8601DateFormatter().string(from: now)]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            try data.write(to: url, options: .atomic)
        } catch {
            // A missing stamp only hides "Last read"; it must never fail a request.
        }
    }

    /// The newest request per known client.
    public static func lastRequests(root: URL) -> [LibraryMCPClient: Date] {
        let directory = root.appendingPathComponent(directoryName, isDirectory: true)
        let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var result: [LibraryMCPClient: Date] = [:]
        for url in entries {
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: String],
                  let name = object["client"], let client = LibraryMCPClient.matching(clientName: name),
                  let raw = object["at"], let date = ISO8601DateFormatter().date(from: raw) else { continue }
            if result[client].map({ date > $0 }) ?? true { result[client] = date }
        }
        return result
    }

    static func slug(_ name: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-_")
        let lowered = name.lowercased().map { allowed.contains($0) ? $0 : "-" }
        return String(String(lowered).trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(48))
    }

    private static func date(at url: URL) -> Date? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let raw = object["at"] else { return nil }
        return ISO8601DateFormatter().date(from: raw)
    }
}
