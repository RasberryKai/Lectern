import LecternCore
import SwiftUI

/// The design handoff's role-based palette. Identity colours never replace semantic UI colours.
enum ModuleArt {
    struct Roles: Decodable {
        let ink, mid, light, ground, paper: String
        var inkColor: Color { Color(hex: UInt32(ink.dropFirst(), radix: 16)!) }
        var groundColor: Color { Color(hex: UInt32(ground.dropFirst(), radix: 16)!) }
    }
    private struct Palette: Decodable {
        let colours: [String: [String: Roles]]
        let icons_24x24_stroke: [String: String]
    }
    private static let palette: Palette = {
        let url = Bundle.appResources.url(forResource: "palette", withExtension: "json", subdirectory: "ModuleArt")!
        return try! JSONDecoder().decode(Palette.self, from: Data(contentsOf: url))
    }()
    private static let cache = NSCache<NSString, NSImage>()

    static func roles(_ colour: ModuleLook.Colour, dark: Bool) -> Roles {
        palette.colours[colour.rawValue]![dark ? "dark" : "light"]!
    }

    static func image(_ look: ModuleLook, dark: Bool, glyph: Bool = false) -> NSImage? {
        let key = "\(look.colour)-\(look.icon)-\(look.picture)-\(dark)-\(glyph)" as NSString
        if let result = cache.object(forKey: key) { return result }
        let path = palette.icons_24x24_stroke[look.icon.rawValue]!
        let ink = roles(look.colour, dark: dark).ink
        let svg: String
        if glyph {
            svg = """
            <svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24">
            <path d="\(path)" stroke="\(ink)" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" fill="none"/></svg>
            """
        } else {
            let scene = look.picture == .icon
            let name = (scene ? "scene-" + look.icon.rawValue : "object-" + look.picture.rawValue) + (dark ? "-dark" : "")
            guard let url = Bundle.appResources.url(forResource: name, withExtension: "svg", subdirectory: "ModuleArt"),
                  var source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let original = roles(.teal, dark: dark && scene)
            let current = roles(look.colour, dark: dark && scene)
            for role in [\Roles.ink, \.mid, \.light, \.paper] {
                source = source.replacingOccurrences(of: original[keyPath: role], with: current[keyPath: role])
            }
            source = source.replacingOccurrences(of: roles(.teal, dark: dark).ground, with: roles(look.colour, dark: dark).ground)
            if !scene {
                source = source.replacingOccurrences(of: palette.icons_24x24_stroke["ledger"]!, with: path)
            }
            svg = source
        }
        guard let image = NSImage(data: Data(svg.utf8)) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

struct ModuleTile: View {
    @Environment(\.colorScheme) private var scheme
    let look: ModuleLook
    var size: CGFloat = 24
    var surface = false

    var body: some View {
        let dark = scheme == .dark
        if let image = ModuleArt.image(look, dark: dark, glyph: true) {
            Image(nsImage: image).resizable().scaledToFit().frame(width: size * 0.61, height: size * 0.61)
                .frame(width: size, height: size)
                .background(surface ? Theme.surface : ModuleArt.roles(look.colour, dark: dark).groundColor,
                            in: RoundedRectangle(cornerRadius: surface ? Radius.m : Radius.s))
                .accessibilityHidden(true)
        }
    }
}

struct ModulePicture: View {
    @Environment(\.colorScheme) private var scheme
    let look: ModuleLook

    var body: some View {
        if let image = ModuleArt.image(look, dark: scheme == .dark) {
            Image(nsImage: image).resizable().aspectRatio(5/3, contentMode: .fit).accessibilityHidden(true)
        }
    }
}

struct ModuleHeader: View {
    @Environment(\.colorScheme) private var scheme
    let name: String
    let exam: String
    let look: ModuleLook
    var pace: String? = nil
    var compact = false
    var asking: Binding<Bool>?
    var settings: (() -> Void)? = nil

    var body: some View {
        let preview = settings == nil
        let roles = ModuleArt.roles(look.colour, dark: scheme == .dark)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ModuleTile(look: look, size: 28, surface: true)
                    Text(exam).eyebrow(color: roles.inkColor)
                    if let pace { Tag(pace, tone: .outline, shape: .pill) }
                }
                Text(name).font(Theme.heading(preview ? 36 : 48)).tracking(preview ? -1.4 : -1.9)
                    .lineLimit(2).minimumScaleFactor(0.55).frame(maxWidth: preview ? 560 : 700, alignment: .leading)
                if let settings {
                    Spacer(minLength: 0)
                    HStack(spacing: 10) {
                        Button("Module settings", action: settings).buttonStyle(SecondaryButtonStyle())
                        if let asking { ModuleAskButton(asking: asking) }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, preview ? 24 : 28).padding(.vertical, preview ? 20 : 24)
            if !compact { ModulePicture(look: look).frame(width: preview ? 280 : 393) }
        }.frame(height: preview || compact ? 168 : 236).background(roles.groundColor).clipped()
    }
}

struct ModuleAppearancePicker: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var look: ModuleLook

    var body: some View {
        let dark = scheme == .dark
        let roles = ModuleArt.roles(look.colour, dark: dark)
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Colour").font(Theme.heading(14, weight: .semibold))
                HStack(spacing: 0) {
                    ForEach(ModuleLook.Colour.allCases, id: \.self) { colour in
                        if colour != .indigo { Spacer() }
                        let ink = ModuleArt.roles(colour, dark: dark).inkColor
                        Button { look.colour = colour } label: {
                            Circle().fill(ink).frame(width: 32, height: 32)
                                .overlay(Circle().strokeBorder(look.colour == colour ? ink : .clear, lineWidth: 2).padding(-5))
                        }.buttonStyle(.plain).accessibilityLabel(colour.rawValue)
                            .accessibilityAddTraits(look.colour == colour ? .isSelected : [])
                    }
                }.padding(.horizontal, 5)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Icon").font(Theme.heading(14, weight: .semibold))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                    ForEach(ModuleLook.Icon.allCases, id: \.self) { icon in
                        let selected = look.icon == icon
                        Button { look.icon = icon } label: {
                            if let image = ModuleArt.image(choice(icon: icon), dark: dark, glyph: true) {
                                Image(nsImage: image).resizable().renderingMode(.template).frame(width: 20, height: 20)
                                    .foregroundStyle(selected ? roles.inkColor : Theme.ink)
                                    .frame(maxWidth: .infinity).frame(height: 44)
                                    .background(selected ? roles.groundColor : Theme.surface, in: RoundedRectangle(cornerRadius: Radius.m))
                                    .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(selected ? roles.inkColor : Theme.borderStrong))
                            }
                        }.buttonStyle(.plain).accessibilityLabel(icon.rawValue)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Picture").font(Theme.heading(14, weight: .semibold))
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(106), spacing: 8), count: 4), spacing: 8) {
                    ForEach(ModuleLook.Picture.allCases, id: \.self) { picture in
                        let selected = look.picture == picture
                        Button { look.picture = picture } label: {
                            VStack(spacing: 0) {
                                ModulePicture(look: choice(picture: picture)).frame(width: 106)
                                Text(picture.rawValue.capitalized).font(Theme.small.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? Theme.ink : Theme.quiet).padding(.vertical, 5)
                            }.clipShape(RoundedRectangle(cornerRadius: Radius.m))
                                .overlay(RoundedRectangle(cornerRadius: Radius.m).strokeBorder(selected ? roles.inkColor : Theme.borderStrong, lineWidth: selected ? 2 : 1))
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func choice(icon: ModuleLook.Icon? = nil, picture: ModuleLook.Picture? = nil) -> ModuleLook {
        var option = look
        option.icon = icon ?? look.icon
        option.picture = picture ?? look.picture
        return option
    }
}
