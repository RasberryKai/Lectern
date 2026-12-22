import Foundation

public extension Bundle {
    /// Finds a SwiftPM resource bundle inside the running app's Contents/Resources.
    ///
    /// Some SwiftPM build systems generate a `Bundle.module` that only checks the .app root and the absolute
    /// path of the build folder. A packaged app would then load files from the build folder, where WebKit
    /// can't read them, or crash once that folder is gone. Outside a packaged app, `fallback` is used.
    static func packagedResources(_ name: String, in main: Bundle = .main,
                                  fallback: @autoclosure () -> Bundle) -> Bundle {
        main.resourceURL
            .flatMap { Bundle(url: $0.appendingPathComponent(name + ".bundle", isDirectory: true)) } ?? fallback()
    }

    internal static let coreResources = packagedResources("Lectern_LecternCore", fallback: .module)
}
