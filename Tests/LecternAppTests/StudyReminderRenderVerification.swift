import AppKit
import SwiftUI
import Testing
@testable import LecternApp

@MainActor
struct StudyReminderRenderVerification {
    @Test func windowTintRendersAcrossStudyContentAndLeavesTheCueSteady() throws {
        let suite = "lectern.offscreen-reminder.\(UUID())"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        store.set(2_000, forKey: StudyReminderPulse.intervalKey)

        let facing = StudyFacingSample.pose(yaw: 0, pitch: 0)
        let away = StudyFacingSample.pose(yaw: 40, pitch: 0)
        var policy = StudyFacingPolicy()
        for index in 0..<6 { _ = policy.receive(facing, at: Double(index) / 4) }
        var cue = StudyReminderCue.hidden
        for index in 0...12 { cue = policy.receive(away, at: 1.5 + Double(index) / 4) }
        try #require(cue == .prominent)

        let off = try frame(renderer(cue, store: store, elapsed: 1))
        store.set(true, forKey: StudyReminderPulse.enabledKey)
        let baseline = try frame(renderer(cue, store: store))
        let middle = try frame(renderer(cue, store: store, elapsed: 0.5))
        let peak = try frame(renderer(cue, store: store, elapsed: 1))
        let repeatStart = try frame(renderer(cue, store: store, elapsed: 2))
        #expect(differences(off, baseline).count == 0)
        #expect(differences(repeatStart, baseline).count == 0)
        let atQuarter = differences(baseline, middle)
        let atPeak = differences(baseline, peak)
        #expect(atPeak.bounds == CGRect(x: 0, y: 0, width: 520, height: 204))
        #expect(atPeak.count > 85_000)
        #expect(atPeak.peak <= 16)
        #expect(atQuarter.peak > 0 && atQuarter.peak < atPeak.peak)
        let cornerDelta = (0..<3).map { Int(peak[$0]) - Int(baseline[$0]) }
        #expect(cornerDelta[0] > cornerDelta[1] && cornerDelta[1] > cornerDelta[2])
        let cueInterior = CGRect(x: 185, y: 74, width: 150, height: 17)
        #expect(differences(baseline, peak, within: cueInterior).count == 0)
        print("Peak tint changed \(atPeak.count) pixels across \(atPeak.bounds), max RGB delta \(atPeak.peak)/255")

        let gentle = try frame(renderer(.gentle, store: store, elapsed: 1))
        let steadyGentle = try frame(renderer(.gentle, store: store))
        #expect(differences(gentle, steadyGentle).count == 0)
        var returnPolicy = policy
        let returned = returnPolicy.receive(facing, at: 4.75)
        let unknown = policy.receive(.unknown, at: 4.75)
        #expect(returned == .hidden && unknown == .hidden)
        let hidden = try frame(renderer(.hidden, store: store))
        let removedOnReturn = try frame(renderer(returned, store: store, elapsed: 1))
        let removedOnUnknown = try frame(renderer(unknown, store: store, elapsed: 1))
        #expect(differences(hidden, removedOnReturn).count == 0)
        #expect(differences(hidden, removedOnUnknown).count == 0)
        #expect(differences(hidden, peak).count > 85_000)
    }

    private func renderer(_ cue: StudyReminderCue, store: UserDefaults, elapsed: TimeInterval = 0) -> ImageRenderer<some View> {
        let result = ImageRenderer(content:
            VStack(spacing: 0) {
                Text("Study · Synthetic flashcard").frame(height: 40)
                StudyReminderCueView(cue: cue).frame(width: 520, height: 84)
                Text("Synthetic question").frame(height: 80)
            }
            .frame(width: 520, height: 204)
            .foregroundStyle(.white)
            .background(Color(red: 0.08, green: 0.08, blue: 0.08))
            .environment(\.colorScheme, .dark)
            .modifier(StudyReminderTint(cue: cue, fixedElapsed: elapsed))
            .defaultAppStorage(store)
        )
        result.scale = 1
        return result
    }

    private func frame<Content: View>(_ renderer: ImageRenderer<Content>) throws -> [UInt8] {
        let image = try #require(renderer.cgImage)
        try #require(image.width == 520 && image.height == 204)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { rawBuffer in
            let context = try #require(CGContext(data: rawBuffer.baseAddress, width: image.width, height: image.height,
                                                 bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    private func differences(_ first: [UInt8], _ second: [UInt8], within region: CGRect = CGRect(x: 0, y: 0, width: 520, height: 204)) -> (count: Int, bounds: CGRect, peak: Int) {
        var bounds = CGRect.null
        var count = 0
        var peak = 0
        for y in Int(region.minY)..<Int(region.maxY) {
            for x in Int(region.minX)..<Int(region.maxX) {
                let offset = (y * 520 + x) * 4
                let delta = (0..<3).map { abs(Int(first[offset + $0]) - Int(second[offset + $0])) }.max() ?? 0
                // Allow single-channel rasterization rounding between independent frames.
                guard delta > 2 else { continue }
                bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                peak = max(peak, delta)
                count += 1
            }
        }
        return (count, bounds, peak)
    }
}
