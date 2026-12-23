import AppKit
import SwiftUI
import Testing
@testable import LecternApp

@MainActor struct TopicPickerTests {
    @Test func panelHugsShortListsAndCapsLongOnes() throws {
        for (rows, height, expected) in [(1, 900, 216), (12, 1000, 634), (30, 1000, 836), (30, 700, 636)] {
            let panel = TopicPickerPanel(availableHeight: CGFloat(height), rowCount: rows) {
                Color.clear.frame(height: 98)
            } lectures: {
                ForEach(0..<rows, id: \.self) { _ in Color.clear.frame(height: 38) }
            } footer: {
                Color.clear.frame(height: 80)
            }
            let renderer = ImageRenderer(content: panel.frame(width: 600, height: CGFloat(height)))
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            // Measure the opaque panel, ignoring its drop shadow and the clear centering frame.
            let painted = (0..<height).filter { (bitmap.colorAt(x: 300, y: $0)?.alphaComponent ?? 0) > 0.9 }
            #expect(painted.count == expected)
        }
    }
}
