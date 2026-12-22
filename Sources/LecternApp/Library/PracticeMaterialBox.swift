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
    @State private var targeted = false
    @State private var pending: [URL] = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Practice material").font(Theme.heading(20))
                Spacer()
                if !empty && !archived {
                    Button("Add") { choosing = true }.buttonStyle(LinkButtonStyle())
                }
            }.frame(height: 30)
            VStack(alignment: .leading, spacing: 0) {
                if targeted {
                    Text("Drop to add").font(Theme.body).foregroundStyle(Theme.accentText).padding(.vertical, 16)
                } else if empty {
                    Text("Drop old exams, mock exams or tutorials here. They show which topics get asked.")
                        .font(Theme.body).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
                    if !archived {
                        Button("Add material") { choosing = true }.buttonStyle(SecondaryButtonStyle()).padding(.top, 14)
                    }
                }
                ForEach(pending, id: \.self) { url in
                    row(url.deletingPathExtension().lastPathComponent, detail: "Reading…", file: nil)
                }
                ForEach(workspace.files) { file in
                    let type = file.kind == .exam ? "question" : "task"
                    row(file.name, detail: "\(file.kind.rawValue), \(Format.count(file.questions.count, type))", file: file)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .panel(padding: 16, fill: targeted ? Theme.goodWash : Theme.surface, stroke: targeted ? Theme.accent : Theme.border)
            .disabled(!pending.isEmpty || archived)
            .dropDestination(for: URL.self) { urls, _ in
                guard !archived, pending.isEmpty, !urls.isEmpty else { return false }
                add(urls)
                return true
            } isTargeted: { targeted = $0 && !archived }
            if let error { Text(error).font(Theme.body).foregroundStyle(Theme.bad) }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
            do { add(try result.get()) } catch { self.error = error.localizedDescription }
        }
        .task(id: moduleID) {
            controller.sync(model, rows: model.lectureRows(in: moduleID))
        }
    }

    private var empty: Bool { pending.isEmpty && workspace.files.isEmpty }

    private func row(_ name: String, detail: String, file: PracticeFile?) -> some View {
        VStack(spacing: 0) {
            if file?.id != workspace.files.first?.id || !pending.isEmpty { Divider() }
            HStack(spacing: 11) {
                Text("PDF").font(Theme.small.bold()).foregroundStyle(Theme.quiet).padding(.bottom, 4)
                    .frame(width: 30, height: 36, alignment: .bottom)
                    .overlay(RoundedRectangle(cornerRadius: Radius.s).strokeBorder(Theme.borderStrong))
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(Theme.body.weight(.semibold)).lineLimit(1)
                    Text(detail).font(Theme.small).foregroundStyle(Theme.quiet)
                }
                Spacer()
                if let file, !archived {
                    Menu {
                        ForEach(PracticeFile.Kind.allCases, id: \.self) { kind in
                            Button { change(file, to: kind) } label: {
                                Label(kind.rawValue, systemImage: kind == file.kind ? "checkmark" : "")
                                Text(kind == .exam ? "Counts as asked in an exam" : "Tutorials, sheets, question sets")
                            }
                        }
                        Divider()
                        Button("Remove", role: .destructive) { change(file, to: nil) }
                    } label: { Image(systemName: "ellipsis").frame(width: 28, height: 28) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Options for \(name)")
                }
            }.padding(.vertical, 9)
        }
    }

    private func add(_ urls: [URL]) {
        guard pending.isEmpty, !archived else { return }
        pending = urls
        error = nil
        Task {
            defer { pending = [] }
            do {
                let updated = try await model.runner.importPractice(urls, moduleID: moduleID,
                    backend: model.settings.backend, model: model.settings.selectedModel)
                controller.changed(updated, app: model)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func change(_ file: PracticeFile, to kind: PracticeFile.Kind?) {
        error = nil
        Task {
            do {
                let updated = try await model.store.setPracticeKind(kind, moduleID: moduleID, fileID: file.id)
                controller.changed(updated, app: model)
            }
            catch { self.error = error.localizedDescription }
        }
    }
}
