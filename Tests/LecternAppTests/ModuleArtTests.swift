import AppKit
import Testing
@testable import LecternApp
import LecternCore

@MainActor struct ModuleArtTests {
    @Test func bundledArtRendersBothAppearances() throws {
        for dark in [false, true] {
            var look = ModuleLook(name: "Accounting")
            for icon in ModuleLook.Icon.allCases {
                look.icon = icon
                #expect(ModuleArt.image(look, dark: dark, glyph: true)?.isValid == true)
                let image = try #require(ModuleArt.image(look, dark: dark))
                #expect(image.size.width == 400 && image.size.height == 240)
                #expect(image.cgImage(forProposedRect: nil, context: nil, hints: nil) != nil)
            }
            for colour in ModuleLook.Colour.allCases {
                look.colour = colour
                for picture in ModuleLook.Picture.allCases {
                    look.picture = picture
                    #expect(ModuleArt.image(look, dark: dark)?.isValid == true)
                }
            }
        }
    }
}
