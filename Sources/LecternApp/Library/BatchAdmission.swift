import LecternCore
import SwiftUI

struct FolderPlan: Identifiable, Sendable {
    enum Choice: Sendable { case lecture, other, omit }
    struct Group: Identifiable, Sendable {
        let id = UUID()
        let name: String
        let files: [URL]
        var choice: Choice
        var sample: String {
            let names = files.map { $0.deletingPathExtension().lastPathComponent }
            return names.count < 2 ? names.joined() : names[0] + " to " + names[names.count - 1]
        }
    }

    let id = UUID()
    var name = ""
    var groups: [Group] = []
    var loose: [URL] = []
    var rejected: [URL] = []
    var destination: ModuleUpload.Destination
    var slot: Int?
    var asks: Bool { !groups.isEmpty }
    var uploads: [ModuleUpload] {
        var result = (loose + rejected).map { ModuleUpload($0, to: destination, slot: slot) }
        for group in groups where group.choice != .omit {
            result += group.files.map { ModuleUpload($0, to: group.choice == .lecture ? .lecture : .other, slot: slot) }
        }
        return result
    }

    @concurrent static func scan(_ urls: [URL], destination: ModuleUpload.Destination, slot: Int?) async throws -> FolderPlan {
        try enumerate(urls, destination: destination, slot: slot)
    }

    nonisolated private static func enumerate(_ urls: [URL], destination: ModuleUpload.Destination, slot: Int?) throws -> FolderPlan {
        var plan = FolderPlan(destination: destination, slot: slot)
        let fm = FileManager.default
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                plan.loose.append(url)
                continue
            }
            plan.name = urls.count == 1 ? url.lastPathComponent : "folders"
            let children = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants])
            for child in PDFMerge.naturalOrder(children) {
                let info = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if info.isSymbolicLink == true { continue }
                if info.isDirectory != true { plan.loose.append(child); continue }
                guard let entries = fm.enumerator(at: child, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                var files: [URL] = []
                for case let file as URL in entries {
                    let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
                    if file.pathExtension.lowercased() == "pdf" { files.append(file) }
                    else { plan.rejected.append(file) }
                }
                guard !files.isEmpty else { continue }
                let name = child.lastPathComponent
                let choice: Choice = name.range(of: "lect|vorles|slide|folien|script|skript", options: [.caseInsensitive, .regularExpression]) != nil
                    ? .lecture : name.range(of: "admin|organi", options: [.caseInsensitive, .regularExpression]) != nil ? .omit : .other
                plan.groups.append(Group(name: name, files: PDFMerge.naturalOrder(files), choice: choice))
            }
        }
        if !plan.groups.isEmpty {
            let pdfs = plan.loose.filter { $0.pathExtension.lowercased() == "pdf" }
            plan.rejected += plan.loose.filter { $0.pathExtension.lowercased() != "pdf" }
            plan.loose = []
            if !pdfs.isEmpty {
                plan.groups.insert(Group(name: "Not in a folder", files: PDFMerge.naturalOrder(pdfs),
                                         choice: destination == .lecture ? .lecture : .other), at: 0)
            }
        }
        return plan
    }
}

struct FolderSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let controller: TopicController
    @State var plan: FolderPlan

    private var summary: String {
        var lines: [String] = []
        let n = plan.groups.filter { $0.choice == .lecture }.reduce(0) { $0 + $1.files.count }
        if n > 0 {
            let numbers = freeNumbers(app.module(controller.moduleID), from: plan.slot, count: n)
            lines.append((n == 1 ? "Lecture " : "Lectures ") + numbers + " in name order.")
        }
        let count = plan.rejected.count
        if count > 0 { lines.append(count == 1 ? "1 file isn’t a PDF." : "\(count) files aren’t PDFs.") }
        return lines.joined(separator: " ")
    }

    var body: some View {
        let count = plan.groups.filter { $0.choice != .omit }.reduce(0) { $0 + $1.files.count }
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add " + plan.name).font(Theme.heading(26)).tracking(-0.5).lineLimit(1)
                Text("Lectern guessed from the folder names. Change what’s wrong.").font(Theme.small).foregroundStyle(Theme.quiet)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach($plan.groups) { $group in
                        if group.id != plan.groups.first?.id { Divider() }
                        HStack(spacing: 12) {
                            Image(systemName: "folder").foregroundStyle(Theme.quiet)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.name).font(Theme.body.weight(.semibold))
                                Text(Format.count(group.files.count, "PDF") + " · " + group.sample)
                                    .font(Theme.small).foregroundStyle(Theme.quiet)
                            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            SegmentedControl(options: [(.lecture, "Lectures"), (.other, "Other files"), (.omit, "Leave out")],
                                             selection: $group.choice, size: .sm, label: group.name).fixedSize()
                        }.padding(.leading, 14).padding(.trailing, 12).padding(.vertical, 10)
                    }
                }
            }.frame(height: min(390, CGFloat(plan.groups.count * 55)))
                .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.border))
            HStack(spacing: 10) {
                Text(summary).font(Theme.small).foregroundStyle(Theme.quiet).frame(maxWidth: .infinity, alignment: .leading)
                Button("Cancel") { dismiss() }.buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Add " + Format.count(count, "file")) {
                    let selection = plan
                    dismiss()
                    Task { await controller.submit(selection, app: app) }
                }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction).disabled(count == 0)
            }
        }.padding(28).frame(width: 640).background(Theme.surface)
    }
}

func freeNumbers(_ module: Module?, from slot: Int?, count: Int) -> String {
    let occupied = Set(module?.lectureSlots.values.map { $0 } ?? [])
    var values: [Int] = []
    var next = slot ?? 1
    while values.count < count {
        if !occupied.contains(next) { values.append(next) }
        next += 1
    }
    let labels = values.map { String(format: "%02d", $0) }
    guard let first = labels.first, let last = labels.last else { return "" }
    if count > 1, let end = values.last, end - values[0] == count - 1 { return first + " to " + last }
    return labels.joined(separator: ", ")
}

struct ImportDropBox: View {
    let active: Bool
    let title, detail: String
    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: "arrow.down.to.line")
            Text(title).font(Theme.body.weight(.semibold))
            if active { Text(detail).font(Theme.small) }
        }
        .multilineTextAlignment(.center).foregroundStyle(active ? Theme.accentText : Theme.quiet)
        .padding(12).frame(maxWidth: .infinity, minHeight: active ? 96 : 64)
        .background(active ? Theme.goodWash : Color.clear, in: RoundedRectangle(cornerRadius: Radius.m))
        .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(active ? Theme.accent : Theme.borderStrong,
                                                                        style: StrokeStyle(lineWidth: active ? 2 : 1.5, dash: [5, 4])))
    }
}

struct OmissionList: View {
    let controller: TopicController
    let destination: ModuleUpload.Destination
    @State private var expanded = false
    var body: some View {
        let items = controller.uploadBatch?.omissions(for: destination) ?? []
        if !items.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text(Format.count(items.count, "file") + " left out").font(Theme.body)
                    Button(expanded ? "Hide" : "Show") { expanded.toggle() }.buttonStyle(LinkButtonStyle(size: .sm))
                    Spacer()
                    Button { controller.imports?.dismissOmissions(controller.moduleID, for: destination) } label: {
                        Image(systemName: "xmark")
                    }.buttonStyle(QuietButtonStyle(size: .sm)).accessibilityLabel("Dismiss")
                }
                if expanded {
                    ForEach(items.indices, id: \.self) { i in
                        HStack(spacing: 12) {
                            Text(items[i].name).fontWeight(.medium)
                            Text(items[i].reason).foregroundStyle(Theme.quiet)
                        }.font(Theme.small)
                    }
                }
            }.padding(.vertical, 11).padding(.horizontal, destination == .lecture ? 20 : 0)
        }
    }
}

struct ImportRowAction: View {
    let controller: TopicController
    let item: ImportBatch.Item
    let hovering: Bool
    @FocusState private var focused: Bool
    var body: some View {
        if let failure = item.failure {
            Button("Try again") { controller.imports?.retry(controller.moduleID, itemID: item.id) }
                .buttonStyle(LinkButtonStyle(size: .sm)).help(failure)
        } else if item.stage != .done && item.id != controller.readingID {
            Button { controller.imports?.remove(controller.moduleID, ids: [item.id]) } label: {
                Image(systemName: "xmark").font(Theme.small).frame(width: 24, height: 24)
            }.buttonStyle(.plain).foregroundStyle(Theme.quiet).focused($focused)
                .opacity(hovering || focused ? 1 : 0).help("Remove").accessibilityLabel("Remove " + item.name)
        }
    }
}
