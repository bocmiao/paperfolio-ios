import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public struct PageStudioRenderer: Sendable {
    public init() {}

    /// A spread has two independent baseline fields. Join only for the on-screen
    /// preview; exported leaves are processed independently in reading order.
    public func automaticallyFlatten(_ image: CGImage, seam: Double?) throws -> CGImage {
        let engine = BookPageFlattener()
        guard let seam else { return try engine.flatten(image) }
        let halves = try split(image, seam: seam, rightFirst: false)
        let left = try engine.flatten(halves[0])
        let right = try engine.flatten(halves[1])
        if left === halves[0] && right === halves[1] { return image }
        let ctx = try rgbContext(width: image.width, height: image.height)
        ctx.draw(left, in: CGRect(x: 0, y: 0, width: left.width, height: image.height))
        ctx.draw(right, in: CGRect(x: left.width, y: 0, width: right.width, height: image.height))
        guard let preview = ctx.makeImage() else { throw FlatlyCoreError.processingFailed("无法预览书页") }
        return preview
    }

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
    public func redactedPNG(_ image: CGImage, masks: [CGRect], maxDimension: Int? = nil) throws -> Data {
        guard !masks.isEmpty else { throw FlatlyCoreError.processingFailed("Select at least one area to redact") }
        let flattened = try raster(image, ink: .none, regions: masks, fill: 0)
        // Every source pixel in the mask is removed before resampling.
        let output = try maxDimension.map { try ImageTransforms().resized(flattened, maxDimension: $0) } ?? flattened
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw FlatlyCoreError.encodingFailed }
        CGImageDestinationAddImage(encoder, output, nil)
        guard CGImageDestinationFinalize(encoder) else { throw FlatlyCoreError.encodingFailed }
        return try pixelOnlyPNG(data as Data)
    }

    /// Retain the encoded pixels, palette and standard sRGB rendering intent. ImageIO can
    /// add ancillary chunks even when encoding a newly drawn bitmap with no metadata options.
    private func pixelOnlyPNG(_ encoded: Data) throws -> Data {
        let signature = Data([137, 80, 78, 71, 13, 10, 26, 10])
        guard encoded.starts(with: signature) else { throw FlatlyCoreError.encodingFailed }
        var output = signature
        var offset = signature.count
        while encoded.count - offset >= 12 {
            let length = encoded[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
            guard length <= encoded.count - offset - 12 else { throw FlatlyCoreError.encodingFailed }
            let type = String(decoding: encoded[(offset + 4)..<(offset + 8)], as: UTF8.self)
            let end = offset + length + 12  // length, type, payload and CRC
            switch type {
            case "IHDR":
                output.append(encoded[offset..<end])
                // The bitmap was drawn in sRGB. Use its standard intent (perceptual, 0)
                // in place of any ICC profile the encoder attached.
                output.append(contentsOf: [0, 0, 0, 1, 0x73, 0x52, 0x47, 0x42, 0, 0xAE, 0xCE, 0x1C, 0xE9])
            case "PLTE", "IDAT":
                output.append(encoded[offset..<end])
            case "IEND":
                guard length == 0, end == encoded.count else { throw FlatlyCoreError.encodingFailed }
                output.append(encoded[offset..<end])
                return output
            default:
                break
            }
            offset = end
        }
        throw FlatlyCoreError.encodingFailed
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
