import LecternCore
import SwiftUI

/// The caller presents this only for an active module with needsInstructionMove.
/// The sheet deliberately cannot dismiss before the atomic move succeeds.
struct ModuleInstructionMoveSheet: View {
    @Environment(AppModel.self) private var model
    let moduleID: UUID
    let instructions: String
    var onMoved: () -> Void
    @State private var state: Phase = .ready
    @State private var failure: String?
    private enum Phase { case ready, running, failed }

    var body: some View {
        VStack(spacing: 0) {
            ModuleInstructionMoveArtwork(running: state == .running, failed: state == .failed)
                .frame(height: 164)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(Theme.heading(22)).foregroundStyle(Theme.ink)
                Text(detail).font(.system(size: 14)).foregroundStyle(Theme.quiet).lineSpacing(4)
                if state == .ready {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("What you wrote").font(Theme.small).foregroundStyle(Theme.quiet)
                        ScrollView {
                            Text(instructions).font(Theme.body).lineSpacing(4).foregroundStyle(Theme.ink)
                                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }.frame(maxHeight: 168).padding(.vertical, 12).padding(.horizontal, 14)
                            .background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.m))
                            .accessibilityLabel("Your module instructions")
                    }.padding(.top, 10)
                }
                if state == .running { ModuleReadingBar().padding(.top, 10) }
                if let failure {
                    Text(failure).font(Theme.small).foregroundStyle(Theme.quiet).textSelection(.enabled)
                }
            }.padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 26)
                .frame(maxWidth: .infinity, alignment: .leading)
            if state != .running {
                Divider()
                HStack(spacing: 10) {
                    if state == .ready {
                        Text("Name, exam date and picture stay in Module settings.")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.quiet)
                        Spacer(minLength: 0)
                        Button("Start") { move(asOne: false) }.buttonStyle(PrimaryButtonStyle(size: .lg))
                    } else {
                        Spacer(minLength: 0)
                        Button("Move as one note") { move(asOne: true) }.buttonStyle(SecondaryButtonStyle(size: .lg))
                        Button("Try again") { move(asOne: false) }.buttonStyle(PrimaryButtonStyle(size: .lg))
                    }
                }.padding(.horizontal, 28).padding(.vertical, 14)
            }
        }
        .frame(width: 520).background(Theme.surface)
        .interactiveDismissDisabled()
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }

    private var title: String {
        switch state {
        case .ready: "Your module instructions are moving"
        case .running: "Moving your instructions"
        case .failed: "That didn’t work"
        }
    }
    private var detail: String {
        switch state {
        case .ready: "They get a better place: What Lectern knows. Every wish becomes its own note, and Lectern follows them everywhere, also in Ask AI."
        case .running: "Lectern turns them into notes."
        case .failed: "Claude didn’t answer. Your instructions are still there, nothing is lost."
        }
    }
    private func move(asOne: Bool) {
        guard state != .running else { return }
        state = .running; failure = nil
        Task {
            do { try await model.moveInstructions(moduleID: moduleID, asOne: asOne); onMoved() }
            catch { state = .failed; failure = error.localizedDescription }
        }
    }
}

/// The host anchors steps 0/1 to the notes and step 2 above the sidebar composer.
/// Persist the completed tour globally, rather than on each module.
struct ModuleMoveHint: View {
    let step: Int
    var width: CGFloat? = 296
    var pointerBelow = false
    var onNext: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false
    private let titles = ["Your instructions are notes now", "It keeps learning", "Just tell it"]
    private let details = [
        "Click a highlighted phrase to see the full note, change it or remove it.",
        "Files you add and cards you correct can add notes. Each note says where it comes from.",
        "Heard something new, or want something changed? Write it here."
    ]
    private var index: Int { min(2, max(0, step)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(titles[index]).font(.system(size: 14, weight: .semibold))
            Text(details[index]).font(Theme.body).opacity(0.82).lineSpacing(3)
            HStack {
                Text("\(index + 1) of 3").font(Theme.small).opacity(0.65)
                Spacer()
                Button(["Next", "Show Ask AI", "Got it"][index], action: onNext)
                    .buttonStyle(SecondaryButtonStyle(foreground: Theme.ink, stroke: Theme.surface, fill: Theme.surface, size: .compact))
            }.padding(.top, 7)
        }
        .foregroundStyle(Theme.surface).padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
        .frame(width: width, alignment: .leading).frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        .background(Theme.ink, in: RoundedRectangle(cornerRadius: Radius.l))
        .overlay(alignment: index == 2 || pointerBelow ? .bottomLeading : .topLeading) {
            RoundedRectangle(cornerRadius: Radius.s).fill(Theme.ink).frame(width: 12, height: 12).rotationEffect(.degrees(45))
                .offset(x: index == 2 || pointerBelow ? 24 : 26, y: index == 2 || pointerBelow ? 5 : -5)
        }
        .shadow(color: Theme.shadow.opacity(0.2), radius: 15, y: 10)
        .opacity(landed || reduceMotion ? 1 : 0).offset(y: landed || reduceMotion ? 0 : -6)
        .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { landed = true } }
        .accessibilityElement(children: .contain).accessibilityLabel("How it works")
    }
}
