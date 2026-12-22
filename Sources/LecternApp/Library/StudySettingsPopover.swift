import LecternCore
import SwiftUI

/// Opens the custom study settings. Shows what is custom, because every Study button uses it.
struct StudySettingsButton: View {
    /// Width without a label.
    static let iconWidth = 16 + 2 * ButtonSize.md.padding

    let custom: StudyCustomOptions
    var shortLabel = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3").frame(width: 16, height: 22)
                if !custom.isEmpty { Text(shortLabel ? "Custom" : custom.label).lineLimit(1) }
            }
        }
        .buttonStyle(custom.isEmpty ? SecondaryButtonStyle()
                     : SecondaryButtonStyle(foreground: Theme.accentText, stroke: Theme.accentText.opacity(0.25), fill: Theme.goodWash))
        .accessibilityLabel(custom.isEmpty ? "Study settings" : "Study settings, custom: \(custom.accessibilitySummary)")
        .help("Study settings")
    }
}

struct StudySettingsPopover: View {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool

    var body: some View {
        let options = model.customStudyOptions
        let plan = model.studyCatalog.plan(options: options, shuffleSeed: model.studyShuffleSeed, now: model.studyNow)
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Study settings").font(Theme.heading(21)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Defaults in Settings") {
                        isPresented = false
                        model.openStudySettings()
                    }.buttonStyle(LinkButtonStyle(color: Theme.quiet))
                }
                Text("Used by every Study button until you reset them.")
                    .font(Theme.small).foregroundStyle(Theme.quiet)
            }
            Divider()
            CustomStudyControls(options: Binding(get: { model.customStudyOptions }, set: { model.setCustomStudyOptions($0) }),
                                defaults: model.studyCatalog.preferences.defaults.session)
            Divider()
            if let error = model.customStudyError {
                ErrorBanner(message: error) { model.customStudyError = nil }
            }
            HStack(spacing: 8) {
                if plan.dueRemaining > 0 {
                    let verb = plan.dueRemaining == 1 ? "stays" : "stay"
                    Text("About \(Format.count(plan.dueRemaining, "due card")) \(verb) for later")
                        .font(Theme.small).foregroundStyle(Theme.amber).monospacedDigit()
                }
                Spacer(minLength: 0)
                Button("Reset to defaults") { model.resetCustomStudy() }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(model.customStudy.isEmpty)
            }
        }
        .padding(20).frame(width: 476)
        // The system popover material turns grey over the page and makes the quiet text hard to read.
        .background(Theme.surface)
        .presentationBackground(Theme.surface)
    }
}

extension StudyCustomOptions {
    /// "Custom: 25 cards · Mixed", or only the number of settings when there are more than two.
    var label: String {
        let names = shortNames
        return names.count > 2 ? "\(names.count) custom settings" : "Custom: " + names.joined(separator: " · ")
    }

    private var shortNames: [String] {
        [stop.map { stop in
            switch stop {
            case .complete: "Whole queue"
            case .cards(let count): Format.count(count, "card")
            case .minutes(let count): "\(count) min"
            }
        }, queueOrder.map { $0 == .mixed ? "Mixed" : "Due first" },
           newCardOrder.map { $0 == .sequential ? "Sequential" : "Shuffled" },
           spaceRelatedCards.map { $0 ? "Spaced" : "Not spaced" }].compactMap { $0 }
    }

    /// Spells out every option, including which of the two shuffles is on.
    var accessibilitySummary: String { descriptions().joined(separator: ", ") }

    /// Completes "Your next session also uses …".
    var sentencePart: String {
        let parts = descriptions(shuffled: "shuffled new cards")
        return parts.count > 2 ? "\(parts.count) custom settings" : parts.joined(separator: " and ")
    }

    private func descriptions(shuffled: String? = nil) -> [String] {
        [stop.map { stop in
            switch stop {
            case .complete: "the whole queue"
            case .cards(let count): "a limit of \(Format.count(count, "card"))"
            case .minutes(let count): "a limit of \(Format.count(count, "minute"))"
            }
        }, queueOrder.map { $0 == .mixed ? "mixed order" : "due cards first" },
           newCardOrder.map { order in
               switch order {
               case .sequential: "sequential new cards"
               case .shuffleWithinLecture: shuffled ?? "new cards shuffled within each lecture"
               case .shuffleAcrossSelection: shuffled ?? "new cards shuffled across lectures"
               }
           },
           spaceRelatedCards.map { $0 ? "related cards spaced apart" : "no spacing" }].compactMap { $0 }
    }
}
