import AppKit
import Darwin
import Foundation
import PDFKit

public enum ChatSourceReferenceKind: String, Codable, Sendable { case slide, card }

public struct ChatSourceReference: Codable, Equatable, Sendable {
    public let moduleID: UUID
    public let lectureID: UUID
    public let kind: ChatSourceReferenceKind
    public let page: Int?
    public let cardID: UUID?
    public let displayCardNumber: Int?
    public let sourcePages: [Int]
    public let highlightTerms: [String]
    public let pdfLayoutRevision: UUID?
    public let pdfIdentity: String?
    public let cardRevisionID: UUID?
    public let cardContentHash: String?

    public init(moduleID: UUID, lectureID: UUID, kind: ChatSourceReferenceKind, page: Int? = nil,
                cardID: UUID? = nil, displayCardNumber: Int? = nil, sourcePages: [Int] = [], highlightTerms: [String] = [],
                pdfLayoutRevision: UUID? = nil, pdfIdentity: String? = nil,
                cardRevisionID: UUID? = nil, cardContentHash: String? = nil) {
        self.moduleID = moduleID
        self.lectureID = lectureID
        self.kind = kind
        self.page = page
        self.cardID = cardID
        self.displayCardNumber = displayCardNumber
        self.sourcePages = sourcePages
        self.highlightTerms = highlightTerms
        self.pdfLayoutRevision = pdfLayoutRevision
        self.pdfIdentity = pdfIdentity
        self.cardRevisionID = cardRevisionID
        self.cardContentHash = cardContentHash
    }
}

public struct ChatSourceSearchGroup: Codable, Equatable, Sendable {
    public let idea: String
    public let terms: [String]

    public init(idea: String, terms: [String]) {
        self.idea = idea
        self.terms = terms
    }
}

public struct ChatSourceSearchHit: Codable, Equatable, Sendable {
    public let idea: String
    public let ref: String
    public let snippet: String
    public let moduleID: UUID
    public let lectureID: UUID
    public let moduleName: String
    public let lectureName: String
    public let lectureNumber: Int
    /// NaturalLanguage's short language code, such as `en` or `de`.
    public let language: String?
    public let reference: ChatSourceReference
}

public struct ChatSourceCard: Codable, Equatable, Sendable {
    public let id: UUID
    public let number: Int
    public let baseRevisionID: UUID?
    public let front: String
    public let back: String
    public let sourcePages: [Int]
    public let solveSample: SolveCaseContent?
    public let contentHash: String
}

public struct ChatSourceRead: Codable, Equatable, Sendable {
    public let ref: String
    public let moduleID: UUID
    public let lectureID: UUID
    public let moduleName: String
    public let lectureName: String
    public let lectureNumber: Int
    public let language: String?
    public let kind: ChatSourceReferenceKind
    public let text: String
    /// Present for slide reads. Codable encodes this as base64 for the provider bridges.
    public let imagePNG: Data?
    public let card: ChatSourceCard?
    /// Card-linked slides can be opened with a subsequent `read_source` call.
    public let sourceSlideRefs: [String]
}

public struct ChatSourceReceipt: Codable, Equatable, Sendable {
    public let references: [String: ChatSourceReference]
    public let slideCount: Int
    public let cardCount: Int
    public let searchCount: Int
    public let readCount: Int

    public init(references: [String: ChatSourceReference], slideCount: Int, cardCount: Int,
                searchCount: Int, readCount: Int = 0) {
        self.references = references
        self.slideCount = slideCount
        self.cardCount = cardCount
        self.searchCount = searchCount
        self.readCount = readCount
    }
}

/// Frozen, read-only search service for one chat job. Scope, usage and citation
/// references are written to `source-search.json` and protected with an advisory
/// file lock so concurrent provider/MCP calls share one budget and ref map.
public final class SourceSearchService: @unchecked Sendable {
    public static let maximumSearches = 6
    public static let maximumReads = 12
    public static let maximumResultsPerCall = 40
    public static let maximumResultsPerIdea = 3

    public let jobDirectory: URL
    public let promptLegend: String
    private let index: SourceSearchIndex

    private init(index: SourceSearchIndex, jobDirectory: URL, manifest: SourceSearchManifest) {
        self.index = index
        self.jobDirectory = jobDirectory.standardizedFileURL
        promptLegend = Self.makePromptLegend(manifest.lectures, focusOnlyLectureID: manifest.focusOnlyLectureID)
    }

    /// Freeze the selected IDs and the current indexed PDF/card versions into the
    /// immutable job folder. Call after `LibraryStore.prepareChatSources` succeeds.
    public static func freeze(index: SourceSearchIndex, jobDirectory: URL, lectures: [ChatSourceLecture],
                              focusOnlyLectureID: UUID? = nil) throws -> SourceSearchService {
        guard Set(lectures.map(\.id)).count == lectures.count else {
            throw AIError.invalidResponse("The selected source list contains a duplicate lecture.")
        }
        try FileManager.default.createDirectory(at: jobDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let frozen = try lectures.map { source -> FrozenSourceLecture in
            guard let metadata = try mapIndexError({ try index.metadata(for: source.id) }), metadata.moduleID == source.moduleID else {
                throw AIError.configuration("A selected lecture is not ready in the local source index. Refresh Sources and try again.")
            }
            let versions = try mapIndexError { try index.approvedCardVersions(lectureID: source.id) }
            guard try index.livePDFIdentity(moduleID: source.moduleID, lectureID: source.id) == metadata.pdfIdentity else {
                throw AIError.configuration("A selected source changed while its scope was being frozen.")
            }
            let identity = try index.frozenPDFIdentity(moduleID: source.moduleID, lectureID: source.id)
            guard try index.livePDFIdentity(moduleID: source.moduleID, lectureID: source.id) == metadata.pdfIdentity else {
                throw AIError.configuration("A selected source changed while its scope was being frozen.")
            }
            let catalog = ChatSourceLecture(id: source.id, moduleID: metadata.moduleID, moduleName: metadata.moduleName,
                                            name: metadata.lectureName, number: metadata.lectureNumber,
                                            slideCount: metadata.pageCount, approvedCardCount: metadata.approvedCardCount,
                                            hasSearchableSlideText: metadata.hasText)
            return FrozenSourceLecture(catalog: catalog, pdfLayoutRevision: metadata.pdfLayoutRevision,
                                       pdfIdentity: identity,
                                       pageCount: metadata.pageCount,
                                       cardsHash: metadata.cardsHash, cardsUpdatedAt: metadata.cardsUpdatedAt,
                                       hasText: metadata.hasText, language: metadata.language, cardVersions: versions)
        }
        let manifest = SourceSearchManifest(version: 1,
                                            libraryRootRelativePath: relativePath(from: jobDirectory, to: index.rootURL),
                                            lectures: frozen, references: [:], searchCount: 0,
                                            fullReadCount: 0, readReferences: [], focusOnlyLectureID: focusOnlyLectureID)
        try writeInitialManifest(manifest, jobDirectory: jobDirectory)
        return try SourceSearchService(index: index, jobDirectory: jobDirectory)
    }

    /// Reconstruct from an in-flight/retried provider job using only its durable job folder.
    public convenience init(jobDirectory: URL) throws {
        let manifest = try Self.readManifest(jobDirectory: jobDirectory)
        let root = Self.libraryRoot(for: manifest, jobDirectory: jobDirectory)
        self.init(index: SourceSearchIndex(rootURL: root), jobDirectory: jobDirectory, manifest: manifest)
    }

    /// Reconstruct when the caller already owns the per-library index object.
    public convenience init(index: SourceSearchIndex, jobDirectory: URL) throws {
        let manifest = try Self.readManifest(jobDirectory: jobDirectory)
        let expectedRoot = Self.libraryRoot(for: manifest, jobDirectory: jobDirectory)
        guard expectedRoot == index.rootURL.standardizedFileURL else {
            throw AIError.configuration("The frozen source map belongs to a different library.")
        }
        self.init(index: index, jobDirectory: jobDirectory, manifest: manifest)
    }

    public func search(groups: [ChatSourceSearchGroup]) throws -> [ChatSourceSearchHit] {
        guard !groups.isEmpty, groups.count <= 40 else {
            throw AIError.invalidResponse("Search Sources needs 1–40 idea groups.")
        }
        let prepared = try groups.map { group -> (idea: String, terms: [String]) in
            let idea = group.idea.trimmingCharacters(in: .whitespacesAndNewlines)
            let terms = Array(Set(group.terms.map(Self.normalizedQueryTerm).filter { !$0.isEmpty }))
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            guard !idea.isEmpty, idea.count <= 180, !terms.isEmpty, terms.count <= 30,
                  terms.allSatisfy({ $0.count <= 200 && !$0.unicodeScalars.contains(where: { $0.value == 0 }) }) else {
                throw AIError.invalidResponse("Each search idea needs a short label and 1–30 search terms of at most 200 characters.")
            }
            return (idea, terms)
        }
        let reserved = try Self.mutateManifest(jobDirectory: jobDirectory) { manifest -> SourceSearchManifest in
            guard manifest.searchCount < Self.maximumSearches else {
                throw AIError.limit("This answer has used all 6 source searches.")
            }
            manifest.searchCount += 1
            return manifest
        }
        try validatePDFVersions(reserved)

        let scopeIDs = reserved.lectures.map { $0.catalog.id }
        let cardVersions = Dictionary(uniqueKeysWithValues: reserved.lectures.flatMap { lecture in
            lecture.cardVersions.map { (Self.cardVersionKey(lectureID: lecture.catalog.id, cardID: $0.key), $0.value) }
        })
        let moduleTags = Self.tags(for: reserved.lectures)
        let tagRequired = Set(reserved.lectures.map { $0.catalog.moduleID }).count > 1
        var output: [ChatSourceSearchHit] = []
        var newReferences: [String: ChatSourceReference] = [:]
        for group in prepared {
            if output.count >= Self.maximumResultsPerCall { break }
            let documents = try Self.mapIndexError {
                try index.search(terms: group.terms, lectureIDs: scopeIDs,
                                 cardVersions: cardVersions, limit: Self.maximumResultsPerCall)
            }
            var seenRefs = Set<String>()
            var ideaHits = 0
            for document in documents {
                guard let source = reserved.lectures.first(where: { $0.catalog.id == document.lectureID }) else { continue }
                let pinnedCardNumber = document.cardID.flatMap { source.cardVersions[$0]?.displayNumber } ?? document.cardNumber
                guard let ref = Self.referenceString(source: source.catalog, kind: document.kind,
                                                     moduleTag: moduleTags[source.catalog.moduleID],
                                                     tagRequired: tagRequired,
                                                     page: document.page, cardNumber: pinnedCardNumber),
                      seenRefs.insert(ref).inserted else { continue }
                let matchingTerms = group.terms.filter { Self.normalizedWhitespace(document.text)
                    .range(of: Self.normalizedQueryTerm($0), options: [.caseInsensitive, .diacriticInsensitive]) != nil }
                guard !matchingTerms.isEmpty else { continue }
                let refKind: ChatSourceReferenceKind = document.kind == .slide ? .slide : .card
                let reference = ChatSourceReference(moduleID: document.moduleID, lectureID: document.lectureID,
                                                    kind: refKind,
                                                    page: document.page, cardID: document.cardID,
                                                    displayCardNumber: pinnedCardNumber,
                                                    sourcePages: document.sourcePages, highlightTerms: matchingTerms,
                                                    pdfLayoutRevision: source.pdfLayoutRevision,
                                                    pdfIdentity: source.pdfIdentity,
                                                    cardRevisionID: document.cardRevisionID,
                                                    cardContentHash: document.cardHash)
                newReferences[ref] = reference
                output.append(ChatSourceSearchHit(idea: group.idea, ref: ref,
                                                  snippet: Self.snippet(document.text, matchingTerms: matchingTerms),
                                                  moduleID: document.moduleID, lectureID: document.lectureID,
                                                  moduleName: source.catalog.moduleName, lectureName: source.catalog.name,
                                                  lectureNumber: source.catalog.number, language: source.language,
                                                  reference: reference))
                ideaHits += 1
                if ideaHits == Self.maximumResultsPerIdea || output.count == Self.maximumResultsPerCall { break }
            }
        }
        if !newReferences.isEmpty {
            try Self.mutateManifest(jobDirectory: jobDirectory) { manifest in
                for (ref, reference) in newReferences { manifest.references[ref] = reference }
            }
        }
        return output
    }

    /// Attach known Study references directly, without guessing search terms or changing the saved Sources selection.
    func readStudyFocus(_ focus: StudyChatFocus) throws -> [ChatSourceRead] {
        let entry = focus.entry
        let refs = try Self.mutateManifest(jobDirectory: jobDirectory) { manifest -> [String] in
            guard let source = manifest.lectures.first(where: { $0.catalog.id == entry.lectureID && $0.catalog.moduleID == entry.moduleID }),
                  let card = source.cardVersions[entry.id],
                  card.revisionID == entry.card.currentRevisionID else { throw LectureError.staleSnapshot }
            let moduleTag = Self.tags(for: manifest.lectures)[entry.moduleID]
            let tagRequired = Set(manifest.lectures.map(\.catalog.moduleID)).count > 1
            guard let cardRef = Self.referenceString(source: source.catalog, kind: .card, moduleTag: moduleTag,
                                                     tagRequired: tagRequired, page: nil, cardNumber: card.displayNumber) else {
                throw LectureError.staleSnapshot
            }
            manifest.references[cardRef] = ChatSourceReference(
                moduleID: entry.moduleID, lectureID: entry.lectureID, kind: .card, cardID: entry.id,
                displayCardNumber: card.displayNumber, sourcePages: entry.card.sourcePages,
                pdfLayoutRevision: source.pdfLayoutRevision, pdfIdentity: source.pdfIdentity,
                cardRevisionID: card.revisionID, cardContentHash: card.contentHash)
            var refs = [cardRef]
            if let page = focus.page {
                guard entry.card.sourcePages.contains(page), page <= source.pageCount,
                      let slideRef = Self.referenceString(source: source.catalog, kind: .slide, moduleTag: moduleTag,
                                                          tagRequired: tagRequired, page: page, cardNumber: nil) else {
                    throw LectureError.staleSnapshot
                }
                manifest.references[slideRef] = Self.slideReference(source: source, page: page)
                refs.append(slideRef)
            }
            manifest.studyFocusRefs = refs
            return refs
        }
        let reads = try read(refs: refs)
        guard let card = reads.first?.card, card.front == entry.card.front, card.back == entry.card.back,
              card.sourcePages == entry.card.sourcePages, card.solveSample == entry.card.solve?.draft.sample else {
            throw LectureError.staleSnapshot
        }
        try resetUsage()
        return reads
    }

    public func read(refs: [String]) throws -> [ChatSourceRead] {
        let normalizedRefs = refs.map(Self.normalizeReference)
        guard !normalizedRefs.isEmpty, normalizedRefs.count <= 100 else {
            throw AIError.invalidResponse("Read Source needs at least one and at most 100 source references.")
        }
        var seen = Set<String>()
        let uniqueRefs = normalizedRefs.filter { seen.insert($0).inserted }
        guard uniqueRefs.count <= Self.maximumReads else {
            throw AIError.invalidResponse("Read Source accepts up to 12 distinct references in one call.")
        }
        let reserved = try Self.mutateManifest(jobDirectory: jobDirectory) { manifest -> SourceSearchManifest in
            let sourceRefs = try uniqueRefs.map { ref -> ChatSourceReference in
                guard let reference = manifest.references[ref] else {
                    throw AIError.invalidResponse("Unknown source reference \(ref). Search Sources first and use one of its returned refs.")
                }
                guard manifest.lectures.contains(where: { $0.catalog.id == reference.lectureID && $0.catalog.moduleID == reference.moduleID }) else {
                    throw AIError.invalidResponse("Source reference \(ref) is outside this answer's selected lectures.")
                }
                return reference
            }
            let added = Set(uniqueRefs).subtracting(manifest.readReferences)
            guard manifest.fullReadCount + uniqueRefs.count <= Self.maximumReads else {
                throw AIError.limit("This answer has used all 12 full source reads.")
            }
            manifest.fullReadCount += uniqueRefs.count
            manifest.readReferences = Array(Set(manifest.readReferences).union(added)).sorted()
            _ = sourceRefs
            return manifest
        }
        try validatePDFVersions(reserved)
        var reads: [ChatSourceRead] = []
        var linkedSlides: [String: ChatSourceReference] = [:]
        let moduleTags = Self.tags(for: reserved.lectures)
        let tagRequired = Set(reserved.lectures.map { $0.catalog.moduleID }).count > 1
        for ref in uniqueRefs {
            guard let reference = reserved.references[ref],
                  let source = reserved.lectures.first(where: { $0.catalog.id == reference.lectureID }) else {
                throw AIError.invalidResponse("Unknown source reference \(ref).")
            }
            switch reference.kind {
            case .slide:
                guard let page = reference.page, page > 0, page <= source.pageCount,
                      let document = try Self.mapIndexError({ try index.slide(lectureID: source.catalog.id, page: page) }) else {
                    throw AIError.configuration("The indexed slide is no longer available. Start a new chat to refresh sources.")
                }
                try Self.requirePDFVersion(reference, source: source)
                let image = try renderSlide(source: source, page: page, expectedText: document.text)
                reads.append(ChatSourceRead(ref: ref, moduleID: source.catalog.moduleID, lectureID: source.catalog.id,
                                            moduleName: source.catalog.moduleName, lectureName: source.catalog.name,
                                            lectureNumber: source.catalog.number, language: source.language, kind: .slide,
                                            text: document.text, imagePNG: image, card: nil, sourceSlideRefs: []))
            case .card:
                guard let cardID = reference.cardID,
                      let document = try Self.mapIndexError({ try index.card(lectureID: source.catalog.id, cardID: cardID) }),
                      document.cardHash == reference.cardContentHash,
                      document.cardRevisionID == reference.cardRevisionID else {
                    throw AIError.configuration("This approved card changed after the source search. Start a new chat to refresh sources.")
                }
                try Self.requirePDFVersion(reference, source: source)
                let card = ChatSourceCard(id: cardID, number: reference.displayCardNumber ?? document.cardNumber ?? 0,
                                          baseRevisionID: document.cardRevisionID,
                                          front: document.front ?? "", back: document.back ?? "",
                                          sourcePages: document.sourcePages, solveSample: Self.decodeSolveSample(document.solveSampleJSON),
                                          contentHash: document.cardHash ?? "")
                let linked = document.sourcePages.filter { $0 > 0 && $0 <= source.pageCount }
                let linkedRefs = try linked.map { page in
                    guard let linkedRef = Self.referenceString(source: source.catalog, kind: .slide,
                                                               moduleTag: moduleTags[source.catalog.moduleID],
                                                               tagRequired: tagRequired, page: page, cardNumber: nil) else {
                        throw AIError.configuration("A linked slide reference could not be created.")
                    }
                    linkedSlides[linkedRef] = Self.slideReference(source: source, page: page)
                    return linkedRef
                }
                reads.append(ChatSourceRead(ref: ref, moduleID: source.catalog.moduleID, lectureID: source.catalog.id,
                                            moduleName: source.catalog.moduleName, lectureName: source.catalog.name,
                                            lectureNumber: source.catalog.number, language: source.language, kind: .card,
                                            text: document.text, imagePNG: nil, card: card,
                                            sourceSlideRefs: linkedRefs))
            }
        }
        if !linkedSlides.isEmpty {
            try Self.mutateManifest(jobDirectory: jobDirectory) { manifest in
                for (ref, reference) in linkedSlides where manifest.references[ref] == nil {
                    manifest.references[ref] = reference
                }
            }
        }
        return reads
    }

    public func receipt() throws -> ChatSourceReceipt {
        let manifest = try Self.readManifest(jobDirectory: jobDirectory)
        let referencesRead = manifest.readReferences.compactMap { manifest.references[$0] }
        return ChatSourceReceipt(references: manifest.references,
                                 slideCount: referencesRead.filter { $0.kind == .slide }.count,
                                 cardCount: referencesRead.filter { $0.kind == .card }.count,
                                 searchCount: manifest.searchCount, readCount: referencesRead.count)
    }

    public func resolveCitation(_ ref: String) throws -> ChatSourceReference? {
        let manifest = try Self.readManifest(jobDirectory: jobDirectory)
        return manifest.references[Self.normalizeReference(ref)]
    }

    /// A retry gets fresh per-answer budgets; frozen lecture scope and ref identities remain.
    public func resetUsage() throws {
        try Self.mutateManifest(jobDirectory: jobDirectory) { manifest in
            manifest.searchCount = 0
            manifest.readReferences = manifest.studyFocusRefs ?? []
            manifest.fullReadCount = 0
        }
    }

    private func validatePDFVersions(_ manifest: SourceSearchManifest) throws {
        let database = LibraryLayout.usesSQLite(index.rootURL)
            ? try LibrarySQLite(url: LibraryLayout.database(in: index.rootURL), access: .readOnly) : nil
        for source in manifest.lectures {
            let moduleID = source.catalog.moduleID
            let lectureID = source.catalog.id
            if let database {
                let module = try database.module(moduleID)
                let lecture = try database.lecture(moduleID: moduleID, id: lectureID)
                let pdf = LibraryLayout.source(in: index.rootURL, moduleID: moduleID, lectureID: lectureID)
                let pending = pdf.deletingLastPathComponent().appendingPathComponent(".pending-pdf-edit")
                guard !module.isArchived, !lecture.isArchived, lecture.pdfLayoutRevision == source.pdfLayoutRevision,
                      !FileManager.default.fileExists(atPath: pending.path) else {
                    throw AIError.configuration("A selected source is archived or its PDF edit is being recovered.")
                }
                _ = try index.warmLecture(moduleName: module.name, lectureNumber: module.lectureSlots[lectureID] ?? 1,
                                          lecture: lecture, pdfURL: pdf)
            }
            let liveIdentity = try index.livePDFIdentity(moduleID: moduleID, lectureID: lectureID)
            guard let metadata = try Self.mapIndexError({ try index.metadata(for: lectureID) }),
                  metadata.moduleID == moduleID,
                  metadata.pageCount == source.pageCount,
                  metadata.pdfLayoutRevision == source.pdfLayoutRevision,
                  // Older JSON jobs and their index rows stored the same legacy identity.
                  // The frozen version check below still verifies it against the live PDF.
                  metadata.pdfIdentity == liveIdentity
                    || (database == nil && metadata.pdfIdentity == source.pdfIdentity) else {
                throw AIError.configuration("A selected source's slide layout or PDF changed after this chat started. Start a new chat to refresh sources.")
            }
            try Self.requireLivePDFVersion(source, index: index)
        }
    }

    private func renderSlide(source: FrozenSourceLecture, page: Int, expectedText: String) throws -> Data {
        let url = LibraryLayout.source(in: index.rootURL, moduleID: source.catalog.moduleID, lectureID: source.catalog.id)
        try Self.requireLivePDFVersion(source, index: index)
        guard let document = PDFDocument(url: url), document.pageCount == source.pageCount,
              let pdfPage = document.page(at: page - 1) else {
            throw AIError.slideRead("Slide \(page) could not be opened from the selected lecture.")
        }
        let extracted = pdfPage.string ?? ""
        guard Self.normalizedWhitespace(extracted) == Self.normalizedWhitespace(expectedText) else {
            throw AIError.configuration("The selected slide text no longer matches its indexed image. Start a new chat to refresh sources.")
        }
        let image = pdfPage.thumbnail(of: NSSize(width: 1400, height: 1400), for: .cropBox)
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw AIError.slideRead("Slide \(page) could not be rendered.")
        }
        try Self.requireLivePDFVersion(source, index: index)
        return png
    }

    private static func slideReference(source: FrozenSourceLecture, page: Int) -> ChatSourceReference {
        ChatSourceReference(moduleID: source.catalog.moduleID, lectureID: source.catalog.id, kind: .slide,
                            page: page, pdfLayoutRevision: source.pdfLayoutRevision, pdfIdentity: source.pdfIdentity)
    }

    private static func requirePDFVersion(_ reference: ChatSourceReference, source: FrozenSourceLecture) throws {
        guard reference.pdfLayoutRevision == source.pdfLayoutRevision,
              reference.pdfIdentity == source.pdfIdentity else {
            throw AIError.configuration("This source reference belongs to an older slide layout. Start a new chat to refresh sources.")
        }
    }

    private static func requireLivePDFVersion(_ source: FrozenSourceLecture, index: SourceSearchIndex) throws {
        guard try index.matchesFrozenPDF(source.pdfIdentity, moduleID: source.catalog.moduleID, lectureID: source.catalog.id) else {
            throw AIError.configuration("The selected source PDF changed while it was being read. Start a new chat to refresh sources.")
        }
    }

    private static func decodeSolveSample(_ json: String?) -> SolveCaseContent? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SolveCaseContent.self, from: data)
    }

    private static func normalizedQueryTerm(_ term: String) -> String {
        normalizedWhitespace(term)
    }

    private static func normalizedWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func snippet(_ text: String, matchingTerms: [String]) -> String {
        let normalized = normalizedWhitespace(text)
        let match = matchingTerms.compactMap { term -> Range<String.Index>? in
            normalized.range(of: normalizedQueryTerm(term), options: [.caseInsensitive, .diacriticInsensitive])
        }.min { normalized.distance(from: normalized.startIndex, to: $0.lowerBound) < normalized.distance(from: normalized.startIndex, to: $1.lowerBound) }
        let characters = Array(normalized)
        guard characters.count > 240 else { return normalized }
        let matchOffset = match.map { normalized.distance(from: normalized.startIndex, to: $0.lowerBound) } ?? 0
        let start = max(0, min(matchOffset - 70, characters.count - 240))
        let end = min(characters.count, start + 240)
        return (start > 0 ? "…" : "") + String(characters[start..<end]) + (end < characters.count ? "…" : "")
    }

    private static func normalizeReference(_ ref: String) -> String {
        ref.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "[]")))
    }

    private static func referenceString(source: ChatSourceLecture, kind: SourceDocumentKind, moduleTag: String?,
                                        tagRequired: Bool, page: Int?, cardNumber: Int?) -> String? {
        let item: String
        switch kind {
        case .slide: guard let page, page > 0 else { return nil }; item = "S\(page)"
        case .card: guard let cardNumber, cardNumber > 0 else { return nil }; item = "C\(cardNumber)"
        }
        let lecture = "L\(source.number) \(item)"
        guard tagRequired else { return lecture }
        guard let moduleTag, !moduleTag.isEmpty else { return nil }
        return "\(moduleTag) \(lecture)"
    }

    private static func tags(for lectures: [FrozenSourceLecture]) -> [UUID: String] {
        let modules = Dictionary(lectures.map { ($0.catalog.moduleID, $0.catalog.moduleName) }, uniquingKeysWith: { first, _ in first })
        guard modules.count > 1 else { return [:] }
        let ordered = modules.sorted {
            let order = $0.value.localizedStandardCompare($1.value)
            return order == .orderedSame ? $0.key.uuidString < $1.key.uuidString : order == .orderedAscending
        }
        var tags: [UUID: String] = [:]
        var used = Set<String>()
        for (id, name) in ordered {
            let transliterated = name.applyingTransform(.toLatin, reverse: false) ?? name
            let ascii = transliterated.applyingTransform(.stripDiacritics, reverse: false) ?? transliterated
            let words = ascii.uppercased().split(whereSeparator: { !$0.isASCII || (!$0.isLetter && !$0.isNumber) })
                .map(String.init).filter { !["AND", "OF", "THE", "FOR", "IN"].contains($0) }
            let initials = words.compactMap { $0.first(where: { $0.isASCII && $0.isLetter }).map(String.init) }
            let lettersAndDigits = Array(ascii.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
            let initialsOrFallback = initials.isEmpty ? ["M"] : initials
            var length = 2
            var candidate = initialsOrFallback.count > 1
                ? initialsOrFallback.prefix(length).joined()
                : String(lettersAndDigits.filter(\.isLetter).prefix(length))
            if candidate.isEmpty { candidate = "M" }
            while used.contains(candidate), initialsOrFallback.count > length {
                length += 1
                candidate = initialsOrFallback.prefix(length).joined()
            }
            if used.contains(candidate) {
                var suffix = 2
                let base = candidate
                while used.contains(candidate) { candidate = "\(base)\(suffix)"; suffix += 1 }
            }
            used.insert(candidate)
            tags[id] = candidate
        }
        return tags
    }

    private static func makePromptLegend(_ lectures: [FrozenSourceLecture], focusOnlyLectureID: UUID?) -> String {
        guard !lectures.isEmpty else { return "" }
        let tagMap = tags(for: lectures)
        let tagRequired = Set(lectures.map { $0.catalog.moduleID }).count > 1
        let groups = Dictionary(grouping: lectures, by: { $0.catalog.moduleID })
        let modules = groups.values.sorted {
            let left = $0.first?.catalog.moduleName ?? ""
            let right = $1.first?.catalog.moduleName ?? ""
            let order = left.localizedStandardCompare(right)
            if order == .orderedSame { return ($0.first?.catalog.moduleID.uuidString ?? "") < ($1.first?.catalog.moduleID.uuidString ?? "") }
            return order == .orderedAscending
        }
        let lines = modules.map { moduleLectures -> String in
            let first = moduleLectures[0]
            let tag = tagMap[first.catalog.moduleID]
            let heading = tagRequired ? "[\(tag ?? "")] \(first.catalog.moduleName)" : first.catalog.moduleName
            let lectureLines = moduleLectures.sorted { $0.catalog.number < $1.catalog.number }.map { source in
                let label = tagRequired ? "\(tag ?? "") L\(source.catalog.number)" : "L\(source.catalog.number)"
                if source.catalog.id == focusOnlyLectureID {
                    return "  - \(label) \"\(source.catalog.name)\" (attached Study context only)"
                }
                let language = source.language.map { "; language: \(languageName($0))" } ?? ""
                return "  - \(label) \"\(source.catalog.name)\" (\(source.pageCount) slides, \(source.catalog.approvedCardCount) approved cards\(language))"
            }
            return ([heading] + lectureLines).joined(separator: "\n")
        }
        return """
        SOURCES (frozen, read-only):
        \(lines.joined(separator: "\n"))
        Search within explicitly selected lectures. Group alternate keywords and phrases by idea, and include each lecture's language when it differs from the question. Cite returned refs exactly, such as [L6 S14], [L5 C9], or [FA L6 S14] when multiple modules are selected. Search hits are snippets; call read_source for the full slide (text and image) or card (with source-slide refs). Source lectures are read-only: never suggest edits or deletions to them.
        """
    }

    private static func languageName(_ code: String) -> String {
        Locale(identifier: "en_US").localizedString(forLanguageCode: code) ?? code
    }

    private static func cardVersionKey(lectureID: UUID, cardID: UUID) -> String {
        "\(lectureID.uuidString)_\(cardID.uuidString)"
    }

    private static func mapIndexError<T>(_ body: () throws -> T) throws -> T {
        do { return try body() }
        catch let error as AIError { throw error }
        catch let error as SourceSearchIndexError {
            switch error {
            case .invalid(let message): throw AIError.invalidResponse(message)
            case .storage(let message), .unavailable(let message): throw AIError.configuration(message)
            }
        }
    }

    private static func libraryRoot(for manifest: SourceSearchManifest, jobDirectory: URL) -> URL {
        let relative = jobDirectory.appendingPathComponent(manifest.libraryRootRelativePath, isDirectory: true).standardizedFileURL
        if let job = LibraryLayout.ManagedJob(jobDirectory), LibraryLayout.usesSQLite(job.root),
           relative.path == job.root.standardizedFileURL.appendingPathComponent("Assets").path {
            // Moving managed assets added one path component to pre-SQLite job folders.
            return job.root.standardizedFileURL
        }
        return relative
    }

    private static func relativePath(from directory: URL, to root: URL) -> String {
        let source = directory.standardizedFileURL.pathComponents
        let destination = root.standardizedFileURL.pathComponents
        var common = 0
        while common < min(source.count, destination.count), source[common] == destination[common] { common += 1 }
        let ups = Array(repeating: "..", count: source.count - common)
        return (ups + Array(destination.dropFirst(common))).joined(separator: "/")
    }

    private static func writeInitialManifest(_ manifest: SourceSearchManifest, jobDirectory: URL) throws {
        let directory = jobDirectory.standardizedFileURL
        let lockURL = directory.appendingPathComponent(".source-search.lock")
        let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw AIError.configuration("Could not lock the frozen source map.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw AIError.configuration("Could not lock the frozen source map.") }
        defer { flock(fd, LOCK_UN) }
        let data = try JSONEncoder.sourceSearchEncoder.encode(manifest)
        try data.write(to: directory.appendingPathComponent("source-search.json"), options: .atomic)
        _ = chmod(directory.appendingPathComponent("source-search.json").path, S_IRUSR | S_IWUSR)
    }

    private static func readManifest(jobDirectory: URL) throws -> SourceSearchManifest {
        try withManifestLock(jobDirectory: jobDirectory, write: false) { $0 }
    }

    private static func mutateManifest<T>(jobDirectory: URL, _ body: (inout SourceSearchManifest) throws -> T) throws -> T {
        try withManifestLock(jobDirectory: jobDirectory, write: true, body)
    }

    private static func withManifestLock<T>(jobDirectory: URL, write: Bool,
                                            _ body: (inout SourceSearchManifest) throws -> T) throws -> T {
        let directory = jobDirectory.standardizedFileURL
        let lockURL = directory.appendingPathComponent(".source-search.lock")
        let fd = Darwin.open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw AIError.configuration("The frozen source map is unavailable.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw AIError.configuration("The frozen source map is busy.") }
        defer { flock(fd, LOCK_UN) }
        let manifestURL = directory.appendingPathComponent("source-search.json")
        guard let data = try? Data(contentsOf: manifestURL),
              var manifest = try? JSONDecoder().decode(SourceSearchManifest.self, from: data), manifest.version == 1 else {
            throw AIError.configuration("The frozen source map is missing or invalid. Start a new chat to refresh sources.")
        }
        let result = try body(&manifest)
        if write {
            try JSONEncoder.sourceSearchEncoder.encode(manifest).write(to: manifestURL, options: .atomic)
            _ = chmod(manifestURL.path, S_IRUSR | S_IWUSR)
        }
        return result
    }
}

private struct FrozenSourceLecture: Codable, Equatable, Sendable {
    var catalog: ChatSourceLecture
    var pdfLayoutRevision: UUID?
    var pdfIdentity: String?
    var pageCount: Int
    var cardsHash: String
    var cardsUpdatedAt: Date
    var hasText: Bool
    var language: String?
    var cardVersions: [UUID: SourceCardVersion]
}

private struct SourceSearchManifest: Codable, Equatable, Sendable {
    var version: Int
    var libraryRootRelativePath: String
    var lectures: [FrozenSourceLecture]
    var references: [String: ChatSourceReference]
    var searchCount: Int
    var fullReadCount: Int
    var readReferences: [String]
    var focusOnlyLectureID: UUID? = nil
    var studyFocusRefs: [String]? = nil
}

private extension JSONEncoder {
    static var sourceSearchEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
