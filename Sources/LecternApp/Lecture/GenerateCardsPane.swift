import LecternCore
import SwiftUI

struct GenerationMaterialChip: Identifiable {
    let id: String
    let title: String
    let isSource: Bool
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
    let materials: [GenerationMaterialChip]
    var attachmentError: String? = nil
    var isImportingFiles = false
    let onClose: () -> Void
    let onAttachFiles: () -> Void
    let onChangeProvider: () -> Void
    let onGenerate: () -> Void
    @ViewBuilder let sourcePicker: () -> SourcePicker

    @FocusState private var instructionsFocused: Bool
    @State private var contextExpanded = false
    @State private var materialHeight: CGFloat = ChatComposerChip<Text>.height
    @State private var contextHeight: CGFloat = 110

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            composer
            contextDisclosure
            if let attachmentError {
                ErrorBanner(message: attachmentError)
            }
            if slideCount > 100 {
                ErrorBanner(message: "Select up to 100 slides per request.")
            } else if slideCount == 0 {
                Text("Tick the slides you want to generate cards from.")
                    .font(Theme.small)
                    .foregroundStyle(Theme.quiet)
            }
            footer
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.sidebar)
        .task { instructionsFocused = true }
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
        let shape = RoundedRectangle(cornerRadius: 12)
        return VStack(alignment: .leading, spacing: 12) {
            instructionsEditor
            if !materials.isEmpty { materialChips }
            HStack(spacing: 8) {
                Button(action: onAttachFiles) {
                    Label("Attach files", systemImage: "paperclip")
                }
                .help("Attach files as supporting material")
                .accessibilityIdentifier("generationAttachFiles")
                .disabled(isImportingFiles)
                Button { showSources.toggle() } label: {
                    Label("Sources", systemImage: "books.vertical")
                }
                .help("Choose other lectures as supporting material")
                .accessibilityIdentifier("generationSources")
                .popover(isPresented: $showSources, arrowEdge: .bottom, content: sourcePicker)
                if isImportingFiles {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Preparing supporting files")
                }
            }
            .buttonStyle(GenerationToolButtonStyle())
            .disabled(isStarting)
        }
        .padding(.horizontal, 15)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Theme.surface, in: shape)
        .overlay {
            shape.strokeBorder(instructionsFocused ? Theme.borderStrong : Theme.border)
                .allowsHitTesting(false)
        }
    }

    private var instructionsEditor: some View {
        let placeholder = "What should these cards focus on?"
        return TextEditor(text: $instructions)
            .font(.system(size: ChatComposerTextView.fontSize))
            .foregroundStyle(Theme.ink)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 50, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                if instructions.isEmpty {
                    Text(placeholder)
                        .font(.system(size: ChatComposerTextView.fontSize))
                        .foregroundStyle(Theme.faint)
                        .padding(.leading, 5)
                        .padding(.top, 4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .focused($instructionsFocused)
            .disabled(isStarting)
            .accessibilityLabel("Additional instructions")
            .accessibilityHint("Optional")
            .accessibilityIdentifier("generationInstructions")
    }

    private var materialChips: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Supporting material")
                .font(Theme.caption)
                .foregroundStyle(Theme.quiet)
                .help("These materials can clarify the selected slides or guide question style.")
            ScrollView {
                chips
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { materialHeight = $0 }
            }
            .frame(height: min(materialHeight, 75))
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(materialHeight > 75 ? .automatic : .hidden)
        }
        .disabled(isStarting)
    }

    private var chips: some View {
        ChatChipFlow(horizontalSpacing: 6, verticalSpacing: 5) {
            ForEach(materials) { item in
                ChatComposerChip(isSource: item.isSource, title: item.title, remove: item.remove) {
                    if item.isSource {
                        Button { showSources = true } label: { chipLabel(item) }
                            .buttonStyle(.plain)
                            .help("Edit supporting lecture sources")
                    } else {
                        chipLabel(item)
                            .help(item.title)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chipLabel(_ item: GenerationMaterialChip) -> some View {
        Label(item.title, systemImage: item.isSource ? "books.vertical" : "doc")
            .truncationMode(.middle)
            .accessibilityLabel("\(item.title), supporting material")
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

private struct GenerationToolButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        configuration.label
            .font(Theme.small.weight(.medium))
            .foregroundStyle(Theme.ink.opacity(isEnabled ? 1 : 0.45))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(configuration.isPressed ? Theme.border : Theme.inset, in: shape)
            .overlay { shape.strokeBorder(Theme.border).allowsHitTesting(false) }
            .contentShape(shape)
    }
}
