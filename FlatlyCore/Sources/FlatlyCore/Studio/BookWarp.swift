import Foundation

/// Manual correction for a photographed double-page spread. Positive bend samples baselines that
/// droop toward the gutter; negative bend handles the reverse. Pinch restores page height there.
public struct BookCurvature: Equatable, Hashable, Sendable {
    public var bend: Double
    public var pinch: Double
    public init(bend: Double = 0, pinch: Double = 0) {
        self.bend = bend
        self.pinch = pinch
    }
    public static let flat = BookCurvature()
}

enum BookWarp {
    enum Failure: Error { case invalidInput }

    private struct Column {
        let leftByte: Int
        let rightByte: Int
        let xWeight: Int
        let influence: Double
    }

    /// Inverse-map a rectified pixel into a curled page with bilinear sampling. Both sides have
    /// separate sample bounds; even the interpolation kernel cannot read the opposite page.
    static func apply(source: UnsafeBufferPointer<UInt8>, output: UnsafeMutableBufferPointer<UInt8>,
                      width: Int, height: Int, sourceStride: Int, outputStride: Int,
                      seam: Double, curvature: BookCurvature) throws {
        guard let cut = StudioGeometry.cutColumn(width: width, seam: seam), height >= 2,
              sourceStride > 0, outputStride > 0, width <= min(sourceStride, outputStride) / 4,
              height <= source.count / sourceStride, height <= output.count / outputStride,
              curvature.bend.isFinite, curvature.pinch.isFinite, abs(curvature.bend) <= 1,
              (0...1).contains(curvature.pinch) else { throw Failure.invalidInput }

        let columns = (0..<width).map { x -> Column in
            let isLeft = x < cut
            let last = isLeft ? cut - 1 : width - 1
            let first = isLeft ? 0 : cut
            let span = Double(last - first)
            let fromSpine = Double(isLeft ? last - x : x - first)
            let t = span > 0 ? fromSpine / span : 0
            let remaining = 1 - t
            let influence = remaining * remaining * remaining
            // Printed width is compressed in the photographed inner margin.
            let horizontal = t * (1 - 0.28 * max(abs(curvature.bend), curvature.pinch) * remaining * remaining)
            let sx = min(Double(last), max(Double(first), isLeft ? Double(last) - span * horizontal : Double(first) + span * horizontal))
            let lo = Int(sx)
            return Column(leftByte: lo * 4, rightByte: min(last, lo + 1) * 4,
                          xWeight: Int(((sx - Double(lo)) * 256).rounded()), influence: influence)
        }
        let extent = Double(height - 1)
        for y in 0..<height {
            if y.isMultiple(of: 32) { try Task.checkCancellation() }
            let v = Double(y) / extent
            let bias = 0.16 * curvature.bend * 4 * v * (1 - v)
            let contraction = (0.5 - v) * 0.28 * curvature.pinch
            let offset = (bias + contraction) * extent
            for (x, c) in columns.enumerated() {
                let sy = min(extent, max(0, Double(y) + c.influence * offset))
                let upper = Int(sy)
                let top = upper * sourceStride
                let bottom = min(height - 1, upper + 1) * sourceStride
                let fy = Int(((sy - Double(upper)) * 256).rounded())
                let fx = c.xWeight
                let dest = y * outputStride + x * 4
                for channel in 0..<3 {
                    let a = Int(source[top + c.leftByte + channel]) * (256 - fx)
                          + Int(source[top + c.rightByte + channel]) * fx
                    let b = Int(source[bottom + c.leftByte + channel]) * (256 - fx)
                          + Int(source[bottom + c.rightByte + channel]) * fx
                    output[dest + channel] = UInt8((a * (256 - fy) + b * fy + 32768) >> 16)
                }
                output[dest + 3] = 255
            }
        }
    }
}
