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

    @Test func versionThreeReplacesOlderRulesWithoutDeletingThem() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        for preset in [CardRulesPreset.v2, .v2Solve] {
            try Data("custom \(preset.title)".utf8).write(to: root.appendingPathComponent(preset.filename))
        }
        try JSONEncoder().encode(CardRulesPreset.v2Solve).write(to: root.appendingPathComponent("card-rules-preset.json"))
        let store = LibraryStore(rootURL: root)

        let initial = try await store.loadCardRules()
        #expect(initial.preset == .v3)
        #expect(initial.rules.hasPrefix("# Lectern card rules v3\n"))
        #expect(!initial.rules.localizedCaseInsensitiveContains("solve"))
        #expect(try Data(contentsOf: root.appendingPathComponent("rules-v3.md")) == Data(initial.rules.utf8))

        _ = try await store.saveRules("custom v3")
        #expect(try await LibraryStore(rootURL: root).loadRules() == "custom v3")
        for preset in [CardRulesPreset.v2, .v2Solve] {
            #expect(try String(contentsOf: root.appendingPathComponent(preset.filename), encoding: .utf8) == "custom \(preset.title)")
        }
    }

    @Test func fullBackupKeepsActiveAndOlderRules() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("lectern-card-rules-backup-\(UUID())", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }

        let sourceRoot = folder.appendingPathComponent("Source", isDirectory: true)
        let source = LibraryStore(rootURL: sourceRoot)
        _ = try await source.saveRules("custom v3")
        try Data("custom solve".utf8).write(to: sourceRoot.appendingPathComponent(CardRulesPreset.v2Solve.filename))
        try JSONEncoder().encode(CardRulesPreset.v2Solve).write(to: sourceRoot.appendingPathComponent("card-rules-preset.json"))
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
        #expect(try await restored.loadCardRules() == CardRulesSelection(preset: .v3, rules: "custom v3"))
        #expect(try String(contentsOf: root.appendingPathComponent(CardRulesPreset.v2Solve.filename), encoding: .utf8) == "custom solve")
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
