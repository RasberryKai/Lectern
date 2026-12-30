import LecternCore
import SwiftUI
import UniformTypeIdentifiers

struct PracticeMaterialBox: View {
    @Environment(AppModel.self) private var model
    let moduleID: UUID
    let controller: TopicController
    private var workspace: ModuleWorkspace { controller.workspace }
    let archived: Bool
    var onFileAction: () -> Void = {}
    @State private var preview: PracticeFile?
    @State private var dropping: String?
    @State private var readingRowID = UUID()
    private var canAdd: Bool { !archived && !controller.working && !controller.generating }
    private var readingHere: Bool { controller.readingFile?.lectureID == nil && controller.readingFile != nil }
    private var empty: Bool { rows.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Other files").font(Theme.heading(20))
                Spacer()
                if let batch = controller.practiceBatch {
                    Text("\(batch.done) of \(batch.items.count) processed").font(Theme.small).foregroundStyle(Theme.quiet)
                    Button("Stop") { controller.stopPractice() }.buttonStyle(SecondaryButtonStyle()).disabled(batch.stopping)
                } else if controller.reclassifying != nil || controller.formatting != nil {
                    Button("Stop") { controller.stopPractice() }.buttonStyle(SecondaryButtonStyle())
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
                    Text("Drop old exams, exercises, summaries or mind maps here. Lectern uses them for your topics and practice.")
                        .font(Theme.body).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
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
        .sheet(item: $preview) { file in PracticePDFWindow(controller: controller, selection: file.id) }
        .task(id: moduleID) { controller.sync(model, rows: model.lectureRows(in: moduleID)) }
    }

    struct MaterialRow: Identifiable {
        let id: UUID
        let name: String
        let detail: String
        let file: PracticeFile?
        let reading: Bool
    }

    var rows: [MaterialRow] {
        func saved(_ file: PracticeFile) -> MaterialRow {
            let type = file.kind == .exam ? "question" : "task"
            let count = file.kind == .other ? Format.count(file.pageCount, "page") : Format.count(file.questions.count, type)
            return MaterialRow(id: file.id, name: file.name, detail: count,
                               file: file, reading: controller.reclassifying == file.id || controller.formatting == file.id || controller.readingFile?.fileID == file.id)
        }
        var result = workspace.files.map(saved)
        if readingHere, let reading = controller.readingFile, !result.contains(where: { $0.id == reading.fileID }) {
            // Classification has not happened: no type may be shown yet.
            result.insert(MaterialRow(id: readingRowID, name: reading.name, detail: "Reading…", file: nil, reading: true), at: 0)
        }
        if let batch = controller.practiceBatch {
            var remaining = Dictionary(uniqueKeysWithValues: workspace.files.map { ($0.id, $0) })
            result = []
            for (index, item) in batch.items.enumerated() {
                if let file = remaining.removeValue(forKey: batch.existingIDs[index] ?? item.id) {
                    result.append(saved(file))
                } else if index >= batch.done {
                    result.append(MaterialRow(id: item.id, name: item.url.deletingPathExtension().lastPathComponent,
                                              detail: batch.label(at: index), file: nil, reading: batch.started(at: index) != nil))
                }
            }
            result += workspace.files.filter { remaining[$0.id] != nil }.map(saved)
        }
        return result
    }

    private func row(_ item: MaterialRow, divider: Bool) -> some View {
        VStack(spacing: 0) {
            if divider { Divider() }
            HStack(spacing: 11) {
                if let file = item.file {
                    Button { preview = file } label: { rowLabel(item) }
                        .buttonStyle(.plain).accessibilityHint("Open PDF").help("Open PDF")
                } else { rowLabel(item) }
                if let file = item.file, !archived {
                    Menu {
                        Button { onFileAction(); controller.makeLecture(file, app: model) } label: {
                            Text("Lecture")
                            Text("You go through it and make cards")
                        }
                        ForEach(PracticeFile.Kind.allCases, id: \.self) { kind in
                            Button { change(file, to: kind) } label: {
                                Label(typeName(kind), systemImage: kind == file.kind ? "checkmark" : "")
                                Text(typeDetail(kind))
                            }
                        }
                        Divider()
                        if file.interrupted {
                            Button("Retry AI check") { onFileAction(); controller.retryReview(file, app: model) }
                        }
                        Button("Remove", role: .destructive) { change(file, to: nil) }
                    } label: {
                        HStack(spacing: 6) {
                            Text(typeName(file.kind))
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }.frame(width: 92)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .buttonStyle(SecondaryButtonStyle(size: .sm)).fixedSize()
                    .disabled(!canAdd).accessibilityLabel("Type of \(item.name): \(typeName(file.kind))")
                }
            }
        }
    }

    private func rowLabel(_ item: MaterialRow) -> some View {
        HStack(spacing: 11) {
            PDFTile(alignment: .bottom)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(Theme.body.weight(.semibold)).lineLimit(1)
                Text(item.reading ? "Reading…" : item.detail).font(.system(size: 12.5)).foregroundStyle(Theme.quiet)
                if item.reading { ModuleReadingBar().frame(maxWidth: 240).padding(.top, 5) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    private func add(_ urls: [URL]) {
        guard canAdd else { return }
        onFileAction()
        controller.addFiles(urls, app: model)
    }
    private func change(_ file: PracticeFile, to kind: PracticeFile.Kind?) {
        onFileAction()
        controller.changePractice(file, to: kind, app: model)
    }
    private func typeName(_ kind: PracticeFile.Kind) -> String {
        switch kind { case .exam: "Old exam"; case .exercises: "Exercises"; case .other: "Background" }
    }
    private func typeDetail(_ kind: PracticeFile.Kind) -> String {
        switch kind {
        case .exam: "Shows what comes up and how"
        case .exercises: "You get the tasks in Practice"
        case .other: "Summaries, mind maps, notes. Lectern reads them for you"
        }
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
