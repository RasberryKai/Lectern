import LecternCore
import SwiftUI

/// Keep native text metrics for prose. Only explicitly delimited math needs WebKit.
struct PracticeText: View {
    let text: String
    let ink: Color
    let emphasized: Bool
    let alignment: TextAlignment
    let inlineEmphasis: Bool
    let preview: String?
    @Environment(\.self) private var environment
    @State private var height: CGFloat = 0

    init(_ text: String, ink: Color = Theme.ink, emphasized: Bool = false,
         alignment: TextAlignment = .leading, inlineEmphasis: Bool = false, enabled: Bool = true,
         feedback: Bool = false) {
        self.text = text
        self.ink = ink
        self.emphasized = emphasized
        self.alignment = alignment
        self.inlineEmphasis = inlineEmphasis
        preview = enabled ? MathPreviewAnalysis(text: PracticeEquation.presentation(text, feedback: feedback)).mathText : nil
    }

    var body: some View {
        if let preview {
            let size = (environment.font ?? Theme.selectionLabel).resolve(in: environment.fontResolutionContext).pointSize
            MathPreviewWebView(previewText: preview,
                               emphasisRuns: inlineEmphasis ? SolveLabelEmphasis.runs(preview) : [],
                               appearance: .init(size: size, emphasized: emphasized, ink: ink.resolve(in: environment),
                                                 lineHeight: size + 5, alignment: alignment),
                               contentHeight: $height)
                .frame(height: max(height, ceil(size * 1.3)))
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
        } else {
            if inlineEmphasis { SolveLabelEmphasis.nativeText(text) }
            else { Text(verbatim: text) }
        }
    }
}
