import LecternCore
import SwiftUI

struct AttentionJobRow: View {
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
