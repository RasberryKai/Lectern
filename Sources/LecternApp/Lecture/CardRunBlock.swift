import LecternCore
import SwiftUI

extension LectureWindowModel {
    var cardRuns: [Job] { runningJobs.filter(\.runsCardCreation).reversed() }
    var hiddenRuns: [Job] { cardRuns.filter { !isAskVisible || $0.threadID != displayedChat.id } }

    func runChat(_ job: Job) -> LectureChat? {
        ([lecture.currentChat] + lecture.archivedChats).first { $0.id == job.threadID }
    }

    /// Runs often share the same opening message, so they go by the chat's place in the lecture, oldest first.
    func runChatName(_ job: Job) -> String {
        let started = (lecture.archivedChats + [lecture.currentChat]).enumerated().compactMap { index, chat in
            chat.messages.first.map { (id: chat.id, at: $0.at, index: index) }
        }
        // Saved times are whole seconds; the current chat wins a tie as the newest.
        return started.sorted { ($0.at, $0.index) < ($1.at, $1.index) }.firstIndex { $0.id == job.threadID }.map { "Chat \($0 + 1)" } ?? "Chat"
    }

    func runSource(_ job: Job) -> String {
        if let message = runChat(job)?.messages.first(where: { $0.editJobID == job.id && $0.role == .user }),
           !message.attachments.isEmpty {
            return message.attachments.contains(where: { !$0.isText }) ? "screenshot" : "pasted text"
        }
        return job.pages.isEmpty ? "your message" : Format.count(job.pages.count, "slide")
    }

    func runOrigin(_ job: Job) -> String {
        let source = runSource(job)
        return source == "screenshot" || source == "pasted text" ? "your \(source)" : source
    }

    func openRun(_ job: Job) async {
        if let id = job.threadID, displayedChat.id != id { await resumeChat(id) }
        showAsk()
        chatScrollTarget = displayedChat.messages.last(where: { $0.editJobID == job.id })?.id
    }
}

extension Job {
    /// Position in the read, write, check sequence.
    func cardStep(_ progress: JobProgress?) -> Int {
        switch progress?.stage {
        case "Checking": 3
        case "Writing": 2
        default: 1
        }
    }

    func elapsed(_ date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(startedAt)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

struct CardRunBlock: View {
    let model: LectureWindowModel
    let job: Job
    var large = false

    private var step: Int { job.cardStep(model.progress(job.id)) }

    private var status: String {
        let name = job.backend.assistantName
        switch step {
        case 3: return "\(name) is checking the cards"
        case 2: return "\(name) is writing the cards"
        default:
            let source = model.runSource(job)
            let item = source == "screenshot" ? "image" : job.pages.isEmpty ? "message" : "slides"
            return "\(name) is reading your \(item)"
        }
    }

    private var detail: some View {
        VStack(alignment: large ? .center : .leading, spacing: 5) {
            Text(large ? "Writing your first cards" : "Writing your cards")
                .font(large ? Theme.heading(28) : Theme.body.weight(.semibold))
            TimelineView(.periodic(from: job.startedAt, by: 1)) { context in
                let source = model.runSource(job)
                Text("\(large ? "From \(source)" : source.prefix(1).uppercased() + source.dropFirst()) · \(job.backend.displayName) · \(job.elapsed(context.date))")
                    .font(Theme.small).monospacedDigit().foregroundStyle(Theme.quiet)
            }
            Text(status).font(Theme.caption).foregroundStyle(Theme.quiet)
            ProgressBar(value: Double(step), total: 3, tone: .ai).frame(maxWidth: 150)
        }
    }

    var body: some View {
        if large {
            VStack(spacing: 20) {
                GenerationAnimation()
                detail
            }.frame(maxWidth: .infinity)
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    GenerationAnimation().scaleEffect(0.4).frame(width: 112, height: 80)
                        .background(Theme.canvas).clipShape(RoundedRectangle(cornerRadius: Radius.m))
                    detail
                    Spacer(minLength: 0)
                }.padding(11)
                Divider()
                HStack(spacing: 4) {
                    Text("Runs on if you leave · Stop with")
                    Image(systemName: "stop.fill").font(.system(size: 7)).accessibilityLabel("the stop button")
                    Text("below or")
                    ShortcutKey(text: "esc")
                }.font(Theme.caption).foregroundStyle(Theme.quiet).lineLimit(1)
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.l))
            .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(Theme.borderStrong))
        }
    }
}

struct CardRunRow: View {
    let model: LectureWindowModel
    let job: Job

    var body: some View {
        HStack(spacing: 10) {
            GenerationAnimation().scaleEffect(0.2).frame(width: 56, height: 40)
                .background(Theme.canvas).clipShape(RoundedRectangle(cornerRadius: Radius.m))
            VStack(alignment: .leading, spacing: 4) {
                Text("Writing your cards").font(Theme.body.weight(.semibold))
                TimelineView(.periodic(from: job.startedAt, by: 1)) { context in
                    Group {
                        if model.cardRuns.count > 1 {
                            Text("\(model.runChatName(job)) · \(model.runSource(job)) · \(job.elapsed(context.date))").lineLimit(1)
                        } else {
                            Text("\(job.elapsed(context.date)) · they land here").lineLimit(1)
                        }
                    }
                    .font(Theme.caption).monospacedDigit().foregroundStyle(Theme.quiet)
                }
                ProgressBar(value: Double(job.cardStep(model.progress(job.id))), total: 3, tone: .ai)
            }
        }
        .panel(padding: 8)
    }
}

struct FoldRunRow: AnimatableModifier {
    var fraction: CGFloat
    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }
    func body(content: Content) -> some View {
        content.frame(maxHeight: 70 * fraction).offset(y: -6 * (1 - fraction)).clipped().opacity(fraction)
    }
}

private struct HiddenRunRow: View {
    let model: LectureWindowModel
    let job: Job
    let open: () -> Void
    @State private var hovering = false

    private var stage: String {
        switch job.cardStep(model.progress(job.id)) {
        case 3: "Checking"
        case 2: "Writing"
        default: "Reading"
        }
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                GenerationAnimation().scaleEffect(0.15).frame(width: 42, height: 30)
                    .background(Theme.canvas).clipShape(RoundedRectangle(cornerRadius: Radius.m))
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(model.runChatName(job)) · from \(model.runOrigin(job))").lineLimit(1)
                        .font(Theme.body.weight(.semibold)).foregroundStyle(Theme.ink)
                    TimelineView(.periodic(from: job.startedAt, by: 1)) { tick in
                        Text("\(stage) · \(job.elapsed(tick.date))")
                            .font(Theme.caption).monospacedDigit().foregroundStyle(Theme.quiet)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "sidebar.right").foregroundStyle(Theme.quiet).accessibilityHidden(true)
            }
            .padding(8)
            .background(hovering ? Theme.inset : .clear, in: RoundedRectangle(cornerRadius: Radius.m))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct MakeCardsControl: View {
    let model: LectureWindowModel
    let makeCards: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var choosingRun = false
    @State private var receipt: UUID?

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 5))
    }

    var body: some View {
        let hidden = model.hiddenRuns
        ZStack {
            if let job = hidden.first {
                Button {
                    if hidden.count > 1 { choosingRun = true }
                    else { Task { await model.openRun(job) } }
                } label: {
                    HStack(spacing: 6) {
                        SketchGlyph().accessibilityHidden(true)
                        if hidden.count > 1 { Text("Writing cards · \(hidden.count)") }
                        else {
                            TimelineView(.periodic(from: job.startedAt, by: 1)) { tick in
                                Text("Writing cards · \(job.elapsed(tick.date))").monospacedDigit()
                            }
                        }
                        Image(systemName: "sidebar.right").foregroundStyle(Theme.quiet).accessibilityHidden(true)
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                .popover(isPresented: $choosingRun) {
                    VStack(spacing: 0) {
                        ForEach(hidden) { run in
                            HiddenRunRow(model: model, job: run) {
                                choosingRun = false
                                Task { await model.openRun(run) }
                            }
                        }
                    }.padding(6).frame(width: 300).background(Theme.surface)
                }
                .transition(transition)
            } else if let receipt, !model.isAskVisible {
                let added = model.activeCards.filter { $0.creationRunID == receipt }
                if let first = added.first {
                    Button("Added \(Format.count(added.count, "card"))") { model.showReviewCard(first.id) }
                        .buttonStyle(SecondaryButtonStyle()).transition(transition)
                }
            } else {
                Button(action: makeCards) { Label("Make cards", systemImage: "sparkles") }
                    .buttonStyle(PrimaryButtonStyle()).disabled(model.readOnly).help("⌘G")
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -5)))
            }
        }
        .animation(.easeOut(duration: 0.15), value: hidden.isEmpty)
        .animation(.easeOut(duration: 0.15), value: receipt)
        .onChange(of: hidden.map(\.id)) { old, current in
            if current.count < 2 { choosingRun = false }
            guard current.isEmpty, !model.isAskVisible else { receipt = nil; return }
            receipt = old.first { id in model.activeCards.contains { $0.creationRunID == id } }
        }
        .task(id: receipt) {
            guard receipt != nil else { return }
            do { try await Task.sleep(for: .seconds(3)); receipt = nil } catch {}
        }
    }
}
