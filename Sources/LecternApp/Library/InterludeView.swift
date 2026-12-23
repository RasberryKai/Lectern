import SwiftUI
import WebKit

struct InterludeView: View {
    let onExit: () -> Void
    @State private var session = InterludeSession()
    @AppStorage("interlude.learnedControls") private var learnedControls = false
    @State private var replayGuide = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var guide: Bool { !learnedControls || replayGuide }
    private var setup: Bool { session.phase == .setup }
    private var track: InterludeSession.Track { session.tracks[session.settings.track] }

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                if setup {
                    menu.frame(width: 480)
                        .background(Theme.surface)
                        .disabled(guide)
                        .accessibilityHidden(guide)
                }
                Playfield(canvas: session.canvas)
                    .allowsHitTesting(session.phase == .playing)
                    .accessibilityLabel("Interlude playfield")
            }
            switch session.phase {
            case .loading:
                ProgressView()
            case .setup:
                if guide {
                    Theme.previewScrim
                    InterludeGuide {
                        learnedControls = true
                        replayGuide = false
                    }
                }
            case .playing:
                VStack {
                    HStack {
                        Button { session.pause() } label: { Label("Pause", systemImage: "pause.fill") }
                            .buttonStyle(SecondaryButtonStyle())
                            .help("Pause (Esc or P)")
                        Spacer()
                    }
                    Spacer()
                }.padding(18).environment(\.colorScheme, .dark)
            case .paused:
                Theme.previewScrim
                pauseMenu
            case .countdown(let number):
                Theme.previewScrim
                Text("\(number)").font(Theme.heading(100)).foregroundStyle(Theme.onAccent)
                    .task(id: number) {
                        do { try await Task.sleep(for: .milliseconds(420)) } catch { return }
                        session.tick(number)
                    }
            case .results:
                Theme.previewScrim
                results
            case .failed:
                VStack(spacing: 16) {
                    Text("Interlude couldn’t load.").font(Theme.body)
                    overview
                }.panel()
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: guide)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: session.phase == .paused)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: session.phase == .results)
        .background {
            if !guide {
                KeyMonitor { event, editing in
                    !editing && session.handleShortcut(event)
                }
            }
        }
        .onChange(of: session.settings) { session.preview() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            session.pause()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
            if let window = event.object as? NSWindow, window === session.canvas.window { session.pause() }
        }
        .onDisappear {
            session.stopPreview()
            session.canvas.pauseAllMediaPlayback()
        }
    }

    private var overview: some View {
        Button(action: onExit) { Label("Overview", systemImage: "arrow.left") }
            .buttonStyle(QuietButtonStyle())
            .keyboardShortcut(.cancelAction)
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                overview
                Spacer()
                Button { session.stopPreview(); replayGuide = true } label: { Label("How to play", systemImage: "questionmark.circle") }
                    .buttonStyle(QuietButtonStyle())
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Interlude").modifier(Theme.display)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Choose a track").eyebrow()
                        ForEach(session.tracks.indices, id: \.self) { index in
                            trackRow(index)
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Difficulty").eyebrow()
                            Spacer()
                            Text("\(track.counts[session.settings.difficulty]) notes").font(Theme.small).foregroundStyle(Theme.quiet)
                        }
                        SegmentedControl(options: [(0, "Easy"), (1, "Normal"), (2, "Hard")],
                                         selection: $session.settings.difficulty, fillsWidth: true, label: "Difficulty")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        SegmentedControl(options: [(false, "Solo"), (true, "Duel")],
                                         selection: $session.settings.duel, fillsWidth: true, label: "Players")
                        HStack {
                            ShortcutKey(text: "A S D F")
                            ShortcutKey(text: "Space")
                            Text(session.settings.duel ? "vs" : "or")
                            ShortcutKey(text: "← ↑ ↓ →")
                            ShortcutKey(text: "Return")
                            Spacer()
                            ShortcutKey(text: "Esc")
                            Text("Pause")
                        }.font(Theme.small).foregroundStyle(Theme.quiet)
                    }
                    DisclosureGroup("Timing") {
                        slider("Scroll speed", $session.settings.speed, 1...5, 0.5,
                               session.settings.speed.formatted() + "×")
                        slider("Audio offset", $session.settings.offset, -150...150, 5,
                               "\(Int(session.settings.offset)) ms")
                    }.font(Theme.body).tint(Theme.accent)
                }.padding(.horizontal, 2)
            }
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(track.key)  ·  \(track.bpm) BPM").font(Theme.body)
                    if let best = session.best, !session.settings.duel {
                        Text("Session best  \(best)").font(Theme.small).foregroundStyle(Theme.quiet)
                    }
                }
                Spacer()
                Button(action: session.start) {
                    Label("Start  ·  Space", systemImage: "play.fill").frame(width: 146)
                }
                .buttonStyle(PrimaryButtonStyle(size: .lg))
                .keyboardShortcut(.space, modifiers: [])
            }
        }
        .padding(28)
    }

    private func trackRow(_ index: Int) -> some View {
        let item = session.tracks[index]
        let selected = session.settings.track == index
        let playing = session.previewTrack == index
        let action = playing ? "Stop preview" : "Preview"
        return HStack(spacing: 0) {
            Button { session.togglePreview(index) } label: {
                Image(systemName: playing ? "stop.fill" : "play.fill")
                    .foregroundStyle(selected ? Theme.accentText : Theme.quiet)
                    .frame(width: 26, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("\(action) \(item.name)")
            .help("\(action) \(item.name)")
            Button { session.settings.track = index } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.ink)
                        Text(item.subject).font(Theme.small).foregroundStyle(Theme.quiet)
                    }
                    Spacer()
                    Text(item.duration).font(Theme.small.monospacedDigit()).foregroundStyle(Theme.quiet)
                }
                .padding(.leading, 14).padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .background(selected ? Theme.goodWash : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selected)
    }

    private func slider(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        _ step: Double, _ text: String) -> some View {
        HStack {
            Text(label).frame(width: 90, alignment: .leading)
            Slider(value: value, in: range, step: step).accessibilityLabel(label)
            Text(text).monospacedDigit().frame(width: 65, alignment: .trailing)
        }
    }

    private var pauseMenu: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(track.name).eyebrow()
            Text("Paused").font(Theme.heading(36))
            Button(action: session.resume) {
                Label("Resume  ·  Space", systemImage: "play.fill").frame(maxWidth: .infinity)
            }.buttonStyle(PrimaryButtonStyle(size: .lg)).keyboardShortcut(.space, modifiers: [])
            HStack {
                Button("Restart  ·  R", action: session.start).keyboardShortcut("r", modifiers: [])
                Button("Tracks  ·  Q", action: session.setup).keyboardShortcut("q", modifiers: [])
                Spacer()
                Button("Exit to Overview", action: onExit)
            }.buttonStyle(SecondaryButtonStyle())
        }
        .frame(width: 360).panel(padding: 28)
    }

    private var resultTitle: String {
        let first = session.results[0]
        if session.results.count == 2 {
            let second = session.results[1]
            if first.score == second.score { return "Draw" }
            return first.score > second.score ? "Player 1 wins" : "Player 2 wins"
        }
        if first.judgments[3] == 0 && first.judgments[4] == 0 { return "Full combo" }
        return first.accuracy >= 0.78 ? "Interlude cleared" : "Good warm-up"
    }

    struct ResultLayout {
        let width: CGFloat
        let duel: Bool

        var columns: Bool { duel && width >= 680 + 2 * 16 }
        var cardWidth: CGFloat { columns ? 680 : 456 }
        var stackActions: Bool { width < 456 + 2 * 16 }
    }

    private var results: some View {
        GeometryReader { proxy in
            let layout = ResultLayout(width: proxy.size.width, duel: session.settings.duel)
            ScrollView {
                resultCard(layout)
                    .panel(padding: 28)
                    .frame(maxWidth: layout.cardWidth)
                    .frame(maxWidth: .infinity)
                    .padding(16)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func resultCard(_ sizing: ResultLayout) -> some View {
        let layout = sizing.columns ? AnyLayout(HStackLayout(spacing: 24)) : AnyLayout(VStackLayout(spacing: 24))
        let actions = sizing.stackActions ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: 20) {
            Text(track.name).eyebrow()
            Text(resultTitle).font(Theme.heading(36))
            layout {
                ForEach(session.results.indices, id: \.self) { index in
                    let result = session.results[index]
                    VStack(alignment: .leading, spacing: 10) {
                        if session.settings.duel { Text("Player \(index + 1)").eyebrow() }
                        HStack {
                            Text(result.grade).font(Theme.heading(42)).foregroundStyle(Theme.accentText)
                            Text(result.score.formatted()).font(Theme.heading(26))
                            Spacer()
                            Text(result.accuracy, format: .percent.precision(.fractionLength(1)))
                        }
                        Text("\(result.combo) max combo  ·  \(result.hits)/\(result.crashes) crashes")
                            .foregroundStyle(Theme.quiet)
                        Divider()
                        ForEach(Array(["Perfect", "Great", "Good", "Miss", "Stray"].enumerated()), id: \.offset) { i, name in
                            HStack { Text(name); Spacer(); Text("\(result.judgments[i])") }
                        }
                        if let best = session.best, !session.settings.duel { Text("Session best  \(best)").foregroundStyle(Theme.accentText) }
                    }.frame(maxWidth: .infinity)
                }
            }.font(Theme.body.monospacedDigit())
            actions {
                overview
                if !sizing.stackActions { Spacer() }
                Button("Tracks", action: session.setup).buttonStyle(SecondaryButtonStyle())
                Button("Play again", action: session.start).buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
    }
}

private struct Playfield: NSViewRepresentable {
    let canvas: WKWebView
    func makeNSView(context: Context) -> WKWebView { canvas }
    func updateNSView(_ webView: WKWebView, context: Context) {}
}
