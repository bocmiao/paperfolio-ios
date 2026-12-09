import Foundation
import CoreGraphics

/// A page ready for export: the final rendered image plus the OCR result whose coordinates are
/// relative to that image.
public struct ExportPage: Sendable {
    public var image: CGImage {
        didSet { embeddedCompression = nil }
    }
    public var ocr: OCRResult?
    private(set) var embeddedCompression: CompressionLevel?

    public init(image: CGImage, ocr: OCRResult?) {
        self.image = image
        self.ocr = ocr
    }

    /// Loads one rendered page for streaming PDF export. A bilevel scan can be embedded
    /// losslessly with Quartz's own compression. All other scans share the JPG export path.
    public init(processedData: Data, compression: CompressionLevel, ocr: OCRResult?) throws {
        self.ocr = ocr
        self.embeddedCompression = compression
        if processedData.starts(with: [0x89, 0x50, 0x4e, 0x47]) {
            let decoded = try ImageCodec().decode(processedData, maxDimension: compression.exportPixelLimit)
            if let binary = try ImageCodec.binaryPDFImage(decoded) {
                self.image = binary
                return
            }
            // A downsampled page can contain anti-aliased gray edges. Keep them intact.
            let jpeg = try JPEGEncoding.encode(decoded, quality: compression.jpegQuality, progressive: true)
            self.image = try Self.jpegImage(jpeg)
        } else {
            let jpeg = try JPEGExporter().makeJPEG(processedData: processedData, compression: compression)
            self.image = try Self.jpegImage(jpeg)
        }
    }

    static func jpegImage(_ jpeg: Data) throws -> CGImage {
        guard let provider = CGDataProvider(data: jpeg as CFData),
              let image = CGImage(jpegDataProviderSource: provider, decode: nil,
                                  shouldInterpolate: true, intent: .defaultIntent)
        else { throw FlatlyCoreError.encodingFailed }
        return image
    }
}
