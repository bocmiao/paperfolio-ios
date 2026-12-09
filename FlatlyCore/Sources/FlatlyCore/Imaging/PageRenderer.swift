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
        var settings = recipe.adjustments
        if recipe.filter == .enhanceAndSharpen || recipe.filter == .lightText {
            image = try FilterEngine().detail(image, pencil: recipe.filter == .lightText,
                                              additionalSharpness: settings.sharpness)
            settings.sharpness = .off
        } else if recipe.filter == .original, settings.shadows == .strong {
            image = try FilterEngine().removingCastShadows(image)
            settings.shadows = .off
        } else {
            image = try FilterEngine().apply(recipe.filter, to: image)
        }
        if settings != .none {
            image = try adjusted(image, settings: settings)
        }
        if !recipe.flattenBook {
            image = try ImageTransforms().rotate(image, by: recipe.rotation)
        }
        if let signature = recipe.signature {
            image = try SignatureRenderer().composite(signature, onto: image)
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
