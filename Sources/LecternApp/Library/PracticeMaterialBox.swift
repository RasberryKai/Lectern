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
    var showTypes: (UUID) -> Void = { _ in }
    var otherDropCount: Binding<Int> = .constant(0)
    var lectureDropCount = 0
    @State private var preview: PracticeFile?
    @State private var choosingFiles = false
    @State private var hovered: UUID?
    private var canEdit: Bool { !archived && !controller.working && !controller.generating }
    private var dragging: Bool { otherDropCount.wrappedValue > 0 || lectureDropCount > 0 }

    var body: some View {
        let materials = rows
        let empty = materials.isEmpty && !dragging && controller.uploadBatch?.omissions(for: .other).isEmpty != false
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
                if !archived {
                    Button("Add files") { choosingFiles = true }.buttonStyle(SecondaryButtonStyle())
                }
            }.frame(height: 30)
            VStack(alignment: .leading, spacing: 0) {
                if empty {
                    Text("Drop old exams, exercises, summaries or mind maps here. Lectern uses them for your topics and practice.")
                        .font(Theme.body).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(materials.enumerated()), id: \.element.id) { index, item in
                    row(item, divider: index > 0)
                }
                if dragging {
                    let active = otherDropCount.wrappedValue > 0
                    let title = PDFDropDelegate.folderTitle(count: otherDropCount.wrappedValue) ??
                        "Drop to add \(Format.count(otherDropCount.wrappedValue, "file"))"
                    ImportDropBox(active: active, title: active ? title : "Other files",
                                  detail: active ? "Exams, exercises, summaries. Lectern reads them for you" : "")
                        .padding(.horizontal, -6).padding(.top, 8).padding(.bottom, 6)
                } else {
                    OmissionList(controller: controller, destination: .other)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, empty ? 20 : 16).padding(.vertical, empty ? 20 : 5)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.l))
            .overlay(RoundedRectangle(cornerRadius: Radius.l)
                .strokeBorder(empty ? Theme.borderStrong : Theme.border, style: StrokeStyle(lineWidth: 1, dash: empty ? [4, 3] : [])))
            if let error = controller.practiceError { Text(error).font(Theme.body).foregroundStyle(Theme.bad) }
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.pdf, .folder], allowsMultipleSelection: true) { result in
            do { add(try result.get()) }
            catch { controller.practiceError = error.localizedDescription }
        }
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], delegate: PDFDropDelegate(count: otherDropCount, lectureID: .constant(nil), slot: .constant(nil),
                                                        enabled: !archived, lectureAt: { _ in nil }, slotAt: { _ in nil }) { urls, _, _ in
            add(urls)
        })
        .sheet(item: $preview) { file in PracticePDFWindow(controller: controller, selection: file.id) }
        .task(id: moduleID) { controller.sync(model, rows: model.lectureRows(in: moduleID)) }
    }

    struct MaterialRow: Identifiable {
        let id: UUID
        let name: String
        let detail: String
        let file: PracticeFile?
        let reading: Bool
        var upload: ImportBatch.Item? = nil
    }

    var rows: [MaterialRow] {
        let readingID = controller.readingID
        func saved(_ file: PracticeFile) -> MaterialRow {
            let type = file.kind == .exam ? "question" : "task"
            let count = file.kind == .other ? Format.count(file.pageCount, "page") : Format.count(file.questions.count, type)
            return MaterialRow(id: file.id, name: file.name, detail: count,
                               file: file, reading: controller.reclassifying == file.id || controller.formatting == file.id || readingID == file.id)
        }
        var result = workspace.files.map(saved)
        if let batch = controller.uploadBatch {
            // A staged file and its saved index share an ID. Keep its original place while
            // the exercise check or guidance request finishes, including after relaunch.
            let pausedID = batch.pause == nil ? nil : batch.active?.id
            let indexed = Dictionary(uniqueKeysWithValues: workspace.files.map { ($0.id, $0) })
            let uploads: [MaterialRow] = batch.rows.compactMap { item in
                let file = indexed[item.id]
                guard item.isLecture != true, item.destination == .other || file != nil else { return nil }
                if item.stage == .done { return file.map(saved) }
                let paused = pausedID == item.id
                let reading = !paused && readingID == item.id
                let detail = item.failure != nil ? "Not read" : paused ? "Paused" : reading ? "Reading…" : "Queued"
                return MaterialRow(id: item.id, name: item.name, detail: detail, file: file, reading: reading, upload: item)
            }
            let ids = Set(uploads.map(\.id))
            result = uploads + result.filter { !ids.contains($0.id) }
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
                if let upload = item.upload, !archived {
                    if let failure = upload.failure {
                        Button("Try again") { model.imports.retry(moduleID, itemID: upload.id) }
                            .buttonStyle(SecondaryButtonStyle(size: .sm)).help(failure)
                    } else if !item.reading && controller.readingID != item.id {
                        ImportRowAction(controller: controller, item: upload, hovering: hovered == item.id)
                    }
                } else if let file = item.file, !archived {
                    let title = ModuleFileType.material(file.kind).title
                    Button { showTypes(file.id) } label: {
                        HStack(spacing: 6) {
                            Text(title)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }.frame(width: 92)
                    }
                    .buttonStyle(SecondaryButtonStyle(size: .sm)).fixedSize()
                    .disabled(!canEdit).accessibilityLabel("Type of \(item.name): \(title)")
                    .anchorPreference(key: FileTypeAnchors.self, value: .bounds) { [file.id: $0] }
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering { hovered = item.id }
                else if hovered == item.id { hovered = nil }
            }
            .contextMenu {
                if let file = item.file, !archived, item.upload == nil {
                    if file.interrupted {
                        Button("Retry AI check") { onFileAction(); controller.retryReview(file, app: model) }
                            .disabled(!canEdit)
                    }
                    Button("Remove", role: .destructive) {
                        onFileAction()
                        controller.changePractice(file, to: nil, app: model)
                    }.disabled(!canEdit)
                }
            }
        }
    }

    private func rowLabel(_ item: MaterialRow) -> some View {
        HStack(spacing: 11) {
            PDFTile(alignment: .bottom)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(Theme.body.weight(.semibold)).lineLimit(1)
                if item.upload?.failure != nil {
                    Text("Not read").font(Theme.small.weight(.medium)).foregroundStyle(Theme.bad)
                } else {
                    Text(item.reading ? "Reading…" : item.detail).font(Theme.questionDetail).foregroundStyle(Theme.quiet)
                }
                if item.reading {
                    if item.upload != nil {
                        ProgressBar(value: model.imports.fraction, total: 1, tone: .ai, importing: true)
                            .frame(maxWidth: 150).padding(.top, 3)
                    } else { ModuleReadingBar().frame(maxWidth: 240).padding(.top, 5) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    private func add(_ urls: [URL]) {
        guard !archived else { return }
        controller.addFiles(urls, to: .other, app: model)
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
