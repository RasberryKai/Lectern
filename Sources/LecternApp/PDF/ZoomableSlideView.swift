import AppKit
import LecternCore
import Observation
import PDFKit
import SwiftUI

/// A single source page, rendered by PDFKit so magnification preserves PDF detail.
struct ZoomableSlideView: View {
    let sourceURL: URL
    let pageIndex: Int
    var layoutRevision: UUID? = nil
    var sourcePageCount: Int? = nil
    @State private var zoom = SlideZoomController()

    var body: some View {
        let request = ZoomableSlideRequest(sourceURL: sourceURL, pageIndex: pageIndex,
                                           layoutRevision: layoutRevision, sourcePageCount: sourcePageCount)
        let state = zoom.state?.request == request ? zoom.state : nil
        let factor = state?.factor ?? 1
        let percent = Int((factor * 100).rounded())
        VStack(spacing: 8) {
            SlidePDFView(request: request, controller: zoom)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay {
                    if state?.failed == true {
                        Label("Slide \(pageIndex + 1) unavailable", systemImage: "exclamationmark.triangle")
                            .font(Theme.caption).foregroundStyle(Theme.quiet)
                    } else if state?.visible != true {
                        ProgressView("Loading slide \(pageIndex + 1)")
                            .controlSize(.small)
                            .font(Theme.caption).foregroundStyle(Theme.quiet)
                    }
                }
            HStack(spacing: 10) {
                Button { zoom.view?.zoom(by: 1 / 1.25) } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .accessibilityLabel("Zoom out")
                .disabled(state?.available != true || factor <= 1.001)
                Text("\(percent)%")
                    .monospacedDigit().frame(minWidth: 42)
                    .accessibilityLabel("Zoom: \(percent) percent of fitted slide")
                Button { zoom.view?.zoom(by: 1.25) } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .accessibilityLabel("Zoom in")
                .disabled(state?.available != true || factor >= 5.999)
                Divider().frame(height: 14)
                Button("Fit") { zoom.view?.fit() }
                    .accessibilityLabel("Fit slide to view")
                    .disabled(state?.available != true)
            }
            .buttonStyle(.plain)
            .font(Theme.small).foregroundStyle(Theme.quiet)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Theme.inset, in: Capsule())
            .help("Pinch to zoom. Scroll to move around the enlarged slide. 100% fits the whole slide.")
        }
    }
}

private nonisolated struct ZoomableSlideRequest: Equatable, Sendable {
    let sourceURL: URL
    let pageIndex: Int
    let layoutRevision: UUID?
    let sourcePageCount: Int?
}

private struct SlidePresentation {
    let request: ZoomableSlideRequest
    let factor: CGFloat
    let visible: Bool
    let available: Bool
    let failed: Bool
}

@Observable @MainActor private final class SlideZoomController {
    var state: SlidePresentation?
    @ObservationIgnored weak var view: ZoomablePDFView?
}

private struct SlidePDFView: NSViewRepresentable {
    let request: ZoomableSlideRequest
    let controller: SlideZoomController

    func makeNSView(context: Context) -> ZoomablePDFView {
        let view = ZoomablePDFView()
        controller.view = view
        view.onZoomChange = { [weak controller, weak view] in
            // PDFKit can notify during SwiftUI layout/update; publish after that pass.
            Task { @MainActor in
                controller?.state = view?.presentation
            }
        }
        return view
    }

    func updateNSView(_ view: ZoomablePDFView, context: Context) {
        view.load(request)
    }

    static func dismantleNSView(_ view: ZoomablePDFView, coordinator: ()) { view.cancelLoad() }
}

@MainActor private final class ZoomablePDFView: PDFView {
    var onZoomChange: (() -> Void)?
    private var request: ZoomableSlideRequest?
    private var loadTask: Task<Void, Never>?
    private var failed = false
    private var fittedScale: CGFloat = 0
    private var relativeZoom: CGFloat = 1
    private var viewportSize: CGSize = .zero
    private var adjustingScale = false
    private let fittedPreview = SlidePreviewImageView()
    private weak var observedScrollView: NSScrollView?
    private var magnificationObservation: NSKeyValueObservation?

    init() {
        super.init(frame: .zero)
        autoScales = false
        displayMode = .singlePage
        displayBox = .cropBox
        displaysPageBreaks = false
        pageShadowsEnabled = false
        backgroundColor = .clear
        fittedPreview.imageScaling = .scaleProportionallyUpOrDown
        addSubview(fittedPreview)
        NotificationCenter.default.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(updatePreview), name: .PDFViewSelectionChanged, object: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func load(_ request: ZoomableSlideRequest) {
        guard self.request != request else { return }
        cancelLoad()
        self.request = request
        fittedScale = 0
        relativeZoom = 1
        viewportSize = .zero
        failed = false
        fittedPreview.image = nil
        document = nil
        setAccessibilityLabel("Slide \(request.pageIndex + 1)")
        reportZoom()

        loadTask = Task { [weak self] in
            let version = await Task.detached(priority: .userInitiated) {
                try? PDFSourceVersion(at: request.sourceURL)
            }.value
            guard !Task.isCancelled, self?.request == request else { return }
            guard let version else {
                self?.failed = true
                self?.reportZoom()
                return
            }

            let detailTask = Task.detached(priority: .userInitiated) {
                try IsolatedPDFPage.load(request, version: version)
            }
            defer { detailTask.cancel() }
            let preview = try? await PDFThumbnailProvider.shared.thumbnail(
                sourceURL: request.sourceURL, pageIndex: request.pageIndex, width: 1120,
                layoutRevision: request.layoutRevision, expectedVersion: version, priority: .userInitiated)
            guard !Task.isCancelled, self?.request == request else { return }
            if let preview { self?.show(preview.image) }

            let detail = try? await detailTask.value
            let latestVersion = await Task.detached(priority: .userInitiated) {
                try? PDFSourceVersion(at: request.sourceURL)
            }.value
            guard !Task.isCancelled, let self, self.request == request else { return }
            guard latestVersion == version else {
                self.fittedPreview.image = nil
                self.failed = true
                self.reportZoom()
                return
            }
            self.document = detail?.document
            self.failed = detail == nil && preview == nil
            self.addSubview(self.fittedPreview, positioned: .above, relativeTo: nil)
            self.needsLayout = true
            self.reportZoom()

            // Prefetch a single neighbor only after the visible request is ready.
            if let detail {
                let neighbor = request.pageIndex + 1 < detail.sourcePageCount ? request.pageIndex + 1 : request.pageIndex - 1
                if neighbor >= 0 {
                    _ = try? await PDFThumbnailProvider.shared.thumbnail(
                        sourceURL: request.sourceURL, pageIndex: neighbor, width: 1120,
                        layoutRevision: request.layoutRevision, expectedVersion: version)
                }
            }
        }
    }

    func cancelLoad() {
        loadTask?.cancel()
        loadTask = nil
    }

    private func show(_ image: NSImage) {
        fittedPreview.image = image
        fittedPreview.frame = bounds
        fittedPreview.isHidden = false
        addSubview(fittedPreview, positioned: .above, relativeTo: nil)
        reportZoom()
    }

    override func layout() {
        super.layout()
        configureScrollView()
        if fittedScale > 0 { updatePreview() }
        else { fittedPreview.frame = bounds }
        guard !adjustingScale, document != nil, bounds.width > 0, bounds.height > 0,
              viewportSize != bounds.size || fittedScale == 0 else { return }
        viewportSize = bounds.size
        adjustingScale = true
        let fitScale = scaleFactorForSizeToFit
        if fitScale.isFinite && fitScale > 0 {
            fittedScale = fitScale
            minScaleFactor = fitScale
            maxScaleFactor = fitScale * 6
            scaleFactor = fitScale * relativeZoom
        }
        adjustingScale = false
        updatePreview()
        reportZoom()
    }

    func zoom(by multiplier: CGFloat) {
        guard fittedScale > 0 else { return }
        scaleFactor = min(maxScaleFactor, max(minScaleFactor, scaleFactor * multiplier))
    }

    func fit() {
        guard fittedScale > 0 else { return }
        scaleFactor = fittedScale
        if let page = document?.page(at: 0) { go(to: page) }
    }

    @objc private func scaleChanged() {
        guard !adjustingScale, fittedScale > 0 else { return }
        relativeZoom = min(6, max(1, scaleFactor / fittedScale))
        updatePreview()
        reportZoom()
    }

    private func configureScrollView() {
        let scrollView = documentView?.enclosingScrollView
        guard observedScrollView !== scrollView else { return }
        observedScrollView = scrollView
        // Let the canvas show through the space around the page.
        scrollView?.drawsBackground = false
        // Native pinch/smart zoom can change the scroll view's magnification
        // without PDFKit posting PDFViewScaleChanged. Both paths use the same scale.
        magnificationObservation = scrollView?.observe(\.magnification) { [weak self] _, _ in
            // AppKit magnification changes, like PDFView's scale notifications,
            // are delivered synchronously on the UI thread.
            MainActor.assumeIsolated { self?.scaleChanged() }
        }
    }

    @objc private func updatePreview() {
        fittedPreview.isHidden = relativeZoom > 1.001 || currentSelection != nil
        if let page = document?.page(at: 0) {
            fittedPreview.frame = convert(page.bounds(for: .cropBox), from: page)
        }
    }

    var presentation: SlidePresentation? {
        request.map {
            SlidePresentation(request: $0, factor: relativeZoom, visible: fittedPreview.image != nil || document != nil,
                              available: document != nil && fittedScale > 0, failed: failed)
        }
    }

    private func reportZoom() { onZoomChange?() }
}

/// PDFKit objects stay on the worker until their single handoff to the PDFView.
/// The worker never retains or accesses the returned document after that handoff.
private nonisolated struct IsolatedPDFPage: @unchecked Sendable {
    let document: PDFDocument
    let sourcePageCount: Int

    static func load(_ request: ZoomableSlideRequest, version: PDFSourceVersion) throws -> Self {
        try Task.checkCancellation()
        guard request.pageIndex >= 0, let source = PDFDocument(url: request.sourceURL),
              request.sourcePageCount == nil || request.sourcePageCount == source.pageCount,
              let page = source.page(at: request.pageIndex)?.copy() as? PDFPage else {
            throw PDFThumbnailError.unreadableSource
        }
        let document = PDFDocument()
        // Scrolling while zoomed must never navigate to another slide.
        document.insert(page, at: 0)
        guard (try? PDFSourceVersion(at: request.sourceURL)) == version else {
            throw PDFThumbnailError.unreadableSource
        }
        return Self(document: document, sourcePageCount: source.pageCount)
    }
}

/// Let the underlying PDF view receive pinch, scroll and selection events.
private final class SlidePreviewImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
