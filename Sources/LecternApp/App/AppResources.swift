import Foundation
import LecternCore

extension Bundle {
    /// Use this instead of `Bundle.module`, which doesn't find packaged resources with every SwiftPM version.
    nonisolated static let appResources = packagedResources("Lectern_LecternApp", fallback: .module)
}
