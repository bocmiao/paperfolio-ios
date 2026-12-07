import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public struct PageStudioRenderer: Sendable {
    public init() {}

    public func gutterSuggestion(_ image: CGImage) throws -> Double? {
        let thumb = try ImageTransforms().resized(image, maxDimension: 480)
        let input = try rgbContext(width: thumb.width, height: thumb.height)
        guard let data = input.data else { return nil }
        input.draw(thumb, in: CGRect(x: 0, y: 0, width: thumb.width, height: thumb.height))
        return BookGutter.suggestion(source: .init(start: data.assumingMemoryBound(to: UInt8.self),
                                                 count: input.bytesPerRow * thumb.height),
                                     width: thumb.width, height: thumb.height, stride: input.bytesPerRow)
    }

    public func flattenSpread(_ image: CGImage, seam: Double, curvature: BookCurvature) throws -> CGImage {
        // Avoid decoding or resampling an already-flat page.
        guard curvature != .flat else { return image }
        let width = image.width, height = image.height
        let input = try rgbContext(width: width, height: height)
        let output = try rgbContext(width: width, height: height)
        guard let from = input.data, let to = output.data else {
            throw FlatlyCoreError.processingFailed("无法建立书页校正缓冲区")
        }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        input.setFillColor(gray: 1, alpha: 1)
        input.fill(bounds)
        input.draw(image, in: bounds)
        try BookWarp.apply(source: .init(start: from.assumingMemoryBound(to: UInt8.self), count: input.bytesPerRow * height),
                           output: .init(start: to.assumingMemoryBound(to: UInt8.self), count: output.bytesPerRow * height),
                           width: width, height: height, sourceStride: input.bytesPerRow, outputStride: output.bytesPerRow,
                           seam: seam, curvature: curvature)
        guard let corrected = output.makeImage() else { throw FlatlyCoreError.processingFailed("书页校正失败") }
        return corrected
    }

    public func split(_ image: CGImage, seam: Double, rightFirst: Bool) throws -> [CGImage] {
        guard let cut = StudioGeometry.cutColumn(width: image.width, seam: seam),
              let left = image.cropping(to: CGRect(x: 0, y: 0, width: cut, height: image.height)),
              let right = image.cropping(to: CGRect(x: cut, y: 0, width: image.width - cut, height: image.height))
        else { throw FlatlyCoreError.processingFailed("Cannot split this page") }
        return rightFirst ? [right, left] : [left, right]
    }

    /// Regions use the same top-left normalised coordinates as the aspect-fit preview.
    public func worksheet(_ image: CGImage, ink: WorksheetInk, erasures: [CGRect]) throws -> CGImage {
        try raster(image, ink: ink, regions: erasures, fill: 255)
    }

    /// A fresh opaque raster, with no source metadata, OCR strings, annotations, or original
    /// file attachments. Every marked pixel is overwritten before the single PNG image is encoded.
    public func redactedPNG(_ image: CGImage, masks: [CGRect]) throws -> Data {
        guard !masks.isEmpty else { throw FlatlyCoreError.processingFailed("Select at least one area to redact") }
        let flattened = try raster(image, ink: .none, regions: masks, fill: 0)
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw FlatlyCoreError.encodingFailed }
        CGImageDestinationAddImage(encoder, flattened, nil)
        guard CGImageDestinationFinalize(encoder) else { throw FlatlyCoreError.encodingFailed }
        return data as Data
    }

    private func rgbContext(width: Int, height: Int) throws -> CGContext {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colorSpace,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw FlatlyCoreError.processingFailed("Cannot allocate page bitmap") }
        return context
    }

    private func raster(_ image: CGImage, ink: WorksheetInk, regions: [CGRect], fill: UInt8) throws -> CGImage {
        let width = image.width, height = image.height
        let context = try rgbContext(width: width, height: height)
        guard let data = context.data else { throw FlatlyCoreError.processingFailed("Cannot access page bitmap") }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.draw(image, in: bounds)
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        try StudioBitmap.apply(to: UnsafeMutableBufferPointer(start: bytes, count: context.bytesPerRow * height),
                               width: width, height: height, rowBytes: context.bytesPerRow,
                               ink: ink, regions: regions, fill: fill)
        guard let result = context.makeImage() else { throw FlatlyCoreError.processingFailed("Cannot render page copy") }
        return result
    }
}
