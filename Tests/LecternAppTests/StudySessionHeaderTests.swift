import AppKit
import SwiftUI
import Testing
@testable import LecternApp

@MainActor
struct StudySessionHeaderTests {
    @Test(arguments: [540, 1000])
    func progressKeepsItsFrameAtCompletion(width: Int) throws {
        let withoutAgain = try render(width: width, isStudying: true, againCount: 0)
        let withAgain = try render(width: width, isStudying: true, againCount: 1)
        // A stopped session can still have retries in its queue.
        let completed = try render(width: width, isStudying: false, againCount: 1)

        for active in [withoutAgain, withAgain] {
            #expect(active.progressBounds == completed.progressBounds)
        }
        #expect(completed.progressBounds.count > 40)
        #expect(withAgain.hasAgainBadge)
        #expect(!withoutAgain.hasAgainBadge)
        #expect(!completed.hasAgainBadge)
    }

    @Test
    func fillUsesTheFractionOfCardsCompleted() throws {
        let half = try render(width: 1000, isStudying: true, againCount: 1, completedCount: 14)
        let full = try render(width: 1000, isStudying: false, againCount: 0)
        #expect(half.progressBounds.lowerBound == full.progressBounds.lowerBound)
        #expect(abs(half.progressBounds.count * 2 - full.progressBounds.count) <= 1)
    }

    private func render(width: Int, isStudying: Bool, againCount: Int, completedCount: Int = 28) throws -> HeaderRendering {
        let header = StudySessionHeader(
            scopeLabel: "A long lecture title for the narrow study header",
            backLabel: "Review",
            totalCount: 28,
            completedCount: completedCount,
            againCount: againCount,
            isStudying: isStudying,
            isEditing: false,
            isPaneOpen: false,
            cannotEndSession: false,
            goBack: {},
            togglePane: {},
            endSession: {}
        )
        let renderer = ImageRenderer(content: header
            .progressViewStyle(ProgressBoundsStyle())
            .frame(width: CGFloat(width))
            .environment(\.colorScheme, .light))
        let image = try #require(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)

        var progressColumns: [Int] = []
        var hasAgainBadge = false
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.greenComponent > 0.9, color.redComponent < 0.1, color.blueComponent < 0.1 {
                    progressColumns.append(x)
                }
                if color.redComponent - color.greenComponent > 0.12,
                   color.greenComponent - color.blueComponent > 0.12 {
                    hasAgainBadge = true
                }
            }
        }
        let first = try #require(progressColumns.min())
        let last = try #require(progressColumns.max())
        return HeaderRendering(progressBounds: first...last, hasAgainBadge: hasAgainBadge)
    }

    private struct HeaderRendering {
        let progressBounds: ClosedRange<Int>
        let hasAgainBadge: Bool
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
