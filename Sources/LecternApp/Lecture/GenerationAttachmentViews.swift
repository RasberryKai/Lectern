import ImageIO
import LecternCore
import SwiftUI

enum GenerationAttachmentStyle {
    static let tileSize: CGFloat = 64
    static let tileShape = RoundedRectangle(cornerRadius: 8)
    static let inset = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: 0x252622) : NSColor(hex: 0xF5F5F2)
    })
}

struct GenerationAttachmentStrip: View {
    let files: [GenerationSupportingFile]
    let failures: [GenerationAttachmentFailure]
    let pendingCount: Int
    let open: (UUID) -> Void
    let remove: (UUID) -> Void
    let dismissFailure: (UUID) -> Void
    @State private var overflow = ScrollEdges()

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(files) { file in
                    GenerationAttachmentTile(name: file.name, remove: { remove(file.id) }) {
                        Button { open(file.id) } label: {
                            GenerationFileArtwork(file: file)
                        }
                        .buttonStyle(.plain)
                        .help(file.name)
                        .accessibilityLabel("Preview \(file.name)")
                    }
                }
                ForEach(failures) { failure in
                    GenerationAttachmentTile(name: failure.name, failed: true, remove: { dismissFailure(failure.id) }) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Theme.bad)
                            .frame(width: GenerationAttachmentStyle.tileSize, height: GenerationAttachmentStyle.tileSize)
                            .help(failure.message)
                            .accessibilityLabel("Couldn’t attach \(failure.name)")
                    }
                }
                ForEach(0..<pendingCount, id: \.self) { _ in
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: GenerationAttachmentStyle.tileSize, height: GenerationAttachmentStyle.tileSize)
                        .background(GenerationAttachmentStyle.inset, in: GenerationAttachmentStyle.tileShape)
                        .overlay { GenerationAttachmentStyle.tileShape.strokeBorder(Theme.borderStrong) }
                        .accessibilityLabel("Preparing attachment")
                }
            }
            .padding(.top, 6)
            .padding(.trailing, 6)
        }
        .frame(height: GenerationAttachmentStyle.tileSize + 6)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: ScrollEdges.self) { geometry in
            ScrollEdges(leading: geometry.visibleRect.minX > 1, trailing: geometry.visibleRect.maxX < geometry.contentSize.width - 1)
        } action: { _, edges in overflow = edges }
        .mask {
            HStack(spacing: 0) {
                if overflow.leading {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 19)
                }
                Rectangle().fill(.black)
                if overflow.trailing {
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 19)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Attached files")
    }

    private struct ScrollEdges: Equatable {
        var leading = false
        var trailing = false
    }
}

private struct GenerationAttachmentTile<Content: View>: View {
    let name: String
    var failed = false
    let remove: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovered = false
    @FocusState private var removeFocused: Bool

    var body: some View {
        let shape = GenerationAttachmentStyle.tileShape
        content()
            .background(GenerationAttachmentStyle.inset, in: shape)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(hovered && !failed ? Theme.quiet : Theme.borderStrong,
                                   style: StrokeStyle(lineWidth: 1, dash: failed ? [3, 2] : []))
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 20, height: 20)
                        .background(Theme.surface, in: Circle())
                        .overlay { Circle().strokeBorder(Theme.borderStrong) }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focused($removeFocused)
                .opacity(hovered || failed || removeFocused ? 1 : 0)
                .allowsHitTesting(hovered || failed)
                .help("Remove \(name)")
                .accessibilityLabel("Remove \(name)")
                .offset(x: 6, y: -6)
            }
            .onHover { hovered = $0 }
            .accessibilityAction(named: Text("Remove \(name)"), remove)
    }
}

private struct GenerationFileArtwork: View {
    let file: GenerationSupportingFile
    @State private var thumbnail: CGImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .padding(3)
            } else {
                VStack(spacing: 4) {
                    Image(systemName: file.image != nil ? "photo" : "doc")
                        .font(.system(size: 19))
                    if file.image == nil {
                        Text(file.name.lowercased().hasSuffix(".pdf") ? "PDF" : "TXT")
                            .font(Theme.caption.weight(.semibold))
                    }
                }
                .foregroundStyle(Theme.quiet)
            }
        }
        .frame(width: GenerationAttachmentStyle.tileSize, height: GenerationAttachmentStyle.tileSize)
        .contentShape(Rectangle())
        .accessibilityHidden(true)
        .task(id: file.id) {
            guard let data = file.image?.data else { return }
            thumbnail = await Task.detached {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil as CGImage? }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 128
                ] as CFDictionary)
            }.value
        }
    }
}

struct GenerationAttachmentPreview: View {
    let file: GenerationSupportingFile
    let close: () -> Void
    let remove: () -> Void
    @AccessibilityFocusState private var focused: Bool
    @State private var image: NSImage?
    @State private var details: String?

    var body: some View {
        GeometryReader { geometry in
            let cardWidth = min(520, geometry.size.width - 44)
            let previewHeight = min((cardWidth - 28) * 0.675, max(110, geometry.size.height - 185))
            ZStack {
                Button(action: close) {
                    Color.black.opacity(0.58)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close attachment preview")

                VStack(alignment: .leading, spacing: 10) {
                    previewContent
                        .frame(maxWidth: .infinity)
                        .frame(height: previewHeight)
                        .background(GenerationAttachmentStyle.inset, in: RoundedRectangle(cornerRadius: 8))
                    HStack(spacing: 10) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                filename.fixedSize(horizontal: true, vertical: false)
                                if let details { metadata(details).fixedSize() }
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                filename
                                if let details { metadata(details) }
                            }
                        }
                        Spacer(minLength: 0)
                        Button("Remove", action: remove)
                            .buttonStyle(GenerationToolButtonStyle())
                    }
                }
                .foregroundStyle(Theme.ink)
                .padding(14)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.borderStrong).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.32), radius: 25, y: 12)
                .frame(width: cardWidth)
                .padding(.horizontal, 22)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Attachment preview")
            }
        }
        .task(id: file.id) {
            focused = true
            guard let data = file.image?.data else { return }
            image = NSImage(data: data)
            let size = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = properties[kCGImagePropertyPixelWidth] as? Int,
               let height = properties[kCGImagePropertyPixelHeight] as? Int {
                details = "\(width) × \(height) · \(size)"
            } else {
                details = size
            }
        }
    }

    private var filename: some View {
        Text(file.name)
            .font(Theme.body.weight(.semibold))
            .lineLimit(1)
            .truncationMode(.middle)
            .help(file.name)
            .accessibilityFocused($focused)
    }

    private func metadata(_ details: String) -> some View {
        Text(details).font(Theme.small).foregroundStyle(Theme.quiet)
    }

    @ViewBuilder private var previewContent: some View {
        if let text = file.textExcerpt {
            ScrollView {
                Text(text)
                    .font(Theme.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .accessibilityLabel("Extracted text")
        } else if let image {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .padding(16)
                .accessibilityLabel(file.name)
        } else {
            ProgressView().controlSize(.small).accessibilityLabel("Loading preview")
        }
    }
}
