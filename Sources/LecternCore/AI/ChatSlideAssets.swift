import AppKit
import Foundation
import OSLog
import PDFKit

public struct ChatSlideAssetMetrics: Sendable {
    public fileprivate(set) var hits = 0
    public fileprivate(set) var snapshotHits = 0
    public fileprivate(set) var renders = 0
    public fileprivate(set) var evictions = 0
    public fileprivate(set) var residentBytes = 0
}

struct PreparedChatSlides: Sendable {
    var slides: [ChatSlide] = []
    var hashes: [String: String] = [:]
    var manifest: ChatSlideAssetCache.SnapshotAssets?
}

/// One worker per runner. It can reuse rendered bytes while the runner continues
/// to deliver progress and service cancellation for other jobs.
actor ChatSlideAssetWorker {
    private var cache = ChatSlideAssetCache(byteLimit: 96 * 1024 * 1024)

    var metrics: ChatSlideAssetMetrics { cache.metrics }

    func snapshot(_ lecture: Lecture, refs: [ContextRef], source: URL, version: PDFSourceVersion?, directory: URL,
                  cardScope: ReviewCardScope, slideTexts: [Int: String]) throws -> (ChatSnapshot, ChatSlideAssetCache.SnapshotAssets?) {
        try JobRunner.chatSnapshot(lecture: lecture, refs: refs, source: source, directory: directory,
                                   cardScope: cardScope, slideTexts: slideTexts, version: version, cache: &cache)
    }

    func retain(_ manifest: ChatSlideAssetCache.SnapshotAssets) {
        cache.retain(manifest)
    }
}

struct ChatSlideAssetCache {
    struct SourceKey: Hashable, Sendable {
        let url: URL
        let version: PDFSourceVersion
        let layoutRevision: UUID?
    }
    private struct Key: Hashable {
        let source: SourceKey
        let page: Int
    }
    struct Asset {
        let png: Data
        let hash: String
    }
    struct SnapshotAssets: Sendable {
        struct FileDigest: Sendable {
            let hash: String
            let bytes: Int
        }

        let source: SourceKey
        let directory: URL
        var images: [String: FileDigest] = [:]
        var texts: [String: FileDigest] = [:]

        func read(at path: String) -> Asset? {
            guard let image = images[path], let bytes = verifiedBytes(at: path, asset: image) else { return nil }
            return Asset(png: bytes, hash: image.hash)
        }

        func readText(at path: String) -> String? {
            guard let text = texts[path], let bytes = verifiedBytes(at: path, asset: text) else { return nil }
            return String(data: bytes, encoding: .utf8)
        }

        private func verifiedBytes(at path: String, asset: FileDigest) -> Data? {
            guard let file = try? FileHandle(forReadingFrom: directory.appendingPathComponent(path)) else { return nil }
            defer { try? file.close() }
            guard let bytes = try? file.read(upToCount: asset.bytes + 1),
                  bytes.count == asset.bytes, PromptBuilder.hash(bytes) == asset.hash else { return nil }
            return bytes
        }
    }

    static let sourceReadError = AIError.slideRead("The lecture PDF could not be opened. Restore its source file and try again.")
    private static let signposter = OSSignposter(subsystem: "com.lectern.mac", category: "PDF")
    let byteLimit: Int
    private(set) var metrics = ChatSlideAssetMetrics()
    private var assets: [Key: Asset] = [:]
    private var accessOrder: [Key] = []
    // Recent job directories already contain frozen PNGs. Keep only a few
    // manifests so a document bigger than the memory budget can still be reused.
    private var snapshots: [SnapshotAssets] = []

    init(byteLimit: Int) { self.byteLimit = byteLimit }

    mutating func prepare(_ lecture: Lecture, source: URL, version: PDFSourceVersion?, directory: URL,
                          slideTexts: [Int: String]) throws -> PreparedChatSlides {
        guard lecture.pageCount > 0 else { return PreparedChatSlides() }
        guard let version else { throw Self.sourceReadError }
        try Task.checkCancellation()
        try Self.verifySource(source, version: version)
        let signpost = Self.signposter.beginInterval("Chat slide assets", id: Self.signposter.makeSignpostID())
        let initialMetrics = metrics
        defer {
            let finalMetrics = metrics
            Self.signposter.endInterval("Chat slide assets", signpost,
                "renders=\(finalMetrics.renders - initialMetrics.renders) hits=\(finalMetrics.hits - initialMetrics.hits) residentBytes=\(finalMetrics.residentBytes)")
        }

        var result = PreparedChatSlides()
        let sourceKey = SourceKey(url: source, version: version, layoutRevision: lecture.pdfLayoutRevision)
        let previousSnapshot = snapshots.first { $0.source == sourceKey }
        var currentSnapshot = SnapshotAssets(source: sourceKey, directory: directory)
        // A warm send can reuse validated frozen text and images without reopening PDFKit.
        var document: PDFDocument?
        func pdfPage(_ index: Int) throws -> PDFPage {
            if document == nil {
                guard let opened = PDFDocument(url: source), opened.pageCount == lecture.pageCount else {
                    throw Self.sourceReadError
                }
                document = opened
            }
            guard let page = document?.page(at: index) else {
                throw AIError.slideRead("Slide \(index + 1) could not be read.")
            }
            return page
        }

        for index in 0..<lecture.pageCount {
            try Task.checkCancellation()
            let page = index + 1
            let key = Key(source: sourceKey, page: page)
            let path = String(format: "slides/%03d.png", page)
            let asset: Asset
            if let cached = assets[key] {
                metrics.hits += 1
                accessOrder.removeAll { $0 == key }
                accessOrder.append(key)
                asset = cached
            } else if let frozen = previousSnapshot?.read(at: path) {
                metrics.hits += 1
                metrics.snapshotHits += 1
                asset = frozen
            } else {
                // Check before caching a render so a changed source cannot deposit
                // pages under the old identity, even when preparation is interrupted.
                try Self.verifySource(source, version: version)
                let image = try pdfPage(index).thumbnail(of: NSSize(width: 1400, height: 1400), for: .cropBox)
                let bitmap = (image.representations.first as? NSBitmapImageRep)
                    ?? image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }
                guard let png = bitmap?.representation(using: .png, properties: [:]) else {
                    throw AIError.slideRead("Slide \(page) could not be rendered.")
                }
                metrics.renders += 1
                try Self.verifySource(source, version: version)
                asset = Asset(png: png, hash: PromptBuilder.hash(png))
                remember(asset, key: key)
            }
            let textPath = String(format: "slides/%03d.txt", page)
            let text = try slideTexts[page] ?? previousSnapshot?.readText(at: textPath) ?? pdfPage(index).string ?? ""
            let textBytes = Data(text.utf8)
            let textHash = PromptBuilder.hash(textBytes)

            // Each job owns its immutable copy. Cache eviction or source replacement
            // cannot change the image a provider or retained retry reads.
            try asset.png.write(to: directory.appendingPathComponent(path), options: .atomic)
            try textBytes.write(to: directory.appendingPathComponent(textPath), options: .atomic)
            currentSnapshot.images[path] = SnapshotAssets.FileDigest(hash: asset.hash, bytes: asset.png.count)
            result.hashes[path] = asset.hash
            currentSnapshot.texts[textPath] = SnapshotAssets.FileDigest(hash: textHash, bytes: textBytes.count)
            result.hashes[textPath] = textHash
            result.slides.append(ChatSlide(page: page, text: text, note: lecture.slides[index].note, imagePath: path))
        }
        try Self.verifySource(source, version: version)
        result.manifest = currentSnapshot
        return result
    }

    mutating func retain(_ committed: SnapshotAssets) {
        snapshots.removeAll { $0.source == committed.source }
        snapshots.insert(committed, at: 0)
        if snapshots.count > 3 { snapshots.removeLast() }
    }

    static func verifySource(_ source: URL, version: PDFSourceVersion) throws {
        guard (try? PDFSourceVersion(at: source)) == version else { throw LectureError.staleSnapshot }
    }

    private mutating func remember(_ asset: Asset, key: Key) {
        guard asset.png.count <= byteLimit else { return }
        while metrics.residentBytes + asset.png.count > byteLimit, !accessOrder.isEmpty {
            let oldest = accessOrder.removeFirst()
            if let removed = assets.removeValue(forKey: oldest) {
                metrics.residentBytes -= removed.png.count
                metrics.evictions += 1
            }
        }
        accessOrder.append(key)
        assets[key] = asset
        metrics.residentBytes += asset.png.count
    }
}
