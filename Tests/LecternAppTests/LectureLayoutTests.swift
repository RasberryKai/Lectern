import AppKit
import LecternCore
import SwiftUI
import Testing
@testable import LecternApp

@MainActor
struct LectureLayoutTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func thumbnailRowsFollowTheDivider(scheme: ColorScheme) async throws {
        _ = NSApplication.shared
        for size in ThumbnailSize.allCases {
            var measured: CGSize?
            let list = CenteredThumbnailList(pageIndices: [0], focusedPageIndex: 0, thumbnailSize: size) { _ in
                Rectangle().aspectRatio(4 / 3, contentMode: .fit)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { measured = $0 }
            }.environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: list)
            host.sizingOptions = []
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 180, height: 480),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            var previous: CGFloat = 0
            for width: CGFloat in [180, 285, 420] {
                window.setContentSize(CGSize(width: width, height: 480))
                host.layoutSubtreeIfNeeded()
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(2)
                while (measured?.width ?? 0) <= previous && clock.now < deadline {
                    try await clock.sleep(for: .milliseconds(10))
                }
                let row = try #require(measured)
                #expect(row.width > previous)
                #expect(row.width <= width - 20)
                #expect(abs(row.height - row.width * 0.75) < 1)
                if size == .regular { #expect(row.width >= (width - 20) * 0.89) }
                previous = row.width
            }
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func occupiedLectureLabelMatchesTitleAlone(scheme: ColorScheme) throws {
        for name in ["Psych 1", "OB 1", "Psych Mythbusters", "03 Distributions", "  "] {
            let title = Format.lectureName(name, slotNumber: 8)
            let expected = name == "  " ? "08" : name
            let label = LectureRowTitle(name: title)
            let reference = Text(expected).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            let actual = try #require(ImageRenderer(content: label.environment(\.colorScheme, scheme)).cgImage)
            let plain = try #require(ImageRenderer(content: reference.environment(\.colorScheme, scheme)).cgImage)
            #expect(title == expected)
            #expect(actual.width == plain.width)
        }
    }
}
