import CoreGraphics
import Foundation

/// Straighten horizontal lines on one page, after perspective correction and
/// before image enhancements. No OCR, text recognition or network requests.
public struct BookPageFlattener: Sendable {
    public init() {}

    /// Returns the original image instance if there is insufficient evidence
    /// of page curl. Split an open spread first so its pages are fit separately.
    public func flatten(_ image: CGImage) throws -> CGImage {
        try Task.checkCancellation()
        let w = image.width, h = image.height
        guard w >= 220, h >= 280, h * 4 >= w * 3, h < w * 3 else { return image }
        let scale = min(1, 980.0 / Double(w), 1200.0 / Double(h))
        let width = Int((Double(w) * scale).rounded()), height = Int((Double(h) * scale).rounded())
        let gray = try preview(image, width: width, height: height)
        let estimate = BookLineGeometry.estimate(gray: gray, width: width, height: height)
        try Task.checkCancellation()
        guard let curve = estimate else { return image }
        let context = try image.makeRGBAContext(width: w, height: h)
        guard let bytes = context.data else { throw FlatlyCoreError.processingFailed("无法建立书页展平画布") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let buffer = UnsafeMutableBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: context.bytesPerRow * h)
        try curve.apply(pixels: buffer, width: w, height: h, rowBytes: context.bytesPerRow, channels: 4)
        guard let page = context.makeImage() else { throw FlatlyCoreError.processingFailed("无法生成展平后的书页") }
        return page
    }

    private func preview(_ image: CGImage, width: Int, height: Int) throws -> [UInt8] {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let bytes = context.data else { throw FlatlyCoreError.processingFailed("无法分析书页文字行") }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        return withExtendedLifetime(context) {
            Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: width * height))
        }
    }
}
