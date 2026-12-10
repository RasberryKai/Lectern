import AppKit
import LecternCore
import SwiftUI

/// Bottom bar for AI work on this lecture: queued/running jobs with stages and Cancel,
/// failed and interrupted jobs with Retry. Editing stays enabled; jobs use snapshots.
struct JobBar: View {
    let model: LectureWindowModel

    var body: some View {
        // In Review a running Generate is shown full-size by GenerationOverlay instead.
        let running = model.runningJobs.filter { $0.kind == .revise || ($0.kind == .generate && model.mode != .review) }
        let attention = model.attentionJobs.filter { $0.kind == .generate || $0.kind == .revise }
        if !running.isEmpty || !attention.isEmpty {
            VStack(spacing: 0) {
                Rectangle().fill(Theme.border).frame(height: 1)
                VStack(spacing: 8) {
                    ForEach(running.prefix(3)) { RunningJobRow(model: model, job: $0) }
                    if running.count > 3 {
                        Text("and \(running.count - 3) more queued").font(Theme.small).foregroundStyle(Theme.quiet)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(attention) { AttentionJobRow(model: model, job: $0) }
                }
                .padding(.horizontal, 22).padding(.vertical, 12)
                .background(Theme.surface)
            }
        }
    }
}

private struct RunningJobRow: View {
    let model: LectureWindowModel
    let job: Job

    private static let stages = ["Queued", "Sending", "Writing", "Checking"]

    var body: some View {
        let stage = model.progress(job.id)?.stage ?? "Queued"
        let index = Self.stages.firstIndex(of: stage) ?? 2
        HStack(spacing: 16) {
            ProgressView(value: Double(index + 1), total: Double(Self.stages.count + 1))
                .progressViewStyle(.linear).tint(Theme.accent).frame(width: 150)
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            HStack(spacing: 10) {
                ForEach(Array(["Sent", "Writing", "Checking"].enumerated()), id: \.offset) { offset, name in
                    let step = offset + 1
                    Text(step < index ? "\(name) ✓" : name)
                        .font(Theme.small)
                        .fontWeight(step == index ? .semibold : .regular)
                        .foregroundStyle(step <= index ? Theme.ink : Theme.faint)
                }
                if stage == "Queued" { Text("Waiting for a free slot").font(Theme.small).foregroundStyle(Theme.quiet) }
                else if !Self.stages.contains(stage) { Text(stage).font(Theme.small).foregroundStyle(Theme.quiet) }
            }
            Text("New cards will appear in their own set.")
                .font(Theme.small).foregroundStyle(Theme.quiet).lineLimit(1)
            Spacer(minLength: 8)
            if let warning = model.progress(job.id)?.warning {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.amber).help(warning)
            }
            Button("Cancel") { Task { await model.cancel(job.id) } }.buttonStyle(SecondaryButtonStyle())
        }
    }

    private var title: String {
        switch job.kind {
        case .generate: "Writing cards from \(Format.count(job.pages.count, "slide"))"
        case .revise:
            if let id = job.targetCardID, let number = model.cardNumbers[id] { "Revising card \(number)" } else { "Revising a card" }
        case .ask: "Answering on \(Format.slides(job.pages))"
        case .chat: "Working on your chat request"
        case .distil: "Picking learning points"
        }
    }
}

private struct AttentionJobRow: View {
    let model: LectureWindowModel
    let job: Job

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: job.state == .interrupted ? "pause.circle" : "exclamationmark.triangle.fill")
                .foregroundStyle(job.state == .interrupted ? Theme.amber : Theme.bad)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.system(size: 13, weight: .semibold))
                if let error = job.error { Text(error).font(Theme.small).foregroundStyle(Theme.quiet).lineLimit(2).textSelection(.enabled) }
            }
            Spacer()
            Button("Retry") { Task { await model.retry(job.id) } }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.readOnly)
                .help("Retries with the exact same snapshot. No automatic paid retries.")
            Button("Dismiss") { model.dismissedJobIDs.insert(job.id) }.buttonStyle(LinkButtonStyle(color: Theme.quiet))
        }
    }

    private var headline: String {
        let what = job.kind == .generate ? "Generating cards from \(Format.count(job.pages.count, "slide"))" : "Revising a card"
        return job.state == .interrupted ? "\(what) was interrupted" : "\(what) failed"
    }
}
