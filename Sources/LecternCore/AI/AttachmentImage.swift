import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A provider-ready image shared by generation and chat attachments.
public struct AttachmentImage: Equatable, Sendable {
    public static let maximumFileBytes = 25 * 1_024 * 1_024
    public let data: Data
    public let mediaType: String
    public var fileExtension: String { mediaType == "image/jpeg" ? "jpg" : "png" }

    public static func acceptsExtension(_ fileExtension: String) -> Bool {
        UTType(filenameExtension: fileExtension)?.conforms(to: .image) == true
    }

    /// Decode the first frame, apply orientation, and bound the upload independently of the source format.
    public static func normalize(_ bytes: Data) throws -> Self {
        guard bytes.count <= maximumFileBytes,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let sourceType = CGImageSourceGetType(source) as String?, UTType(sourceType)?.conforms(to: .image) == true,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2_048,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw LibraryError.invalid("This image couldn’t be opened. Choose a valid image file.") }
        func encode(_ type: UTType, quality: Double? = nil) -> Data? {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
            let options = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
            CGImageDestinationAddImage(destination, image, options)
            return CGImageDestinationFinalize(destination) ? output as Data : nil
        }
        if let png = encode(.png), png.count <= ChatAttachment.maximumImageBytes {
            return Self(data: png, mediaType: "image/png")
        }
        guard let jpeg = encode(.jpeg, quality: 0.85), jpeg.count <= ChatAttachment.maximumImageBytes else {
            throw LibraryError.invalid("This image is too large to attach. Try a smaller image.")
        }
        return Self(data: jpeg, mediaType: "image/jpeg")
    }
}
