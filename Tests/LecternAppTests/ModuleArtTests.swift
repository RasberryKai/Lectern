import PDFKit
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

extension ModuleArtTests {
    @Test func moduleRouteGeneratesAndReopensWithoutAnExternalProvider() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(rootURL: root)
        try await store.initializeEmptyLibrary()
        let app = AppModel(store: store, fixtureProviders: AIBackend.allCases.map { AskFixtureProvider(backend: $0) })
        let module = try await app.createModule(name: "Accounting")
        let url = root.appendingPathComponent("Lecture.pdf")
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        try #require(pdf.write(to: url))
        await app.importPDFs([url], into: module.id)
        #expect(app.lectureRows(in: module.id).count == 1)
        let controller = app.topics(module.id)
        controller.choose(app, excluding: [])
        controller.stop()
        while controller.generating { try await Task.sleep(for: .milliseconds(10)) }
        #expect(controller.workspace.map == nil)
        controller.choose(app, excluding: [])
        while controller.generating { try await Task.sleep(for: .milliseconds(20)) }
        #expect(controller.error == nil)
        #expect(controller.workspace.map?.topics.first?.parts.count == 3)
        let second = root.appendingPathComponent("Second.pdf")
        pdf.insert(PDFPage(), at: 1)
        try #require(pdf.write(to: second))
        await app.importPDFs([second], into: module.id)
        let added = try #require(app.lectureRows(in: module.id).first { $0.pageCount == 2 })
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while controller.workspace.map?.lectureCount != 2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(controller.workspace.map?.lectureCount == 2)
        controller.choose(app, excluding: [added.id])
        while controller.working { try await Task.sleep(for: .milliseconds(10)) }
        #expect(controller.workspace.excluded == [added.id] && controller.workspace.map?.lectureCount == 1)
        controller.acknowledge(app, undo: true)
        while controller.working { try await Task.sleep(for: .milliseconds(10)) }
        #expect(controller.workspace.excluded.isEmpty && controller.workspace.map?.lectureCount == 2)
        var look = module.look
        look.picture = .clipboard
        look.icon = .chart
        look.colour = .rose
        try await store.updateModuleSettings(moduleID: module.id, name: "Financial reporting", plannedLectureCount: 2, examDate: nil, look: look)
        let reopened = LibraryStore(rootURL: root)
        #expect(try await reopened.loadModule(moduleID: module.id).look == look)
        #expect(try await reopened.workspace(module.id).map == controller.workspace.map)
    }
}
