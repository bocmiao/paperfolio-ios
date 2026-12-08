import Foundation

/// A bounded grayscale cross-check for confident Vision bands that span opposite sides of a frame.
/// It only suggests a replacement when the photo itself shows all four sides of an inset sheet.
struct PhotometricPaperOutline {
    static let maximumDimension = 256
    let pixels: [UInt8]
    let width: Int
    let height: Int

    static func shouldCheck(_ quad: Quadrilateral) -> Bool {
        let points = quad.corners
        let xs = points.map(\.x), ys = points.map(\.y)
        let frameSpan = max((xs.max() ?? 0) - (xs.min() ?? 0), (ys.max() ?? 0) - (ys.min() ?? 0))
        return quad.area < 0.5 && frameSpan > 0.90
    }

    func replacement(for observed: Quadrilateral) -> (quad: Quadrilateral, confidence: Float)? {
        guard Self.shouldCheck(observed), width >= 16, height >= 16, pixels.count == width * height,
              let threshold = luminanceThreshold() else { return nil }
        // A long receipt whose visible edges agree with the pixels keeps its Vision outline.
        guard supportedEdges(of: observed, threshold: threshold).filter({ $0 >= 0.65 }).count < 2 else { return nil }

        // For a high-contrast sheet near upright, its four extremes lie at the paper corners.
        // A second bright object in the background generally moves an extreme off the sheet.
        // The per-edge checks below then reject that outline.
        var minSum = Int.max, maxSum = Int.min, minDifference = Int.max, maxDifference = Int.min
        var tl = CGPoint.zero, tr = CGPoint.zero, br = CGPoint.zero, bl = CGPoint.zero
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                guard pixels[i] > threshold, pixels[i - 1] > threshold, pixels[i + 1] > threshold,
                      pixels[i - width] > threshold, pixels[i + width] > threshold else { continue }
                let sum = x + y, difference = x - y
                let p = CGPoint(x: x, y: y)
                if sum < minSum { minSum = sum; tl = p }
                if sum > maxSum { maxSum = sum; br = p }
                if difference > maxDifference { maxDifference = difference; tr = p }
                if difference < minDifference { minDifference = difference; bl = p }
            }
        }
        func normalized(_ p: CGPoint) -> CGPoint {
            CGPoint(x: (p.x + 0.5) / CGFloat(width), y: 1 - (p.y + 0.5) / CGFloat(height))
        }
        let outline = Quadrilateral(topLeft: normalized(tl), topRight: normalized(tr),
                                    bottomRight: normalized(br), bottomLeft: normalized(bl))
        guard outline.isConvex, outline.area >= 0.08 else { return nil }
        let support = supportedEdges(of: outline, threshold: threshold)
        guard let minimum = support.min(), minimum >= 0.8 else { return nil }
        return (outline, Float(minimum))
    }

    /// Otsu's threshold separates paper and desk without assuming a particular exposure.
    private func luminanceThreshold() -> UInt8? {
        var histogram = [Int](repeating: 0, count: 256)
        var total = 0
        for value in pixels {
            histogram[Int(value)] += 1
            total += Int(value)
        }
        var count = 0, sum = 0, bestThreshold = 0
        var maxVariance = 0.0, contrast = 0.0
        for level in 0..<255 {
            count += histogram[level]
            sum += level * histogram[level]
            let remainder = pixels.count - count
            guard count > 0, remainder > 0 else { continue }
            let gap = Double(total - sum) / Double(remainder) - Double(sum) / Double(count)
            let variance = Double(remainder) * Double(count) * gap * gap
            if variance > maxVariance {
                maxVariance = variance
                bestThreshold = level
                contrast = gap
            }
        }
        return contrast >= 32 ? UInt8(bestThreshold) : nil
    }

    /// Fraction of samples along each side that cross from bright paper to darker surroundings.
    private func supportedEdges(of quad: Quadrilateral, threshold: UInt8) -> [Double] {
        let p = quad.corners.map { CGPoint(x: $0.x * CGFloat(width), y: (1 - $0.y) * CGFloat(height)) }
        func sample(_ x: CGFloat, _ y: CGFloat) -> UInt8? {
            guard x >= 0, y >= 0, x < CGFloat(width), y < CGFloat(height) else { return nil }
            return pixels[Int(y) * width + Int(x)]
        }
        let offset = max(2, CGFloat(min(width, height)) * 0.018)
        return p.indices.map { i in
            let start = p[i], end = p[(i + 1) % p.count]
            let dx = end.x - start.x, dy = end.y - start.y
            let length = hypot(dx, dy)
            guard length > 0 else { return 0 }
            let nx = -dy / length * offset, ny = dx / length * offset
            var supported = 0
            for step in 2...14 {
                let t = CGFloat(step) / 16
                let x = start.x + t * dx, y = start.y + t * dy
                if let inner = sample(x + nx, y + ny), let outer = sample(x - nx, y - ny),
                   inner > threshold, outer <= threshold, Int(inner) - Int(outer) >= 16 {
                    supported += 1
                }
            }
            return Double(supported) / 13
        }
    }
}
