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

    fileprivate func registration(command: String?, args: [String]?) -> LibraryMCPRegistration {
        guard let command, let args, args.count == 3,
              args[0] == "mcp-library", args[1] == "--root", args[2].hasPrefix("/") else {
            return .unreadable("The lectern entry needs an executable and mcp-library --root <absolute library path>.")
        }
        let configuredRoot = LibraryMCPReader(root: URL(fileURLWithPath: args[2], isDirectory: true)).root
        let currentRoot = LibraryMCPReader(root: URL(fileURLWithPath: root, isDirectory: true)).root
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: args[2], isDirectory: &isDirectory), isDirectory.boolValue,
              Self.sameDirectory(configuredRoot, currentRoot) else { return .outdated }
        guard Self.isExecutableFile(command) else { return .outdated }

        let target = URL(fileURLWithPath: command).resolvingSymlinksInPath()
        let macOS = target.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let bundle = contents.deletingLastPathComponent()
        let currentTarget = URL(fileURLWithPath: executable).resolvingSymlinksInPath()
        guard target.lastPathComponent == "lectern", macOS.lastPathComponent == "MacOS",
              contents.lastPathComponent == "Contents" else {
            return target.path == currentTarget.path ? .added : .outdated
        }
        switch Bundle(url: bundle)?.bundleIdentifier {
        case "com.lectern.mac":
            let helper = contents.appendingPathComponent("Helpers/LecternMCP.app", isDirectory: true)
            if Self.isHelper(helper) { return .added }
            // Some releases bundled a standalone CLI here before library MCP
            // existed. Only the CLI that supports this subcommand has this usage string.
            guard let binary = try? Data(contentsOf: target, options: .mappedIfSafe),
                  binary.range(of: Data("mcp-library --root PATH".utf8)) != nil else {
                return .outdated
            }
            return .added
        case "com.lectern.mac.mcp":
            return Self.isHelper(bundle) ? .added : .outdated
        default:
            return .outdated
        }
    }

    private static func isHelper(_ bundle: URL) -> Bool {
        Bundle(url: bundle)?.bundleIdentifier == "com.lectern.mac.mcp"
            && isExecutableFile(bundle.appendingPathComponent("Contents/MacOS/lectern").path)
    }

    private static func isExecutableFile(_ path: String) -> Bool {
        guard path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else { return false }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    private static func sameDirectory(_ lhs: URL, _ rhs: URL) -> Bool {
        if lhs.path == rhs.path { return true }
        guard let left = try? lhs.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
              let right = try? rhs.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier else { return false }
        return left.isEqual(right)
    }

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
    /// The entry points to an unavailable Lectern host or a different library.
    case outdated
    case disabled
    /// The configuration file or entry could not be read.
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
        switch clientName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "codex", "codex-mcp-client": .codex
        case "claude-ai", "claude desktop", "claude-desktop", "claude_desktop": .claudeDesktop
        default: nil
        }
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

    /// Reads the local stdio registration in the `[mcp_servers.lectern]` table.
    public static func registration(toml: String, launch: LibraryMCPLaunch) -> LibraryMCPRegistration {
        var inTable = false, found = false
        var command: String?, args: [String]?
        var pendingArray: String?
        var enabled = true
        var fields: Set<String> = []
        let invalid = LibraryMCPRegistration.unreadable("Codex's lectern entry has an invalid launch configuration.")
        for rawLine in toml.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if var pending = pendingArray {
                pending += "\n" + line
                if let parsed = parseStringArray(pending) {
                    args = parsed
                    pendingArray = nil
                } else {
                    pendingArray = pending
                }
                continue
            }
            if line.hasPrefix("[") {
                inTable = line.range(
                    of: #"^\[\s*(?:mcp_servers|"mcp_servers"|'mcp_servers')\s*\.\s*(?:lectern|"lectern"|'lectern')\s*\]\s*(?:#.*)?$"#,
                    options: .regularExpression
                ) != nil
                if inTable, found { return invalid }
                found = found || inTable
                continue
            }
            guard inTable else { continue }
            guard let equals = line.firstIndex(of: "=") else { return invalid }
            let rawKey = line[..<equals].trimmingCharacters(in: .whitespaces)
            let key = parseString(rawKey) ?? rawKey
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard fields.insert(key).inserted else { return invalid }
            switch key {
            case "command":
                guard let parsed = parseString(value) else { return invalid }
                command = parsed
            case "args":
                guard value.hasPrefix("[") else { return invalid }
                args = parseStringArray(value)
                if args == nil { pendingArray = value }
            case "enabled":
                switch value.prefix(while: { $0 != "#" }).trimmingCharacters(in: .whitespaces) {
                case "true": enabled = true
                case "false": enabled = false
                default: return invalid
                }
            case "url": return invalid
            default: break
            }
        }
        guard found else { return .notAdded }
        guard pendingArray == nil else { return invalid }
        let registration = launch.registration(command: command, args: args)
        return registration == .added && !enabled ? .disabled : registration
    }

    static func parseString(_ value: String) -> String? {
        let scanner = TOMLStringScanner(value)
        guard let value = scanner.string(), scanner.atEnd else { return nil }
        return value
    }

    static func parseStringArray(_ value: String) -> [String]? {
        let scanner = TOMLStringScanner(value)
        guard scanner.consume("[") else { return nil }
        var result: [String] = []
        while !scanner.consume("]") {
            guard let item = scanner.string() else { return nil }
            result.append(item)
            if scanner.consume("]") { return scanner.atEnd ? result : nil }
            guard scanner.consume(",") else { return nil }
        }
        return scanner.atEnd ? result : nil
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

/// Scans the strings, punctuation and comments used by Lectern's stdio launch line.
private final class TOMLStringScanner {
    private let characters: [Character]
    private var index = 0

    init(_ text: String) { characters = Array(text) }

    private func skipTrivia() {
        while index < characters.count {
            if characters[index].isWhitespace {
                index += 1
            } else if characters[index] == "#" {
                while index < characters.count, characters[index] != "\n" { index += 1 }
            } else {
                break
            }
        }
    }

    var atEnd: Bool {
        skipTrivia()
        return index == characters.count
    }

    func consume(_ character: Character) -> Bool {
        skipTrivia()
        guard index < characters.count, characters[index] == character else { return false }
        index += 1
        return true
    }

    func string() -> String? {
        skipTrivia()
        guard index < characters.count else { return nil }
        let quote = characters[index]
        guard quote == "\"" || quote == "'" else { return nil }
        index += 1
        var result = ""
        while index < characters.count {
            let character = characters[index]
            index += 1
            if character == quote { return result }
            guard !character.isNewline else { return nil }
            if quote == "\"", character == "\\", index < characters.count {
                let escaped = characters[index]
                index += 1
                switch escaped {
                case "n": result.append("\n")
                case "t": result.append("\t")
                case "b": result.append("\u{08}")
                case "f": result.append("\u{0c}")
                case "r": result.append("\r")
                case "\\": result.append("\\")
                case "\"": result.append("\"")
                case "u", "U":
                    let length = escaped == "u" ? 4 : 8
                    guard index + length <= characters.count,
                          let code = UInt32(String(characters[index..<index + length]), radix: 16),
                          let scalar = Unicode.Scalar(code) else { return nil }
                    result.unicodeScalars.append(scalar)
                    index += length
                default: return nil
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
        guard let rawServers = object["mcpServers"] else { return .notAdded }
        guard let servers = rawServers as? [String: Any] else {
            return .unreadable("Claude Desktop's mcpServers must be a JSON object.")
        }
        guard let rawEntry = servers[serverName] else { return .notAdded }
        guard let entry = rawEntry as? [String: Any] else {
            return .unreadable("Claude Desktop's lectern entry must be a JSON object.")
        }
        let command = entry["command"] as? String
        let args = entry["args"] as? [String]
        return launch.registration(command: command, args: args)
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

/// On-disk activity shared by the read-only helper and Settings.
public enum LibraryMCPActivity {
    public static let directoryName = ".mcp-activity"

    public struct History: Equatable, Sendable {
        public fileprivate(set) var lastReads: [LibraryMCPClient: Date] = [:]
        public fileprivate(set) var lastUnattributedRead: Date?
        public fileprivate(set) var lastLegacyCall: Date?

        public init() {}
    }

    private struct Receipt: Codable {
        let client: String
        let at: Date
    }

    public static func recordSuccess(client: LibraryMCPClient?, root: URL, now: Date = Date()) {
        let source = client?.rawValue ?? "unattributed"
        let directory = root.appendingPathComponent(directoryName, isDirectory: true)
        let url = directory.appendingPathComponent("success-\(source).json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        guard isActivityDirectory(directory) else { return }
        do {
            let data = try JSONEncoder().encode(Receipt(client: source, at: now))
            try data.write(to: url, options: .atomic)
        } catch {
            // A missing stamp only hides "Last read"; it must never fail a request.
        }
    }

    public static func history(root: URL) -> History {
        let directory = root.appendingPathComponent(directoryName, isDirectory: true)
        guard isActivityDirectory(directory) else { return History() }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        var result = History()
        for url in entries {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let data = try? Data(contentsOf: url) else { continue }
            if let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
               url.lastPathComponent == "success-\(receipt.client).json" {
                if let client = LibraryMCPClient(rawValue: receipt.client) {
                    result.lastReads[client] = receipt.at
                } else if receipt.client == "unattributed" {
                    result.lastUnattributedRead = receipt.at
                }
            } else if let legacy = try? JSONSerialization.jsonObject(with: data) as? [String: String],
                      legacy["client"] != nil, let raw = legacy["at"],
                      let date = ISO8601DateFormatter().date(from: raw),
                      result.lastLegacyCall.map({ date > $0 }) ?? true {
                // Older helpers stamped attempts before checking permission or success.
                result.lastLegacyCall = date
            }
        }
        return result
    }

    private static func isActivityDirectory(_ directory: URL) -> Bool {
        guard let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink == false
    }
}
