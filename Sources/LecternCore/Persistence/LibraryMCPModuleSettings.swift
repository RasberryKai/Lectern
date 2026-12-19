import CryptoKit
import Darwin
import Foundation

extension LibraryMCPReader {
    /// Call outside withSnapshot. Instruction text is user data, gated separately from study settings.
    public func moduleSettings(moduleID: UUID) throws -> [String: Any] {
        try withSnapshot(moduleID: moduleID) { consent, modules, _, _ in
            guard let module = modules.first(where: { $0.id == moduleID }) else {
                throw LibraryError.unavailable("Module unavailable or not shared.")
            }
            if LibraryLayout.usesSQLite(root) {
                let db = try LibrarySQLite(url: LibraryLayout.database(in: root), access: .readOnly)
                return try ModuleSettingsSnapshot(module: module, preferences: db.preferences(),
                    overrides: db.overrides(moduleID: moduleID), consent: consent).response()
            }

            // Read only committed legacy records. Never fall back to a backup or repair the store.
            func legacy<T: Decodable>(_ path: String, fallback: T) throws -> T {
                let url = root.appendingPathComponent(path)
                var info = stat()
                if lstat(url.path, &info) != 0, errno == ENOENT,
                   lstat(url.appendingPathExtension("bak").path, &info) != 0, errno == ENOENT { return fallback }
                guard Self.containedRegularFile(url, in: root) else {
                    throw LibraryError.unavailable("Open Lectern to check the study settings.")
                }
                return try LibraryStore.decoder().decode(T.self, from: Data(contentsOf: url))
            }
            var readOnly = consent
            readOnly.moduleSettingsWrites = false
            return try ModuleSettingsSnapshot(module: module,
                preferences: legacy("study-preferences.json", fallback: StudyPreferences()),
                overrides: legacy("Modules/\(moduleID)/study-overrides.json", fallback: StudyOverrides()),
                consent: readOnly).response()
        }
    }

    public func patchModuleSettings(moduleID: UUID, expectedRevision: String, patch: [String: Any]) throws -> [String: Any] {
        let descriptor = try acquireExclusiveLock()
        defer { close(descriptor) }
        try rejectPendingRecovery()
        let consent = try LibraryMCPSettings.load(root: root)
        guard consent.enabled, consent.moduleIDs.contains(moduleID), consent.moduleSettingsWrites else {
            throw LibraryError.unavailable("Module settings edits are disabled or the module is not shared.")
        }
        let database = LibraryLayout.database(in: root)
        guard Self.containedRegularFile(database, in: root) else {
            throw LibraryError.unavailable("Editing module settings requires an existing SQLite library.")
        }
        let db = try LibrarySQLite(url: database, access: .readWrite)
        return try db.transaction {
            let module = try db.module(moduleID)
            guard !module.isArchived else { throw LibraryError.unavailable("Module unavailable or not shared.") }
            for id in module.lectureIDs {
                let pending = LibraryLayout.source(in: root, moduleID: moduleID, lectureID: id)
                    .deletingLastPathComponent().appendingPathComponent(".pending-pdf-edit")
                var info = stat()
                guard lstat(pending.path, &info) != 0, errno == ENOENT else {
                    throw LibraryError.unavailable("Open Lectern to complete a pending PDF edit.")
                }
            }
            var snapshot = try ModuleSettingsSnapshot(module: module, preferences: db.preferences(),
                overrides: db.overrides(moduleID: moduleID), consent: consent)
            guard try snapshot.revision() == expectedRevision else {
                throw LibraryError.invalid("Module settings changed. Read them again before editing.")
            }
            guard !patch.isEmpty, Set(patch.keys).isSubset(of: ["instructions", "studyOverrides"]) else {
                throw LibraryError.invalid("Specify instructions or studyOverrides only.")
            }
            if let instructions = patch["instructions"] {
                guard consent.moduleInstructionsAccess, let text = instructions as? String else {
                    throw LibraryError.invalid("Editing instructions requires shared module instructions and a string.")
                }
                snapshot.module.instructions = text
            }
            if let study = patch["studyOverrides"] {
                guard let edits = study as? [String: Any], !edits.isEmpty else {
                    throw LibraryError.invalid("Specify at least one study override.")
                }
                try snapshot.overrides.applyMCPPatch(edits)
            }
            let response = try snapshot.response()
            if patch["instructions"] != nil {
                try db.execute("UPDATE modules SET instructions = ? WHERE id = ?",
                               [.text(snapshot.module.instructions), .text(moduleID.uuidString)])
            }
            if patch["studyOverrides"] != nil {
                try db.saveOverrides(snapshot.overrides, moduleID: moduleID)
            }
            return response
        }
    }
}

private struct ModuleSettingsSnapshot {
    var module: Module
    let preferences: StudyPreferences
    var overrides: StudyOverrides
    let consent: LibraryMCPSettings

    func revision() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        struct Revision: Encodable {
            let id: UUID
            let instructions: String?
            let defaults: StudyConfiguration
            let overrides: StudyOverrides
        }
        let data = try encoder.encode(Revision(id: module.id,
            instructions: consent.moduleInstructionsAccess ? module.instructions : nil,
            defaults: preferences.defaults, overrides: overrides))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func response() throws -> [String: Any] {
        try preferences.validated()
        let effective = overrides.applying(to: preferences.defaults)
        try effective.validated()
        var result: [String: Any] = [
            "moduleID": module.id.uuidString, "revision": try revision(),
            "canWrite": consent.moduleSettingsWrites, "instructionsShared": consent.moduleInstructionsAccess,
            "studyOverrides": overrides.mcpValues, "effectiveStudy": StudyOverrides(effective).mcpValues
        ]
        if consent.moduleInstructionsAccess {
            result["instructions"] = module.instructions
            result["instructionsContentType"] = "user_data"
        }
        return result
    }
}

extension LibraryMCPReader {
    public static var moduleSettingsPatchSchema: [String: Any] {
        let properties = Dictionary(uniqueKeysWithValues: StudyField.all.map { ($0.name, $0.schema) })
        let study: [String: Any] = [
            "type": "object", "properties": properties, "minProperties": 1, "additionalProperties": false,
            "description": "Set individual module study overrides. Use null to inherit the app default."
        ]
        return [
            "type": "object", "minProperties": 1, "additionalProperties": false,
            "properties": ["instructions": ["type": "string"], "studyOverrides": study]
        ]
    }
}

private extension StudyOverrides {
    init(_ effective: StudyConfiguration) {
        self.init()
        for field in StudyField.all { field.copyEffective(&self, effective) }
    }

    var mcpValues: [String: Any] {
        var values: [String: Any] = [:]
        for field in StudyField.all { values[field.name] = field.read(self) }
        return values
    }

    mutating func applyMCPPatch(_ patch: [String: Any]) throws {
        let fields = StudyField.all
        for (name, value) in patch {
            guard let field = fields.first(where: { $0.name == name }) else {
                throw LibraryError.invalid("Unknown study override.")
            }
            try field.write(&self, value)
        }
    }
}

/// Keep each supported wire value, its schema and its domain key path together.
/// Domain validation still runs on the complete effective configuration before commit.
private struct StudyField {
    typealias Schema = [String: Any]
    let name: String
    let schema: Schema
    let read: (StudyOverrides) -> Any?
    let write: (inout StudyOverrides, Any) throws -> Void
    let copyEffective: (inout StudyOverrides, StudyConfiguration) -> Void

    init<T>(_ name: String, _ key: WritableKeyPath<StudyOverrides, T?>, _ effective: KeyPath<StudyConfiguration, T>,
            _ choices: [Schema], encode: @escaping (T) -> Any = { $0 }, decode: @escaping (Any) -> T?) {
        self.name = name
        schema = ["anyOf": choices + [["type": "null"]]]
        read = { $0[keyPath: key].map(encode) }
        copyEffective = { $0[keyPath: key] = $1[keyPath: effective] }
        write = { overrides, value in
            if value is NSNull { overrides[keyPath: key] = nil }
            else if let parsed = decode(value) { overrides[keyPath: key] = parsed }
            else { throw LibraryError.invalid("Invalid value for \(name).") }
        }
    }

    static func int(_ value: Any) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: number)
    }

    static func argument(_ value: Any, _ name: String) -> Int? {
        guard let object = value as? Schema, object.count == 1, let raw = object[name] else { return nil }
        return int(raw)
    }

    static func integer(_ min: Int, _ max: Int = Int.max) -> Schema {
        ["type": "integer", "minimum": min, "maximum": max]
    }

    static func object(_ name: String, max: Int = Int.max) -> Schema {
        ["type": "object", "properties": [name: integer(1, max)], "required": [name], "additionalProperties": false]
    }

    static func flag(_ name: String, _ key: WritableKeyPath<StudyOverrides, Bool?>,
                     _ effective: KeyPath<StudyConfiguration, Bool>) -> Self {
        Self(name, key, effective, [["type": "boolean"]]) { value in
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }
    }

    static func choice<T: CaseIterable & RawRepresentable>(_ name: String, _ key: WritableKeyPath<StudyOverrides, T?>,
        _ effective: KeyPath<StudyConfiguration, T>) -> Self where T.RawValue == String {
        Self(name, key, effective, [["type": "string", "enum": T.allCases.map(\.rawValue)]],
             encode: { $0.rawValue }, decode: { ($0 as? String).flatMap(T.init(rawValue:)) })
    }

    static func first(_ name: String, _ key: WritableKeyPath<StudyOverrides, StudyFirstCorrect?>,
                      _ effective: KeyPath<StudyConfiguration, StudyFirstCorrect>) -> Self {
        Self(name, key, effective, [["const": "startSpacedReviews"], object("repeatAfter", max: 60)], encode: {
            if case .repeatAfter(let minutes) = $0 { return ["repeatAfter": minutes] }
            return "startSpacedReviews"
        }, decode: {
            if $0 as? String == "startSpacedReviews" { return .startSpacedReviews }
            return argument($0, "repeatAfter").map(StudyFirstCorrect.repeatAfter)
        })
    }

    static var all: [StudyField] {
        [
            Self("newCardLimit", \.newCardLimit, \.newCardLimit, [integer(0)], decode: int),
            Self("desiredRetention", \.desiredRetention, \.desiredRetention, [integer(80, 97)], decode: int),
            first("flipFirstCorrect", \.flipFirstCorrect, \.flipFirstCorrect),
            first("solveFirstCorrect", \.solveFirstCorrect, \.solveFirstCorrect),
            flag("retryAfterMiss", \.retryAfterMiss, \.retryAfterMiss),
            Self("newRetryMinutes", \.newRetryMinutes, \.newRetryMinutes, [integer(1, 60)], decode: int),
            Self("establishedRetryMinutes", \.establishedRetryMinutes, \.establishedRetryMinutes, [integer(1, 60)], decode: int),
            Self("maximumInterval", \.maximumInterval, \.maximumInterval, [["const": "automatic"], object("days", max: 36500)], encode: {
                if case .days(let days) = $0 { return ["days": days] }
                return "automatic"
            }, decode: {
                if $0 as? String == "automatic" { return .automatic }
                return argument($0, "days").map(StudyIntervalLimit.days)
            }),
            flag("spreadReviewDates", \.spreadReviewDates, \.spreadReviewDates),
            choice("cardTypes", \.cardTypes, \.session.cardTypes),
            choice("queueOrder", \.queueOrder, \.session.queueOrder),
            choice("newCardOrder", \.newCardOrder, \.session.newCardOrder),
            flag("spaceRelatedCards", \.spaceRelatedCards, \.session.spaceRelatedCards),
            Self("stop", \.stop, \.session.stop, [["const": "complete"], object("cards"), object("minutes")], encode: {
                switch $0 {
                case .complete: return "complete"
                case .minutes(let n): return ["minutes": n]
                case .cards(let n): return ["cards": n]
                }
            }, decode: {
                if $0 as? String == "complete" { return .complete }
                if let n = argument($0, "minutes") { return .minutes(n) }
                return argument($0, "cards").map(StudyStop.cards)
            })
        ]
    }
}
