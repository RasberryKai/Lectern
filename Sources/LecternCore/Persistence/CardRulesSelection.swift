import CryptoKit
import Foundation

public enum CardRulesPreset: String, Codable, Sendable, CaseIterable, Hashable {
    case v2
    case v2Solve

    public var title: String {
        switch self {
        case .v2: "v2"
        case .v2Solve: "v2+solve"
        }
    }

    public var filename: String {
        switch self {
        case .v2: "rules.md"
        case .v2Solve: "rules-v2-solve.md"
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
    private var cardRulesPresetURL: URL {
        rootURL.appendingPathComponent("card-rules-preset.json")
    }

    public func loadCardRules() throws -> CardRulesSelection {
        try locked {
            let preset = try selectedCardRulesPresetUnlocked()
            return CardRulesSelection(preset: preset, rules: try loadCardRulesUnlocked(for: preset))
        }
    }

    @discardableResult
    public func selectCardRulesPreset(_ preset: CardRulesPreset) throws -> CardRulesSelection {
        try locked {
            // Resolve the target before publishing the selection. A missing or malformed target
            // must leave the currently selected preset untouched.
            let rules = try loadCardRulesUnlocked(for: preset)
            if let sqlite { try sqlite.savePreset(preset) }
            else { try LibraryStore.encoder().encode(preset).write(to: cardRulesPresetURL, options: .atomic) }
            return CardRulesSelection(preset: preset, rules: rules)
        }
    }

    /// Compatibility API used by existing generation paths; always returns the active preset.
    public func loadRules() throws -> String {
        try loadCardRules().rules
    }

    /// Saves to the active preset unless an explicit preset is supplied.
    @discardableResult
    public func saveRules(_ rules: String, for preset: CardRulesPreset? = nil) throws -> String {
        try locked {
            let target = try preset ?? selectedCardRulesPresetUnlocked()
            let data = Data(rules.utf8)
            try data.write(to: rootURL.appendingPathComponent(target.filename), options: .atomic)
            return Self.rulesHash(data)
        }
    }

    private func selectedCardRulesPresetUnlocked() throws -> CardRulesPreset {
        if let sqlite { return try sqlite.preset() }
        return try Self.selectedCardRulesPreset(at: rootURL)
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

    private func loadCardRulesUnlocked(for preset: CardRulesPreset) throws -> String {
        let destination = rootURL.appendingPathComponent(preset.filename)
        if FileManager.default.fileExists(atPath: destination.path) {
            let saved = try String(contentsOf: destination, encoding: .utf8)
            if preset != .v2 || Self.rulesHash(Data(saved.utf8)) != Self.legacyV1RulesHash {
                return saved
            }
        }

        let resource = URL(fileURLWithPath: preset.filename)
        guard let bundled = Bundle.module.url(forResource: resource.deletingPathExtension().lastPathComponent,
                                              withExtension: resource.pathExtension) else {
            throw LibraryError.unavailable("Bundled rules are missing for \(preset.title).")
        }
        let rules = try String(contentsOf: bundled, encoding: .utf8)
        try Data(rules.utf8).write(to: destination, options: .atomic)
        return rules
    }

    private static let legacyV1RulesHash = "5ec4304f730f073861f07f663660a6a551b02a093069d5dde66245f443180fa1"

    private static func rulesHash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
