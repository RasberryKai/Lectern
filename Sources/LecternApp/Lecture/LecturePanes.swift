import AppKit
import LecternCore
import Observation
import SwiftUI

/// Independent layouts for the thumbnail workspace and the wider review list.
@Observable final class LecturePaneState {
    var prepareLeft: Double = UserDefaults.standard.object(forKey: "v2.prepare.left") as? Double ?? 180
    var prepareRight: Double = UserDefaults.standard.object(forKey: "v2.prepare.right") as? Double ?? 360
    var reviewLeft: Double = UserDefaults.standard.object(forKey: "v2.review.left") as? Double ?? 270
    var reviewRight: Double = UserDefaults.standard.object(forKey: "v2.review.right") as? Double ?? 360
    var focusedDivider: PaneSide?
    var reviewLeftVisible = true

    func width(_ side: PaneSide, mode: LectureMode) -> Double {
        mode == .prepare ? (side == .left ? prepareLeft : prepareRight) : (side == .left ? reviewLeft : reviewRight)
    }
    func resize(_ side: PaneSide, mode: LectureMode, width: Double) {
        let value = min(max(width, side == .left ? 150 : 300), side == .left ? 420 : 680)
        if mode == .prepare {
            if side == .left { prepareLeft = value } else { prepareRight = value }
        } else {
            if side == .left { reviewLeft = value } else { reviewRight = value }
        }
        UserDefaults.standard.set(value, forKey: "v2.\(mode == .prepare ? "prepare" : "review").\(side.rawValue)")
    }
}

nonisolated enum PaneSide: String { case left, right }

struct LecturePanes<Left: View, Stage: View, Right: View>: View {
    @Bindable var model: LectureWindowModel
    @ViewBuilder let left: () -> Left
    @ViewBuilder let stage: () -> Stage
    @ViewBuilder let right: () -> Right

    var body: some View {
        GeometryReader { geometry in
            let available = max(360, geometry.size.width)
            let showLeft = model.showsLeftPane(at: available)
            let showRight = model.showsRightPane(at: available)
            let budget = available - 360 - (showLeft ? 6 : 0) - (showRight ? 6 : 0)
            let desiredLeft = model.panes.width(.left, mode: model.mode)
            let desiredRight = model.panes.width(.right, mode: model.mode)
            let rightWidth = showRight ? min(desiredRight, max(300, budget - (showLeft ? 150 : 0))) : 0
            let leftWidth = showLeft ? min(desiredLeft, max(150, budget - rightWidth)) : 0
            HStack(spacing: 0) {
                if showLeft {
                    left().frame(width: leftWidth).background(Theme.surface)
                    divider(.left, displayedWidth: leftWidth, maximum: budget - rightWidth)
                }
                stage().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                if showRight {
                    divider(.right, displayedWidth: rightWidth, maximum: budget - leftWidth)
                    right().frame(width: rightWidth).background(Theme.surface)
                }
            }
        }
    }

    private func divider(_ side: PaneSide, displayedWidth: Double, maximum: Double) -> some View {
        PaneDivider(side: side, width: displayedWidth, maximum: maximum, defaultWidth: side == .left ? (model.mode == .prepare ? 180 : 270) : 360) { width in
            model.panes.resize(side, mode: model.mode, width: width)
        } focusChanged: { active in
            model.panes.focusedDivider = active ? side : nil
        } collapse: {
            if side == .right { model.closeRightPane() }
            else if model.mode == .prepare { model.thumbnailsVisible = false }
            else { model.panes.reviewLeftVisible = false }
        }
    }
}

extension LectureWindowModel {
    func showsLeftPane(at width: CGFloat) -> Bool {
        width >= 516 && (mode == .prepare ? thumbnailsVisible : panes.reviewLeftVisible)
    }

    func showsRightPane(at width: CGFloat) -> Bool {
        hasVisibleRightPane && width >= (showsLeftPane(at: width) ? 822 : 666)
    }
}

struct PaneDivider: View {
    let side: PaneSide
    let width: Double
    let maximum: Double
    let defaultWidth: Double
    let resize: (Double) -> Void
    let focusChanged: (Bool) -> Void
    let collapse: () -> Void
    @State private var dragStart: Double?
    @FocusState private var focused: Bool

    private var minimum: Double { side == .left ? 150 : 300 }

    var body: some View {
        Rectangle().fill(Color.clear)
            .frame(width: 6)
            .overlay {
                if side == .left { Rectangle().fill(Theme.border).frame(width: 1) }
            }
            .contentShape(Rectangle())
            .focusable().focusEffectDisabled().focused($focused)
            .onChange(of: focused) { _, value in focusChanged(value) }
            .onDisappear { focusChanged(false) }
            .onHover { if $0 { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { value in
                if dragStart == nil { dragStart = width }
                let proposed = (dragStart ?? width) + value.translation.width * (side == .left ? 1 : -1)
                resize(min(maximum, max(minimum, proposed)))
            }.onEnded { value in
                let proposed = (dragStart ?? width) + value.translation.width * (side == .left ? 1 : -1)
                if proposed < minimum * 0.55 {
                    resize(dragStart ?? width)
                    collapse()
                }
                dragStart = nil
            })
            .onTapGesture(count: 2) { resize(min(maximum, defaultWidth)) }
            .onKeyPress(.leftArrow) { resize(min(maximum, width + (side == .left ? -16 : 16))); return .handled }
            .onKeyPress(.rightArrow) { resize(min(maximum, width + (side == .left ? 16 : -16))); return .handled }
            .accessibilityLabel("Resize \(side.rawValue) pane")
            .accessibilityValue("\(Int(width)) points")
            .accessibilityAdjustableAction { direction in resize(min(maximum, width + (direction == .increment ? 16 : -16))) }
            .help("Drag to resize · double-click to reset · arrow keys resize")
    }
}

struct ShortcutKey: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.quiet)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: Radius.s).strokeBorder(Theme.borderStrong))
    }
}

struct WorkspaceBackButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.backward").frame(width: 14, height: 16)
        }
        .buttonStyle(SecondaryButtonStyle())
        .accessibilityLabel(label)
        .help(label)
    }
}

nonisolated enum CardSidebarTab: CaseIterable, Hashable {
    case ask, slide, variations

    var title: String {
        switch self {
        case .ask: "AI"
        case .slide: "Slide"
        case .variations: "Variations"
        }
    }

    var icon: String {
        switch self {
        case .ask: "sparkles"
        case .slide: "display"
        case .variations: "square.stack"
        }
    }

    var help: String {
        switch self {
        case .ask: "Ask AI · ⌘⇧A"
        case .slide: "Source slides · ⌘⇧S"
        case .variations: "Solve card variations"
        }
    }
}

struct SidebarHeader<Tabs: View, Tools: View>: View {
    @ViewBuilder let tabs: () -> Tabs
    @ViewBuilder let tools: () -> Tools

    var body: some View {
        HStack(spacing: 6) {
            tabs()
            Spacer(minLength: 0)
            tools()
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        Divider().overlay(Theme.border)
    }
}

struct CardSidebarTabs: View {
    let selection: CardSidebarTab
    let includesVariations: Bool
    var includesSlides = true
    var askEnabled = true
    let select: (CardSidebarTab) -> Void

    var body: some View {
        ForEach(CardSidebarTab.allCases, id: \.self) { tab in
            if (tab != .variations || includesVariations) && (tab != .slide || includesSlides) {
                Button { select(tab) } label: {
                    Label(tab.title, systemImage: tab.icon)
                        .font(Theme.small.weight(.semibold))
                        .foregroundStyle(tab == selection ? Theme.ink : Theme.quiet)
                        .lineLimit(1)
                        .padding(.horizontal, 6).padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(tab == selection ? Theme.ink : .clear).frame(height: 2)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == selection ? .isSelected : [])
                .help(tab.help)
                .disabled(tab == .ask && !askEnabled)
            }
        }
    }
}

struct WorkspaceSidebar<Header: View, Content: View>: View {
    var chatImageHandler: (([ChatImageInput]) -> Bool)?
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content
    @State private var imageDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            header()
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surface)
        .overlay {
            ChatImageDropOverlay(enabled: chatImageHandler != nil, isTargeted: $imageDropTargeted) { images in
                chatImageHandler?(images) ?? false
            }
        }
        .overlay {
            if imageDropTargeted && chatImageHandler != nil {
                let shape = RoundedRectangle(cornerRadius: Radius.m)
                VStack(spacing: 7) {
                    Image(systemName: "arrow.down.to.line").font(.system(size: 17, weight: .medium))
                    Text("Drop to attach").font(Theme.heading(14))
                    Text("Images, PDFs and text files").font(Theme.small).foregroundStyle(Theme.quiet)
                }
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.surface.opacity(0.92), in: shape)
                .overlay { shape.strokeBorder(Theme.ai, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])) }
                .padding(6)
                .allowsHitTesting(false)
            }
        }
    }
}

struct SidebarScrollContent<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var scrollerStyle = NSScroller.preferredScrollerStyle

    var body: some View {
        GeometryReader { viewport in
            // Keep the slide width stable when a legacy scrollbar starts or stops overflowing.
            let gutter = scrollerStyle == .legacy
                ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: scrollerStyle)
                : 0

            ScrollView {
                content()
                    .font(Theme.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .frame(width: max(0, viewport.size.width - gutter), alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            scrollerStyle = NSScroller.preferredScrollerStyle
        }
    }
}

struct SidebarSlidePreview: View {
    let sourceURL: URL
    let page: Int
    let isHidden: Bool
    let hiddenMessage: String
    var layoutRevision: UUID? = nil
    var sourcePageCount: Int? = nil
    let enlarge: () -> Void

    var body: some View {
        if isHidden {
            image
                .blur(radius: 18)
                .clipShape(RoundedRectangle(cornerRadius: Radius.s))
                .accessibilityHidden(true)
                .overlay {
                    Text(hiddenMessage)
                        .font(Theme.small.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.s))
                        .padding(8)
                }
        } else {
            Button(action: enlarge) { image }
                .buttonStyle(.plain)
                .accessibilityLabel("Enlarge slide \(page)")
                .help("Enlarge slide")
        }
    }

    private var image: some View {
        SlideImage(sourceURL: sourceURL, pageIndex: page - 1, width: 900,
                   layoutRevision: layoutRevision, sourcePageCount: sourcePageCount)
            .id("\(sourceURL.path)#\(page)")
    }
}

struct SidebarSlideControls: View {
    let page: Int
    let enlarge: () -> Void
    let openPrepare: () -> Void
    var canOpenPrepare = true

    var body: some View {
        HStack {
            Text("Slide \(page)")
            Spacer()
            Button("Enlarge", action: enlarge).buttonStyle(LinkButtonStyle(color: Theme.quiet))
            Button("Prepare", action: openPrepare).buttonStyle(LinkButtonStyle(color: Theme.quiet))
                .help("Open this slide in Prepare · G")
                .disabled(!canOpenPrepare)
        }
    }
}

struct SidebarSourcePager: View {
    let index: Int
    let count: Int
    let previous: () -> Void
    let next: () -> Void

    var body: some View {
        HStack {
            Button(action: previous) { Image(systemName: "chevron.left") }
                .accessibilityLabel("Previous source slide")
            Text("\(index + 1) of \(count) sources").font(Theme.caption).foregroundStyle(Theme.faint)
            Button(action: next) { Image(systemName: "chevron.right") }
                .accessibilityLabel("Next source slide")
        }.buttonStyle(.plain)
    }
}

struct LectureSidebar: View {
    @Bindable var model: LectureWindowModel
    var focus: FocusState<EditorField?>.Binding

    var body: some View {
        WorkspaceSidebar(chatImageHandler: imageHandler, header: { header }, content: { pane })
    }

    @ViewBuilder private var header: some View {
        if model.mode == .review {
            SidebarHeader {
                CardSidebarTabs(selection: model.activeReviewSidebarTab,
                                includesVariations: model.selectedCard?.solve != nil, includesSlides: model.lecture.pageCount > 0, select: select)
            } tools: {
                chatHistory
            }
        } else if model.currentWaitTower == nil {
            SidebarHeader {
                Label("Ask AI", systemImage: "sparkles")
                    .font(Theme.small.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 8)
                    .accessibilityAddTraits(.isHeader)
            } tools: {
                chatHistory
            }
        }
    }

    @ViewBuilder private var pane: some View {
        if model.isAskVisible {
            let isReview = model.mode == .review
            let page = isReview ? model.selectedCard?.sourcePages.first : model.focusedPage
            AskPanel(model: model, page: page ?? 0, cardID: isReview ? model.selectedCardID : nil, focus: focus, offersAskActivity: true)
        } else if model.activeReviewSidebarTab == .variations, let card = model.selectedCard, let solve = card.solve {
            ReviewVariationsPane(model: model, card: card, solve: solve).id(card.id)
        } else {
            ReviewSourcePane(model: model)
        }
    }

    @ViewBuilder private var chatHistory: some View {
        if model.isAskVisible && model.currentWaitTower == nil { ChatHistoryControls(model: model) }
    }

    private var acceptsChatImages: Bool {
        model.isAskVisible && model.canAttachChatImages && model.currentWaitTower == nil
    }

    private var imageHandler: (([ChatImageInput]) -> Bool)? {
        guard acceptsChatImages else { return nil }
        return addChatImages
    }

    private func addChatImages(_ images: [ChatImageInput]) -> Bool {
        guard acceptsChatImages, !images.isEmpty else { return false }
        Task {
            if await model.importChatImages(images), model.isAskVisible { focus.wrappedValue = .ask }
        }
        return true
    }

    private func select(_ tab: CardSidebarTab) {
        model.reviewSidebarTab = tab
        if tab != .ask, focus.wrappedValue == .ask {
            focus.wrappedValue = nil
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }
}
