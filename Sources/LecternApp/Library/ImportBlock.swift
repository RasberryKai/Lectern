import LecternCore
import SwiftUI

/// The same live import moves between the module page and Ask AI. Only its layout changes.
struct ImportPageBlock: View {
    @Environment(AppModel.self) private var app
    let controller: TopicController
    let show: () -> Void

    var body: some View {
        if let batch = controller.uploadBatch {
            if batch.inProgress {
                ImportBlock(controller: controller, batch: batch, onPage: true)
            } else if !batch.dismissed {
                HStack(spacing: 12) {
                    Text(batch.completionTitle).fontWeight(.semibold).foregroundStyle(Theme.ink)
                    if controller.workspace.conversation.pendingQuestion != nil { Text("One question for you") }
                    Spacer(minLength: 0)
                    Button("Show", action: show).buttonStyle(SecondaryButtonStyle(size: .sm))
                    Button { app.imports.dismiss(batch.moduleID) } label: {
                        Image(systemName: "xmark").frame(width: 24, height: 24)
                    }.buttonStyle(QuietButtonStyle(size: .sm)).accessibilityLabel("Dismiss")
                }
                .font(Theme.body).foregroundStyle(Theme.quiet).padding(.leading, 16).padding(.trailing, 12)
                .padding(.vertical, 9).panel(padding: 0, stroke: Theme.borderStrong)
            }
        }
    }
}

extension ImportBatch {
    var completionTitle: String {
        if let only = completed.first, completed.count == 1 { return "Read " + only.name }
        if completed.isEmpty { return items.isEmpty ? "Import removed" : "No file could be read. Try again in the list." }
        return "Read \(completed.count) files"
    }

    var readCount: Int { items.count - pending.count }
    var sidebarLabel: String {
        switch phase {
        case .files: "\(readCount) / \(items.count)"
        case .notes: "Notes"
        case .topics: "Topics"
        case .finished: completionTitle
        }
    }

    var providerWarning: String? {
        switch pause {
        case .offline: "Offline"
        case .limit(let time): time.map { "Limit until " + $0.formatted(date: .omitted, time: .shortened) } ?? "Limit reached"
        case .signedOut: "Signed out"
        default: nil
        }
    }
}

struct ImportBlock: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controller: TopicController
    let batch: ImportBatch
    let onPage: Bool
    private let currentFile: ImportBatch.Item?
    private let nextID: UUID?

    init(controller: TopicController, batch: ImportBatch, onPage: Bool = false) {
        self.controller = controller
        self.batch = batch
        self.onPage = onPage
        let pending = batch.phase == .files ? batch.pending : []
        currentFile = pending.first
        nextID = pending.dropFirst().first?.id
    }

    private var count: Int { batch.items.count }
    private var waitingFor: ImportBatch? {
        guard batch.pause == nil, let running = app.imports.running, running != batch.moduleID else { return nil }
        return app.imports.batches[running]
    }
    private var one: Bool { count == 1 && waitingFor == nil }
    private var held: Bool { batch.pause != nil || waitingFor != nil }
    private var activeID: UUID? { waitingFor == nil ? currentFile?.id : nil }
    private var kind: ModuleReadingArtwork.Kind {
        switch batch.phase {
        case .notes: .notes
        case .topics: .topics
        default: currentFile?.isLecture == false || currentFile?.destination == .other ? .pages : .slides
        }
    }

    private var header: (title: String, detail: String) {
        let files = Format.count(count, "file")
        if let first = waitingFor {
            let name = app.module(first.moduleID)?.name ?? "Another module"
            let detail = first.phase == .files ? "\(Format.count(first.pending.count, "file")) left" : first.sidebarLabel
            return ("\(files) waiting", "\(name) is first, \(detail)")
        }
        let how = batch.phase == .files ? "\(batch.readCount) of \(count) read" :
            (one ? "Read, topics next" : "All \(count) read, topics next")
        switch batch.pause {
        case .manual: return ("Paused", how)
        case .offline: return ("You’re offline", "\(how). Goes on when you’re back.")
        case .signedOut: return ("You’re signed out", "\(how). Goes on when you sign in.")
        case .limit(let time):
            let provider = app.settings.backend == .claudeCLI ? "Claude Code" : app.settings.backend.displayName
            let when = time.map { " at " + $0.formatted(date: .omitted, time: .shortened) } ?? ""
            return ("\(provider) reached its limit", "\(how). Goes on by itself\(when).")
        case .archived: return ("Paused", "Goes on when you unarchive this module.")
        case .question: return ("Answer or skip the open question", "Then the import will finish.")
        case .failed(let reason):
            return (batch.phase == .topics ? "Couldn’t update your topics" :
                    batch.phase == .notes ? "Couldn’t update What Lectern knows" : "Import paused", reason)
        case nil: break
        }
        switch batch.phase {
        case .notes: return ("Updating What Lectern knows", Format.count(batch.noteCount, "new note"))
        case .topics:
            return ("Updating your topics", batch.topicIndex > batch.topicCount ? "Sorting them" :
                        "Lecture \(batch.topicIndex) of \(batch.topicCount)")
        case .files, .finished:
            if one, let item = batch.items.first { return ("Reading " + item.name, Format.count(item.pages, "page")) }
            let minutes = max(1, batch.pending.count + Int(ceil(Double(count) * 0.4)))
            return ("Reading " + files, "\(batch.readCount) of \(count) · about \(minutes) min left")
        }
    }

    var body: some View {
        let copy = header
        ModuleWorkingBlock(kind: kind, title: copy.title, detail: copy.detail, progress: batch.progress,
                           paused: held, warning: batch.providerWarning != nil, onPage: onPage) {
            if one, let item = batch.items.first {
                singleFile(item)
            } else if !controller.filesHidden {
                ChatChangeDivider()
                if onPage { columns } else { scrollingFiles }
                ChatChangeDivider()
                endSteps
            }
        } footer: {
            controls
        }
    }

    private func singleFile(_ item: ImportBatch.Item) -> some View {
        let read = item.stage == .guidance || item.stage == .done
        let checked = item.stage == .done
        let pages = Format.count(item.pages, "page")
        return VStack(spacing: 0) {
            ChatChangeDivider()
            VStack(alignment: .leading, spacing: 7) {
                ModuleStepLabel(title: read ? "\(pages) read" : "Reading \(pages)",
                                status: read ? .done : held ? .later : .active)
                ModuleStepLabel(title: checked ? "Checked what Lectern knows" : "Checking what Lectern knows",
                                status: checked ? .done : read && !held ? .active : .later)
                topicStep
            }.padding(.horizontal, 12).padding(.vertical, 9)
        }
    }

    private var endSteps: some View {
        let updated = batch.phase == .topics
        let detail = batch.noteCount == 0 ? "Nothing new" : Format.count(batch.noteCount, "new note")
        return VStack(alignment: .leading, spacing: 7) {
            ModuleStepLabel(title: updated ? "Updated What Lectern knows" : "Updating What Lectern knows",
                            status: updated ? .done : batch.phase == .notes && !held ? .active : .later,
                            detail: batch.phase == .files ? "At the end" : detail, singleLine: true)
            topicStep
        }.padding(.horizontal, 12).padding(.vertical, 9)
    }

    private var topicStep: some View {
        ModuleStepLabel(title: "Updating your topics", status: batch.phase == .topics && !held ? .active : .later,
                        detail: one || batch.phase == .topics ? nil : batch.phase == .notes ? "Next" : "At the end",
                        singleLine: true)
    }

    private var columns: some View {
        let length = (count + 2) / 3
        return HStack(alignment: .top, spacing: 32) {
            ForEach(0..<3, id: \.self) { i in
                VStack(spacing: 0) {
                    ForEach(batch.items.dropFirst(i * length).prefix(length)) { item in
                        file(item).padding(.vertical, 3.5)
                    }
                }.frame(maxWidth: .infinity)
            }
        }.padding(.horizontal, 12).padding(.vertical, 9)
    }

    private var scrollingFiles: some View {
        let height = min(336, CGFloat(11 + count * 25))
        return ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 7) {
                    ForEach(batch.items) { item in file(item).id(item.id) }
                }.padding(.horizontal, 12).padding(.vertical, 9)
            }
            .scrollIndicators(.hidden)
            .frame(minHeight: min(44, height), idealHeight: height, maxHeight: height)
            .onChange(of: activeID, initial: true) { previous, id in
                guard let id else { return }
                withAnimation(reduceMotion || previous == id ? nil : .smooth) {
                    reader.scrollTo(id, anchor: .center)
                }
            }
        }
    }

    private func file(_ item: ImportBatch.Item) -> some View {
        let current = item.id == activeID
        let next = !held && item.id == nextID
        let status: ModuleStepLabel.Status
        let detail: String?
        if item.failure != nil {
            status = .failed
            detail = "Not read"
        } else if item.stage == .done {
            status = .done
            detail = item.noteCount == 0 ? nil : Format.count(item.noteCount, "note")
        } else if current {
            status = held ? .waiting : .active
            detail = held ? "Paused" : "Reading"
        } else {
            status = .waiting
            detail = next ? "Next" : nil
        }
        return ImportFileRow(title: item.name, status: status, detail: detail, removable: status == .waiting && !current) {
            app.imports.remove(batch.moduleID, ids: [item.id])
        }.help(item.failure ?? item.name)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if !one {
                Button(controller.filesHidden ? "Show \(Format.count(count, "file"))" : "Hide files") {
                    controller.filesHidden.toggle()
                }.buttonStyle(LinkButtonStyle(color: Theme.quiet, size: .sm))
            }
            Spacer(minLength: 0)
            if let pause = batch.pause {
                if pause != .archived && pause != .question {
                    Button(pause == .manual ? "Resume" : batch.providerWarning == nil ? "Try again" : "Try now") {
                        app.imports.resume(batch.moduleID)
                    }.buttonStyle(SecondaryButtonStyle(size: .sm))
                    let left = batch.pending
                    if !left.isEmpty {
                        Button(left.count == 1 ? "Remove the last one" : "Remove the other \(left.count)") {
                            app.imports.remove(batch.moduleID, ids: Set(left.map(\.id)))
                        }.buttonStyle(QuietButtonStyle(size: .sm))
                    }
                }
            } else if waitingFor != nil {
                Button("Read these first") { app.imports.prioritize(batch.moduleID) }
                    .buttonStyle(SecondaryButtonStyle(size: .sm))
            } else {
                Button { app.imports.pause(batch.moduleID) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "pause.fill").font(.system(size: 9))
                        Text("Pause")
                    }
                }.buttonStyle(SecondaryButtonStyle(size: .sm))
            }
        }.padding(.horizontal, 12).padding(.vertical, 7).frame(minHeight: 40)
    }
}

private struct ImportFileRow: View {
    let title: String
    let status: ModuleStepLabel.Status
    let detail: String?
    let removable: Bool
    let remove: () -> Void
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            ModuleStepLabel(title: title, status: status, detail: detail, singleLine: true)
            if removable {
                Button(action: remove) {
                    Image(systemName: "xmark").font(Theme.caption)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                        .background(hovered || focused ? Theme.inset : .clear, in: RoundedRectangle(cornerRadius: Radius.s))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.quiet).focused($focused)
                .accessibilityLabel("Remove \(title)").help("Remove")
                .opacity(hovered || focused ? 1 : 0)
                .padding(.leading, -4).padding(.trailing, -3)
            }
        }.contentShape(Rectangle()).onHover { hovered = $0 }
    }
}
