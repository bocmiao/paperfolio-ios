import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

public enum LongImageExporter {
    public static let maxWidth = 1440
    public static let maxHeight = 16_384
    public static let maxPixels = 12_000_000

    public struct PageSize: Sendable {
        public let width: Int
        public let height: Int
        public init(width: Int, height: Int) { self.width = width; self.height = height }
    }

    public struct Slot: Equatable, Sendable {
        public let top: Int
        public let height: Int
    }

    public struct Layout: Sendable {
        public let width: Int
        public let height: Int
        public let slots: [Slot]
    }

    public struct Source: Sendable {
        public let number: Int
        public let url: URL
        public init(number: Int, url: URL) { self.number = number; self.url = url }
    }

    public enum ExportError: LocalizedError {
        case noPages, invalidSize, tooLarge, cannotWrite
        case unreadable(Int)
        public var errorDescription: String? {
            switch self {
            case .noPages: "请先选择至少一页。"
            case .invalidSize: "页面尺寸无效，无法生成长图。"
            case .tooLarge: "长图超过 16,384 像素高度或 1,200 万像素。请选择较小宽度或减少页数。"
            case .cannotWrite: "无法生成 JPG 文件，请检查设备剩余空间后重试。"
            case .unreadable(let number): "无法读取第 \(number) 页的扫描成品。"
            }
        }
    }

    /// Whole-pixel stacking with each page's original aspect ratio. Check both limits before
    /// converting potentially untrusted image dimensions to Int or allocating a bitmap.
    public static func layout(width: Int, pages: [PageSize]) throws -> Layout {
        guard !pages.isEmpty else { throw ExportError.noPages }
        guard (1...maxWidth).contains(width) else { throw ExportError.invalidSize }
        let heightLimit = min(maxHeight, maxPixels / width)
        var height = 0
        var slots: [Slot] = []
        for page in pages {
            guard page.width > 0 && page.height > 0 else { throw ExportError.invalidSize }
            let scaled = max(1, (Double(page.height) / Double(page.width) * Double(width)).rounded())
            guard scaled <= Double(heightLimit - height) else { throw ExportError.tooLarge }
            let pageHeight = Int(scaled)
            slots.append(Slot(top: height, height: pageHeight))
            height += pageHeight
        }
        return Layout(width: width, height: height, slots: slots)
    }

    #if canImport(ImageIO)
    private static func open(_ page: Source) throws -> CGImageSource {
        guard let source = CGImageSourceCreateWithURL(page.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { throw ExportError.unreadable(page.number) }
        return source
    }

    private static func dimensions(of source: CGImageSource, pageNumber: Int) throws -> PageSize {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let values = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let w = (values[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (values[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
w > 0 && h > 0 else { throw ExportError.unreadable(pageNumber) }
        let orientation = (values[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation) ? PageSize(width: h, height: w) : PageSize(width: w, height: h)
    }

    #if hasAttribute(concurrent)
    @concurrent
    #endif
    public static func measure(_ sources: [Source], width: Int) async throws -> Layout {
        let sizes = try sources.map { page in
            try Task.checkCancellation()
            return try autoreleasepool { try dimensions(of: open(page), pageNumber: page.number) }
        }
        return try layout(width: width, pages: sizes)
    }

    /// Keep the original 90% JPEG quality for existing callers.
    public static func write(_ sources: [Source], width: Int, to url: URL,
                             progress: @Sendable (Int) async -> Void) async throws -> Layout {
        try await write(sources, width: width, compression: .low, to: url, progress: progress)
    }

    /// Decode only the pixels for the current strip and stream JPEG to a fresh export folder.
    /// The selected quality affects the encoding, while the separately chosen width determines layout.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    public static func write(_ sources: [Source], width: Int, compression: CompressionLevel, to url: URL,
                             progress: @Sendable (Int) async -> Void) async throws -> Layout {
        let layout = try await measure(sources, width: width)
        try Task.checkCancellation()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: width, height: layout.height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ExportError.cannotWrite }
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: layout.height))
        canvas.interpolationQuality = .high
        for (index, page) in sources.enumerated() {
            try Task.checkCancellation()
            let slot = layout.slots[index]
            try autoreleasepool {
                let source = try open(page)
                // Always downsample in ImageIO. Check the source geometry again in case a page
                // was edited between measurement and drawing.
                let current = try dimensions(of: source, pageNumber: page.number)
                let measured = try Self.layout(width: width, pages: [current])
                guard measured.height == slot.height else { throw ExportError.unreadable(page.number) }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: min(max(current.width, current.height), max(width, slot.height))
                ]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                    throw ExportError.unreadable(page.number)
                }
                canvas.draw(image, in: CGRect(x: 0, y: layout.height - slot.top - slot.height, width: width, height: slot.height))
            }
            await progress(index + 1)
        }
        try Task.checkCancellation()
        guard let combined = canvas.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ExportError.cannotWrite }
        CGImageDestinationAddImage(destination, combined, [kCGImageDestinationLossyCompressionQuality: compression.jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ExportError.cannotWrite }
        try Task.checkCancellation()
        return layout
    }
    #endif
}
