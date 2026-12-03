import Darwin
import Foundation

/// Detects replacements at a managed PDF URL, including atomic restores that
/// preserve the file's modification date. A URL alone is not a cache key.
public struct PDFSourceVersion: Hashable, Sendable, CustomStringConvertible {
    private let device: dev_t
    private let inode: ino_t
    private let byteCount: off_t
    private let modifiedSeconds: Int
    private let modifiedNanoseconds: Int
    private let changedSeconds: Int
    private let changedNanoseconds: Int

    public init(at url: URL) throws {
        var metadata = stat()
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw POSIXError(.EINVAL) }
            guard Darwin.fstatat(AT_FDCWD, path, &metadata, 0) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        device = metadata.st_dev
        inode = metadata.st_ino
        byteCount = metadata.st_size
        modifiedSeconds = metadata.st_mtimespec.tv_sec
        modifiedNanoseconds = metadata.st_mtimespec.tv_nsec
        changedSeconds = metadata.st_ctimespec.tv_sec
        changedNanoseconds = metadata.st_ctimespec.tv_nsec
    }

    public var description: String {
        "\(device)-\(inode)-\(byteCount)-\(modifiedSeconds)-\(modifiedNanoseconds)-\(changedSeconds)-\(changedNanoseconds)"
    }
}
