import AppKit
import CryptoKit
import Foundation
import ImageIO
import LecternCore
import OSLog
import PDFKit
import SwiftUI

nonisolated struct PDFThumbnail: @unchecked Sendable {
    let image: NSImage
    let byteCost: Int

    init(image: NSImage) {
        self.image = image
        byteCost = image.representations.reduce(0) { cost, representation in
            cost + max(0, representation.pixelsWide) * max(0, representation.pixelsHigh) * 4
        }
    }
}

nonisolated enum PDFThumbnailError: LocalizedError, Equatable, Sendable {
    case invalidRequest, unreadableSource

    var errorDescription: String? {
        switch self {
        case .invalidRequest: "The thumbnail request is invalid."
        case .unreadableSource: "The source PDF could not be opened."
        }
    }
}

/// Derived raster previews. Live zoom is handled by an isolated PDFKit page.
actor PDFThumbnailProvider {
    static let shared = PDFThumbnailProvider()
    private static let signposter = OSSignposter(subsystem: "com.lectern.mac", category: "PDF")

    private let cacheDirectory: URL
    private let memoryLimit = 64 * 1024 * 1024
    private let diskLimit = 256 * 1024 * 1024
    private var memoryCache: [String: PDFThumbnail] = [:]
    private var memoryOrder: [String] = []
    private var memoryBytes = 0
    private var diskCache: [URL: DiskEntry]?
    private var diskBytes = 0
    private var inFlight: [String: Task<RenderedThumbnail, Error>] = [:]

    private struct DiskEntry {
        var bytes: Int
        var accessedAt: Date
    }
    private nonisolated struct RenderedThumbnail: Sendable {
        let preview: PDFThumbnail
        let newPNG: Data?
    }

    init() {
        if let fixture = QAFixture.root ?? PreviewStorage.root {
            cacheDirectory = fixture.appendingPathComponent("Thumbnails", isDirectory: true)
        } else if let isolatedRoot = ProcessInfo.processInfo.environment["LECTERN_THUMBNAIL_CACHE_ROOT"] {
            cacheDirectory = URL(fileURLWithPath: isolatedRoot, isDirectory: true)
        } else {
            cacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Lectern/Thumbnails", isDirectory: true)
        }
    }

    /// `pageIndex` is zero based, matching PDFKit and `SlideState.pageIndex`.
    func thumbnail(sourceURL: URL, pageIndex: Int, width: CGFloat, layoutRevision: UUID? = nil,
                   expectedVersion: PDFSourceVersion? = nil, priority: TaskPriority = .utility) async throws -> PDFThumbnail {
        try Task.checkCancellation()
        guard pageIndex >= 0, width.isFinite, width > 0 else { throw PDFThumbnailError.invalidRequest }
        guard let version = try? PDFSourceVersion(at: sourceURL), expectedVersion == nil || expectedVersion == version else {
            throw PDFThumbnailError.unreadableSource
        }
        let maxPixels = min(2240, (width / 80).rounded(.up) * 160)
        let keyText = "preview-v2|\(sourceURL.path)|\(version)|\(layoutRevision?.uuidString ?? "legacy")|\(pageIndex)|\(maxPixels)"
        let key = SHA256.hash(data: Data(keyText.utf8)).map { String(format: "%02x", $0) }.joined()
        if let hit = memoryCache[key] {
            memoryOrder.removeAll { $0 == key }
            memoryOrder.append(key)
            let resident = memoryBytes
            Self.signposter.emitEvent("Preview memory hit", "residentBytes=\(resident)")
            return hit
        }
        if let existing = inFlight[key] {
            let result = try await existing.value.preview
            try Task.checkCancellation()
            guard (try? PDFSourceVersion(at: sourceURL)) == version else { throw PDFThumbnailError.unreadableSource }
            return result
        }

        let cacheURL = cacheDirectory.appendingPathComponent("\(key).png")
        let task = Task.detached(priority: priority) {
            try Self.loadThumbnail(cacheURL: cacheURL, sourceURL: sourceURL, pageIndex: pageIndex, maxPixels: maxPixels)
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        let result = try await task.value
        guard (try? PDFSourceVersion(at: sourceURL)) == version else { throw PDFThumbnailError.unreadableSource }
        remember(result.preview, key: key)
        try? recordDiskAsset(result.newPNG, at: cacheURL)
        try Task.checkCancellation()
        return result.preview
    }

    private nonisolated static func loadThumbnail(cacheURL: URL, sourceURL: URL, pageIndex: Int,
                                                  maxPixels: CGFloat) throws -> RenderedThumbnail {
        if let source = CGImageSourceCreateWithURL(cacheURL as CFURL, nil),
           let cached = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            signposter.emitEvent("Preview disk hit")
            let image = NSImage(cgImage: cached, size: NSSize(width: cached.width, height: cached.height))
            return RenderedThumbnail(preview: PDFThumbnail(image: image), newPNG: nil)
        }
        let interval = signposter.beginInterval("Render preview", id: signposter.makeSignpostID())
        defer { signposter.endInterval("Render preview", interval) }
        guard let document = PDFDocument(url: sourceURL), let page = document.page(at: pageIndex) else {
            throw PDFThumbnailError.unreadableSource
        }
        let image = try render(page, maxPixels: maxPixels)
        let png = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            .flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        return RenderedThumbnail(preview: PDFThumbnail(image: image), newPNG: png)
    }

    /// Explanation attachments are already assembled in memory, including practice PDFs.
    nonisolated static func render(_ page: PDFPage, maxPixels: CGFloat) throws -> NSImage {
        let bounds = page.bounds(for: .cropBox)
        let longestSide = max(bounds.width, bounds.height)
        guard longestSide.isFinite, longestSide > 0 else { throw PDFThumbnailError.unreadableSource }
        let scale = maxPixels / longestSide
        let size = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        return page.thumbnail(of: size, for: .cropBox)
    }

    private func remember(_ thumbnail: PDFThumbnail, key: String) {
        guard thumbnail.byteCost > 0, thumbnail.byteCost <= memoryLimit else { return }
        while memoryBytes + thumbnail.byteCost > memoryLimit, !memoryOrder.isEmpty {
            if let removed = memoryCache.removeValue(forKey: memoryOrder.removeFirst()) {
                memoryBytes -= removed.byteCost
                Self.signposter.emitEvent("Preview memory eviction", "bytes=\(removed.byteCost)")
            }
        }
        memoryOrder.append(key)
        memoryCache[key] = thumbnail
        memoryBytes += thumbnail.byteCost
    }

    private func recordDiskAsset(_ png: Data?, at url: URL) throws {
        let files = FileManager.default
        if diskCache == nil {
            let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
            let existing = (try? files.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: Array(keys))) ?? []
            diskCache = [:]
            for file in existing where file.pathExtension == "png" && file.deletingPathExtension().lastPathComponent.count == 64 {
                guard let values = try? file.resourceValues(forKeys: keys), let bytes = values.fileSize else { continue }
                diskCache?[file] = DiskEntry(bytes: bytes, accessedAt: values.contentModificationDate ?? .distantPast)
                diskBytes += bytes
            }
        }
        let now = Date()
        let incomingBytes = png?.count ?? 0
        guard incomingBytes <= diskLimit else { return }
        diskCache?[url]?.accessedAt = now
        if diskBytes + incomingBytes - (png == nil ? 0 : (diskCache?[url]?.bytes ?? 0)) > diskLimit {
            let oldest = (diskCache ?? [:]).sorted { $0.value.accessedAt < $1.value.accessedAt }
            for (file, entry) in oldest where file != url || png == nil {
                if (try? files.removeItem(at: file)) != nil || !files.fileExists(atPath: file.path) {
                    diskCache?[file] = nil
                    diskBytes -= entry.bytes
                    Self.signposter.emitEvent("Preview disk eviction", "bytes=\(entry.bytes)")
                }
                if diskBytes + incomingBytes - (png == nil ? 0 : (diskCache?[url]?.bytes ?? 0)) <= diskLimit { break }
            }
        }
        if let png {
            let previousBytes = diskCache?[url]?.bytes ?? 0
            guard diskBytes + png.count - previousBytes <= diskLimit else { return }
            try files.createDirectory(at: cacheDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try png.write(to: url, options: .atomic)
            diskCache?[url] = DiskEntry(bytes: png.count, accessedAt: now)
            diskBytes += png.count - previousBytes
        }
    }
}

/// A rendered slide that loads lazily and keeps its aspect ratio.
struct SlideImage: View {
    let sourceURL: URL
    /// Zero based.
    let pageIndex: Int
    var width: CGFloat
    var cornerRadius: CGFloat = Radius.s
    var layoutRevision: UUID? = nil
    var sourcePageCount: Int? = nil
    @State private var visiblePreview: (request: Request, image: NSImage?)?

    private struct Request: Equatable {
        let source: URL
        let page: Int
        let widthBucket: CGFloat
        let layoutRevision: UUID?
        let sourcePageCount: Int?
    }

    var body: some View {
        let request = Request(source: sourceURL, page: pageIndex, widthBucket: (width / 80).rounded(.up),
                              layoutRevision: layoutRevision, sourcePageCount: sourcePageCount)
        let current = visiblePreview.flatMap { $0.request == request ? $0 : nil }
        Group {
            if let image = current?.image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Rectangle().fill(Theme.inset)
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .overlay {
                        if current != nil {
                            Label("Slide \(pageIndex + 1) unavailable", systemImage: "exclamationmark.triangle")
                                .font(Theme.caption).foregroundStyle(Theme.quiet)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .task(id: request) {
            let preview = try? await PDFThumbnailProvider.shared.thumbnail(sourceURL: sourceURL, pageIndex: pageIndex,
                                                                           width: width, layoutRevision: layoutRevision)
            guard !Task.isCancelled else { return }
            visiblePreview = (request, preview?.image)
        }
        .accessibilityLabel("Slide \(pageIndex + 1)")
    }
}
