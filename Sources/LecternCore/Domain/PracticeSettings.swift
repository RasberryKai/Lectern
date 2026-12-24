import Foundation

package struct PracticeSettings: Codable, Sendable, Equatable {
    package static let range = 1...30
    package let length: Int
    package let shuffle: Bool

    package init() {
        length = 10
        shuffle = false
    }

    package init?(length: Int, shuffle: Bool) {
        guard Self.range.contains(length) else { return nil }
        self.length = length
        self.shuffle = shuffle
    }

    enum CodingKeys: CodingKey { case length, shuffle }
    package init(from decoder: Decoder) throws {
        guard let values = try? decoder.container(keyedBy: CodingKeys.self),
              let length = try? values.decode(Int.self, forKey: .length),
              let shuffle = try? values.decode(Bool.self, forKey: .shuffle),
              let valid = Self(length: length, shuffle: shuffle) else { self.init(); return }
        self = valid
    }
}

extension LibraryStore {
    package func setPracticeSettings(_ settings: PracticeSettings, moduleID: UUID, revision: Int) throws -> ModuleWorkspace {
        try changeWorkspace(moduleID, expected: revision) { workspace, _ in
            workspace.practiceOptions = settings == PracticeSettings() ? nil : settings
        }
    }
}
