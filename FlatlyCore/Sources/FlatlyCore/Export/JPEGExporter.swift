import Foundation
import CoreGraphics

/// Single-page JPEG export honouring a `CompressionLevel`.
public struct JPEGExporter: Sendable {
    public init() {}

    /// Encodes `image` as JPEG using `compression.jpegQuality`. Downsampling to
    /// `compression.maxPixelDimension` is the caller's job.
    public func makeJPEG(_ image: CGImage, compression: CompressionLevel) throws -> Data {
        try JPEGEncoding.encode(image, quality: compression.jpegQuality)
    }

    /// Exports only the final edited page. The camera original can contain material cropped out
    /// by the user. Decode with the selected size bound when a smaller encoding is requested.
    public func makeJPEG(processedData: Data, compression: CompressionLevel) throws -> Data {
        if compression == .low, let jpeg = JPEGEncoding.copyUprightJPEG(processedData) {
            return jpeg
        }
        let image = try ImageCodec().decode(processedData, maxDimension: compression.exportPixelLimit)
        return try JPEGEncoding.encode(image, quality: compression.jpegQuality, progressive: true)
    }
}
