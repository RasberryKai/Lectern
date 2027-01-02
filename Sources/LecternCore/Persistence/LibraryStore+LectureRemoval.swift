import Foundation

extension LibraryStore {
    /// Remove one lecture and free its numbered slot without moving the others.
    public func removeLecture(moduleID: UUID, lectureID: UUID) throws {
        try removeLecture(moduleID: moduleID, lectureID: lectureID, confirming: nil)
    }

    package func removeLecture(moduleID: UUID, lectureID: UUID, confirming proposal: ModuleProposal?) throws {
        try removeLectures(moduleID: moduleID, confirming: proposal) { _ in [lectureID] }
    }

    /// The selection may also update queue metadata in the same SQLite transaction.
    /// Keep every source recoverable until all removals and metadata changes commit.
    func removeLectures(moduleID: UUID, confirming proposal: ModuleProposal? = nil,
                        selecting select: (inout Module) throws -> [UUID]) throws {
        try locked(openRecords: false) {
            let fm = FileManager.default
            var staged: [(pending: URL, directory: URL)] = []
            let ids: [UUID]
            do {
                ids = try withSQLiteRecords {
                    var module = try moduleUnlocked(moduleID)
                    try requireEditable(module)
                    let ids = try select(&module)
                    guard !ids.isEmpty else { return [] }
                    if let proposal {
                        guard proposal.removesLecture, ids.count == 1, proposal.lectureID == ids.first, proposal.moduleID == moduleID
                        else { throw LectureError.staleSnapshot }
                        try validateProposal(proposal, module: module)
                    }
                    for lectureID in ids {
                        guard module.lectureIDs.contains(lectureID) else {
                            throw LibraryError.unavailable("This lecture is no longer in the module.")
                        }
                        let lecture = try readLecture(moduleID, lectureID)
                        guard !lecture.jobs.contains(where: { $0.state == .running }) else {
                            throw LibraryError.invalid("Wait for this lecture’s running jobs, or cancel them before removing it.")
                        }

                        module.lectureIDs.removeAll { $0 == lectureID }
                        module.lectureSlots[lectureID] = nil
                        let directory = lectureDirectory(moduleID, lectureID)
                        if fm.fileExists(atPath: directory.path) {
                            let pending = pendingLectureRemoval(moduleID, lectureID)
                            try fm.moveItem(at: directory, to: pending)
                            staged.append((pending, directory))
                            try LibraryLayout.synchronize(directory.deletingLastPathComponent())
                        }
                    }

                    try saveModule(module)
                    if let sqlite {
                        for lectureID in ids {
                            let key: [LibrarySQLite.Value] = [.text(moduleID.uuidString), .text(lectureID.uuidString)]
                            try sqlite.execute("DELETE FROM migrated_pdf_versions WHERE module_id=? AND lecture_id=?", key)
                            try sqlite.execute("DELETE FROM lectures WHERE module_id=? AND id=?", key)
                            try sqlite.unlinkRemovedLecture(lectureID, from: moduleID, proposal: proposal)
                        }
                    }
                    return ids
                }
            } catch {
                for (pending, directory) in staged {
                    try fm.moveItem(at: pending, to: directory)
                    try LibraryLayout.synchronize(directory.deletingLastPathComponent())
                }
                throw error
            }
            // The record is already committed. A crash or failed unlink only leaves
            // hidden staged files, which the next library scan will reclaim.
            for (pending, _) in staged { try? fm.removeItem(at: pending) }
            for lectureID in ids {
                try? SourceSearchIndex(rootURL: rootURL).removeLecture(moduleID: moduleID, lectureID: lectureID)
            }
        }
    }

    private func pendingLectureRemoval(_ moduleID: UUID, _ lectureID: UUID) -> URL {
        lectureDirectory(moduleID, lectureID).deletingLastPathComponent()
            .appendingPathComponent(".remove-\(lectureID.uuidString)", isDirectory: true)
    }

    /// The caller holds the library lock. Metadata decides whether an interrupted
    /// removal committed, so an uncommitted removal never strands the lecture’s PDF.
    func recoverLectureRemoval(_ moduleID: UUID, _ lectureID: UUID) throws {
        let fm = FileManager.default
        let pending = pendingLectureRemoval(moduleID, lectureID)
        guard fm.fileExists(atPath: pending.path) else { return }
        let directory = lectureDirectory(moduleID, lectureID)
        if try readModule(moduleID).lectureIDs.contains(lectureID) {
            if !fm.fileExists(atPath: directory.path) { try fm.moveItem(at: pending, to: directory) }
        } else {
            try? fm.removeItem(at: pending)
        }
    }

    func recoverLectureRemovals(in moduleID: UUID) throws {
        let parent = moduleDirectory(moduleID).appendingPathComponent("Lectures", isDirectory: true)
        guard FileManager.default.fileExists(atPath: parent.path) else { return }
        for item in try FileManager.default.contentsOfDirectory(atPath: parent.path)
            where item.hasPrefix(".remove-") {
            guard let id = UUID(uuidString: String(item.dropFirst(".remove-".count))),
                  item == ".remove-\(id.uuidString)" else { continue }
            try recoverLectureRemoval(moduleID, id)
        }
    }
}

private extension LibrarySQLite {
    func unlinkRemovedLecture(_ lectureID: UUID, from moduleID: UUID, proposal: ModuleProposal?) throws {
        var value = try workspace(moduleID)
        let previous = value
        value.excludedLectures?.remove(lectureID)
        // Removing a failed lecture must also release its digest for reimport.
        value.batch?.items.removeAll { $0.id == lectureID && $0.stage != .done }
        value.batch?.earlierFailures.removeAll { $0.id == lectureID }
        if let map = value.map {
            if let digest = map.readings[lectureID]?.digest { value.cache[digest] = nil }
            value.map = map.withoutDeletedLecture(lectureID)
        }
        if let deleted = value.deleted {
            var cache = deleted.cache
            if let digest = deleted.map.readings[lectureID]?.digest { cache[digest] = nil }
            value.deleted = .init(map: deleted.map.withoutDeletedLecture(lectureID),
                                  cache: cache, excluded: deleted.excluded.subtracting([lectureID]))
        }
        proposal?.record(in: &value)
        guard value != previous else { return }
        value.revision += 1
        try saveWorkspace(value, id: moduleID)
    }
}

extension TopicMap {
    func withoutDeletedLecture(_ id: UUID) -> TopicMap {
        let currentAffected = readings[id] != nil || contents.topics.contains { topic in
            topic.parts.contains { part in part.sources.contains { $0.lectureID == id } }
        }
        var map = currentAffected ? leavingOut([id]) : self
        // Do not let Undo or Redo bring back source links to a removed lecture.
        func clean(_ contents: Contents?) -> Contents? {
            guard let contents else { return nil }
            guard contents.topics.contains(where: { topic in
                topic.parts.contains { part in part.sources.contains { $0.lectureID == id } }
            }) else { return contents }
            var snapshot = self
            snapshot.contents = contents
            return snapshot.leavingOut([id]).contents
        }
        map.previous = clean(map.previous)
        map.redo = clean(map.redo)
        if let selection = map.previousSelection {
            var readings = selection.readings
            readings[id] = nil
            map.previousSelection = .init(excluded: selection.excluded.subtracting([id]), readings: readings)
        }
        return map
    }
}
