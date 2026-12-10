import Foundation
import CoreGraphics

/// Crop first and sign last. Book pages need their reading orientation before fitting lines.
public struct PageRenderer: Sendable {
    public init() {}

    /// Applies `recipe` to the stored original page image.
    public func render(_ original: CGImage, recipe: PageRenderRecipe) throws -> CGImage {
        var image = original
        if let cropRect = recipe.cropRect, !Self.isFullRect(cropRect) {
            image = try ImageTransforms().crop(image, to: cropRect)
        }
        if recipe.flattenBook {
            image = try ImageTransforms().rotate(image, by: recipe.rotation)
            image = try BookPageFlattener().flatten(image)
        }
        let rotation = recipe.flattenBook ? Rotation.none : recipe.rotation
        let source = image
        if Self.needsPhotoAnalysis(recipe.filter, recipe.adjustments) {
            let coverage = try PhotographicTreatment.analyse(source, rotation: rotation)
            image = try treated(source, recipe: recipe, coverage: coverage)
        } else {
            image = try paper(source, recipe: recipe)
        }
        image = try ImageTransforms().rotate(image, by: rotation)
        if let signature = recipe.signature {
            image = try SignatureRenderer().composite(signature, onto: image)
        }
        return image
    }

    private static func needsPhotoAnalysis(_ filter: ScanFilter, _ settings: PageAdjustments) -> Bool {
        // Never bring colour back into binary output. An untouched scan requires
        // neither a second bitmap nor any content analysis.
        filter != .blackAndWhite && (filter != .original || settings != .none)
    }

    private func treated(_ source: CGImage, recipe: PageRenderRecipe, coverage: PhotoCoverage) throws -> CGImage {
        try PhotographicTreatment.render(source: source, filter: recipe.filter, adjustments: recipe.adjustments,
                                        coverage: coverage) { try paper(source, recipe: recipe) }
    }

    /// The filter strip has one source and up to six treatments. The analysis is
    /// shared only for that immutable crop and orientation, never across pages.
    public struct FilterPreview: Sendable {
        private let source: CGImage
        private let rotation: Rotation
        private let coverage: PhotoCoverage
        public init(source: CGImage, rotation: Rotation) throws {
            self.source = source
            self.rotation = rotation
            coverage = try PhotographicTreatment.analyse(source, rotation: rotation)
        }
        public func render(filter: ScanFilter, adjustments: PageAdjustments) throws -> CGImage {
            let recipe = PageRenderRecipe(filter: filter, adjustments: adjustments)
            let mask = PageRenderer.needsPhotoAnalysis(filter, adjustments) ? coverage : .document
            let image = try PageRenderer().treated(source, recipe: recipe, coverage: mask)
            return try ImageTransforms().rotate(image, by: rotation)
        }
    }

    private func paper(_ source: CGImage, recipe: PageRenderRecipe) throws -> CGImage {
        var image = source
        var settings = recipe.adjustments
        if recipe.filter == .enhanceAndSharpen || recipe.filter == .lightText {
            image = try FilterEngine().detail(image, pencil: recipe.filter == .lightText,
                                              additionalSharpness: settings.sharpness)
            settings.sharpness = .off
        } else if recipe.filter == .original, settings.shadows == .strong {
            image = try FilterEngine().removingCastShadows(image)
            settings.shadows = .off
        } else {
            image = try FilterEngine().applyToPaper(recipe.filter, to: image)
        }
        if settings != .none {
            image = try adjusted(image, settings: settings)
        }
        return image
    }

    private func adjusted(_ image: CGImage, settings: PageAdjustments) throws -> CGImage {
        let width = image.width, height = image.height
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: image.rgbOutputColorSpace, bitmapInfo: format), let data = ctx.data
        else { throw FlatlyCoreError.processingFailed("无法创建图像调整画布") }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        let pixels = UnsafeMutableBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: ctx.bytesPerRow * height)
        try PaperAdjustmentRaster.apply(settings, pixels: pixels, width: width, height: height, rowBytes: ctx.bytesPerRow)
        guard let result = ctx.makeImage() else { throw FlatlyCoreError.processingFailed("无法生成调整后的页面") }
        return result
    }

    private static func isFullRect(_ rect: CGRect) -> Bool {
        let r = rect.standardized
        let eps: CGFloat = 1e-4
        return r.minX <= eps && r.minY <= eps && r.maxX >= 1 - eps && r.maxY >= 1 - eps
    }
}
