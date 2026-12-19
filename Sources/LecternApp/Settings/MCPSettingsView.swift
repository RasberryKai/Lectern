import AppKit
import LecternCore
import SwiftUI

/// Settings › MCP: what local clients can read, and which clients are connected.
struct MCPConnectionsTab: View {
    @Environment(AppModel.self) private var model
    @State private var settings = LibraryMCPSettings()
    @State private var loaded = false
    @State private var error: String?
    @State private var registrations: [LibraryMCPClient: LibraryMCPRegistration] = [:]
    @State private var activity = LibraryMCPActivity.History()
    @State private var busy: LibraryMCPClient?
    @State private var copied: String?

    private static let testPrompt = "Use the Lectern MCP server to list my modules, then summarize the lecture slots of one module with source citations."

    private var executablePath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/lectern").path
    }

    private var launch: LibraryMCPLaunch {
        LibraryMCPLaunch(executable: executablePath, root: model.store.rootURL.path)
    }

    private var canLaunch: Bool { FileManager.default.isExecutableFile(atPath: executablePath) }

    private var codexExecutable: URL { CodexCLIProvider.resolveExecutable(configuredPath: nil) }

    private var activeModules: [Module] {
        model.modules.filter { !$0.isArchived }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static let horizontalPadding: CGFloat = 56
    private static let columnSpacing: CGFloat = 28
    private static let minColumnWidth: CGFloat = 360
    private static let maxContentWidth: CGFloat = 940

    var body: some View {
        GeometryReader { viewport in
            let contentWidth = max(0, min(Self.maxContentWidth, viewport.size.width - 2 * Self.horizontalPadding))
            ScrollView {
                VStack(alignment: .leading, spacing: Self.columnSpacing) {
                    header
                    columns(contentWidth: contentWidth)
                    if let error { ErrorBanner(message: error, dismiss: { self.error = nil }) }
                }
                .frame(width: contentWidth, alignment: .leading)
                .padding(.vertical, 44)
                .frame(maxWidth: .infinity)
            }
        }
        .task {
            loadSettings()
            while !Task.isCancelled {
                refreshClients()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshClients()
        }
    }

    @ViewBuilder
    private func columns(contentWidth: CGFloat) -> some View {
        // Use the viewport, not a row's ideal width. A new setup hint should
        // wrap within its column without switching the entire page to one column.
        if contentWidth >= 2 * Self.minColumnWidth + Self.columnSpacing {
            let width = (contentWidth - Self.columnSpacing) / 2
            HStack(alignment: .top, spacing: Self.columnSpacing) {
                accessColumn.frame(width: width, alignment: .topLeading)
                clientsColumn.frame(width: width, alignment: .topLeading)
            }
        } else {
            VStack(alignment: .leading, spacing: Self.columnSpacing) {
                accessColumn
                clientsColumn
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                Text("MCP").font(.system(size: 34, weight: .bold)).tracking(-1.1)
                    .accessibilityAddTraits(.isHeader)
                Text(settings.enabled
                     ? "Codex and Claude Desktop can access shared modules on this Mac with the permissions below. What they read can go to their own AI service."
                     : "Off. No client can read your library. Your choices below are kept.")
                    .font(.system(size: 13.5)).foregroundStyle(Theme.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 560, alignment: .leading)
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Text(settings.enabled ? "On" : "Off").font(.system(size: 13, weight: .semibold))
                Toggle("Allow MCP clients", isOn: binding(\.enabled))
                    .toggleStyle(LecternSwitchStyle(large: true))
                    .disabled(!loaded)
            }
            .padding(.top, 4)
        }
    }

    // MARK: Module access

    private var accessColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Module access").eyebrow().padding(.horizontal, 2).padding(.bottom, 8)
            VStack(spacing: 0) {
                if activeModules.isEmpty {
                    Text("No modules yet. New modules appear here, switched off.")
                        .font(Theme.body).foregroundStyle(Theme.quiet)
                        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading).padding(.horizontal, 16)
                }
                ForEach(Array(activeModules.enumerated()), id: \.element.id) { index, module in
                    if index > 0 { Divider().overlay(Theme.border) }
                    switchRow(module.name,
                              detail: module.lectureIDs.count == 1 ? "1 lecture" : "\(module.lectureIDs.count) lectures",
                              accessibility: "Share \(module.name)", isOn: moduleBinding(module.id))
                }
                Rectangle().fill(Theme.borderStrong).frame(height: 1)
                switchRow("Original PDFs", detail: "File paths for shared modules. Nothing is uploaded.",
                          accessibility: "Share original PDFs", isOn: binding(\.pdfAccess))
                Divider().overlay(Theme.border)
                switchRow("Module instructions", detail: "Read your card generation instructions in shared modules.",
                          accessibility: "Share module instructions", isOn: binding(\.moduleInstructionsAccess))
                Divider().overlay(Theme.border)
                switchRow("Edit module settings", detail: "Change study overrides and any shared module instructions.",
                          accessibility: "Allow module settings edits", isOn: binding(\.moduleSettingsWrites))
            }
            .block()
            Text(sharedLine).font(Theme.small).foregroundStyle(Theme.faint)
                .padding(.horizontal, 2).padding(.top, 10)
        }
        .opacity(settings.enabled ? 1 : 0.45)
        .disabled(!settings.enabled || !loaded)
    }

    private var sharedLine: String {
        let count = activeModules.filter { settings.moduleIDs.contains($0.id) }.count
        if count == 0 { return "Nothing shared. Clients only see an empty library." }
        return "\(count) of \(activeModules.count) modules shared. Changes apply on the next request."
    }

    private func switchRow(_ title: String, detail: String, accessibility: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(Theme.small).foregroundStyle(Theme.faint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(accessibility, isOn: isOn).toggleStyle(LecternSwitchStyle())
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .frame(minHeight: 46)
    }

    // MARK: Clients

    private var clientsColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Clients").eyebrow().padding(.horizontal, 2).padding(.bottom, 8)
            VStack(spacing: 0) {
                ForEach(Array(LibraryMCPClient.allCases.enumerated()), id: \.element) { index, client in
                    if index > 0 { Divider().overlay(Theme.border) }
                    clientRow(client)
                }
            }
            .block()
            VStack(alignment: .leading, spacing: 4) {
                if let date = activity.lastUnattributedRead {
                    Text("Last read from an unidentified client \(relativeTime(date))")
                }
                if let date = activity.lastLegacyCall {
                    Text("Older helper reported a call \(relativeTime(date)). Outcome unknown.")
                }
            }
            .font(Theme.small).foregroundStyle(Theme.quiet)
            .padding(.horizontal, 2)
            HStack(spacing: 4) {
                if canLaunch {
                    Text("Another client?").foregroundStyle(Theme.faint)
                    copyLink(key: "command", label: "Copy the server command", value: launch.shellCommand)
                } else {
                    Text("Open Lectern from Lectern.app to connect clients.").foregroundStyle(Theme.amber)
                }
            }
            .font(Theme.small).padding(.horizontal, 2).padding(.top, 10)
        }
        .opacity(settings.enabled ? 1 : 0.45)
        .disabled(!settings.enabled || !loaded)
    }

    private func clientRow(_ client: LibraryMCPClient) -> some View {
        let registration = registrations[client]
        let lastRead = activity.lastReads[client]
        let manual = client == .codex
            ? (key: "command-\(client.rawValue)", value: "\(LibraryMCPLaunch.shellQuote(codexExecutable.path)) \(CodexMCPConfig.addArguments(launch: launch).map(LibraryMCPLaunch.shellQuote).joined(separator: " "))", noun: "command")
            : (key: "json-\(client.rawValue)", value: ClaudeDesktopMCPConfig.snippet(launch: launch), noun: "JSON")
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: client == .codex ? "terminal" : "macwindow")
                    .font(.system(size: 14)).foregroundStyle(Theme.ink)
                    .frame(width: 34, height: 34)
                    .background(Theme.inset, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(client.displayName).font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 7) {
                        if let dot = dotColor(registration) { Circle().fill(dot).frame(width: 7, height: 7) }
                        Text(statusText(registration)).font(Theme.small).foregroundStyle(Theme.quiet)
                    }
                    if let lastRead {
                        Text("Last read \(relativeTime(lastRead))").font(Theme.small).foregroundStyle(Theme.quiet)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                action(client, registration)
            }
            Group {
                switch registration {
                case .notAdded:
                    copyLink(key: manual.key, label: "Copy \(manual.noun) instead", value: manual.value)
                case .clientMissing:
                    copyLink(key: manual.key, label: "Copy \(manual.noun)", value: manual.value)
                case .added where lastRead == nil:
                    hint(client == .codex
                         ? "To test it, start a new Codex session and ask about your lectures."
                         : "To test it, quit and reopen Claude Desktop, then ask about your lectures.")
                    copyLink(key: "prompt-\(client.rawValue)", label: "Copy a test prompt", value: Self.testPrompt,
                             copiedLabel: "Copied. Paste it into \(client.displayName).")
                case .outdated:
                    hint("The configured Lectern host is unavailable or uses a different library. Update points this client here"
                         + (client == .claudeDesktop ? ", then reopen Claude Desktop." : "."), amber: true)
                case .disabled:
                    hint("Enable the lectern entry in Codex to allow requests.", amber: true)
                case .unreadable(let message):
                    hint(message, amber: true)
                    copyLink(key: manual.key, label: "Copy \(manual.noun) instead", value: manual.value)
                case .added, nil:
                    EmptyView()
                }
            }
            .padding(.leading, 46)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }

    private func statusText(_ status: LibraryMCPRegistration?) -> String {
        switch status {
        case .clientMissing: "Not found on this Mac"
        case .notAdded: "Not added"
        case .added: "Added to config"
        case .outdated: "Check Lectern path"
        case .unreadable: "Check client config"
        case .disabled: "Disabled in client config"
        case nil: "Checking config"
        }
    }

    private func relativeTime(_ date: Date) -> String {
        date > Date().addingTimeInterval(-60) ? "just now" : date.formatted(.relative(presentation: .named))
    }

    private func dotColor(_ status: LibraryMCPRegistration?) -> Color? {
        switch status {
        case .clientMissing, nil: nil
        case .outdated, .unreadable, .disabled: Theme.amber
        case .notAdded, .added: Theme.borderStrong
        }
    }

    @ViewBuilder
    private func action(_ client: LibraryMCPClient, _ status: LibraryMCPRegistration?) -> some View {
        let working = busy == client
        let isUpdate = registrations[client] == .outdated
        switch status {
        case .notAdded, .outdated:
            Button {
                perform(client, remove: false)
            } label: {
                HStack(spacing: 6) {
                    if working { ProgressView().controlSize(.mini).tint(Theme.onAccent) }
                    Text(isUpdate ? "Update" : "Add to \(client.displayName)")
                }
            }
            .buttonStyle(CompactButtonStyle(primary: true))
            .disabled(working || !canLaunch || (client == .codex && !FileManager.default.isExecutableFile(atPath: codexExecutable.path)))
        case .added, .disabled:
            Button("Remove") { perform(client, remove: true) }
                .buttonStyle(CompactButtonStyle(primary: false))
                .disabled(working)
        case .clientMissing, .unreadable, nil:
            EmptyView()
        }
    }

    private func hint(_ text: String, amber: Bool = false) -> some View {
        Text(text)
            .font(Theme.small).foregroundStyle(amber ? Theme.ink : Theme.quiet)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(amber ? Theme.amberWash : Theme.inset, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(amber ? Color.clear : Theme.border))
    }

    private func copyLink(key: String, label: String, value: String, copiedLabel: String = "Copied") -> some View {
        let done = copied == key
        return Button(done ? copiedLabel : label) { copy(value, key: key) }
            .buttonStyle(QuietLinkStyle(done: done))
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Actions

    private func perform(_ client: LibraryMCPClient, remove: Bool) {
        guard busy == nil else { return }
        busy = client
        error = nil
        let launch = launch
        let codex = codexExecutable
        Task {
            defer { busy = nil; refreshClients() }
            do {
                switch client {
                case .codex:
                    if remove || registrations[client] == .outdated {
                        try? await CodexMCPConfig.run(executable: codex, arguments: CodexMCPConfig.removeArguments)
                    }
                    if !remove { try await CodexMCPConfig.run(executable: codex, arguments: CodexMCPConfig.addArguments(launch: launch)) }
                case .claudeDesktop:
                    if remove { try ClaudeDesktopMCPConfig.uninstall() } else { try ClaudeDesktopMCPConfig.install(launch: launch) }
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func refreshClients() {
        let launch = launch
        var next: [LibraryMCPClient: LibraryMCPRegistration] = [:]
        let codexState = CodexMCPConfig.registration(configURL: CodexMCPConfig.configURL(), launch: launch)
        next[.codex] = codexState == .notAdded && !FileManager.default.isExecutableFile(atPath: codexExecutable.path)
            ? .clientMissing : codexState
        next[.claudeDesktop] = ClaudeDesktopMCPConfig.registration(launch: launch)
        if next != registrations { registrations = next }
        let history = LibraryMCPActivity.history(root: model.store.rootURL)
        if history != activity { activity = history }
    }

    private func copy(_ value: String, key: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copied = key
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if copied == key { copied = nil }
        }
    }

    // MARK: Settings

    private func binding(_ keyPath: WritableKeyPath<LibraryMCPSettings, Bool>) -> Binding<Bool> {
        Binding(get: { settings[keyPath: keyPath] }, set: { value in
            var updated = settings
            updated[keyPath: keyPath] = value
            persist(updated)
        })
    }

    private func moduleBinding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { settings.moduleIDs.contains(id) }, set: { selected in
            var updated = settings
            if selected { updated.moduleIDs.insert(id) } else { updated.moduleIDs.remove(id) }
            persist(updated)
        })
    }

    private func loadSettings() {
        guard !loaded else { return }
        do {
            settings = try LibraryMCPSettings.load(root: model.store.rootURL)
            loaded = true
        } catch { self.error = error.localizedDescription }
    }

    private func persist(_ updated: LibraryMCPSettings) {
        do {
            try updated.save(root: model.store.rootURL)
            settings = updated
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private extension View {
    func block() -> some View {
        background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border))
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// The design's switch: 34 × 20 (44 × 26 large), Lectern green when on.
private struct LecternSwitchStyle: ToggleStyle {
    var large = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let width: CGFloat = large ? 44 : 34, height: CGFloat = large ? 26 : 20
        Button { configuration.isOn.toggle() } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? Theme.accent : Theme.borderStrong)
                Circle().fill(Color.white)
                    .frame(width: height - 4, height: height - 4)
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                    .padding(2)
            }
            .frame(width: width, height: height)
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isOn)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// 30 pt buttons from the design: green primary, hairline secondary.
private struct CompactButtonStyle: ButtonStyle {
    var primary: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: primary ? .semibold : .medium))
            .foregroundStyle(primary ? Theme.onAccent : Theme.ink)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(primary ? Theme.accent : (configuration.isPressed ? Theme.inset : Theme.surface),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(primary ? Theme.accent : Theme.borderStrong))
            .opacity(isEnabled ? (configuration.isPressed && primary ? 0.85 : 1) : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Small grey link with a faint underline; turns into a green "Copied" for a moment.
private struct QuietLinkStyle: ButtonStyle {
    var done = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: done ? .semibold : .regular))
            .foregroundStyle(done ? Theme.good : (configuration.isPressed ? Theme.ink : Theme.quiet))
            .underline(!done, color: Theme.borderStrong)
            .contentShape(Rectangle())
    }
}
