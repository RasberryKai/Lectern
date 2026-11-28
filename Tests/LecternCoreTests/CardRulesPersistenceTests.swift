import Foundation
import Testing
@testable import LecternCore

struct CardRulesPersistenceTests {
    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-card-rules-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func preferences(_ appearance: String) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["lectern.appearance": appearance], format: .xml, options: 0)
    }

    @Test func presetsKeepIndependentCustomRulesAndReloadTheActiveSelection() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)

        let initial = try await store.loadCardRules()
        #expect(initial.preset == .v2)
        #expect(initial.preset.title == "v2")
        #expect(initial.preset.filename == "rules.md")
        #expect(CardRulesPreset.v2Solve.title == "v2+solve")
        #expect(CardRulesPreset.v2Solve.filename == "rules-v2-solve.md")
        #expect(try await store.loadRules() == initial.rules)
        #expect(try Data(contentsOf: root.appendingPathComponent("rules.md")) == Data(initial.rules.utf8))

        _ = try await store.saveRules("custom v2")
        _ = try await store.saveRules("custom solve", for: .v2Solve)
        let selected = try await store.selectCardRulesPreset(.v2Solve)
        #expect(selected == CardRulesSelection(preset: .v2Solve, rules: "custom solve"))
        #expect(try await store.loadRules() == "custom solve")

        let reopened = LibraryStore(rootURL: root)
        #expect(try await reopened.loadCardRules() == selected)
        _ = try await reopened.saveRules("edited active solve")
        #expect(try await reopened.selectCardRulesPreset(.v2).rules == "custom v2")
        #expect(try await reopened.selectCardRulesPreset(.v2Solve).rules == "edited active solve")
    }

    @Test func invalidTargetDoesNotChangeThePersistedSelection() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        _ = try await store.selectCardRulesPreset(.v2)
        try Data([0xFF]).write(to: root.appendingPathComponent(CardRulesPreset.v2Solve.filename))

        await #expect(throws: (any Error).self) {
            try await store.selectCardRulesPreset(.v2Solve)
        }
        #expect(try await store.loadCardRules().preset == .v2)
    }

    @Test func fullBackupKeepsBothRuleFilesAndSelectedPreset() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("lectern-card-rules-backup-\(UUID())", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }

        let source = LibraryStore(rootURL: folder.appendingPathComponent("Source", isDirectory: true))
        _ = try await source.saveRules("custom v2")
        _ = try await source.saveRules("custom solve", for: .v2Solve)
        _ = try await source.selectCardRulesPreset(.v2Solve)
        let archive = folder.appendingPathComponent("Lectern Backup.zip")
        let importedPreferences = try preferences("Dark")
        try await source.exportLibraryBackup(to: archive, preferences: importedPreferences)

        let root = folder.appendingPathComponent("Current", isDirectory: true)
        let restored = LibraryStore(rootURL: root)
        let sessionLock = try LibrarySessionLock(rootURL: root)
        defer { withExtendedLifetime(sessionLock) {} }
        try await restored.stageLibraryBackupImport(from: archive)
        let result = try #require(try await restored.restorePendingLibraryBackup(previousPreferences: preferences("Light")))
        #expect(result.preferences == importedPreferences)
        #expect(try await restored.loadCardRules() == CardRulesSelection(preset: .v2Solve, rules: "custom solve"))
        #expect(try await restored.selectCardRulesPreset(.v2).rules == "custom v2")
        try await restored.finishPendingLibraryBackupImport()
    }

    @Test func backupImportRejectsMalformedPresetMetadata() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("lectern-card-rules-invalid-backup-\(UUID())", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }

        let sourceRoot = folder.appendingPathComponent("Source", isDirectory: true)
        try files.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        try Data("not a preset".utf8).write(to: sourceRoot.appendingPathComponent("card-rules-preset.json"))
        let source = LibraryStore(rootURL: sourceRoot)
        let archive = folder.appendingPathComponent("Invalid.zip")
        try await source.exportLibraryBackup(to: archive, preferences: preferences("Dark"))

        let destination = LibraryStore(rootURL: folder.appendingPathComponent("Current", isDirectory: true))
        await #expect(throws: LibraryError.self) {
            try await destination.stageLibraryBackupImport(from: archive)
        }
    }
}
