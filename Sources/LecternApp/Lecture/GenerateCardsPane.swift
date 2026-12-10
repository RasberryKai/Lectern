import LecternCore
import SwiftUI

struct GenerationSourceChip: Identifiable {
    let id: UUID
    let title: String
    let remove: () -> Void
}

struct GenerateCardsPane<SourcePicker: View>: View {
    @Binding var instructions: String
    @Binding var showSources: Bool
    let slideCount: Int
    let canGenerate: Bool
    let isStarting: Bool
    let provider: String
    let contextSummary: String
    let contextDetails: [String]
    let sources: [GenerationSourceChip]
    let files: [GenerationSupportingFile]
    let failures: [GenerationAttachmentFailure]
    let pendingFileCount: Int
    let canAttach: Bool
    @Binding var previewID: UUID?
    let onClose: () -> Void
    let onAttachFiles: () -> Void
    let onReceiveFiles: ([ChatImageInput]) -> Bool
    let onRemoveFile: (UUID) -> Void
    let onDismissFailure: (UUID) -> Void
    let onChangeProvider: () -> Void
    let onGenerate: () -> Void
    @ViewBuilder let sourcePicker: () -> SourcePicker

    @State private var dropTargeted = false
    @State private var contextExpanded = false
    @State private var toolbarHeight: CGFloat = 28
    @State private var errorHeight: CGFloat = 16
    @State private var contextHeight: CGFloat = 110

    var body: some View {
        let preview = files.first { $0.id == previewID }
        VStack(alignment: .leading, spacing: 16) {
            header
            composer
            contextDisclosure
            if slideCount > 100 {
                ErrorBanner(message: "Select up to 100 slides per request.")
            } else if slideCount == 0 {
                Text("Tick the slides you want to generate cards from.")
                    .font(Theme.small)
                    .foregroundStyle(Theme.quiet)
            }
            footer
        }
        .padding(.horizontal, 25)
        .padding(.top, 22)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.sidebar)
        .disabled(preview != nil)
        .accessibilityHidden(preview != nil)
        .overlay {
            if let preview {
                GenerationAttachmentPreview(file: preview, close: { previewID = nil }) {
                    previewID = nil
                    onRemoveFile(preview.id)
                }
            }
        }
        .onChange(of: canAttach) { _, enabled in
            if !enabled { dropTargeted = false }
        }
    }

    private var header: some View {
        HStack {
            Text("Generate cards")
                .font(Theme.heading(24))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.quiet)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close Generate cards")
            .accessibilityLabel("Close Generate cards")
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 11) {
            composerField
            if !failures.isEmpty { attachmentErrors }
        }
    }

    private var composerField: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        return VStack(alignment: .leading, spacing: 11) {
            instructionsEditor
            if !files.isEmpty || !failures.isEmpty || pendingFileCount > 0 {
                GenerationAttachmentStrip(files: files, failures: failures, pendingCount: pendingFileCount,
                                          open: { previewID = $0 }, remove: onRemoveFile, dismissFailure: onDismissFailure)
                    .disabled(isStarting)
            }
            toolbar
        }
        .padding(.horizontal, 15)
        .padding(.top, 13)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .opacity(dropTargeted ? 0.1 : 1)
        .background(Theme.surface, in: shape)
        .overlay {
            if dropTargeted {
                VStack(spacing: 7) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 17, weight: .medium))
                    Text("Drop to attach").font(Theme.heading(14))
                    Text("Images, PDFs and text files").font(Theme.body).foregroundStyle(Theme.quiet)
                }
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    shape.strokeBorder(Theme.ink, style: StrokeStyle(lineWidth: 1.25, dash: [2.5, 1.5]))
                }
                .allowsHitTesting(false)
            } else {
                shape.strokeBorder(Theme.borderStrong).allowsHitTesting(false)
            }
        }
        .overlay {
            GenerationAttachmentDrop(enabled: canAttach, isTargeted: $dropTargeted, receive: onReceiveFiles)
        }
    }

    private var instructionsEditor: some View {
        GenerationInstructionsEditor(text: $instructions, editable: !isStarting && previewID == nil, receive: onReceiveFiles)
            .frame(minHeight: 50, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                if instructions.isEmpty {
                    Text("What should these cards focus on?")
                        .font(.system(size: GenerationInstructionsEditor.fontSize))
                        .foregroundStyle(Theme.faint)
                        .padding(.top, 3)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    private var toolbar: some View {
        ScrollView {
            ChatChipFlow(horizontalSpacing: 8, verticalSpacing: 5) {
                Button(action: onAttachFiles) {
                    Label("Attach files", systemImage: "paperclip")
                }
                .buttonStyle(GenerationToolButtonStyle())
                .help("Attach files as supporting material")
                .accessibilityIdentifier("generationAttachFiles")
                .disabled(!canAttach)

                Button { showSources.toggle() } label: {
                    Label("Sources", systemImage: "books.vertical")
                }
                .buttonStyle(GenerationToolButtonStyle())
                .help("Choose other lectures as supporting material")
                .accessibilityIdentifier("generationSources")
                .popover(isPresented: $showSources, arrowEdge: .bottom, content: sourcePicker)

                ForEach(sources) { source in
                    ChatComposerChip(isSource: true, title: source.title, remove: source.remove) {
                        Button { showSources = true } label: {
                            Label(source.title, systemImage: "books.vertical").truncationMode(.middle)
                        }
                        .buttonStyle(.plain)
                        .help(source.title)
                        .accessibilityLabel("\(source.title), supporting lecture source")
                    }
                    .frame(height: 28)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { toolbarHeight = $0 }
        }
        .frame(height: min(toolbarHeight, 94))
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(toolbarHeight > 94 ? .automatic : .hidden)
        .disabled(isStarting)
    }

    private var attachmentErrors: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(failures) { failure in
                    Text(failure.message)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { errorHeight = $0 }
        }
        .frame(height: min(errorHeight, 64))
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(errorHeight > 64 ? .automatic : .hidden)
        .font(Theme.body)
        .foregroundStyle(Theme.bad)
        .accessibilityLabel("Attachment errors")
    }

    private var contextDisclosure: some View {
        DisclosureGroup(isExpanded: $contextExpanded) {
            ScrollView {
                contextRows
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contextHeight = $0 }
            }
            .frame(height: min(contextHeight, 110))
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(contextHeight > 110 ? .automatic : .hidden)
            .padding(.top, 5)
        } label: {
            Text(contextSummary.isEmpty ? "Also sent" : "Also sent: \(contextSummary)")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Theme.small)
        .foregroundStyle(Theme.quiet)
        .accessibilityIdentifier("generationAlsoSent")
    }

    private var contextRows: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(contextDetails.enumerated()), id: \.offset) { _, detail in
                Text(detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        VStack(spacing: 9) {
            Button(action: onGenerate) {
                HStack(spacing: 6) {
                    if isStarting {
                        ProgressView().controlSize(.small)
                        Text("Preparing generation…")
                    } else {
                        Text("Generate from \(Format.count(slideCount, "slide"))")
                        Text("⇧↩").opacity(0.75).accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 26)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!canGenerate || isStarting)
            .accessibilityIdentifier("generationSubmit")

            HStack(spacing: 5) {
                Text(provider).lineLimit(1).truncationMode(.middle).help(provider)
                Button(action: onChangeProvider) { Text("Change").underline() }
                    .buttonStyle(.plain)
                    .help("Change AI provider or model")
            }
            .font(Theme.small)
            .foregroundStyle(Theme.quiet)
            .disabled(isStarting)
        }
    }
}

struct GenerationToolButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        configuration.label
            .font(Theme.body.weight(.semibold))
            .foregroundStyle(Theme.ink.opacity(isEnabled ? 1 : 0.45))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(configuration.isPressed ? Theme.borderStrong : GenerationAttachmentStyle.inset, in: shape)
            .overlay { shape.strokeBorder(Theme.border).allowsHitTesting(false) }
            .contentShape(shape)
    }
}
