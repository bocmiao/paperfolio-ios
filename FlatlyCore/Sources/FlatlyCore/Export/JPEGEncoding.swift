import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Shared ImageIO JPEG encoder for the exporters.
enum JPEGEncoding {
    /// Progressive scans allow the encoder to optimise coding of long runs of flat paper.
    /// Tiny images stay baseline because their scan headers cost more than they save.
    static func encode(_ image: CGImage, quality: CGFloat, progressive: Bool = false) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw FlatlyCoreError.encodingFailed
        }
        var options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: min(max(quality, 0), 1)
        ]
        if progressive, image.width * image.height >= 512 * 512 {
            options[kCGImagePropertyJFIFDictionary] = [kCGImagePropertyJFIFIsProgressive: true]
        }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw FlatlyCoreError.encodingFailed
        }
        return data as Data
    }

    /// Reuse the already rendered JPEG scan without a second lossy quantisation. Replace
    /// metadata even for legacy/backup pages, and leave orientation correction to the normal
    /// decode path if the stored pixels aren't already upright.
    static func copyUprightJPEG(_ data: Data) -> Data? {
        guard data.starts(with: [0xff, 0xd8, 0xff]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              ((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) == 1 else { return nil }
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageDestinationMetadata: CGImageMetadataCreateMutable(),
            kCGImageDestinationEmbedThumbnail: false
        ]
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil)
        else { return nil }
        return result as Data
    }
}
