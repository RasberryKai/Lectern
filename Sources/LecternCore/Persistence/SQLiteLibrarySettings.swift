import Foundation

extension LibrarySQLite {
  func savePreset(_ preset: CardRulesPreset) throws {
    try execute("INSERT OR REPLACE INTO library_settings VALUES (1,?)", [.text(preset.rawValue)])
  }

  func preset() throws -> CardRulesPreset {
    guard
      let name = try rows("SELECT rules_preset FROM library_settings", map: { try $0.text(0) })
        .first
    else { return .v2 }
    guard let preset = CardRulesPreset(rawValue: name) else { throw Self.inconsistent }
    return preset
  }

  func appendUsage(_ bytes: Data, module: UUID, lecture: UUID) throws {
    let key: [Value] = [.text(module.uuidString), .text(lecture.uuidString)]
    try execute(
      """
      INSERT INTO usage_attempts SELECT ?,?,COALESCE(MAX(ordinal)+1,0),?
      FROM usage_attempts WHERE module_id=? AND lecture_id=?
      """, key + [.blob(bytes)] + key)
  }

  func usage(module: UUID, lecture: UUID) throws -> Data {
    var data = Data()
    try rows(
      "SELECT ordinal,record FROM usage_attempts WHERE module_id=? AND lecture_id=? ORDER BY ordinal",
      [.text(module.uuidString), .text(lecture.uuidString)], map: { try ($0.int(0), $0.data(1)) }
    )
    .enumerated().forEach { i, row in
      guard row.0 == i else { throw Self.inconsistent }
      data.append(row.1)
    }
    return data
  }

  // Only for private staging trees. Verify exact bytes, including a torn final line,
  // before retiring any input. Publication swaps the entire validated directory.
  static func importSidecars(in root: URL) throws -> Int {
    let db = try LibrarySQLite(url: LibraryLayout.database(in: root), access: .readWrite)
    var retired: [URL] = []
    let files = FileManager.default
    try db.transaction {
      let selection = root.appendingPathComponent("card-rules-preset.json")
      if files.fileExists(atPath: selection.path) {
        let value = try JSONDecoder().decode(
          CardRulesPreset.self, from: Data(contentsOf: selection))
        try db.savePreset(value)
        guard try db.preset() == value else { throw Self.inconsistent }
        retired.append(selection)
      }
      for module in try db.moduleIDs() {
        for lecture in try db.lectureIDs(moduleID: module) {
          let url = LibraryLayout.source(in: root, moduleID: module, lectureID: lecture)
            .deletingLastPathComponent().appendingPathComponent("ai-usage.jsonl")
          guard files.fileExists(atPath: url.path) else { continue }
          let bytes = try Data(contentsOf: url)
          var start = bytes.startIndex
          while start < bytes.endIndex {
            let end = bytes[start...].firstIndex(of: 10).map { $0 + 1 } ?? bytes.endIndex
            try db.appendUsage(bytes[start..<end], module: module, lecture: lecture)
            start = end
          }
          guard try db.usage(module: module, lecture: lecture) == bytes else {
            throw Self.inconsistent
          }
          retired.append(url)
        }
      }
      try db.validateIntegrity()
    }
    for url in retired { try files.removeItem(at: url) }
    return retired.count
  }
}

extension LibraryStore {
  /// Existing libraries require explicit offline conversion. Only bootstrap a pristine root.
  public func initializeEmptyLibrary() throws {
    try locked(openRecords: false) {
      let files = FileManager.default
      let names = try Set(files.contentsOfDirectory(atPath: rootURL.path))
        .subtracting([".library.lock", ".session.lock", ".DS_Store"])
      let marker = rootURL.appendingPathComponent("Modules")
      let pending = Data("Lectern SQLite library. Initialization pending.\n".utf8)
      let assets = rootURL.appendingPathComponent("Assets/Modules", isDirectory: true)
      if !names.isEmpty {
        // Resume only our own interrupted bootstrap. Never recreate a missing database.
        guard names.isSubset(of: ["Modules", "Assets"]), names.contains("Modules"),
          try marker.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
          try Data(contentsOf: marker) == pending
        else { return }
        if names.contains("Assets") {
          let items = try files.contentsOfDirectory(atPath: assets.deletingLastPathComponent().path)
          guard
            try items.isEmpty
              || items == ["Modules"]
                && (try files.contentsOfDirectory(atPath: assets.path)).isEmpty
          else { throw LibrarySQLite.inconsistent }
        }
      } else {
        try pending.write(to: marker, options: .withoutOverwriting)
      }
      try files.createDirectory(at: assets, withIntermediateDirectories: true)
      let temp = rootURL.deletingLastPathComponent().appendingPathComponent(
        ".empty-\(UUID()).sqlite")
      defer { try? files.removeItem(at: temp) }
      try LibrarySQLite(url: temp, access: .create).validateIntegrity()
      try files.moveItem(at: temp, to: LibraryLayout.database(in: rootURL))
      try Data("Lectern SQLite library. Requires SQLite v3 support.\n".utf8).write(
        to: marker, options: .atomic)
      try LibraryLayout.synchronize(rootURL)
    }
  }
}
