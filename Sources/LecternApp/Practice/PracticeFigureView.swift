import LecternCore
import SwiftUI

/// Session-local, at most four 1400px images. Restore a shared crop immediately
/// when changing parts. Never display a result for a previous question.
@MainActor final class PracticeFigureCache {
    private var recent = [(PracticeFigure, CGImage)]()
    func image(_ figure: PracticeFigure) -> CGImage? { recent.first { $0.0 == figure }?.1 }
    func insert(_ image: CGImage, for figure: PracticeFigure) {
        recent.removeAll { $0.0 == figure }
        recent.insert((figure, image), at: 0)
        if recent.count > 4 { recent.removeLast() }
    }
}

struct PracticeFigureView: View {
    @Environment(AppModel.self) private var app
    let figure: PracticeFigure
    let file: PracticeFile
    let module: UUID
    let cache: PracticeFigureCache
    let open: () -> Void
    @State private var loaded: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image = loaded ?? cache.image(figure) {
                Image(decorative: image, scale: 1)
                    .resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 300)
                    .contentShape(Rectangle()).onTapGesture(perform: open)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Open original figure on page \(figure.page)")
                    .accessibilityAddTraits(.isButton).accessibilityAction { open() }
                    .help("View source page \(figure.page)")
            } else if failed {
                Button("View figure on page \(figure.page)", action: open).buttonStyle(LinkButtonStyle())
            } else {
                ProgressView().controlSize(.small).accessibilityLabel("Loading original figure")
            }
        }.task(id: figure) {
            guard cache.image(figure) == nil else { return }
            do {
                let image = try await figure.render(store: app.store, module: module, file: file)
                try Task.checkCancellation()
                cache.insert(image, for: figure)
                loaded = image
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
