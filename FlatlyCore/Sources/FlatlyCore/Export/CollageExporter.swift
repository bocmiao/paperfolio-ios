import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

/// A single sheet made from final edited scans. Preview, hit testing and export all use
/// the same top-left-origin rectangles in PDF points. No export reads an uncropped source.
public enum CollageExporter {
    public static let maxPages = 16
    public static let maxPixels = 12_000_000
    public static let maxEdge = 16_384
    private static let pointsPerMM: CGFloat = 72 / 25.4

    public enum Mode: String, CaseIterable, Hashable, Sendable {
        case idCard, vertical, horizontal, grid, freeform
    }

    public enum Format: String, CaseIterable, Hashable, Sendable {
        case jpeg, png, pdf
    }

    public struct Transform: Hashable, Sendable {
        /// Clockwise quarter turns on top of the scan's already-applied edits.
        public var turns: Int
        public var scale: CGFloat
        /// Fractions of the whole sheet, positive to the right and down.
        public var offsetX: CGFloat
        public var offsetY: CGFloat

        public init(turns: Int = 0, scale: CGFloat = 1, offsetX: CGFloat = 0, offsetY: CGFloat = 0) {
            self.turns = turns
            self.scale = scale
            self.offsetX = offsetX
            self.offsetY = offsetY
        }
    }

    public struct Options: Hashable, Sendable {
        public var mode: Mode
        public var columns: Int
        public var marginMM: CGFloat
        public var spacingMM: CGFloat
        public var transforms: [Transform]

        public init(mode: Mode = .idCard, columns: Int = 2, marginMM: CGFloat = 10,
                    spacingMM: CGFloat = 12, transforms: [Transform] = []) {
            self.mode = mode
            self.columns = columns
            self.marginMM = marginMM
            self.spacingMM = spacingMM
            self.transforms = transforms
        }
    }

    public struct Layout: Equatable, Sendable {
        public let size: CGSize
        public let slots: [CGRect]
        fileprivate let turns: [Int]
    }

    public enum ExportError: LocalizedError {
        case pageCount, cardCount, invalidGeometry, tooLarge, couldNotWrite
        case pageChanged(Int)
        public var errorDescription: String? {
            switch self {
            case .pageCount: "请选择 1 至 16 页进行拼图。"
            case .cardCount: "请选择证件的正面和反面，共两页。"
            case .invalidGeometry: "拼图尺寸无效，请检查页面、缩放和间距。"
            case .tooLarge: "拼图过长，请减少页数或改用网格排版。"
            case .couldNotWrite: "无法生成拼图，请检查设备剩余空间并重试。"
            case .pageChanged(let number): "第 \(number) 页的尺寸发生变化，请重新打开拼图。"
            }
        }
    }

    public static func layout(sizes: [CGSize], options: Options) throws -> Layout {
        guard (1...maxPages).contains(sizes.count) else { throw ExportError.pageCount }
        guard options.mode != .idCard || sizes.count == 2 else { throw ExportError.cardCount }
        guard (0...30).contains(options.marginMM), (0...30).contains(options.spacingMM),
              (1...4).contains(options.columns) else { throw ExportError.invalidGeometry }
        let edits = sizes.indices.map { options.transforms.indices.contains($0) ? options.transforms[$0] : Transform() }
        let turns = edits.map { ($0.turns % 4 + 4) % 4 }
        let rotated = try sizes.enumerated().map { index, size -> CGSize in
            let edit = edits[index]
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
                  (0.01...100).contains(size.width / size.height),
                  edit.scale.isFinite, edit.scale > 0, edit.offsetX.isFinite, edit.offsetY.isFinite else {
                throw ExportError.invalidGeometry
            }
            // Normalising before fitting also avoids overflow for very large source dimensions.
            let aspect = turns[index].isMultiple(of: 2) ? size.width / size.height : size.height / size.width
            return CGSize(width: aspect, height: 1)
        }
        let margin = options.marginMM * pointsPerMM
        let gap = options.spacingMM * pointsPerMM
        var sheet = CGSize(width: 210 * pointsPerMM, height: 297 * pointsPerMM)
        let inner = CGRect(origin: .zero, size: sheet).insetBy(dx: margin, dy: margin)
        var slots: [CGRect] = []

        switch options.mode {
        case .idCard:
            // The two physical card envelopes are independent of raster DPI. A loosely cropped
            // scan is letterboxed inside the envelope, never stretched or clipped to the ID ratio.
            let boxes = rotated.map { size in
                size.width >= size.height ? CGSize(width: 85.6 * pointsPerMM, height: 54 * pointsPerMM)
                    : CGSize(width: 54 * pointsPerMM, height: 85.6 * pointsPerMM)
            }
            var top = (sheet.height - boxes[0].height - boxes[1].height - gap) / 2
            for index in rotated.indices {
                let box = boxes[index]
                let frame = CGRect(x: (sheet.width - box.width) / 2, y: top, width: box.width, height: box.height)
                slots.append(fit(rotated[index], inside: frame))
                top += box.height + gap
            }
        case .vertical, .horizontal:
            let vertical = options.mode == .vertical
            let span = inner.width
            var start = margin
            for size in rotated {
                let length = vertical ? span / size.width : span * size.width
                let rect = vertical
                    ? CGRect(x: margin, y: start, width: span, height: length)
                    : CGRect(x: start, y: margin, width: length, height: span)
                slots.append(rect)
                start += length + gap
            }
            let extent = start - gap + margin
            sheet = vertical ? CGSize(width: sheet.width, height: extent) : CGSize(width: extent, height: sheet.width)
        case .grid, .freeform:
            let columns = min(options.columns, sizes.count)
            let rows = (sizes.count + columns - 1) / columns
            let w = CGFloat(columns), h = CGFloat(rows)
            // In dense grids even the largest requested gap must leave space for actual images.
            let spacing = min(gap, inner.width / (2 * w - 1), inner.height / (2 * h - 1))
            let width = (inner.width - (w - 1) * spacing) / w
            let height = (inner.height - (h - 1) * spacing) / h
            for index in rotated.indices {
                let cell = CGRect(x: margin + CGFloat(index % columns) * (width + spacing),
                                  y: margin + CGFloat(index / columns) * (height + spacing),
                                  width: width, height: height)
                var rect = fit(rotated[index], inside: cell)
                if options.mode == .freeform {
                    let edit = edits[index]
                    let scale = min(max(0.25, edit.scale), 4, inner.width / rect.width, inner.height / rect.height)
                    let newWidth = rect.width * scale, newHeight = rect.height * scale
                    let x = rect.midX + min(1, max(-1, edit.offsetX)) * sheet.width - newWidth / 2
                    let y = rect.midY + min(1, max(-1, edit.offsetY)) * sheet.height - newHeight / 2
                    rect = CGRect(x: max(margin, min(x, inner.maxX - newWidth)),
                                  y: max(margin, min(y, inner.maxY - newHeight)),
                                  width: newWidth, height: newHeight)
                }
                slots.append(rect)
            }
        }
        // Respect the interoperable 200-inch PDF page limit even for extreme photo ratios.
        guard max(sheet.width, sheet.height) <= 14_400 else { throw ExportError.tooLarge }
        return Layout(size: sheet, slots: slots, turns: turns)
    }

    private static func fit(_ source: CGSize, inside frame: CGRect) -> CGRect {
        let scale = min(frame.width / source.width, frame.height / source.height)
        let width = source.width * scale, height = source.height * scale
        return CGRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height)
    }

    /// The same pixel budget applies to previews, JPG, PNG and the flattened single-page PDF.
    static func bitmapSize(_ layout: Layout, maxPixelDimension: Int) throws -> CGSize {
        guard maxPixelDimension > 0 else { throw ExportError.invalidGeometry }
        let size = layout.size
        let scale = min(CGFloat(min(maxPixelDimension, maxEdge)) / max(size.width, size.height),
                        sqrt(CGFloat(maxPixels) / (size.width * size.height)))
        let width = max(1, (size.width * scale).rounded(.down))
        let height = max(1, (size.height * scale).rounded(.down))
        return CGSize(width: width, height: height)
    }

    #if canImport(ImageIO)
    /// The loader supplies the edited result at the requested long edge. It is called once per
    /// slot, in drawing order, and is never retained. Most scans need far fewer than 4096 pixels.
    public static func preview(_ layout: Layout, maxPixelDimension: Int = 1200,
                               page: (Int, Int) throws -> ExportPage) throws -> CGImage {
        guard (1...4096).contains(maxPixelDimension) else { throw ExportError.invalidGeometry }
        return try render(layout, maxPixelDimension: maxPixelDimension, page: page)
    }

    /// A flattened sheet keeps redactions, annotations, watermarks and stacking order identical
    /// across formats. The PDF embeds only the visible composition, with an exact point media box.
    public static func write(_ layout: Layout, to url: URL, format: Format, compression: CompressionLevel,
                             page: (Int, Int) throws -> ExportPage) throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        guard url.isFileURL, !fm.fileExists(atPath: url.path) else { throw ExportError.couldNotWrite }
        let dpi: CGFloat = switch compression {
        case .low: 300
        case .medium: 220
        case .high: 135
        }
        let edge = Int((max(layout.size.width, layout.size.height) * dpi / 72).rounded())
        let image = try render(layout, maxPixelDimension: edge, page: page)
        let staging = url.deletingLastPathComponent().appendingPathComponent(".collage-\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: staging) }
        try Task.checkCancellation()
        switch format {
        case .jpeg, .png:
            let type = format == .jpeg ? UTType.jpeg : UTType.png
            guard let output = CGImageDestinationCreateWithURL(staging as CFURL, type.identifier as CFString, 1, nil)
            else { throw ExportError.couldNotWrite }
            var properties: [CFString: Any] = [
                kCGImagePropertyDPIWidth: CGFloat(image.width) * 72 / layout.size.width,
                kCGImagePropertyDPIHeight: CGFloat(image.height) * 72 / layout.size.height
            ]
            if format == .jpeg { properties[kCGImageDestinationLossyCompressionQuality] = compression.jpegQuality }
            CGImageDestinationAddImage(output, image, properties as CFDictionary)
            guard CGImageDestinationFinalize(output) else { throw ExportError.couldNotWrite }
        case .pdf:
            try writePDF(image, size: layout.size, compression: compression, to: staging)
        }
        try Task.checkCancellation()
        guard let bytes = try staging.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
            throw ExportError.couldNotWrite
        }
        try fm.moveItem(at: staging, to: url)
    }

    private static func writePDF(_ image: CGImage, size: CGSize, compression: CompressionLevel, to url: URL) throws {
        let jpeg = try JPEGEncoding.encode(image, quality: compression.jpegQuality, progressive: true)
        try Task.checkCancellation()
        let embedded = try ExportPage.jpegImage(jpeg)
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw ExportError.couldNotWrite }
        context.beginPDFPage(nil)
        context.draw(embedded, in: box)
        context.endPDFPage()
        context.closePDF()
    }

    private static func render(_ layout: Layout, maxPixelDimension: Int,
                               page: (Int, Int) throws -> ExportPage) throws -> CGImage {
        try Task.checkCancellation()
        let size = try bitmapSize(layout, maxPixelDimension: maxPixelDimension)
        let width = Int(size.width), height = Int(size.height)
        guard width <= maxEdge, height <= maxEdge, width <= maxPixels / height,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ExportError.couldNotWrite }
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(CGRect(origin: .zero, size: size))
        canvas.interpolationQuality = .high
        let scaleX = size.width / layout.size.width, scaleY = size.height / layout.size.height
        canvas.scaleBy(x: scaleX, y: scaleY)
        for (index, slot) in layout.slots.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool {
                let needed = max(slot.width * scaleX, slot.height * scaleY).rounded(.up)
                let image = try page(index, min(4096, max(1, Int(needed)))).image
                try Task.checkCancellation()
                let turns = layout.turns[index]
                let w = turns.isMultiple(of: 2) ? slot.width : slot.height
                let h = turns.isMultiple(of: 2) ? slot.height : slot.width
                guard image.width > 0, image.height > 0, image.width <= maxEdge, image.height <= maxEdge,
                      image.width <= 24_000_000 / image.height else { throw ExportError.tooLarge }
                // A changed scan must never be silently stretched into a stale preview slot.
                // ImageIO downsampling can round the short edge by a pixel.
                let pixelsPerPoint = CGFloat(max(image.width, image.height)) / max(w, h)
                guard abs(CGFloat(image.width) - w * pixelsPerPoint) <= 2,
                      abs(CGFloat(image.height) - h * pixelsPerPoint) <= 2 else {
                    throw ExportError.pageChanged(index + 1)
                }
                canvas.saveGState()
                defer { canvas.restoreGState() }
                canvas.translateBy(x: slot.midX, y: layout.size.height - slot.midY)
                canvas.rotate(by: -CGFloat(turns) * .pi / 2)
                canvas.draw(image, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
            }
        }
        try Task.checkCancellation()
        guard let image = canvas.makeImage() else { throw ExportError.couldNotWrite }
        return image
    }
    #endif
}
