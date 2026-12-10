import Foundation
import CoreGraphics
import ImageIO
import FlatlyCore

/// Source document and page identities survive reordering, document switches and cancelled pickers.
struct CollagePageRef: Identifiable, Hashable, Sendable {
    let documentID: UUID
    let id: UUID
}

struct CollageDraft: Equatable, Sendable {
    typealias Mode = CollageExporter.Mode
    typealias Transform = CollageExporter.Transform
    var mode: Mode
    private(set) var order: [CollagePageRef]
    var focused: UUID?
    var columns = 2
    var margin: CGFloat = 8
    var spacing: CGFloat = 4
    var cardSpacing: CGFloat = 15
    var adjustments: [UUID: Transform] = [:]

    init(mode: Mode, pages: [CollagePageRef]) {
        self.mode = mode
        order = []
        replace(pages)
    }

    var visible: [CollagePageRef] { mode == .idCard ? Array(order.prefix(2)) : order }
    var limit: Int { mode == .idCard ? 2 : CollageExporter.maxPages }
    var focusIndex: Int { visible.firstIndex(where: { $0.id == focused }) ?? 0 }
    var activeID: UUID? { visible.isEmpty ? nil : visible[focusIndex].id }

    mutating func replace(_ selection: [CollagePageRef]) {
        var seen = Set<UUID>()
        order = Array(selection.filter { seen.insert($0.id).inserted }.prefix(CollageExporter.maxPages))
        if !visible.contains(where: { $0.id == focused }) { focused = visible.first?.id }
        let retained = Set(order.map(\.id))
        adjustments = adjustments.filter { retained.contains($0.key) }
    }

    mutating func switchMode(_ newMode: Mode) {
        mode = newMode
        focused = activeID
    }

    mutating func move(_ offset: Int) {
        let index = focusIndex
        guard visible.indices.contains(index + offset), visible.indices.contains(index) else { return }
        focused = order[index].id
        order.swapAt(index, index + offset)
    }

    mutating func rotate() {
        guard let id = activeID else { return }
        var transform = adjustments[id] ?? Transform()
        transform.turns = (transform.turns + 1) % 4
        adjustments[id] = transform
    }

    mutating func resetPositions() {
        adjustments = adjustments.mapValues { Transform(turns: $0.turns) }
    }

    struct Placement {
        let frame: CGRect
        let transform: Transform
        let maximumScale: CGFloat
    }

    /// Start a gesture at the visible placement, including any clamping caused by a change
    /// of columns, rotation or margins. Ask the exporter for the limits as well as the result.
    func placement(for id: UUID, sizes: [CGSize], translation: CGSize = .zero,
                   magnification: CGFloat = 1, absoluteScale: CGFloat? = nil) -> Placement? {
        guard mode == .freeform, sizes.count == visible.count,
              let index = visible.firstIndex(where: { $0.id == id }),
              translation.width.isFinite, translation.height.isFinite, magnification.isFinite,
              magnification > 0, absoluteScale?.isFinite != false else { return nil }
        var options = options(for: sizes)
        guard let current = try? CollageExporter.layout(sizes: sizes, options: options) else { return nil }
        options.mode = .grid
        guard let grid = try? CollageExporter.layout(sizes: sizes, options: options) else { return nil }
        let base = grid.slots[index]
        let start = current.slots[index]
        options.mode = .freeform
        options.transforms[index].scale = 4
        guard let largest = try? CollageExporter.layout(sizes: sizes, options: options) else { return nil }
        let maximum = min(4, max(1, largest.slots[index].width / base.width))
        let requested = absoluteScale ?? (start.width / base.width * magnification)
        var edit = options.transforms[index]
        edit.scale = min(maximum, max(0.25, requested))
        edit.offsetX = (start.midX - base.midX) / grid.size.width + translation.width
        edit.offsetY = (start.midY - base.midY) / grid.size.height + translation.height
        options.transforms[index] = edit
        guard let result = try? CollageExporter.layout(sizes: sizes, options: options) else { return nil }
        let frame = result.slots[index]
        edit.offsetX = (frame.midX - base.midX) / grid.size.width
        edit.offsetY = (frame.midY - base.midY) / grid.size.height
        return Placement(frame: frame, transform: edit, maximumScale: maximum)
    }

    mutating func commitPlacement(for id: UUID, sizes: [CGSize], translation: CGSize = .zero,
                                  magnification: CGFloat = 1, absoluteScale: CGFloat? = nil) {
        guard let placement = placement(for: id, sizes: sizes, translation: translation,
                                        magnification: magnification, absoluteScale: absoluteScale) else { return }
        focused = id
        adjustments[id] = placement.transform
    }

    /// A portrait photo of a card starts landscape. The user's rotation is relative to this initial orientation.
    func options(for sizes: [CGSize]) -> CollageExporter.Options {
        let transforms = visible.enumerated().map { index, page in
            var transform = adjustments[page.id] ?? Transform()
            if mode == .idCard, sizes.indices.contains(index), sizes[index].height > sizes[index].width {
                transform.turns = (transform.turns + 1) % 4
            }
            return transform
        }
        return .init(mode: mode, columns: columns, marginMM: mode == .idCard ? 10 : margin,
                     spacingMM: mode == .idCard ? cardSpacing : spacing, transforms: transforms)
    }
}

struct CollageInput: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        let ref: CollagePageRef
        let url: URL
        let version: Int
        let rendering: Bool
    }
    let items: [Item]

    #if hasAttribute(concurrent)
    @concurrent
    #endif
    func sizes() async throws -> [CGSize] {
        try items.map { item in
            try Task.checkCancellation()
            guard !item.rendering else { throw FlatlyCoreError.processingFailed("扫描页正在更新，请稍后再导出。") }
            // Read processed files only. A full export must never silently fall back to an unedited image.
            return try ExportImageFile.size(item.url)
        }
    }

    func page(_ index: Int, _ dimension: Int) throws -> ExportPage {
        try Task.checkCancellation()
        guard items.indices.contains(index) else { throw FlatlyCoreError.decodingFailed }
        let image = try ImageCodec().decode(contentsOf: items[index].url, maxDimension: dimension)
        return ExportPage(image: image, ocr: nil)
    }

    #if hasAttribute(concurrent)
    @concurrent
    #endif
    func preview(_ layout: CollageExporter.Layout) async throws -> CGImage {
        try Task.checkCancellation()
        return try CollageExporter.preview(layout, maxPixelDimension: 1800, page: page)
    }

    #if hasAttribute(concurrent)
    @concurrent
    #endif
    func generate(_ layout: CollageExporter.Layout, url: URL, format: CollageExporter.Format,
                  compression: CompressionLevel) async throws -> MeasuredExport {
        try Task.checkCancellation()
        try CollageExporter.write(layout, to: url, format: format, compression: compression, page: page)
        try Task.checkCancellation()
        return try await MeasuredExport.measure([url])
    }
}

/// Pixel dimensions in display orientation, without decoding a full bitmap.
enum ExportImageFile {
    static func size(_ url: URL) throws -> CGSize {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw FlatlyCoreError.decodingFailed }
        let swap = (5...8).contains(props[kCGImagePropertyOrientation] as? Int ?? 1)
        return swap ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }
}
