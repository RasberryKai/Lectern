import LecternCore
import SwiftUI
import UniformTypeIdentifiers

struct PracticeMaterialBox: View {
    @Environment(AppModel.self) private var model
    let moduleID: UUID
    let controller: TopicController
    private var workspace: ModuleWorkspace { controller.workspace }
    let archived: Bool
    @State private var preview: PracticeFile?
    @State private var choosing = false
    /// What hovers over the box, nil when nothing does.
    @State private var dropping: String?
    private var canAdd: Bool { !archived && !controller.working && !controller.generating }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Practice material").font(Theme.heading(20))
                Spacer()
                if let batch = controller.practiceBatch {
                    Text("\(batch.done) of \(batch.items.count) processed · \(batch.saved) saved")
                        .font(Theme.small).monospacedDigit().foregroundStyle(Theme.quiet)
                    Button("Stop") { controller.stopPractice() }
                        .buttonStyle(SecondaryButtonStyle()).disabled(batch.stopping)
                } else if controller.reclassifying != nil || controller.formatting != nil {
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
                ForEach(rows.enumerated(), id: \.element.id) { index, item in
                    row(item, divider: index > 0 || dropping != nil)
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
        .sheet(item: $preview) { file in
            PracticePDFWindow(controller: controller, selection: file.id)
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
            do { add(try result.get()) } catch { controller.practiceError = error.localizedDescription }
        }
        .task(id: moduleID) {
            controller.sync(model, rows: model.lectureRows(in: moduleID))
        }
    }

    private var empty: Bool { controller.practiceBatch?.pending.isEmpty != false && workspace.files.isEmpty }

    struct MaterialRow: Identifiable {
        let id: UUID
        let name: String
        let detail: String
        let file: PracticeFile?
        let started: Date?
    }

    var rows: [MaterialRow] {
        func saved(_ file: PracticeFile) -> MaterialRow {
            let type = file.kind == .exam ? "question" : "task"
            let count = file.kind == .other ? Format.count(file.pageCount, "page") : Format.count(file.questions.count, type)
            let progress = file.kind == .exercises && file.formattedCount > 0
                ? " · \(file.formattedCount)/\(file.questions.count) formatted" : ""
            if controller.formatting == file.id {
                return MaterialRow(id: file.id, name: file.name,
                                   detail: "Formatting with AI · \(file.formattedCount)/\(file.questions.count) · ",
                                   file: file, started: controller.reclassifyingSince)
            }
            return MaterialRow(id: file.id, name: file.name, detail: "\(file.kind.rawValue), \(count)" + progress, file: file,
                               started: controller.reclassifying == file.id ? controller.reclassifyingSince : nil)
        }

        guard let batch = controller.practiceBatch else { return workspace.files.map(saved) }
        // A workspace refresh can expose a save before its progress event arrives.
        var remaining = Dictionary(uniqueKeysWithValues: workspace.files.map { ($0.id, $0) })
        var result: [MaterialRow] = []
        for (index, item) in batch.items.enumerated() {
            if let file = remaining.removeValue(forKey: batch.existingIDs[index] ?? item.id) {
                result.append(saved(file))
            } else if index >= batch.done {
                result.append(MaterialRow(id: item.id, name: item.url.deletingPathExtension().lastPathComponent,
                                          detail: batch.label(at: index), file: nil, started: batch.started(at: index)))
            }
        }
        result += workspace.files.filter { remaining[$0.id] != nil }.map(saved)
        return result
    }

    private func row(_ item: MaterialRow, divider: Bool) -> some View {
        let name = item.name
        return VStack(spacing: 0) {
            if divider { Divider() }
            HStack(spacing: 11) {
                if let file = item.file {
                    Button { preview = file } label: { rowLabel(item) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Open PDF")
                        .help("Open PDF")
                } else {
                    rowLabel(item)
                }
                if let file = item.file, !archived {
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
                        if file.kind == .exercises && file.formattedCount < file.questions.count {
                            Button(file.formattedCount == 0 ? "Reformat questions with AI" : "Format remaining questions with AI") {
                                controller.formatExercises(file, app: model)
                            }
                        }
                        Button("Remove", role: .destructive) { change(file, to: nil) }
                    } label: { Image(systemName: "ellipsis").frame(width: 28, height: 28) }
                    .disabled(!canAdd).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Options for \(name)")
                }
            }
        }
    }

    private func rowLabel(_ item: MaterialRow) -> some View {
        let name = item.name, started = item.started
        return HStack(spacing: 11) {
            PDFTile(alignment: .bottom)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(Theme.body.weight(.semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(started == nil || controller.formatting == item.id ? item.detail : "Reading…")
                    if let started { Text(started, style: .timer).monospacedDigit() }
                }.font(Theme.small).foregroundStyle(Theme.quiet)
                if started != nil {
                    ProgressView().progressViewStyle(.linear).tint(Theme.ai).controlSize(.small)
                        .accessibilityLabel(controller.formatting == item.id ? "Formatting \(name)" : "Reading \(name)")
                }
            }
            Spacer()
        }.padding(.vertical, 9).contentShape(Rectangle())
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
