import LecternCore
import SwiftUI
import UniformTypeIdentifiers

struct PracticeMaterialBox: View {
    @Environment(AppModel.self) private var model
    let moduleID: UUID
    let controller: TopicController
    private var workspace: ModuleWorkspace { controller.workspace }
    let archived: Bool
    @State private var choosing = false
    /// What hovers over the box, nil when nothing does.
    @State private var dropping: String?
    private var pending: ArraySlice<URL> { controller.practiceBatch?.pending ?? [] }
    private var canAdd: Bool { !archived && !controller.working && !controller.generating }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Practice material").font(Theme.heading(20))
                Spacer()
                if let batch = controller.practiceBatch {
                    Text("\(batch.done) of \(batch.urls.count) processed · \(batch.saved) saved")
                        .font(Theme.small).monospacedDigit().foregroundStyle(Theme.quiet)
                    Button("Stop") { controller.stopPractice() }
                        .buttonStyle(SecondaryButtonStyle()).disabled(batch.stopping)
                } else if controller.reclassifying != nil {
                    Button("Stop") { controller.stopPractice() }.buttonStyle(SecondaryButtonStyle())
                } else if !empty && !archived {
                    Button { choosing = true } label: { Label("Add", systemImage: "plus") }
                        .buttonStyle(SecondaryButtonStyle()).disabled(!canAdd)
                }
            }.frame(height: 30)
            VStack(alignment: .leading, spacing: 0) {
                if let dropping {
                    Text("Drop to add \(dropping)").font(Theme.body.weight(.semibold)).foregroundStyle(Theme.accentText)
                        .lineLimit(2).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(16)
                        .background(Theme.goodWash, in: RoundedRectangle(cornerRadius: Radius.m))
                        .overlay(RoundedRectangle(cornerRadius: Radius.m)
                            .strokeBorder(Theme.accentText, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
                        .padding(.vertical, empty ? 0 : 10)
                } else if empty {
                    Text("Drop exams, exercise sheets, summaries or mind maps here. Notes help explain topics. Exams show what gets asked.")
                        .font(Theme.body).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
                    if !archived {
                        Button { choosing = true } label: { Label("Add material", systemImage: "plus") }
                            .buttonStyle(SecondaryButtonStyle()).disabled(!canAdd).padding(.top, 14)
                    }
                }
                if let batch = controller.practiceBatch {
                    ForEach(batch.pending.indices, id: \.self) { index in
                        row(batch.urls[index].deletingPathExtension().lastPathComponent,
                            detail: batch.label(at: index), file: nil,
                            started: batch.started(at: index))
                    }
                }
                ForEach(workspace.files) { file in
                    let type = file.kind == .exam ? "question" : "task"
                    let count = file.kind == .other ? Format.count(file.pageCount, "page") : Format.count(file.questions.count, type)
                    row(file.name, detail: "\(file.kind.rawValue), \(count)", file: file,
                        started: controller.reclassifying == file.id ? controller.reclassifyingSince : nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, empty ? 20 : 16).padding(.vertical, empty ? 20 : 5)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.l))
            .overlay(RoundedRectangle(cornerRadius: Radius.l)
                .strokeBorder(empty ? Theme.borderStrong : Theme.border, style: StrokeStyle(lineWidth: 1, dash: empty ? [4, 3] : [])))
            .onDrop(of: [.fileURL], delegate: PracticeDropDelegate(dropping: $dropping, enabled: canAdd, perform: add))
            if let error = controller.practiceError { Text(error).font(Theme.body).foregroundStyle(Theme.bad) }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
            do { add(try result.get()) } catch { controller.practiceError = error.localizedDescription }
        }
        .task(id: moduleID) {
            controller.sync(model, rows: model.lectureRows(in: moduleID))
        }
    }

    private var empty: Bool { pending.isEmpty && workspace.files.isEmpty }

    private var firstPending: String? { pending.first?.deletingPathExtension().lastPathComponent }

    private func row(_ name: String, detail: String, file: PracticeFile?, started: Date? = nil) -> some View {
        VStack(spacing: 0) {
            if file.map({ $0.id != workspace.files.first?.id || !pending.isEmpty || dropping != nil }) ?? (name != firstPending || dropping != nil) {
                Divider()
            }
            HStack(spacing: 11) {
                PDFTile(alignment: .bottom)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(Theme.body.weight(.semibold)).lineLimit(1)
                    HStack(spacing: 6) {
                        Text(started == nil ? detail : "Reading…")
                        if let started { Text(started, style: .timer).monospacedDigit() }
                    }.font(Theme.small).foregroundStyle(Theme.quiet)
                    if started != nil {
                        ProgressView().progressViewStyle(.linear).tint(Theme.ai).controlSize(.small)
                            .accessibilityLabel("Reading \(name)")
                    }
                }
                Spacer()
                if let file, !archived {
                    Menu {
                        ForEach(PracticeFile.Kind.allCases, id: \.self) { kind in
                            Button { change(file, to: kind) } label: {
                                Label(kind.rawValue, systemImage: kind == file.kind ? "checkmark" : "")
                                switch kind {
                                case .exam: Text("Counts as asked in an exam")
                                case .exercises: Text("Tutorials, sheets, question sets")
                                case .other: Text("Summaries, mind maps and other notes")
                                }
                            }
                        }
                        Divider()
                        Button("Remove", role: .destructive) { change(file, to: nil) }
                    } label: { Image(systemName: "ellipsis").frame(width: 28, height: 28) }
                    .disabled(!canAdd).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Options for \(name)")
                }
            }.padding(.vertical, 9)
        }
    }

    private func add(_ urls: [URL]) {
        guard !archived else { return }
        controller.importPractice(urls, app: model)
    }

    private func change(_ file: PracticeFile, to kind: PracticeFile.Kind?) {
        controller.changePractice(file, to: kind, app: model)
    }
}

/// The small page that stands for a PDF in lists of files and sources.
struct PDFTile: View {
    var alignment: Alignment = .center

    var body: some View {
        Text("PDF").font(Theme.eyebrow.bold()).foregroundStyle(Theme.quiet).padding(.bottom, alignment == .bottom ? 4 : 0)
            .frame(width: 30, height: 36, alignment: alignment)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.s))
            .overlay(RoundedRectangle(cornerRadius: Radius.s).strokeBorder(Theme.borderStrong))
            .accessibilityHidden(true)
    }
}

private struct PracticeDropDelegate: DropDelegate {
    @Binding var dropping: String?
    let enabled: Bool
    let perform: ([URL]) -> Void

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }
    func dropEntered(info: DropInfo) {
        guard enabled else { return }
        let files = info.itemProviders(for: [.fileURL])
        dropping = files.count == 1 ? files[0].suggestedName ?? "this PDF" : Format.count(files.count, "PDF")
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: enabled ? .copy : .forbidden) }
    func dropExited(info: DropInfo) { dropping = nil }
    func performDrop(info: DropInfo) -> Bool {
        dropping = nil
        guard enabled else { return false }
        let providers = info.itemProviders(for: [.fileURL])
        Task {
            let urls = await PDFDropDelegate.urls(from: providers)
            if !urls.isEmpty { perform(urls) }
        }
        return true
    }
}
