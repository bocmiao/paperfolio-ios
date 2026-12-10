import Foundation
import CoreGraphics
import CryptoKit
import FlatlyCore

enum StudioMode: String, CaseIterable, Sendable {
    case book = "书籍"
    case rotate = "旋转"
    case worksheet = "试卷"
    case redact = "遮敏"
}

/// Use the cropped, rotated page dimensions. Retain explicit choices by ID, never by position.
struct StudioBookLayout: Sendable {
    private var overrides: [UUID: Bool] = [:]

    private func defaultsToWhole(_ page: ScanPage) -> Bool {
        // An older scan may have no recorded dimensions. Never guess a cut in that case.
        page.heightPx <= 0 || page.widthPx <= page.heightPx
    }

    func keepsWhole(_ page: ScanPage) -> Bool {
        overrides[page.id] ?? defaultsToWhole(page)
    }

    mutating func setWhole(_ keep: Bool, for page: ScanPage) {
        overrides[page.id] = keep == defaultsToWhole(page) ? nil : keep
    }

    func outputCount(for pages: [ScanPage]) -> Int {
        pages.reduce(0) { $0 + (keepsWhole($1) ? 1 : 2) }
    }
}

enum StudioComparison: String, CaseIterable, Sendable {
    case result = "处理效果"
    case input = "处理前"
    case original = "来源原图"

    func storedImage(for pageID: UUID, in store: PageImageStore) -> PageImageStore.Kind? {
        switch self {
        case .result: nil
        case .input: .processed
        case .original:
            // Imported photos may retain the full frame. VisionKit supplies an already cropped scan.
            store.exists(for: pageID, kind: .source) ? .source : .original
        }
    }
}

struct StudioInput: Sendable {
    let id: UUID
    let pageNumber: Int
    let recipe: PageRenderRecipe
    let seam: Double
    let keepWhole: Bool
    let regions: [CGRect]
    let maskedImageDigest: Data?
}

struct StudioPreview: Sendable {
    let image: CGImage
    var digest: Data? = nil
}

struct StudioOperation: Sendable {
    let mode: StudioMode
    let ink: WorksheetInk
    let rotation: Rotation
    let rightFirst: Bool
    let curvature: BookCurvature
    var automaticCurve = false
}

struct StudioPageService: Sendable {
    let processor: ScanProcessor

    func suggestGutter(pageID: UUID) async throws -> Double? {
        let image = try await processor.loadImage(pageID: pageID, kind: .processed, maxDimension: 480)
        return try PageStudioRenderer().gutterSuggestion(image)
    }

    /// Renders from the page as seen in the editor. For colour separation we restore colour
    /// from the stored original while preserving its crop, rotation and signature.
    func base(_ page: StudioInput, mode: StudioMode, limit: Int?) async throws -> CGImage {
        if mode == .worksheet {
            var recipe = page.recipe
            recipe.filter = .original
            recipe.adjustments = .none
            let original = try await processor.loadImage(pageID: page.id, kind: .original, maxDimension: limit)
            return try PageRenderer().render(original, recipe: recipe)
        }
        return try await processor.loadImage(pageID: page.id, kind: .processed, maxDimension: limit)
    }

    func preview(_ page: StudioInput, operation: StudioOperation, comparison: StudioComparison) async throws -> StudioPreview {
        if let kind = comparison.storedImage(for: page.id, in: processor.imageStore) {
            return StudioPreview(image: try await processor.loadImage(pageID: page.id, kind: kind, maxDimension: 1400))
        }
        if operation.mode == .redact {
            let data = try processor.imageStore.read(for: page.id, kind: .processed)
            return StudioPreview(image: try ImageCodec().decode(data, maxDimension: 1400),
                                 digest: Data(SHA256.hash(data: data)))
        }
        let autoBook = operation.mode == .book && operation.automaticCurve && !(page.keepWhole && page.recipe.flattenBook)
        let image = try await base(page, mode: operation.mode, limit: autoBook ? nil : 1400)
        try Task.checkCancellation()
        switch operation.mode {
        case .worksheet:
            return StudioPreview(image: try PageStudioRenderer().worksheet(image, ink: operation.ink, erasures: []))
        case .rotate:
            return StudioPreview(image: try ImageTransforms().rotate(image, by: operation.rotation))
        case .book:
            if autoBook {
                let flat = try PageStudioRenderer().automaticallyFlatten(image, seam: page.keepWhole ? nil : page.seam)
                return StudioPreview(image: try ImageTransforms().resized(flat, maxDimension: 1400))
            }
            if page.keepWhole { return StudioPreview(image: image) }
            return StudioPreview(image: try PageStudioRenderer().flattenSpread(image, seam: page.seam, curvature: operation.curvature))
        case .redact:
            return StudioPreview(image: image)
        }
    }

    func prepare(_ page: StudioInput, operation: StudioOperation) async throws -> [ScanProcessor.PreparedPage] {
        let image = try await base(page, mode: operation.mode, limit: nil)
        try Task.checkCancellation()
        let renderer = PageStudioRenderer()
        let images: [CGImage]
        switch operation.mode {
        case .book:
            if operation.automaticCurve && !(page.keepWhole && page.recipe.flattenBook) {
                let leaves = page.keepWhole ? [image] : try renderer.split(image, seam: page.seam, rightFirst: operation.rightFirst)
                images = try leaves.map { try BookPageFlattener().flatten($0) }
            } else if page.keepWhole {
                images = [image]
            } else {
                let flat = try renderer.flattenSpread(image, seam: page.seam, curvature: operation.curvature)
                images = try renderer.split(flat, seam: page.seam, rightFirst: operation.rightFirst)
            }
        case .rotate:
            images = [try ImageTransforms().rotate(image, by: operation.rotation)]
        case .worksheet:
            images = [try renderer.worksheet(image, ink: operation.ink, erasures: page.regions)]
        case .redact:
            throw FlatlyCoreError.processingFailed("Redacted pages must use the image-only export")
        }
        var prepared: [ScanProcessor.PreparedPage] = []
        do {
            for output in images {
                try Task.checkCancellation()
                prepared.append(try await processor.preparePage(correctedImage: output, recipe: .init(filter: .original)))
            }
            return prepared
        } catch {
            for page in prepared { await processor.discardStagedImport(pageID: page.id) }
            throw error
        }
    }

    func writeRedactions(_ pages: [StudioInput], documentID: UUID, resolution: PNGExportResolution = .original) async throws -> [URL] {
        let directory = try ScanProcessor.makeExportDirectory(for: documentID)
        var result: [URL] = []
        do {
            for page in pages {
                try Task.checkCancellation()
                let source = try processor.imageStore.read(for: page.id, kind: .processed)
                guard let digest = page.maskedImageDigest, digest == Data(SHA256.hash(data: source)) else {
                    throw FlatlyCoreError.processingFailed("第\(page.pageNumber)页已更改，请重新核对遮盖区域。")
                }
                let image = try ImageCodec().decode(source)
                let data = try PageStudioRenderer().redactedPNG(image, masks: page.regions, maxDimension: resolution.maxPixelDimension)
                let url = directory.appendingPathComponent("遮敏副本-第\(page.pageNumber)页.png")
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                result.append(url)
            }
            try Task.checkCancellation()
            return result
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}
