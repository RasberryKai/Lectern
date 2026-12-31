import AppKit
import SwiftUI

// The pieces every Ask AI sidebar is built from, so the lecture, Study and topic map chats look and behave alike.

struct AskSidebarTitle: View {
    var body: some View {
        Label("Ask AI", systemImage: "sparkles")
            .font(Theme.small.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

struct ChatEmptyState: View {
    let eyebrow: String
    let title: String
    let line: String
    var titleSize: CGFloat = 27

    var body: some View {
        VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: Radius.l).fill(Theme.ink)
                .overlay(LogoMark().fill(Theme.surface).frame(width: 19, height: 19))
                .frame(width: 47, height: 47)
                .accessibilityHidden(true)
            Text(eyebrow)
                .font(Theme.eyebrow).tracking(0.65).textCase(.uppercase)
                .foregroundStyle(Theme.quiet).padding(.top, 19)
            Text(title)
                .font(Theme.heading(titleSize)).tracking(-0.9).foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader).padding(.top, 7)
            Text(line)
                .font(.system(size: 13.5)).foregroundStyle(Theme.quiet)
                .lineSpacing(2).frame(maxWidth: 250).padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .containerRelativeFrame(.vertical) { length, _ in max(0, length - 36) }
        .accessibilityElement(children: .combine)
    }
}

enum ChatFailure {
    /// Sign-in and setup problems are solved in Settings.
    static func needsSettings(_ message: String) -> Bool {
        ["login", "auth", "sign in", "subscription profile", "configure", "api key"].contains { message.localizedCaseInsensitiveContains($0) }
    }
}

struct ChatQuestionBubble: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 13.5)).lineSpacing(4).textSelection(.enabled)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(Theme.inset, in: RoundedRectangle(cornerRadius: Radius.l))
    }
}

struct ChatMessageAction: View {
    let title: String
    let symbol: String
    let perform: () -> Void

    var body: some View {
        Button(action: perform) { Label(title, systemImage: symbol).font(.system(size: 10.5)) }
            .buttonStyle(.plain).foregroundStyle(Theme.faint)
    }

    static func copy(_ text: String) -> Self {
        Self(title: "Copy", symbol: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}

struct ChatComposerSurface<Content: View>: View {
    let focused: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.l)
        VStack(alignment: .leading, spacing: 0) { content() }
            .background { shape.fill(Theme.surface) }
            .overlay {
                if focused {
                    shape.strokeBorder(Theme.aiWash, lineWidth: 3).padding(-2)
                }
                shape.strokeBorder(focused ? Theme.ai : Theme.borderStrong)
            }
    }
}

struct ChatComposerRow<Input: View, Action: View>: View {
    @ViewBuilder let input: () -> Input
    @ViewBuilder let action: () -> Action

    var body: some View {
        HStack(alignment: .bottom, spacing: 7) {
            input()
            action()
        }
        .padding(.leading, 13).padding(.trailing, 9).padding(.vertical, 9)
    }
}

struct ChatComposerInput: View {
    @Binding var text: String
    let placeholder: String
    var inputLabel = "Ask AI message"
    var isQuestionAnswer = false
    var sourceRange: NSRange?
    let editable: Bool
    let focus: FocusState<EditorField?>.Binding
    let onSend: () -> Void
    let onMenuKey: (UInt16) -> Bool
    var onFlashcardKey: (NSEvent) -> Bool = { _ in false }
    var onImages: (([ChatImageInput]) -> Void)?
    var onPastedTextAttachment: ((String) -> Void)?
    @State private var height = ChatComposerTextView.minimumHeight
    @State private var hasContentAbove = false

    var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: ChatComposerTextView.fontSize)).foregroundStyle(Theme.faint)
                    .lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
            }
            ChatComposerTextView(
                text: $text, height: $height, hasContentAbove: $hasContentAbove,
                placeholder: placeholder, inputLabel: inputLabel, isQuestionAnswer: isQuestionAnswer, sourceRange: sourceRange,
                focused: focus.wrappedValue == .ask, editable: editable,
                onFocus: { hasFocus in
                    if hasFocus { focus.wrappedValue = .ask }
                    else if focus.wrappedValue == .ask { focus.wrappedValue = nil }
                }, onSend: onSend, onMenuKey: onMenuKey, onFlashcardKey: onFlashcardKey,
                onImages: onImages, onPastedTextAttachment: onPastedTextAttachment)
                .focused(focus, equals: .ask)
                .frame(height: height)
                .mask(alignment: .top) { mask }
        }
    }

    @ViewBuilder private var mask: some View {
        if hasContentAbove {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 10)
                Color.black
            }
        } else {
            Color.black
        }
    }
}

struct ChatComposerAction: View {
    let icon: String
    let label: String
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .foregroundStyle(Theme.surface)
                .background(disabled ? Theme.borderStrong : Theme.ink, in: .rect(cornerRadius: Radius.m))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(label)
        .accessibilityLabel(label)
    }
}
