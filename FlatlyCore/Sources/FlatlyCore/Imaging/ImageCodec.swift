import Foundation
import CoreGraphics
import ImageIO

/// Decoding (HEIC/JPEG/PNG, EXIF orientation applied) and encoding (JPEG/PNG) via ImageIO.
public struct ImageCodec: Sendable {
    public init() {}

    /// Decodes image data, applying EXIF orientation so the returned `CGImage` is upright.
    /// - Parameters:
    ///   - index: image index inside the file (a page of a multi-page TIFF); 0 for ordinary photos.
    ///     Throws `FlatlyCoreError.decodingFailed` when out of range.
    ///   - maxDimension: when set, downsamples during decode (memory friendly).
    public func decode(_ data: Data, index: Int = 0, maxDimension: Int? = nil) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw FlatlyCoreError.decodingFailed
        }
        return try decode(source: source, index: index, maxDimension: maxDimension)
    }

    /// Decodes the image file at `url` (see `decode(_:index:maxDimension:)`).
    public func decode(contentsOf url: URL, index: Int = 0, maxDimension: Int? = nil) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw FlatlyCoreError.decodingFailed
        }
        return try decode(source: source, index: index, maxDimension: maxDimension)
    }

    /// Number of pages to import from an image file: the frame count of a multi-page TIFF, 1 for
    /// any other decodable image (HEIC bursts/sequences, animated GIF/PNG count as one page), 0
    /// when the data isn't a readable image.
    public func pageCount(_ data: Data) -> Int {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return 0 }
        return pageCount(source: source)
    }

    /// Like `pageCount(_:)`, reading only what's needed from the file at `url`.
    public func pageCount(contentsOf url: URL) -> Int {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return 0 }
        return pageCount(source: source)
    }

    /// Encodes `image` as JPEG.
    /// - Parameter focalLength35mm: when set (finite, > 0), written as EXIF `FocalLenIn35mmFilm` so a
    ///   stored camera photo keeps what `PerspectiveCorrector` needs. No other metadata is written:
    ///   no GPS, no orientation, no maker notes.
    public func jpegData(_ image: CGImage, quality: CGFloat, focalLength35mm: Double? = nil) throws -> Data {
        var properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: min(max(quality, 0), 1)
        ]
        if let focalLength35mm, focalLength35mm.isFinite, focalLength35mm > 0 {
            properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifFocalLenIn35mmFilm: Int(focalLength35mm.rounded())]
        }
        return try encode(image, type: "public.jpeg", properties: properties)
    }

    /// Encodes the final, edited page once. Never discard colour on an original/colour scan,
    /// or when the user has overlaid a signature on a monochrome page.
    public func processedData(_ image: CGImage, recipe: PageRenderRecipe) throws -> Data {
        let monochrome = recipe.filter == .grayscale || recipe.filter == .blackAndWhite
        if monochrome, recipe.signature == nil, let gray = Self.grayCanvas(image) {
            if recipe.filter == .blackAndWhite, let packed = try Self.packBinary(gray),
               let png = try? pngData(packed) {
                return png
            }
            if let singleChannel = gray.makeImage() {
                return try JPEGEncoding.encode(singleChannel, quality: CompressionLevel.low.jpegQuality, progressive: true)
            }
        }
        return try JPEGEncoding.encode(image, quality: CompressionLevel.low.jpegQuality, progressive: true)
    }

    /// ImageIO can expand 1-bit PNGs to 8-bit grayscale on read. Restore the compact raster
    /// for Quartz only when every decoded pixel is still exactly black or white.
    static func binaryPDFImage(_ image: CGImage) throws -> CGImage? {
        guard image.colorSpace?.model == .monochrome, image.alphaInfo == .none else { return nil }
        if image.bitsPerPixel == 1 { return image }
        guard let canvas = grayCanvas(image) else { return nil }
        return try packBinary(canvas)
    }

    private static func grayCanvas(_ image: CGImage) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
              let canvas = CGContext(data: nil, width: image.width, height: image.height,
                                     bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(bounds)
        canvas.interpolationQuality = .none
        canvas.draw(image, in: bounds)
        return canvas
    }

    /// PDF and PNG store the leftmost pixel in the high bit. Each row starts on a byte
    /// boundary even when the width isn't a multiple of eight. Never threshold gray detail.
    private static func packBinary(_ canvas: CGContext) throws -> CGImage? {
        guard let pixels = canvas.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = canvas.width, height = canvas.height
        let stride = (width + 7) / 8
        var packed = Data(count: stride * height)
        let binary = try packed.withUnsafeMutableBytes { buffer -> Bool in
            let output = buffer.bindMemory(to: UInt8.self)
            for row in 0..<height {
                if row.isMultiple(of: 64) { try Task.checkCancellation() }
                let input = pixels.advanced(by: row * canvas.bytesPerRow)
                var byte: UInt8 = 0
                for column in 0..<width {
                    let value = input[column]
                    guard value == 0 || value == 255 else { return false }
                    if value == 255 { byte |= 0x80 >> (column & 7) }
                    if (column & 7) == 7 || column == width - 1 {
                        output[row * stride + (column >> 3)] = byte
                        byte = 0
                    }
                }
            }
            return true
        }
        guard binary, let provider = CGDataProvider(data: packed as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 1,
                       bitsPerPixel: 1, bytesPerRow: stride, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// The 35 mm-equivalent focal length stored in the image's EXIF (`FocalLenIn35mmFilm`), or nil.
    /// Only reported for a 4:3 frame (within 1 %): the value describes an uncropped camera frame,
    /// and for crops or other formats it would be wrong.
    public func focalLength35mm(of data: Data) -> Double? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        guard let value = (exif?[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.doubleValue,
              value.isFinite, value > 0 else { return nil }
        let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        guard min(width, height) > 0, abs(max(width, height) / min(width, height) - 4.0 / 3.0) <= 4.0 / 3.0 * 0.01 else { return nil }
        return value
    }

    public func pngData(_ image: CGImage) throws -> Data {
        try encode(image, type: "public.png", properties: [:])
    }

    /// Encode directly into a new export file without keeping another full PNG in memory.
    public func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { throw FlatlyCoreError.encodingFailed }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw FlatlyCoreError.encodingFailed }
    }

    /// Single-image inputs retain their original bytes. Split multi-page TIFFs into independent,
    /// full-resolution TIFF frames, so page deletion and backup don't duplicate an entire stack.
    public func sourceFrameData(_ data: Data, index: Int) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              index >= 0, index < pageCount(source: source) else { throw FlatlyCoreError.decodingFailed }
        guard pageCount(source: source) > 1 else { return data }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, "public.tiff" as CFString, 1, nil)
        else { throw FlatlyCoreError.encodingFailed }
        let properties: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]]
        CGImageDestinationAddImageFromSource(destination, source, index, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw FlatlyCoreError.encodingFailed }
        return output as Data
    }

    // MARK: - Private

    private func pageCount(source: CGImageSource) -> Int {
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return 0 }
        // Exact type match: DNG / camera RAW (TIFF-based) never splits into pages.
        return (CGImageSourceGetType(source) as String?) == "public.tiff" ? count : 1
    }

    private func decode(source: CGImageSource, index: Int, maxDimension: Int?) throws -> CGImage {
        guard index >= 0, index < CGImageSourceGetCount(source) else { throw FlatlyCoreError.decodingFailed }
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let pixelWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let pixelHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0

        if let maxDimension, maxDimension > 0, max(pixelWidth, pixelHeight) > maxDimension || pixelWidth == 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimension,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                throw FlatlyCoreError.decodingFailed
            }
            return image
        }

        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateImageAtIndex(source, index, options as CFDictionary) else {
            throw FlatlyCoreError.decodingFailed
        }
        let rawOrientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: rawOrientation) ?? .up
        return try image.applyingOrientation(orientation)
    }

    private func encode(_ image: CGImage, type: String, properties: [CFString: Any]) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type as CFString, 1, nil) else {
            throw FlatlyCoreError.encodingFailed
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw FlatlyCoreError.encodingFailed }
        return data as Data
    }
}
