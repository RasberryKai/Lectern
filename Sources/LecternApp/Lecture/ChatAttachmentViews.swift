import AppKit
import ImageIO
import LecternCore
import SwiftUI

struct ChatAttachmentStrip: View {
    private struct ScrollEdges: Equatable {
        var leading = false
        var trailing = false
    }

    let model: any ChatAttachmentSource
    let attachments: [ChatAttachment]
    var isDraft = false
    var pendingCount = 0
    var error: String?
    var remove: ((UUID) -> Void)?
    var dismissError: (() -> Void)?
    let open: (ChatAttachment) -> Void
    @State private var overflow = ScrollEdges()

    init(model: any ChatAttachmentSource, attachments: [ChatAttachment], isDraft: Bool = false,
         pendingCount: Int = 0, error: String? = nil, remove: ((UUID) -> Void)? = nil,
         dismissError: (() -> Void)? = nil, open: @escaping (ChatAttachment) -> Void) {
        self.model = model
        self.attachments = attachments
        self.isDraft = isDraft
        self.pendingCount = pendingCount
        self.error = error
        self.remove = remove
        self.dismissError = dismissError
        self.open = open
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(attachments) { attachment in
                        ChatAttachmentTile(remove: remove.map { action in { action(attachment.id) } },
                                           removeLabel: "Remove \(attachment.filename)") {
                            ChatAttachmentArtwork(model: model, attachment: attachment) {
                                open(attachment)
                            }
                        }
                    }
                    if pendingCount > 0 {
                        HStack(spacing: 8) {
                            ForEach(0..<pendingCount, id: \.self) { _ in
                                ChatAttachmentTile {
                                    ProgressView().controlSize(.small).accessibilityLabel("Preparing attachment")
                                }
                            }
                        }
                        .id("pending")
                    }
                    if let error {
                        ChatAttachmentTile(failed: true, remove: dismissError, removeLabel: "Dismiss attachment error") {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.bad)
                                .help(error).accessibilityLabel("Couldn’t attach file")
                        }
                        .id("failure")
                    }
                }
                .padding(3)
            }
            .frame(height: ChatAttachmentStyle.tileSize + 6)
            .defaultScrollAnchor(isDraft ? .leading : .trailing, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: ScrollEdges.self) { geometry in
                ScrollEdges(leading: geometry.visibleRect.minX > 1,
                            trailing: geometry.visibleRect.maxX < geometry.contentSize.width - 1)
            } action: { _, edges in overflow = edges }
            .mask {
                HStack(spacing: 0) {
                    if overflow.leading {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 19)
                    }
                    Rectangle()
                    if overflow.trailing {
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 19)
                    }
                }
            }
            .onChange(of: pendingCount) { _, count in
                if count > 0 { proxy.scrollTo("pending", anchor: .trailing) }
                else if let last = attachments.last { proxy.scrollTo(last.id, anchor: .trailing) }
            }
            .onChange(of: error) { _, error in
                if error != nil { proxy.scrollTo("failure", anchor: .trailing) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Attached files")
    }
}

private struct ChatAttachmentTile<Content: View>: View {
    var failed = false
    var remove: (() -> Void)?
    var removeLabel = ""
    @ViewBuilder let content: () -> Content
    @State private var hovered = false
    @FocusState private var removeFocused: Bool

    var body: some View {
        let shape = ChatAttachmentStyle.tileShape
        content()
            .frame(width: ChatAttachmentStyle.tileSize, height: ChatAttachmentStyle.tileSize)
            .background(Theme.inset, in: shape)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(hovered && !failed ? Theme.quiet : Theme.borderStrong,
                                   style: StrokeStyle(lineWidth: 1, dash: failed ? [3, 2] : []))
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                if let remove {
                    Button(action: remove) {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .frame(width: 20, height: 20)
                            .background(Theme.surface, in: Circle())
                            .overlay { Circle().strokeBorder(Theme.borderStrong) }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .focused($removeFocused)
                    .opacity(hovered || failed || removeFocused ? 1 : 0)
                    .allowsHitTesting(hovered || failed)
                    .accessibilityLabel(removeLabel)
                    .help(removeLabel)
                    .offset(x: 3, y: -3)
                }
            }
            .onHover { hovered = $0 }
    }
}

private struct ChatAttachmentArtwork: View {
    let model: any ChatAttachmentSource
    let attachment: ChatAttachment
    let open: () -> Void
    @State private var thumbnail: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if thumbnail != nil, let url = model.dragURL(for: attachment) {
                button.onDrag {
                    NSItemProvider(contentsOf: url) ?? NSItemProvider()
                }
            } else {
                button
            }
        }
        .task(id: attachment.id) {
            guard !attachment.isText else { return }
            do {
                let data = try await model.loadAttachmentPreview(attachment)
                thumbnail = await Task.detached {
                    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil as CGImage? }
                    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 160
                    ] as CFDictionary)
                }.value
                failed = thumbnail == nil
            } catch { failed = true }
        }
    }

    private var button: some View {
        Button(action: open) {
            Group {
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1).resizable().scaledToFit().padding(3)
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: failed ? "exclamationmark.triangle" : attachment.isText ? "doc.text" : "photo")
                            .font(.system(size: 17))
                        if attachment.isText { Text("TXT").font(Theme.caption.weight(.semibold)) }
                    }
                    .foregroundStyle(failed ? Theme.bad : Theme.quiet)
                }
            }
            .frame(width: ChatAttachmentStyle.tileSize, height: ChatAttachmentStyle.tileSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(attachment.filename)
        .accessibilityLabel("Preview \(attachment.filename)")
    }
}

struct ChatAttachmentPreviewSelection {
    let attachment: ChatAttachment
    let isDraft: Bool
}

struct ChatAttachmentPreview: View {
    let model: any ChatAttachmentSource
    let attachment: ChatAttachment
    let close: () -> Void
    var remove: (() -> Void)?
    @State private var image: NSImage?
    @State private var text: String?
    @State private var failed = false
    @FocusState private var closeFocused: Bool
    @AccessibilityFocusState private var previewFocused: Bool

    var body: some View {
        GeometryReader { geometry in
            let width = min(520, max(0, geometry.size.width - 32))
            let height = min(width * 0.65, max(65, geometry.size.height - 115))
            ZStack {
                Theme.previewScrim.contentShape(Rectangle()).onTapGesture(perform: close)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 10) {
                    previewContent
                        .frame(maxWidth: .infinity)
                        .frame(height: height)
                        .background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.m))
                        .clipShape(RoundedRectangle(cornerRadius: Radius.m))
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(attachment.filename).font(Theme.body.weight(.semibold))
                                .lineLimit(1).truncationMode(.middle).help(attachment.filename)
                            Text(details).font(Theme.caption).foregroundStyle(Theme.quiet).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if let remove { Button("Remove", action: remove) }
                        Button(action: close) {
                            Image(systemName: "xmark")
                        }
                        .help("Close attachment preview")
                        .accessibilityLabel("Close attachment preview")
                        .keyboardShortcut(.cancelAction)
                        .focused($closeFocused)
                    }
                }
                .padding(12)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.l))
                .overlay { RoundedRectangle(cornerRadius: Radius.l).strokeBorder(Theme.borderStrong).allowsHitTesting(false) }
                .shadow(color: Theme.shadow.opacity(0.32), radius: 25, y: 12)
                .frame(width: width)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Attachment preview")
                .accessibilityFocused($previewFocused)
            }
        }
        .task(id: attachment.id) {
            closeFocused = true
            previewFocused = true
            do {
                let data = try await model.loadAttachmentPreview(attachment)
                if attachment.isText { text = String(data: data, encoding: .utf8) }
                else { image = NSImage(data: data) }
                failed = image == nil && text == nil
            } catch { failed = true }
        }
    }

    private var details: String {
        if let count = attachment.wordCount { return Format.count(count, "word") }
        let size = ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file)
        guard let rep = image?.representations.first else { return size }
        return "\(rep.pixelsWide) × \(rep.pixelsHigh) · \(size)"
    }

    @ViewBuilder private var previewContent: some View {
        if let image {
            Image(nsImage: image).resizable().scaledToFit().padding(12).accessibilityLabel(attachment.filename)
        } else if let text {
            ScrollView {
                Text(text).font(Theme.body).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
        } else if failed {
            Text("This attachment is unavailable.").font(Theme.body).foregroundStyle(Theme.quiet)
        } else {
            ProgressView().controlSize(.small).accessibilityLabel("Loading preview")
        }
    }
}

/// Shared attachment UI. Only saved lecture attachments expose a file URL for dragging out.
@MainActor protocol ChatAttachmentSource {
    func loadAttachmentPreview(_ attachment: ChatAttachment) async throws -> Data
    func dragURL(for attachment: ChatAttachment) -> URL?
}

extension LectureWindowModel: ChatAttachmentSource {
    func dragURL(for attachment: ChatAttachment) -> URL? {
        app.store.chatAttachmentURL(moduleID: ref.moduleID, lectureID: ref.lectureID, attachment: attachment)
    }

    func loadAttachmentPreview(_ attachment: ChatAttachment) async throws -> Data {
        try await app.store.loadChatAttachment(moduleID: ref.moduleID, lectureID: ref.lectureID, attachment: attachment)
    }
}

private enum ChatAttachmentStyle {
    static let tileSize: CGFloat = 64
    static let tileShape = RoundedRectangle(cornerRadius: Radius.m)
}
