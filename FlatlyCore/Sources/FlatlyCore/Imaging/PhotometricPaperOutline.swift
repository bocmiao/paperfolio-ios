import Foundation

/// A bounded cross-check for missed sheets, inner tables and frame-spanning bands.
/// All four sides of a proposed crop must be visible against the background.
struct PhotometricPaperOutline {
    static let maximumDimension = 256
    let pixels: [UInt8]
    let width: Int
    let height: Int
    var colorContrast: [UInt8] = []

    static func shouldCheck(_ quad: Quadrilateral) -> Bool {
        // An inset table may be mistaken for the page. Larger crops already include most
        // of the photo, so avoid an extra readback on these live camera frames.
        quad.area < 0.60
    }

    private static func isFrameSpanningBand(_ quad: Quadrilateral) -> Bool {
        let points = quad.corners
        let xs = points.map(\.x), ys = points.map(\.y)
        let xSpan = (xs.max() ?? 0) - (xs.min() ?? 0), ySpan = (ys.max() ?? 0) - (ys.min() ?? 0)
        return quad.area < 0.5 && max(xSpan, ySpan) > 0.90 && min(xSpan, ySpan) < 0.55
    }

    /// A phone shadow may be the only rectangle on an already full-frame page. Require
    /// bright, textured content beyond multiple dark boundaries, not just a dark interior.
    func isShadowOnPrintedPage(_ quad: Quadrilateral) -> Bool {
        guard width >= 64, height >= 64, quad.area < 0.60 else { return false }
        let corners = quad.flippedVertically().scaled(to: CGSize(width: width, height: height)).corners
        let offset = max(4, CGFloat(min(width, height)) * 0.035)
        var printedSides = 0
        for index in corners.indices {
            let start = corners[index], end = corners[(index + 1) % 4]
            let dx = end.x - start.x, dy = end.y - start.y
            let length = hypot(dx, dy)
            guard length > 0 else { return false }
            let nx = -dy / length * offset, ny = dx / length * offset
            var darkerInside = 0, printedOutside = 0
            for step in 2...18 {
                let t = CGFloat(step) / 20
                let x = start.x + t * dx, y = start.y + t * dy
                guard let inner = sample(x + nx, y + ny), let outer = sample(x - nx, y - ny),
                      outer >= 115, Int(outer) - Int(inner) >= 45 else { continue }
                darkerInside += 1
                let outside = [sample(x - nx - 2, y - ny), sample(x - nx + 2, y - ny),
                               sample(x - nx, y - ny - 2), sample(x - nx, y - ny + 2)]
                if outside.compactMap({ $0 }).contains(where: { abs(Int($0) - Int(outer)) >= 18 }) {
                    printedOutside += 1
                }
            }
            if darkerInside >= 12, printedOutside >= 6 { printedSides += 1 }
        }
        return printedSides >= 2
    }

    private func sample(_ x: CGFloat, _ y: CGFloat) -> UInt8? {
        guard x >= 0, y >= 0, x < CGFloat(width), y < CGFloat(height) else { return nil }
        return pixels[Int(y) * width + Int(x)]
    }

    /// With pale paper on a pale surface, Vision can snap an entire edge to the image
    /// border. The opposite edge predicts a search range only. Both adjoining sides
    /// must independently show a continuous contrast step before a corner moves.
    func correctedFrameCorner(of quad: Quadrilateral) -> Quadrilateral? {
        guard min(width, height) >= 96, colorContrast.count == pixels.count else { return nil }
        var points = quad.flippedVertically().corners
        var bestScore = 0
        var best: Quadrilateral?
        for index in points.indices {
            let point = points[index]
            guard min(point.x, 1 - point.x) < 0.025, min(point.y, 1 - point.y) < 0.025 else { continue }
            let previous = points[(index + 3) % 4], next = points[(index + 1) % 4], opposite = points[(index + 2) % 4]
            for axis in [\CGPoint.x, \CGPoint.y] {
                let current = point[keyPath: axis]
                let a = previous[keyPath: axis], b = next[keyPath: axis]
                let estimate = a + b - opposite[keyPath: axis]
                guard min(abs(a - current), abs(b - current)) < 0.025,
                      (0.12...0.45).contains(abs(estimate - current)), estimate > 0, estimate < 1 else { continue }
                for step in -18...18 {
                    let position = estimate + CGFloat(step) * 0.005
                    guard position > 0.04, position < 0.96 else { continue }
                    var candidate = point
                    candidate[keyPath: axis] = position
                    let first = edgeEvidence(from: previous, to: candidate)
                    guard first >= 22 else { continue }
                    let second = edgeEvidence(from: candidate, to: next)
                    guard second >= 22, first + second > bestScore else { continue }
                    points[index] = candidate
                    let adjusted = Quadrilateral(topLeft: points[0], topRight: points[1],
                                                 bottomRight: points[2], bottomLeft: points[3]).flippedVertically()
                    points[index] = point
                    guard adjusted.isConvex, adjusted.area > quad.area * 0.68, adjusted.area < quad.area else { continue }
                    bestScore = first + second
                    best = adjusted
                }
            }
        }
        return best
    }

    private func edgeEvidence(from start: CGPoint, to end: CGPoint) -> Int {
        let dx = (end.x - start.x) * CGFloat(width), dy = (end.y - start.y) * CGFloat(height)
        let length = hypot(dx, dy)
        guard length > 0 else { return 0 }
        let nx = -dy / length * 2.5, ny = dx / length * 2.5
        var luminance = 0, chroma = 0
        for step in 2...30 {
            let t = CGFloat(step) / 32
            let x = start.x * CGFloat(width) + t * dx, y = start.y * CGFloat(height) + t * dy
            guard x >= abs(nx), y >= abs(ny), x + abs(nx) < CGFloat(width), y + abs(ny) < CGFloat(height) else { continue }
            let inner = Int(y + ny) * width + Int(x + nx), outer = Int(y - ny) * width + Int(x - nx)
            if Int(pixels[inner]) - Int(pixels[outer]) >= 4 { luminance += 1 }
            if Int(colorContrast[inner]) - Int(colorContrast[outer]) >= 4 { chroma += 1 }
        }
        return max(luminance, chroma)
    }

    func replacement(for observed: Quadrilateral?) -> (quad: Quadrilateral, confidence: Float)? {
        guard width >= 16, height >= 16, pixels.count == width * height else { return nil }
        if let observed, !Self.shouldCheck(observed) { return nil }
        var luminanceSheet: (quad: Quadrilateral, confidence: Float)?
        if let threshold = luminanceThreshold() {
            if let observed, supports(observed, threshold: threshold) { return nil }
            luminanceSheet = candidate(for: observed, threshold: threshold)
        }
        // A shadow can make white paper darker than the desk. The relative blue channel
        // still separates neutral paper from warm wood under uneven illumination.
        guard colorContrast.count == pixels.count else { return luminanceSheet }
        let color = Self(pixels: colorContrast, width: width, height: height)
        guard let threshold = color.luminanceThreshold() else { return luminanceSheet }
        if let observed, color.supports(observed, threshold: threshold) { return nil }
        guard let colorSheet = color.candidate(for: observed, threshold: threshold) else { return luminanceSheet }
        if let luminanceSheet {
            // A hard shadow can itself make a perfect rectangle. Expand only when the
            // color boundary includes the entire illuminated region.
            guard colorSheet.quad.area > 1.20 * luminanceSheet.quad.area,
                  Self.encloses(colorSheet.quad, luminanceSheet.quad) else { return luminanceSheet }
        }
        return colorSheet
    }

    /// Preserve long receipts with two visible sides even when the ends extend out of frame.
    private func supports(_ observed: Quadrilateral, threshold: UInt8) -> Bool {
        supportedEdges(of: observed, threshold: threshold).filter { $0 >= 0.65 }.count >= 2
    }

    private func candidate(for observed: Quadrilateral?, threshold: UInt8) -> (quad: Quadrilateral, confidence: Float)? {
        guard let outline = dominantSheet(threshold: threshold),
              outline.isConvex, outline.area >= 0.08 else { return nil }
        if let observed, !Self.isFrameSpanningBand(observed) {
            // An enlarged crop must contain the original selection. Never switch to a
            // different object on the desk or trim a page to a smaller bright patch.
            guard outline.area > 1.20 * observed.area, Self.encloses(outline, observed) else { return nil }
        }
        let support = supportedEdges(of: outline, threshold: threshold)
        guard let minimum = support.min(), minimum >= 0.8 else { return nil }
        return (outline, Float(minimum))
    }

    private static func encloses(_ outer: Quadrilateral, _ inner: Quadrilateral) -> Bool {
        let points = outer.corners
        return inner.corners.allSatisfy { point in
            points.indices.allSatisfy { index in
                let start = points[index], end = points[(index + 1) % points.count]
                return (end.x - start.x) * (point.y - start.y) <= (end.y - start.y) * (point.x - start.x)
            }
        }
    }

    /// Use one connected region so a reflection or a bright object in a corner cannot
    /// displace a paper corner. Two similarly sized sheets require manual selection.
    private func dominantSheet(threshold: UInt8) -> Quadrilateral? {
        var unvisited = pixels.map { $0 > threshold }
        var component = [Int]()
        var dominant = [Int]()
        var runnerUpCount = 0
        func visit(_ index: Int) {
            if unvisited[index] {
                unvisited[index] = false
                component.append(index)
            }
        }
        for seed in pixels.indices where unvisited[seed] {
            component.removeAll(keepingCapacity: true)
            visit(seed)
            var cursor = 0
            while cursor < component.count {
                let index = component[cursor]
                cursor += 1
                let x = index % width
                if x > 0 { visit(index - 1) }
                if x + 1 < width { visit(index + 1) }
                if index >= width { visit(index - width) }
                if index + width < pixels.count { visit(index + width) }
            }
            if component.count > dominant.count {
                swap(&component, &dominant)
            }
            runnerUpCount = max(runnerUpCount, component.count)
        }
        guard dominant.count >= pixels.count / 20, runnerUpCount * 4 < dominant.count * 3 else { return nil }

        // Convert pixel cells to their outside corners. Using eroded pixel centres here
        // would remove a strip of paper on all four sides at full camera resolution.
        var minSum = Int.max, maxSum = Int.min, minDifference = Int.max, maxDifference = Int.min
        var tl = CGPoint.zero, tr = CGPoint.zero, br = CGPoint.zero, bl = CGPoint.zero
        for index in dominant {
            let x = index % width, y = index / width
            let sum = x + y, difference = x - y
            if sum < minSum { minSum = sum; tl = CGPoint(x: x, y: y) }
            if sum > maxSum { maxSum = sum; br = CGPoint(x: x + 1, y: y + 1) }
            if difference > maxDifference { maxDifference = difference; tr = CGPoint(x: x + 1, y: y) }
            if difference < minDifference { minDifference = difference; bl = CGPoint(x: x, y: y + 1) }
        }
        func normalized(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x / CGFloat(width), y: 1 - p.y / CGFloat(height))
        }
        return Quadrilateral(topLeft: normalized(tl), topRight: normalized(tr),
                             bottomRight: normalized(br), bottomLeft: normalized(bl))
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

extension PhotometricPaperOutline {
    init(rgba: [UInt8], width: Int, height: Int) {
        var gray = [UInt8](repeating: 0, count: width * height)
        var color = gray
        for index in gray.indices {
            let offset = index * 4
            let red = Int(rgba[offset]), green = Int(rgba[offset + 1]), blue = Int(rgba[offset + 2])
            gray[index] = UInt8((77 * red + 150 * green + 29 * blue + 128) >> 8)
            // A small floor on the denominator avoids amplifying noise in nearly black regions.
            color[index] = UInt8(clamping: 510 * blue / (48 + red + green + blue))
        }
        self.init(pixels: gray, width: width, height: height, colorContrast: color)
    }
}
