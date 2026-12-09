import Foundation

/// Vertical source coordinates for an inverse warp. Offsets for all intervening
/// rows are interpolated; the outermost image rows and columns are never cropped.
struct BookLineGeometry: Sendable {
    struct Offset: Sendable {
        let top: Double
        let bottom: Double
        func value(at y: Double) -> Double { top + (bottom - top) * y }
    }

    let columns: [Offset]
    let analysisHeight: Int

    private struct Point {
        let x: Int
        let y: Int
    }

    private struct Direction {
        let y: Double
        let slope: Double
        let strength: Double
    }

    /// Measure text direction in overlapping tiles. A cylindrical page seen in
    /// perspective has a local baseline slope that varies approximately linearly
    /// with height, even though its horizontal profile can be very asymmetric.
    static func estimate(gray: [UInt8], width: Int, height: Int) -> Self? {
        guard width >= 220, height >= 280, width <= 1500, height <= 1500,
              gray.count == width * height, height * 4 >= width * 3, height < width * 3 else { return nil }
        let step = 18, halfWidth = width * 7 / 100, halfHeight = height / 9
        var slopes = [Offset?](repeating: nil, count: step + 1)
        let mask = inkMask(gray, width: width, height: height)
        for i in 1..<step {
            if Task.isCancelled { return nil }
            let cx = (i * width) / step
            let left = max(2, cx - halfWidth), right = min(width - 2, cx + halfWidth)
            var samples: [Direction] = []
            for row in 0..<7 {
                let cy = halfHeight + (height - halfHeight * 2) * row / 6
                let y0 = max(2, cy - halfHeight), y1 = min(height - 2, cy + halfHeight)
                var ink: [Point] = []
                for y in y0..<y1 {
                    let base = y * width
                    for x in left..<right where mask[base + x] {
                        ink.append(Point(x: x - cx, y: y - y0))
                    }
                }
                if let sample = direction(ink, columns: right - left, rows: y1 - y0,
                                          midY: Double(cy) / Double(height)) {
                    samples.append(sample)
                }
            }
            slopes[i] = fit(samples)
        }
        return integrate(slopes, width: width, height: height)
    }

    // A small local contrast test, independent of paper colour. Ignore long
    // flat shadow regions and smooth illumination variation around the gutter.
    private static func inkMask(_ gray: [UInt8], width: Int, height: Int) -> [Bool] {
        let r = max(3, width / 110)
        var result = [Bool](repeating: false, count: gray.count)
        for y in r..<(height - r) {
            for x in r..<(width - r) {
                let i = y * width + x, center = Int(gray[i])
                let sum = Int(gray[i - r]) + Int(gray[i + r]) + Int(gray[i - r * width]) + Int(gray[i + r * width])
                result[i] = sum > 4 * center + max(68, center / 2)
            }
        }
        return result
    }

    /// Sweep line orientations, favouring projections with repeated bright
    /// word gaps. A single rule or an isolated graphic is insufficient.
    private static func direction(_ points: [Point], columns: Int, rows: Int, midY: Double) -> Direction? {
        guard points.count > max(36, rows * columns / 95), points.count < rows * columns / 3 else { return nil }
        let pad = columns / 2 + 5
        let bins = rows + 2 * pad
        var profile = [Int](repeating: 0, count: bins)
        var scores = [Double](repeating: 0, count: 61)
        var best = 0, bestRuns = 0
        for j in scores.indices {
            for k in profile.indices { profile[k] = 0 }
            let slope = j - 30
            for p in points {
                let pos = (p.y + pad) * 64 - slope * p.x
                let k = pos >> 6, f = pos & 63
                profile[k] += 64 - f
                profile[k + 1] += f
            }
            var energy = 0.0, runs = 0, blank = 0
            let threshold = max(96, points.count * 115 / rows)
            for k in 1..<(bins - 1) {
                let v = profile[k - 1] + 2 * profile[k] + profile[k + 1]
                energy += Double(v * v)
                if v < threshold { blank += 1 }
                else {
                    if blank >= 3 { runs += 1 }
                    blank = 0
                }
            }
            scores[j] = energy
            if energy > scores[best] || j == 0 { best = j; bestRuns = runs }
        }
        guard bestRuns >= 3, best > 0, best < scores.count - 1 else { return nil }
        let peak = scores[best]
        let average = scores.reduce(0, +) / Double(scores.count)
        let prominence = (peak - average) / max(1, peak)
        guard prominence > 0.16 else { return nil }
        let a = scores[best - 1], b = scores[best + 1]
        let adjustment = (b - a) / max(1, 2 * (2 * peak - a - b))
        return Direction(y: midY, slope: (Double(best - 30) + adjustment) / 64, strength: prominence)
    }

    /// Consensus first, then weighted least squares. Ignore illustrations and
    /// headings whose direction contradicts the surrounding lines of type.
    private static func fit(_ samples: [Direction]) -> Offset? {
        guard samples.count >= 3 else { return nil }
        var selected: [Direction] = [], bestWeight = 0.0
        for s in samples {
            for t in samples where t.y - s.y > 0.25 {
                let gradient = (t.slope - s.slope) / (t.y - s.y)
                guard abs(gradient) < 0.98 else { continue }
                let keep = samples.filter { abs($0.slope - s.slope - ($0.y - s.y) * gradient) < 0.044 }
                let weight = keep.reduce(0.0) { $0 + $1.strength }
                if weight > bestWeight { selected = keep; bestWeight = weight }
            }
        }
        guard selected.count >= 3, selected.count * 2 > samples.count,
              let first = selected.first, let last = selected.last, last.y - first.y > 0.32 else { return nil }
        let y = selected.reduce(0.0) { $0 + $1.strength * $1.y } / bestWeight
        let slope = selected.reduce(0.0) { $0 + $1.strength * $1.slope } / bestWeight
        var sum = 0.0, square = 0.0
        for d in selected {
            sum += (d.slope - slope) * (d.y - y) * d.strength
            square += (d.y - y) * (d.y - y) * d.strength
        }
        let gradient = sum / max(1e-6, square)
        return Offset(top: slope - gradient * y, bottom: slope + gradient * (1 - y))
    }

    private static func integrate(_ slopes: [Offset?], width: Int, height: Int) -> Self? {
        let reliable = slopes.indices.filter { slopes[$0] != nil }
        guard let start = reliable.first, let stop = reliable.last, stop - start >= 8,
              reliable.count >= 9, zip(reliable, reliable.dropFirst()).allSatisfy({ $1 - $0 < 4 }) else { return nil }
        let dx = Double(width) / Double(slopes.count - 1)
        var directions = [Offset](repeating: Offset(top: 0, bottom: 0), count: slopes.count)
        for (a, b) in zip(reliable, reliable.dropFirst()) {
            guard let left = slopes[a], let right = slopes[b] else { return nil }
            for j in a...b {
                let t = Double(j - a) / Double(b - a)
                directions[j] = Offset(top: left.top * (1 - t) + right.top * t,
                                       bottom: left.bottom * (1 - t) + right.bottom * t)
            }
        }
        var positions = directions
        for j in start...stop {
            let p = directions[max(start, j - 1)], m = directions[j], n = directions[min(stop, j + 1)]
            positions[j] = Offset(top: (p.top + m.top * 3 + n.top) / 5, bottom: (p.bottom + m.bottom * 3 + n.bottom) / 5)
        }
        let mid = (start + stop) / 2
        var offsets = [Offset](repeating: Offset(top: 0, bottom: 0), count: slopes.count)
        for sign in [-1, 1] {
            let end = sign < 0 ? start : stop
            var j = mid
            while j != end {
                let k = j + sign
                let delta = dx * Double(sign) * 0.5
                let before = offsets[j]
                let top = before.top + delta * (positions[j].top + positions[k].top)
                let bottom = before.bottom + delta * (positions[j].bottom + positions[k].bottom)
                offsets[k] = Offset(top: top, bottom: bottom)
                j = k
            }
        }
        let dy = Double(height)
        for j in offsets.indices where j < start || j > stop {
            let end = j < start ? start : stop
            let extensionX = dx * Double(j < start ? -1 : 1) * 0.52
            offsets[j] = Offset(top: offsets[end].top + extensionX * positions[end].top,
                                bottom: offsets[end].bottom + extensionX * positions[end].bottom)
        }
        guard offsets.allSatisfy({ max(abs($0.top), abs($0.bottom)) < dy * 0.145 && abs($0.top - $0.bottom) < dy * 0.24 })
        else { return nil }
        // A tilted but flat document has a straight baseline. Only accept a
        // measurable bow over the part of the page with actual text evidence.
        var peak = 0.0
        for y in [0.16, 0.5, 0.84] {
            let a = offsets[start].value(at: y), b = offsets[stop].value(at: y)
            for j in start...stop {
                let linear = a + (b - a) * Double(j - start) / Double(stop - start)
                peak = max(peak, abs(offsets[j].value(at: y) - linear))
            }
        }
        guard peak > Double(width) * 0.0055 else { return nil }
        return Self(columns: offsets, analysisHeight: height)
    }

    func column(at x: Int, width: Int, height: Int) -> Offset {
        let u = Double(x) * Double(columns.count - 1) / Double(width - 1)
        let i = min(columns.count - 2, Int(u))
        let t = u - Double(i), a = columns[i], b = columns[i + 1]
        let scale = Double(height) / Double(analysisHeight)
        return Offset(top: (a.top * (1 - t) + b.top * t) * scale,
                      bottom: (a.bottom * (1 - t) + b.bottom * t) * scale)
    }

    /// Keep the full page and taper the correction inside its outer margins.
    /// Limit the slope of the taper so neighbouring original rows cannot cross.
    func sourceY(_ row: Int, height: Int, shift: Offset) -> Double {
        let extent = Double(height - 1), y = Double(row)
        let top = max(0.044 * extent, abs(shift.top) * 1.9)
        let bottom = max(0.044 * extent, abs(shift.bottom) * 1.9)
        let amount = min(1, y / top, (extent - y) / bottom)
        return min(extent, max(0, y + amount * shift.value(at: y / extent)))
    }

    /// Warp in-place in narrow blocks, using a single scratch strip rather
    /// than a second full-sized image. Resample only the vertical direction.
    func apply(pixels: UnsafeMutableBufferPointer<UInt8>, width: Int, height: Int, rowBytes: Int, channels: Int) throws {
        guard width >= 2, height >= 2, channels == 1 || channels == 4,
              width <= rowBytes / channels, rowBytes > 0, pixels.count / rowBytes >= height else { return }
        let block = min(32, width)
        let stride = block * channels
        var scratch = [UInt8](repeating: 0, count: stride * height)
        for x0 in Swift.stride(from: 0, to: width, by: block) {
            try Task.checkCancellation()
            let n = min(width - x0, block)
            for y in 0..<height {
                let start = y * rowBytes + x0 * channels
                for j in 0..<(n * channels) { scratch[y * stride + j] = pixels[start + j] }
            }
            for x in 0..<n {
                let shift = column(at: x + x0, width: width, height: height)
                for y in 1..<(height - 1) {
                    let source = sourceY(y, height: height, shift: shift)
                    let row = min(height - 2, Int(source))
                    let weight = Int((source - Double(row)) * 256 + 0.5)
                    let index = row * stride + x * channels
                    let dest = y * rowBytes + (x + x0) * channels
                    for c in 0..<channels {
                        let a = Int(scratch[index + c]), b = Int(scratch[index + stride + c])
                        pixels[dest + c] = UInt8((a * (256 - weight) + b * weight + 128) >> 8)
                    }
                }
            }
        }
    }
}
