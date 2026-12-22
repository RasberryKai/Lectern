import Foundation

/// `v3` is the only active rule set. The older cases keep saved selections and backups readable.
public enum CardRulesPreset: String, Codable, Sendable, CaseIterable, Hashable {
    case v2
    case v2Solve
    case v3

    public var title: String {
        switch self {
        case .v2: "v2"
        case .v2Solve: "v2+solve"
        case .v3: "v3"
        }
    }

    public var filename: String {
        switch self {
        case .v2: "rules.md"
        case .v2Solve: "rules-v2-solve.md"
        case .v3: "rules-v3.md"
        }
    }
}

public struct CardRulesSelection: Equatable, Sendable {
    public let preset: CardRulesPreset
    public let rules: String

    public init(preset: CardRulesPreset, rules: String) {
        self.preset = preset
        self.rules = rules
    }
}

extension LibraryStore {
    /// Version 3 has its own file, so custom v2 rules stay on disk but are no longer sent.
    public func loadCardRules() throws -> CardRulesSelection {
        try locked { CardRulesSelection(preset: .v3, rules: try loadActiveRulesUnlocked()) }
    }

    public func loadRules() throws -> String {
        try loadCardRules().rules
    }

    @discardableResult
    public func saveRules(_ rules: String) throws -> String {
        try locked {
            let data = Data(rules.utf8)
            try data.write(to: rootURL.appendingPathComponent(CardRulesPreset.v3.filename), options: .atomic)
            return PromptBuilder.hash(data)
        }
    }

    static func validateCardRulesStorage(at rootURL: URL) throws {
        if LibraryLayout.usesSQLite(rootURL) {
            _ = try LibrarySQLite(url: LibraryLayout.database(in: rootURL), access: .readOnly).preset()
        } else { _ = try selectedCardRulesPreset(at: rootURL) }
        for preset in CardRulesPreset.allCases {
            let url = rootURL.appendingPathComponent(preset.filename)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                _ = try String(contentsOf: url, encoding: .utf8)
            } catch {
                throw LibraryError.invalid("The backup contains invalid card rules.")
            }
        }
    }

    private static func selectedCardRulesPreset(at rootURL: URL) throws -> CardRulesPreset {
        let url = rootURL.appendingPathComponent("card-rules-preset.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return .v2 }
        do {
            return try LibraryStore.decoder().decode(CardRulesPreset.self, from: Data(contentsOf: url))
        } catch {
            throw LibraryError.invalid("The saved card-rules preset is invalid.")
        }
    }

    private func loadActiveRulesUnlocked() throws -> String {
        let filename = CardRulesPreset.v3.filename
        let destination = rootURL.appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: destination.path) {
            return try String(contentsOf: destination, encoding: .utf8)
        }
        guard let bundled = Bundle.coreResources.url(forResource: filename, withExtension: nil) else {
            throw LibraryError.unavailable("Bundled card rules are missing.")
        }
        let rules = try String(contentsOf: bundled, encoding: .utf8)
        try Data(rules.utf8).write(to: destination, options: .atomic)
        return rules
    }
}
