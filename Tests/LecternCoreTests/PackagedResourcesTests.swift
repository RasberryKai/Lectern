import Foundation
import Testing
@testable import LecternCore

struct PackagedResourcesTests {
    @Test func packagedAppUsesItsOwnResourcesInsteadOfTheBuildFolder() throws {
        let app = try makeApp()
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let packaged = app.appendingPathComponent("Contents/Resources/Lectern_Sample.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: packaged, withIntermediateDirectories: true)
        try Data("packaged".utf8).write(to: packaged.appendingPathComponent("sample.txt"))

        var usedFallback = false
        func buildFolder() -> Bundle { usedFallback = true; return .main }
        let bundle = Bundle.packagedResources("Lectern_Sample", in: try #require(Bundle(url: app)), fallback: buildFolder())

        #expect(!usedFallback)
        let file = try #require(bundle.url(forResource: "sample", withExtension: "txt"))
        #expect(try String(contentsOf: file, encoding: .utf8) == "packaged")
    }

    @Test func unpackagedRunsUseTheBuildFolder() throws {
        let app = try makeApp()
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let bundle = Bundle.packagedResources("Lectern_Sample", in: try #require(Bundle(url: app)), fallback: .main)
        #expect(bundle === Bundle.main)
    }

    @Test func cardRulesAreInTheCoreResources() {
        #expect(Bundle.coreResources.url(forResource: CardRulesPreset.v3.filename, withExtension: nil) != nil)
    }

    private func makeApp() throws -> URL {
        let app = FileManager.default.temporaryDirectory
            .appendingPathComponent("lectern-resources-\(UUID().uuidString)/Sample.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/Resources"),
                                                withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.lectern.sample",
                                                                         "CFBundlePackageType": "APPL"],
                                                      format: .xml, options: 0)
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }
}
