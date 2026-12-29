import SwiftUI

/// Keyframes in lectern-module.css. The clock only draws an active glyph.
/// Provider events alone select the step and replace its details.
struct ModuleActivityFrame {
    let elapsed: TimeInterval
    let reduceMotion: Bool

    private func phase(_ period: Double) -> Double {
        max(0, elapsed).truncatingRemainder(dividingBy: period) / period
    }

    func slot(_ index: Int) -> Double {
        let time = elapsed - Double(index) * 0.12
        guard !reduceMotion, time >= 0 else { return 1 }
        let t = time.truncatingRemainder(dividingBy: 2.4) / 2.4
        if t < 0.10 { return 0.25 + 0.75 * UnitCurve.easeOut.value(at: t / 0.10) }
        if t < 0.55 { return 1 }
        if t < 0.70 { return 1 - 0.75 * UnitCurve.easeOut.value(at: (t - 0.55) / 0.15) }
        return 0.25
    }

    var lens: CGPoint {
        if reduceMotion { return CGPoint(x: 12, y: 12) }
        let t = phase(2.8)
        func travel(_ from: Double, _ to: Double) -> Double {
            UnitCurve.easeInOut.value(at: min(1, max(0, (t - from) / (to - from))))
        }
        let down = travel(0.38, 0.54)
        let back = travel(0.92, 1)
        return CGPoint(x: 5 + 7 * (travel(0.08, 0.38) - down + travel(0.54, 0.84) - back),
                       y: 4 + 8 * (down - back))
    }

    var slideOpacity: Double {
        if reduceMotion { return 1 }
        let t = phase(5.8)
        return min(1, max(0, (0.465 - t) / 0.035, (t - 0.965) / 0.035))
    }

    func scan(combined: Bool) -> Double {
        if reduceMotion { return 0 }
        let t = combined ? phase(5.8) / 0.448 : phase(2.6)
        return UnitCurve.easeInOut.value(at: max(0, 1 - abs(t * 2 - 1)))
    }

    func fan(combined: Bool) -> (spread: Double, lift: Double) {
        if reduceMotion { return (0, 0) }
        let t: Double
        if combined {
            let turn = phase(5.8)
            if turn < 0.448 { return (0, 0) }
            t = (turn - (turn < 0.724 ? 0.448 : 0.724)) / 0.276
        } else { t = phase(1.6) }
        let rise = combined ? 0.124 / 0.276 : 0.45
        let fall = combined ? 0.166 / 0.276 : 0.60
        let spread = min(1, max(0, min(t / rise, (1 - t) / (1 - fall))))
        return (UnitCurve.easeInOut.value(at: spread), UnitCurve.easeInOut.value(at: max(0, 1 - abs(2 * t - 1))))
    }
}

struct ModuleActivityGlyph: View {
    let kind: ChatWorkHint.Glyph
    let frame: ModuleActivityFrame

    var body: some View {
        Canvas { context, _ in
            let ink = GraphicsContext.Shading.color(Theme.ai)
            let surface = GraphicsContext.Shading.color(Theme.surface)
            switch kind {
            case .moduleOverview:
                for i in 0..<9 {
                    let rect = CGRect(x: 1 + i % 3 * 6, y: 1 + i / 3 * 6, width: 4, height: 4)
                    context.opacity = frame.slot(i)
                    context.fill(Path(roundedRect: rect, cornerSize: CGSize(width: 1, height: 1)), with: ink)
                }
            case .sourceSearch:
                let stroke = StrokeStyle(lineWidth: 1.4, lineCap: .round)
                var lines = Path()
                for (index, end) in [17.0, 12, 16, 10].enumerated() {
                    let y = Double(index * 4 + 2)
                    lines.move(to: CGPoint(x: 1, y: y))
                    lines.addLine(to: CGPoint(x: end, y: y))
                }
                let centre = frame.lens
                func circle(_ radius: CGFloat) -> Path {
                    Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius))
                }
                context.stroke(lines, with: .color(Theme.ai.opacity(0.35)), style: stroke)
                context.fill(circle(4.2), with: surface)
                var inside = context
                inside.clip(to: circle(3.6))
                inside.stroke(lines, with: ink, style: stroke)
                context.stroke(circle(3.8), with: ink, style: stroke)
                var handle = Path()
                handle.move(to: CGPoint(x: centre.x + 2.9, y: centre.y + 2.9))
                handle.addLine(to: CGPoint(x: centre.x + 4.9, y: centre.y + 4.9))
                context.stroke(handle, with: ink, style: stroke)
            case .slides, .deck, .both:
                let combined = kind == .both
                let opacity = combined ? frame.slideOpacity : kind == .slides ? 1.0 : 0.0
                if opacity > 0 {
                    var slide = context
                    slide.opacity = opacity
                    slide.drawLayer { layer in
                        let outline = Path(roundedRect: CGRect(x: 0.75, y: 2.75, width: 16.5, height: 12.5), cornerSize: CGSize(width: 2.25, height: 2.25))
                        layer.fill(outline, with: surface)
                        layer.stroke(outline, with: ink, lineWidth: 1.5)
                        layer.clip(to: Path(CGRect(x: 1.5, y: 3.5, width: 15, height: 11)))
                        for (index, width) in [6.3, 9, 4.95].enumerated() {
                            let line = CGRect(x: 4.5, y: 6.5 + Double(index) * 3.5, width: width, height: 1.5)
                            layer.fill(Path(roundedRect: line, cornerSize: CGSize(width: 0.75, height: 0.75)),
                                       with: .color(Theme.ai.opacity(index == 0 ? 0.7 : 0.4)))
                        }
                        let bar = CGRect(x: 1.5, y: 3.5 + 9 * frame.scan(combined: combined), width: 15, height: 3)
                        layer.fill(Path(bar), with: .color(Theme.ai.opacity(0.85)))
                    }
                }
                if opacity < 1 {
                    var deck = context
                    deck.opacity = 1 - opacity
                    let fan = frame.fan(combined: combined)
                    deck.drawLayer { layer in
                        func card(angle: Double, x: Double, y: Double, opacity: Double) {
                            var card = layer
                            card.translateBy(x: 9, y: 9)
                            card.rotate(by: .degrees(angle))
                            card.translateBy(x: x, y: y)
                            card.opacity = opacity
                            card.drawLayer { face in
                                let shape = Path(roundedRect: CGRect(x: -5.25, y: -7.25, width: 10.5, height: 14.5),
                                                 cornerSize: CGSize(width: 1.75, height: 1.75))
                                face.fill(shape, with: surface)
                                face.stroke(shape, with: ink, lineWidth: 1.5)
                            }
                        }
                        card(angle: -22 * fan.spread, x: -3 * fan.spread, y: fan.spread, opacity: 0.35)
                        card(angle: 16 * fan.spread, x: 3 * fan.spread, y: fan.spread, opacity: 0.6)
                        card(angle: 0, x: 0, y: -2 * fan.lift, opacity: 1)
                    }
                }
            default: break
            }
        }
        .frame(width: 18, height: 18)
    }
}
