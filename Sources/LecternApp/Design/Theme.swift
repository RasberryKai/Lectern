import AppKit
import LecternCore
import SwiftUI

enum Radius {
    static let s: CGFloat = 4
    static let m: CGFloat = 8
    static let l: CGFloat = 12
}

enum Theme {
    struct Display: ViewModifier {
        func body(content: Content) -> some View {
            content.font(Theme.heading(56)).tracking(-2.24)
        }
    }
    static let display = Display()
    static let onStageToReview = Color(hex: 0x0E1E30)
    static let onStagePreparing = Color(hex: 0x3A2A12)

    static let toggleKnob = Color.white
    static let shadow = Color.black
    static let previewScrim = Color.black.opacity(0.58)

    static let canvas = dynamic(light: 0xF4F4F1, dark: 0x141513)
    static let sidebar = dynamic(light: 0xFAFAF8, dark: 0x181917)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x1E1F1D)
    static let inset = dynamic(light: 0xF7F7F4, dark: 0x1A1B19)
    static let border = dynamic(light: 0xE0E0DA, dark: 0x2E2F2C)
    static let borderStrong = dynamic(light: 0xCFCFC8, dark: 0x41423E)
    static let ink = dynamic(light: 0x111110, dark: 0xECECE8)
    static let quiet = dynamic(light: 0x5C5C56, dark: 0xA3A39C)
    static let faint = dynamic(light: 0x73736C, dark: 0x989891)

    static let accent = dynamic(light: 0x3E5C41, dark: 0x4F7553)
    static let launchGlint = dynamic(light: 0xB7D0B3, dark: 0xA9CBA6)
    static let accentText = dynamic(light: 0x3E5C41, dark: 0x8DB591)
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0xF4F4F1)

    static let ai = dynamic(light: 0x2F5D8C, dark: 0x8DB4DD)
    static let aiStrong = dynamic(light: 0x244A70, dark: 0xA9CBEE)
    static let aiWash = dynamic(light: 0xE3ECF5, dark: 0x22303E)

    static let good = dynamic(light: 0x3F7A4A, dark: 0x8EC497)
    static let goodWash = dynamic(light: 0xE7EFE6, dark: 0x1F2A20)
    static let amber = dynamic(light: 0x7A4810, dark: 0xE2B47C)
    static let amberWash = dynamic(light: 0xF6EBDD, dark: 0x3A2E1E)
    static let bad = dynamic(light: 0xB3412E, dark: 0xE88E7D)
    static let badWash = dynamic(light: 0xF8E6E2, dark: 0x3C2520)

    static let solveGreen = accent
    static let solveGreenInk = dynamic(light: 0x2D4430, dark: 0xA9CBAD)
    static let solveRedInk = dynamic(light: 0x7E2A1B, dark: 0xF0AE9E)
    static let onSolveGreen = onAccent

    static let diffRemovedText = dynamic(light: 0xA9661A, dark: 0xF0B072)
    static let diffRemovedWash = dynamic(light: 0xFBE6D5, dark: 0x45301C)
    static let diffAddedText = aiStrong
    static let diffAddedWash = dynamic(light: 0xDCE8F5, dark: 0x1F3448)

    static func stage(_ status: LectureProgressStatus) -> Color {
        switch status {
        case .done: dynamic(light: 0x3E5C41, dark: 0x5F8A63)
        case .toExport: dynamic(light: 0x9DBB9A, dark: 0x7E9E7B)
        case .toReview: dynamic(light: 0x6F94BC, dark: 0x6F94BC)
        case .preparing: dynamic(light: 0xD9B98A, dark: 0xB8996C)
        case .notImported: .clear
        }
    }

    private static let grid = dynamic(light: 0xE9E9E4, dark: 0x1D1E1C)

    static var canvasGrid: some View { canvasGrid(horizontalOffset: 0) }

    static func canvasGrid(horizontalOffset: CGFloat) -> some View {
        Canvas { context, size in
            var lines = Path()
            let firstColumn = horizontalOffset == 0 ? 40 : horizontalOffset.truncatingRemainder(dividingBy: 40)
            for x in stride(from: firstColumn + 0.5, to: size.width, by: 40) {
                lines.move(to: CGPoint(x: x, y: 0))
                lines.addLine(to: CGPoint(x: x, y: size.height))
            }
            for y in stride(from: 0.5, to: size.height, by: 40) {
                lines.move(to: CGPoint(x: 0, y: y))
                lines.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(lines, with: .color(grid), lineWidth: 1)
        }
        .background(canvas)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func heading(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight)
    }

    // MARK: Type

    /// The wordmark is the only serif element.
    static func serif(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        if NSFont(name: "Newsreader", size: size) != nil {
            return .custom("Newsreader", size: size).weight(weight)
        }
        return .system(size: size, weight: weight, design: .serif)
    }
    static let question = Font.system(size: 13.5)
    static let questionDetail = Font.system(size: 12.5)
    static let topicRow = Font.system(size: 14)
    static let topicGroup = topicRow.weight(.semibold)
    static let topicSection = Font.system(size: 15, weight: .semibold)
    static let topicBody = Font.system(size: 14.5)
    static let body = Font.system(size: 13)
    static let small = Font.system(size: 12)
    static let importDetail = Font.system(size: 11.5)
    static let caption = Font.system(size: 11)
    static let eyebrow = Font.system(size: 10.5, weight: .semibold)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        })
    }
}

extension NSColor {
    nonisolated convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

// MARK: - Logo

/// The Lectern mark: an L whose foot rises into a reading desk and an approval tick.
nonisolated struct LogoMark: Shape {
    func path(in rect: CGRect) -> Path {
        let points: [CGPoint] = [.init(x: 50, y: 32), .init(x: 94, y: 32), .init(x: 94, y: 146.4),
                                 .init(x: 184.5, y: 94.2), .init(x: 206.5, y: 132.3), .init(x: 50, y: 222.6)]
        let scale = min(rect.width, rect.height) / 256
        let dx = rect.minX + (rect.width - 256 * scale) / 2, dy = rect.minY + (rect.height - 256 * scale) / 2
        var path = Path()
        path.addLines(points.map { CGPoint(x: dx + $0.x * scale, y: dy + $0.y * scale) })
        path.closeSubpath()
        return path
    }
}

struct Wordmark: View {
    var size: CGFloat = 22
    var body: some View {
        HStack(spacing: 8) {
            LogoMark().fill(Theme.accent).frame(width: size * 1.05, height: size * 1.05)
            Text("Lectern").font(Theme.serif(size)).foregroundStyle(Theme.ink)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Lectern")
    }
}

// MARK: - Buttons

enum ButtonSize {
    case sm, compact, md, lg

    var height: CGFloat {
        switch self { case .sm: 26; case .compact: 28; case .md: 30; case .lg: 38 }
    }
    var fontSize: CGFloat {
        switch self { case .sm: 12; case .compact, .md: 13; case .lg: 13.5 }
    }
    var padding: CGFloat {
        switch self { case .sm: 10; case .compact: 9; case .md: 12; case .lg: 16 }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = Theme.accent
    var size: ButtonSize = .md
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size.fontSize, weight: .semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, size == .md ? 14 : size.padding).frame(height: size.height)
            .background(tint.opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4), in: RoundedRectangle(cornerRadius: Radius.m))
            .contentShape(RoundedRectangle(cornerRadius: Radius.m))
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var foreground: Color = Theme.ink
    var stroke: Color = Theme.borderStrong
    var fill: Color = Theme.surface
    var size: ButtonSize = .md
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size.fontSize, weight: .medium))
            .foregroundStyle(foreground.opacity(isEnabled ? 1 : 0.45))
            .padding(.horizontal, size.padding).frame(height: size.height)
            .background(configuration.isPressed ? Theme.inset : fill, in: RoundedRectangle(cornerRadius: Radius.m))
            .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(stroke, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: Radius.m))
    }
}

struct LinkButtonStyle: ButtonStyle {
    var color: Color = Theme.accentText
    var size: ButtonSize = .md
    var confirmed = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size.fontSize, weight: confirmed ? .semibold : .medium))
            .underline(!confirmed)
            .frame(height: size.height)
            .foregroundStyle((confirmed ? Theme.good : color).opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4))
            .contentShape(Rectangle())
    }
}

struct QuietButtonStyle: ButtonStyle {
    var color: Color = Theme.quiet
    var size: ButtonSize = .md
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size.fontSize, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 2)
            .frame(height: size.height)
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

/// Two- or three-way segmented control styled like the mockups (green fill for the active segment).
struct SegmentedControl<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    @Binding var selection: Value
    enum Size { case md, sm }
    var size: Size = .md
    var fillsWidth = false
    var disabledOptions: Set<Value> = []
    var label: String?
    @FocusState private var focusedIndex: Int?
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                let active = option.value == selection
                let disabled = disabledOptions.contains(option.value)
                Button { selection = option.value } label: {
                    Text(option.label)
                        .font(.system(size: size == .sm ? 12 : 13, weight: active ? .semibold : .regular))
                        .foregroundStyle(disabled ? Theme.faint : (active ? Theme.onAccent : Theme.ink))
                        .padding(.horizontal, fillsWidth ? 0 : (size == .sm ? 10 : 13))
                        .padding(.vertical, size == .sm ? 5 : 6)
                        .frame(maxWidth: fillsWidth ? .infinity : nil)
                        .background(active ? Theme.accent : Color.clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(disabled)
                .focused($focusedIndex, equals: index)
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                    guard label != nil, enabled else { return .ignored }
                    let next = index + (press.key == .leftArrow ? -1 : 1)
                    guard options.indices.contains(next), !disabledOptions.contains(options[next].value) else { return .ignored }
                    selection = options[next].value
                    focusedIndex = next
                    return .handled
                }
                .accessibilityAddTraits(active ? .isSelected : [])
                if index < options.count - 1 { Rectangle().fill(Theme.border).frame(width: 1) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label ?? "")
        .fixedSize(horizontal: !fillsWidth, vertical: true)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.m))
        .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(Theme.borderStrong, lineWidth: 1))
    }
}

// MARK: - Containers and badges

struct PanelModifier: ViewModifier {
    var padding: CGFloat = 20
    var fill: Color = Theme.surface
    var stroke: Color = Theme.border
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(fill, in: RoundedRectangle(cornerRadius: Radius.l))
            .overlay(RoundedRectangle(cornerRadius: Radius.l).strokeBorder(stroke, lineWidth: 1))
    }
}

extension View {
    func panel(padding: CGFloat = 20, fill: Color = Theme.surface, stroke: Color = Theme.border) -> some View {
        modifier(PanelModifier(padding: padding, fill: fill, stroke: stroke))
    }
    func eyebrow(color: Color = Theme.quiet) -> some View {
        font(Theme.eyebrow).kerning(0.8).foregroundStyle(color).textCase(.uppercase)
    }
}

enum Tone {
    case neutral, good, ai, amber, bad, outline, onAccent
    var text: Color {
        switch self {
        case .neutral, .outline: Theme.quiet
        case .good: Theme.good
        case .ai: Theme.aiStrong
        case .amber: Theme.amber
        case .bad: Theme.bad
        case .onAccent: Theme.onAccent
        }
    }
    var wash: Color {
        switch self {
        case .neutral: Theme.inset
        case .good: Theme.goodWash
        case .ai: Theme.aiWash
        case .amber: Theme.amberWash
        case .bad: Theme.badWash
        case .outline: .clear
        case .onAccent: Theme.onAccent.opacity(0.18)
        }
    }
}

struct Tag: View {
    enum Shape { case pill, square }
    let text: String
    let tone: Tone
    let shape: Shape

    init(_ text: String, tone: Tone, shape: Shape) {
        self.text = text
        self.tone = tone
        self.shape = shape
    }

    var body: some View {
        let mask = shape == .pill ? AnyShape(Capsule()) : AnyShape(RoundedRectangle(cornerRadius: Radius.s))
        Text(text)
            .font(Theme.caption.weight(.semibold))
            .foregroundStyle(tone.text)
            .padding(.horizontal, shape == .pill ? 8 : 6)
            .frame(height: 18)
            .background(tone.wash, in: mask)
            .overlay {
                if tone == .outline {
                    mask.stroke(Theme.borderStrong, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
            }
            .lineLimit(1)
    }
}

enum FieldSize { case md, lg }

private struct LecternField: ViewModifier {
    let size: FieldSize
    let height: CGFloat?
    let focus: FocusState<Bool>.Binding?
    let accentFocus: Bool
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.m)
        let binding = focus ?? $focused
        content
            .focused(binding)
            .font(size == .md ? Theme.body : .system(size: 14))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, size == .md ? 10 : 12)
            .frame(minHeight: height ?? (size == .md ? 30 : 44), maxHeight: height)
            .background(Theme.surface, in: shape)
            .overlay {
                shape.strokeBorder(binding.wrappedValue ? (accentFocus ? Theme.accent : Theme.ai) : Theme.borderStrong).allowsHitTesting(false)
                if binding.wrappedValue && !accentFocus {
                    shape.inset(by: -3).strokeBorder(Theme.ai.opacity(0.28), lineWidth: 3).allowsHitTesting(false)
                }
            }
    }
}

extension View {
    func lecternField(size: FieldSize = .md, height: CGFloat? = nil, focus: FocusState<Bool>.Binding? = nil,
                      accentFocus: Bool = false) -> some View {
        modifier(LecternField(size: size, height: height, focus: focus, accentFocus: accentFocus))
    }
}

extension CardVerdict {
    var status: StatusDot.Status {
        switch self {
        case .good: .good
        case .bad: .bad
        case .unreviewed, .needsAdjustment: .waiting
        }
    }
}

struct StatusDot: View {
    enum Status { case good, bad, waiting }
    let status: Status
    init(_ status: Status) { self.status = status }

    var body: some View {
        Group {
            switch status {
            case .good: Circle().fill(Theme.good)
            case .bad: Circle().fill(Theme.bad)
            case .waiting: Circle().strokeBorder(Theme.faint, lineWidth: 1.5)
            }
        }
        .frame(width: 7, height: 7)
    }
}

struct ProgressBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    enum Tone { case accent, ai, paused }
    let value: Double
    let total: Double
    var tone: Tone = .accent
    var importing = false

    private var color: Color {
        switch tone {
        case .accent: Theme.accentText
        case .ai: Theme.ai
        case .paused: Theme.faint
        }
    }

    var body: some View {
        let fraction = total > 0 ? min(max(value / total, 0), 1) : 0
        Capsule().fill(Theme.border)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(color)
                        .frame(width: proxy.size.width * fraction)
                        .animation(reduceMotion ? nil : importing ? .linear(duration: 0.2) : .easeOut(duration: 0.15), value: fraction)
                }
            }
            .frame(height: 4)
            .accessibilityRepresentation { ProgressView(value: fraction) }
    }
}

struct LectureStatusOptions: View {
    let current: LectureProgressStatus?
    let onSelect: (LectureProgressStatus?) -> Void

    var body: some View {
        option("Automatic", status: nil)
        Divider()
        ForEach([LectureProgressStatus.done, .toReview, .preparing], id: \.self) { status in
            option(Format.statusLabel(status), status: status)
        }
    }

    private func option(_ title: String, status: LectureProgressStatus?) -> some View {
        Button {
            onSelect(status)
        } label: {
            if current == status { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }
}

struct Banner<Actions: View>: View {
    let tone: Tone
    let title: String?
    let message: String
    let onDismiss: (() -> Void)?
    let edge: Bool
    let actions: Actions

    init(_ tone: Tone, title: String? = nil, message: String = "",
         onDismiss: (() -> Void)? = nil, edge: Bool = false,
         @ViewBuilder actions: () -> Actions) {
        self.tone = tone
        self.title = title
        self.message = message
        self.onDismiss = onDismiss
        self.edge = edge
        self.actions = actions()
    }

    private var icon: String {
        switch tone {
        case .good: "checkmark.circle.fill"
        case .bad: "exclamationmark.triangle.fill"
        case .amber: edge ? "archivebox" : "exclamationmark.triangle.fill"
        default: "info.circle"
        }
    }

    var body: some View {
        let padding: CGFloat = title == nil ? 10 : 12
        HStack(alignment: edge ? .center : .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tone.text).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if let title { Text(title).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.ink) }
                if !message.isEmpty {
                    Text(message).font(Theme.small).foregroundStyle(title == nil ? Theme.ink : Theme.quiet)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                if title != nil { actions }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if title == nil { actions }
            if let onDismiss {
                Button(action: onDismiss) { Image(systemName: "xmark").frame(width: 22, height: 22) }
                    .buttonStyle(.plain).foregroundStyle(Theme.quiet).accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, edge ? 12 : padding).padding(.vertical, edge ? 7 : padding)
        .background(tone.wash, in: RoundedRectangle(cornerRadius: edge ? 0 : Radius.m))
    }
}

extension Banner where Actions == EmptyView {
    init(_ tone: Tone, title: String? = nil, message: String, edge: Bool = false) {
        self.init(tone, title: title, message: message, edge: edge) { EmptyView() }
    }
}

struct ErrorBanner: View {
    let message: String
    var copyTrace: (() -> Void)? = nil
    var dismiss: (() -> Void)?
    var body: some View {
        Banner(.bad, message: message) {
            if let copyTrace {
                Button("Copy trace", action: copyTrace)
                    .buttonStyle(LinkButtonStyle(color: Theme.quiet))
                    .fixedSize()
            }
            if let dismiss {
                Button("Dismiss", action: dismiss).buttonStyle(LinkButtonStyle(color: Theme.quiet))
            }
        }
    }
}

struct ReadOnlyBanner: View {
    var body: some View {
        Banner(.amber, message: "This module is archived and read-only. Export still works; unarchive it in Module settings to make changes.", edge: true)
    }
}

struct VariationRowButtonStyle: ButtonStyle {
    var hovering: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed || hovering ? Theme.inset : .clear)
    }
}

struct DrawerIconButtonStyle: ButtonStyle {
    let tint: Color
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovering ? tint : Theme.quiet)
            .background(hovering ? Theme.surface : .clear, in: RoundedRectangle(cornerRadius: Radius.s))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .onHover { hovering = $0 }
    }
}
