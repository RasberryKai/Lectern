import AppKit
import SwiftUI
import Testing
@testable import LecternApp

@MainActor
struct StudySessionHeaderTests {
    @Test(arguments: [540, 1000])
    func progressKeepsItsFrameAtCompletion(width: Int) throws {
        let active = try renderProgress(width: width, isStudying: true)
        let completed = try renderProgress(width: width, isStudying: false)

        #expect(active == completed)
        #expect(completed.count > 40)
    }

    @Test
    func fillUsesTheFractionOfCardsCompleted() throws {
        let half = try renderProgress(width: 1000, isStudying: true, completedCount: 14)
        let full = try renderProgress(width: 1000, isStudying: false)
        #expect(half.lowerBound == full.lowerBound)
        #expect(abs(half.count * 2 - full.count) <= 1)
    }

    private func renderProgress(width: Int, isStudying: Bool, completedCount: Int = 28) throws -> ClosedRange<Int> {
        let header = StudySessionHeader(
            scopeLabel: "A long lecture title for the narrow study header",
            backLabel: "Review",
            totalCount: 28,
            completedCount: completedCount,
            isStudying: isStudying,
            isEditing: false,
            isPaneOpen: false,
            goBack: {},
            togglePane: {}
        )
        let renderer = ImageRenderer(content: header
            .progressViewStyle(ProgressBoundsStyle())
            .frame(width: CGFloat(width))
            .environment(\.colorScheme, .light))
        let image = try #require(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)

        var progressColumns: [Int] = []
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.greenComponent > 0.9, color.redComponent < 0.1, color.blueComponent < 0.1 {
                    progressColumns.append(x)
                }
            }
        }
        let first = try #require(progressColumns.min())
        let last = try #require(progressColumns.max())
        return first...last
    }

    // ImageRenderer cannot render AppKit's native progress track. Draw the proposed fill in green.
    private struct ProgressBoundsStyle: ProgressViewStyle {
        func makeBody(configuration: Configuration) -> some View {
            GeometryReader { proxy in
                Color(red: 0, green: 1, blue: 0)
                    .frame(width: proxy.size.width * (configuration.fractionCompleted ?? 0))
            }
            .frame(height: 4)
        }
    }
}
