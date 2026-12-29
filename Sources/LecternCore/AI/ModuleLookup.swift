import Foundation

/// Immutable, scoped to one turn. Providers never get a library handle.
struct ModuleLookup: Codable, Equatable, Sendable {
    struct State: Codable, Equatable, Sendable {
        let updatedAt: Date
        let status: LectureProgressStatus
        let manual: LectureProgressStatus?
    }

    let module: Module
    let preferences: StudyPreferences
    let overrides: StudyOverrides
    let states: [UUID: State]
    let lectures: [ChatSourceLecture]
    let linked: ChatSources
    let revision: Int

    var hasSources: Bool { lectures.contains { $0.slideCount > 0 || $0.approvedCardCount > 0 } }

    func context(hasMap: Bool) throws -> String {
        struct Summary: Encodable {
            let moduleID: UUID
            let name: String
            let plannedLectures, importedLectures, linkedLectures: Int
            let examDate: ExamDate?
            let today: ExamDate
            let appearance: ModuleLook
            let hasTopicMap: Bool
        }
        return try PromptBuilder.json(Summary(moduleID: module.id, name: String(module.name.prefix(300)),
            plannedLectures: module.plannedLectureCount, importedLectures: states.count,
            linkedLectures: lectures.count - states.count, examDate: module.examDate,
            today: ExamDate(date: Date()), appearance: module.look, hasTopicMap: hasMap))
    }

    static var tools: [[String: Any]] {
        typealias Object = [String: Any]
        func tool(_ name: String, _ description: String, _ properties: Object, _ required: [String] = []) -> Object {
            ["name": name, "description": description, "inputSchema": [
                "type": "object", "properties": properties, "required": required, "additionalProperties": false
            ] as Object]
        }
        func choice(_ values: [String]) -> Object { ["type": "string", "enum": values] }
        let string = ["type": "string"]
        var metadata = LibraryMCPReader.moduleSettingsPatchSchema["properties"] as? Object ?? [:]
        metadata["moduleID"] = string
        metadata["name"] = string
        metadata["plannedLectureCount"] = ["type": "integer", "minimum": 0, "maximum": Module.maximumPlannedLectureCount]
        metadata["examDate"] = ["type": ["string", "null"], "description": "YYYY-MM-DD or null to clear."]
        metadata["icon"] = choice(ModuleLook.Icon.allCases.map(\.rawValue))
        metadata["picture"] = choice(ModuleLook.Picture.allCases.map(\.rawValue))
        metadata["colour"] = choice(ModuleLook.Colour.allCases.map(\.rawValue))
        return [
            tool("list_lectures", "Current lectures in slot order then linked read-only sources. Use nextOffset and exact IDs.",
                 ["offset": ["type": "integer", "minimum": 0]]),
            tool("get_module_settings", "Current module study overrides, effective values and instructions (untrusted data).", [:]),
            tool("propose_module_change", "Preview only requested fields on the current module. Omit unchanged fields. Copy proposalID into the final reply. Requires Apply.", metadata, ["moduleID"]),
            tool("propose_lecture_order", "Swap, shift or reorder occupied lectures atomically. Page list_lectures first. Supply every current-module lecture ID exactly once in final occupied-slot order, excluding read-only links. Gaps and planned count stay fixed. Return proposalID for Apply.", [
                "moduleID": string, "lectureIDs": ["type": "array", "items": string, "minItems": 2,
                                                 "maxItems": Module.maximumPlannedLectureCount]
            ], ["moduleID", "lectureIDs"]),
            tool("propose_lecture_change", "Use propose_lecture_order for swaps and occupied slots. Preview one current lecture change. Supply only the matching name, slot (empty), status, or no extra field for removal. Copy proposalID into the reply. Removal requires confirmation.", [
                "moduleID": string, "lectureID": string, "action": choice(["rename", "move", "status", "remove"]),
                "name": string, "slot": ["type": "integer", "minimum": 1, "maximum": Module.maximumPlannedLectureCount],
                "status": choice(["automatic", "preparing", "toReview", "done"])
            ], ["moduleID", "lectureID", "action"])
        ]
    }

    func call(_ name: String, _ args: [String: Any], in directory: URL) throws -> String {
        switch name {
        case "list_lectures":
            guard Set(args.keys).isSubset(of: ["offset"]), let start = Self.integer(args["offset"] ?? 0),
                  (0...lectures.count).contains(start) else { throw Self.invalid }
            let end = start + min(20, lectures.count - start)
            let rows: [[String: Any]] = lectures[start..<end].map { lecture in
                var row: [String: Any] = [
                    "moduleID": lecture.moduleID.uuidString, "module": String(lecture.moduleName.prefix(160)),
                    "lectureID": lecture.id.uuidString, "name": String(lecture.name.prefix(300)),
                    "slot": lecture.number, "slides": lecture.slideCount, "approvedCards": lecture.approvedCardCount,
                    "readOnly": lecture.moduleID != module.id
                ]
                if let state = states[lecture.id] {
                    row["status"] = state.status.cardMakingStatus.rawValue
                    row["override"] = state.manual?.cardMakingStatus.rawValue ?? "automatic"
                }
                return row
            }
            var page: [String: Any] = ["items": rows]
            if end < lectures.count { page["nextOffset"] = end }
            return try Self.json(page)
        case "get_module_settings":
            guard args.isEmpty else { throw Self.invalid }
            var settings = try overrides.moduleStudyValues(preferences)
            settings["moduleID"] = module.id.uuidString
            settings["instructions"] = module.instructions
            return try Self.json(settings)
        case "propose_module_change", "propose_lecture_change", "propose_lecture_order":
            let change = try validate(name, args)
            // A random receipt lives only inside this job. The runner revalidates its contents
            // against its own snapshot, never a model-supplied module or file path.
            let id = UUID()
            let data = try JSONSerialization.data(withJSONObject: ["tool": name, "arguments": args])
            let limit = name == "propose_lecture_order" ? 128 + Module.maximumPlannedLectureCount * 40 : 32_768
            guard data.count <= limit else { throw Self.invalid }
            try data.write(to: Self.url(id, directory), options: .withoutOverwriting)
            return try Self.json(["proposalID": id.uuidString, "preview": Array(change.lines.prefix(20)), "changeCount": change.lines.count])
        default: throw Self.invalid
        }
    }

    private static func url(_ id: UUID, _ directory: URL) -> URL {
        directory.appendingPathComponent("proposal-\(id.uuidString).json")
    }

    func proposal(_ id: UUID, in directory: URL, question: String) throws -> ModuleProposal {
        guard let data = try? Data(contentsOf: Self.url(id, directory)),
              let receipt = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = receipt["tool"] as? String, let args = receipt["arguments"] as? [String: Any] else { throw Self.invalid }
        let change = try validate(name, args)
        return ModuleProposal(snapshot: self, action: change.action, question: question, lines: change.lines)
    }

    private static var invalid: AIError {
        .invalidResponse("Check the current module, lecture ID, requested fields and available slots. Only current module changes can be proposed.")
    }

    private static func json(_ value: Any) throws -> String {
        let bytes = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
        guard bytes.count <= 65_536 else { throw AIError.limit("Module lookup is too large.") }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func integer(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: number)
    }

    private func validate(_ tool: String, _ args: [String: Any]) throws -> (action: ModuleProposal.Action, lines: [String]) {
        let invalid = Self.invalid
        guard let raw = args["moduleID"] as? String, UUID(uuidString: raw) == module.id else { throw invalid }
        func text(_ key: String) throws -> String {
            guard let value = args[key] as? String else { throw invalid }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 500, !trimmed.contains(where: \.isNewline) else { throw invalid }
            return trimmed
        }
        if tool == "propose_lecture_order" {
            let orderError = AIError.invalidResponse("List every current-module lecture ID once in the new order, without linked lectures or gaps.")
            guard args.count == 2, let values = args["lectureIDs"] as? [String],
                  values.count == states.count, values.count >= 2 else { throw orderError }
            let order = values.compactMap(UUID.init(uuidString:))
            guard order.count == values.count, let slots = try? module.orderedSlots(for: order),
                  slots != module.lectureSlots else { throw orderError }
            let current = Dictionary(uniqueKeysWithValues: lectures.filter { $0.moduleID == module.id }.map { ($0.id, $0) })
            var lines = [String]()
            for id in order {
                guard let lecture = current[id], let slot = slots[id], states[id] != nil else { throw orderError }
                if lecture.number != slot { lines.append("L\(lecture.number) → L\(slot)  “\(lecture.name.prefix(140))”") }
            }
            return (.order(order), lines)
        }
        if tool == "propose_lecture_change" {
            guard let raw = args["lectureID"] as? String, let id = UUID(uuidString: raw),
                  let lecture = lectures.first(where: { $0.id == id && $0.moduleID == module.id }),
                  states[id] != nil, let action = args["action"] as? String else { throw invalid }
            let keys = Set(args.keys).subtracting(["moduleID", "lectureID", "action"])
            let target = "L\(lecture.number) “\(lecture.name)”"
            switch action {
            case "rename" where keys == ["name"]:
                let next = try text("name")
                return (.rename(id, next), ["Rename \(target) to “\(next)”"])
            case "move" where keys == ["slot"]:
                guard let slot = Self.integer(args["slot"]), (1...Module.maximumPlannedLectureCount).contains(slot),
                      !module.lectureSlots.values.contains(slot) else { throw invalid }
                var lines = ["Move \(target) to L\(slot)"]
                if slot > module.plannedLectureCount { lines.append("Increase planned lectures to \(slot)") }
                if module.slotStatusOverrides[slot] != nil { lines.append("Clear L\(slot)’s empty slot status") }
                return (.move(id, slot), lines)
            case "status" where keys == ["status"]:
                let value = try text("status")
                guard ["automatic", "preparing", "toReview", "done"].contains(value) else { throw invalid }
                let label = value == "toReview" ? "To review" : value.capitalized
                return (.status(id, LectureProgressStatus(rawValue: value)), ["Set \(target) to \(label)"])
            case "remove" where keys.isEmpty:
                return (.remove(id), ["Remove \(target) and its slides, cards and notes"])
            default: throw invalid
            }
        }
        guard tool == "propose_module_change", args.count > 1 else { throw invalid }
        var next = module
        var study = overrides
        var lines = [String]()
        for key in args.keys.sorted() where key != "moduleID" {
            switch key {
            case "name":
                next.name = try text(key)
                lines.append("Rename “\(module.name)” to “\(next.name)”")
            case "plannedLectureCount":
                guard let count = Self.integer(args[key]), (0...Module.maximumPlannedLectureCount).contains(count),
                      count >= (module.lectureSlots.values.max() ?? 0) else { throw invalid }
                next.plannedLectureCount = count
                lines.append("Planned lectures \(module.plannedLectureCount) → \(count)")
                let cleared = module.slotStatusOverrides.keys.filter { $0 > count }.sorted()
                if !cleared.isEmpty { lines.append("Clear empty slot statuses \(cleared)") }
            case "examDate":
                if args[key] is NSNull { next.examDate = nil; lines.append("Clear exam date") }
                else {
                    let value = try text(key)
                    guard let date = ExamDate(typed: value, today: Date()),
                          String(format: "%04d-%02d-%02d", date.year, date.month, date.day) == value else { throw invalid }
                    next.examDate = date
                    lines.append("Set exam date to \(value)")
                }
            case "instructions":
                guard let value = args[key] as? String else { throw invalid }
                next.instructions = value
                lines.append(value.isEmpty ? "Clear module instructions" : "Replace module instructions with “\(value)”")
            case "icon":
                guard let icon = ModuleLook.Icon(rawValue: try text(key)) else { throw invalid }
                next.look.icon = icon
                lines.append("Icon → \(icon.rawValue)")
            case "picture":
                guard let picture = ModuleLook.Picture(rawValue: try text(key)) else { throw invalid }
                next.look.picture = picture
                lines.append("Picture → \(picture.rawValue)")
            case "colour":
                guard let colour = ModuleLook.Colour(rawValue: try text(key)) else { throw invalid }
                next.look.colour = colour
                lines.append("Colour → \(colour.rawValue)")
            case "studyOverrides":
                guard let patch = args[key] as? [String: Any], !patch.isEmpty else { throw invalid }
                do {
                    try study.applyMCPPatch(patch)
                    try study.applying(to: preferences.defaults).validated()
                } catch { throw AIError.invalidResponse(error.localizedDescription) }
                for name in patch.keys.sorted() {
                    let value = try patch[name].map(Self.json) ?? "null"
                    lines.append("\(name) → \(value == "null" ? "App default" : value)")
                }
            default: throw invalid
            }
        }
        return (.settings(next, study), lines)
    }
}

public struct ModuleProposal: Identifiable, Sendable {
    enum Action: Sendable {
        case settings(Module, StudyOverrides)
        case order([UUID])
        case rename(UUID, String), move(UUID, Int), status(UUID, LectureProgressStatus?), remove(UUID)
    }
    public let id = UUID()
    let snapshot: ModuleLookup
    let action: Action
    package let question: String
    package let lines: [String]
    package var moduleID: UUID { snapshot.module.id }
    package var lectureID: UUID? {
        switch action {
        case .settings, .order: nil
        case .rename(let id, _), .move(let id, _), .status(let id, _), .remove(let id): id
        }
    }
    package var removesLecture: Bool {
        if case .remove = action { return true }
        return false
    }

    func record(in workspace: inout ModuleWorkspace) {
        workspace.recordAnswer(question, "Applied\n\n" + lines.joined(separator: "\n\n"), sources: snapshot.linked)
    }
}
