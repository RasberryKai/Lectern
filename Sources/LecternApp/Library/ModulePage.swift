import LecternCore
import SwiftUI

/// The module's detail screens keep navigation fixed while the index and document scroll.
struct ModulePage<Tools: View, Content: View, Sidebar: View>: View {
    @Environment(AppModel.self) private var app
    let moduleID: UUID
    let title: String
    let onBack: () -> Void
    @Binding var asking: Bool
    @Binding var sidebarWidth: Double
    let screenWidth: CGFloat
    var spacing: CGFloat = 16
    @ViewBuilder var tools: () -> Tools
    @ViewBuilder var content: () -> Content
    @ViewBuilder var sidebar: () -> Sidebar

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: spacing) {
                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Button(action: onBack) { Image(systemName: "chevron.left").frame(width: 8) }
                                .buttonStyle(SecondaryButtonStyle(size: .sm)).accessibilityLabel("Back to the module")
                            if let module = app.module(moduleID) {
                                ModuleTile(look: module.look)
                                Text(module.name).eyebrow()
                            }
                        }
                        Text(title).modifier(Theme.display).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    Spacer()
                    tools()
                    ModuleAskButton(asking: $asking).disabled(app.isArchived(moduleID))
                }
                content()
            }.padding(.horizontal, 44).padding(.vertical, 30)
            if asking && !app.isArchived(moduleID) {
                let maximum = max(300, min(680, screenWidth - 740))
                let width = min(sidebarWidth, maximum)
                PaneDivider(side: .right, width: width, maximum: maximum, defaultWidth: 360) {
                    sidebarWidth = max(300, $0)
                } focusChanged: { _ in } collapse: { asking = false }
                sidebar().frame(width: width)
            }
        }
    }
}
