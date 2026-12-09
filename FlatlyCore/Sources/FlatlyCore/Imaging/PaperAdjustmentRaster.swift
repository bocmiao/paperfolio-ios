import Foundation

public enum AdjustmentStrength: Int, Codable, CaseIterable, Sendable {
    case off, light, standard, strong
}

public struct PageAdjustments: Hashable, Codable, Sendable {
    public var brightness: AdjustmentStrength = .off
    public var shadows: AdjustmentStrength = .off
    public var contrast: AdjustmentStrength = .off
    public var sharpness: AdjustmentStrength = .off
    public init() {}
    public static let none = Self()
}

/// Operates on opaque, display-encoded RGBA. A no-op returns without touching any byte.
enum PaperAdjustmentRaster {
    static func apply(_ settings: PageAdjustments, pixels: UnsafeMutableBufferPointer<UInt8>,
                      width: Int, height: Int, rowBytes: Int) throws {
        guard settings != .none else { return }
        guard width > 0, height > 0, rowBytes > 0, width <= rowBytes / 4, height <= pixels.count / rowBytes
        else { throw FlatlyCoreError.invalidImage }

        let lift = [0.0, 0.085, 0.16, 0.24][settings.brightness.rawValue]
        let contrast = [0.0, 0.28, 0.53, 0.78][settings.contrast.rawValue]
        let tone = (0..<256).map { value -> Int in
            let x = Double(value) / 255
            let bright = x + lift * 4 * x * (1 - x)
            let curved = bright + contrast * (2 * bright - 1) * bright * (1 - bright)
            return min(255, max(0, Int((curved * 255).rounded())))
        }
        let field = settings.shadows == .off ? nil : try Illumination(
            rgba: pixels, width: width, height: height, rowBytes: rowBytes, strength: settings.shadows)
        var luma = [UInt8]()
        if settings.sharpness != .off {
            luma = [UInt8](repeating: 0, count: width * height)
            for y in 0..<height {
                if y.isMultiple(of: 32) { try Task.checkCancellation() }
                for x in 0..<width { luma[y * width + x] = UInt8(lightness(pixels, at: y * rowBytes + x * 4)) }
            }
        }
        let radius = max(1, Int((Double(max(width, height)) / 1450).rounded()))
        let amount = [0, 110, 205, 305][settings.sharpness.rawValue]
        let bound = [0, 12, 23, 36][settings.sharpness.rawValue]
        for y in 0..<height {
            if y.isMultiple(of: 24) { try Task.checkCancellation() }
            let gains = field?.row(y)
            let upper = max(0, y - radius) * width
            let lower = min(height - 1, y + radius) * width
            for x in 0..<width {
                let i = y * width + x
                let offset = y * rowBytes + x * 4
                var detail = 0
                if !luma.isEmpty {
                    let neighbours = Int(luma[upper + x]) + Int(luma[lower + x])
                        + Int(luma[y * width + max(0, x - radius)]) + Int(luma[y * width + min(width - 1, x + radius)])
                    let residual = Int(luma[i]) - (neighbours + 2) / 4
                    // Only boost detail that clears the paper-noise floor. A gradual onset
                    // avoids giving faint JPEG ringing the same treatment as a pen stroke.
                    let magnitude = max(0, abs(residual) - 3)
                    let enhancement = min(bound, (magnitude * amount + 128) / 256)
                    detail = residual < 0 ? -enhancement : enhancement
                }
                var gain = gains?[x] ?? 256
                if gain > 256 {
                    let peak = max(pixels[offset], pixels[offset + 1], pixels[offset + 2])
                    // Limit all channels together when saturated ink reaches the display gamut.
                    gain = min(gain, 255 * 256 / max(1, Int(peak)))
                }
                for channel in 0..<3 {
                    let value = min(255, (Int(pixels[offset + channel]) * gain + 128) >> 8)
                    pixels[offset + channel] = UInt8(clamping: tone[value] + detail)
                }
            }
        }
    }

    private static func lightness(_ pixels: UnsafeMutableBufferPointer<UInt8>, at i: Int) -> Int {
        (54 * Int(pixels[i]) + 183 * Int(pixels[i + 1]) + 19 * Int(pixels[i + 2]) + 128) >> 8
    }

    /// Estimates paper brightness on connected neutral tiles. A single interpolated gain
    /// lifts each RGB triplet, retaining the local ink-to-paper ratio.
    private struct Illumination {
        let columns: Int, rows: Int, width: Int, height: Int
        let gains: [Int]
        let xSamples: [(Int, Int, Int)]

        init(rgba: UnsafeMutableBufferPointer<UInt8>, width: Int, height: Int, rowBytes: Int, strength: AdjustmentStrength) throws {
            self.width = width
            self.height = height
            let side = max(4, (max(width, height) + 55) / 56)
            let columns = max(1, (width + side - 1) / side), rows = max(1, (height + side - 1) / side)
            self.columns = columns
            self.rows = rows
            var estimates = [Int?](repeating: nil, count: columns * rows)
            for row in 0..<rows {
                try Task.checkCancellation()
                for col in 0..<columns {
                    estimates[row * columns + col] = Self.paperLevel(rgba, stride: rowBytes,
                        x: (col * width / columns)..<((col + 1) * width / columns),
                        y: (row * height / rows)..<((row + 1) * height / rows))
                }
            }
            let sorted = estimates.compactMap { $0 }.sorted()
            let reference = sorted.isEmpty ? 0 : sorted[(sorted.count - 1) * 97 / 100]

            // A dark grey illustration can be as neutral as paper. Only grow an illumination
            // field into tiles connected to light paper by gradual changes in brightness.
            var trusted = [Bool](repeating: false, count: estimates.count)
            var queue: [Int] = []
            for i in estimates.indices where (estimates[i] ?? -255) >= reference - 7 {
                trusted[i] = true
                queue.append(i)
            }
            var head = 0
            while head < queue.count {
                let i = queue[head], row = i / columns, col = i % columns
                head += 1
                guard let level = estimates[i] else { continue }
                for y in max(0, row - 1)...min(rows - 1, row + 1) {
                    for x in max(0, col - 1)...min(columns - 1, col + 1) {
                        let j = y * columns + x
                        guard !trusted[j], let adjacent = estimates[j],
                              abs(adjacent - level) <= max(18, max(adjacent, level) / 7) else { continue }
                        trusted[j] = true
                        queue.append(j)
                    }
                }
            }
            let fraction = [0.0, 0.54, 0.93, 1.0][strength.rawValue]
            let ceiling = [1.0, 2.05, 3.35, 4.0][strength.rawValue]
            var solved = [Int?](repeating: nil, count: estimates.count)
            for i in estimates.indices where trusted[i] {
                guard let center = estimates[i] else { continue }
                let row = i / columns, col = i % columns
                var total = 8 * center, weights = 8
                for y in max(0, row - 1)...min(rows - 1, row + 1) {
                    for x in max(0, col - 1)...min(columns - 1, col + 1) {
                        let j = y * columns + x
                        guard j != i, trusted[j], let other = estimates[j], abs(other - center) <= 30 else { continue }
                        total += other
                        weights += 1
                    }
                }
                let base = Double(total) / Double(weights)
                let gain = min(ceiling, max(1, Double(reference) / max(1, base)))
                solved[i] = Int((256 * (1 + fraction * (gain - 1))).rounded())
            }
            self.gains = try Self.fillFromPaper(solved, width: columns, height: rows)
            self.xSamples = (0..<width).map { Self.sample($0, length: width, cells: columns) }
        }

        /// Printed colours and hard-edged dark areas never supply their own paper level.
        /// Extend the surrounding exposure field smoothly through them to avoid bright rims
        /// around an otherwise untouched graphic. With too little confirmed paper, abstain.
        private static func fillFromPaper(_ anchors: [Int?], width: Int, height: Int) throws -> [Int] {
            let unknown = anchors.indices.filter { anchors[$0] == nil }
            var frontier = anchors.indices.filter { anchors[$0] != nil }
            guard !frontier.isEmpty, frontier.count * 8 >= anchors.count else {
                return [Int](repeating: 256, count: anchors.count)
            }
            var field = anchors.map { Double($0 ?? 0) }
            var head = 0
            while head < frontier.count {
                let i = frontier[head], x = i % width, y = i / width
                head += 1
                let neighbours = [y * width + max(0, x - 1), y * width + min(width - 1, x + 1),
                                  max(0, y - 1) * width + x, min(height - 1, y + 1) * width + x]
                for next in neighbours where field[next] == 0 {
                    field[next] = field[i]
                    frontier.append(next)
                }
            }
            if !unknown.isEmpty {
                for iteration in 0..<64 {
                    if iteration.isMultiple(of: 8) { try Task.checkCancellation() }
                    var largestChange = 0.0
                    for i in unknown {
                        let x = i % width, y = i / width
                        let horizontal = field[y * width + max(0, x - 1)] + field[y * width + min(width - 1, x + 1)]
                        let vertical = field[max(0, y - 1) * width + x] + field[min(height - 1, y + 1) * width + x]
                        let average = (horizontal + vertical) / 4
                        largestChange = max(largestChange, abs(field[i] - average))
                        field[i] = average
                    }
                    if largestChange < 0.08 { break }
                }
            }
            return field.map { Int($0.rounded()) }
        }

        private static func paperLevel(_ rgba: UnsafeMutableBufferPointer<UInt8>, stride rowBytes: Int,
                                       x xs: Range<Int>, y ys: Range<Int>) -> Int? {
            let step = max(1, max(xs.count, ys.count) / 18)
            var histogram = [Int](repeating: 0, count: 256)
            var neutral = 0, total = 0
            for y in stride(from: ys.lowerBound, to: ys.upperBound, by: step) {
                for x in stride(from: xs.lowerBound, to: xs.upperBound, by: step) {
                    let i = y * rowBytes + x * 4
                    let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
                    let luminance = PaperAdjustmentRaster.lightness(rgba, at: i)
                    total += 1
                    if luminance >= 33 && max(r, g, b) - min(r, g, b) <= max(15, luminance / 6) {
                        neutral += 1
                        histogram[luminance] += 1
                    }
                }
            }
            guard neutral > 0 && neutral * 100 >= total * 43 else { return nil }
            var accumulated = 0, level = 0
            for value in histogram.indices {
                accumulated += histogram[value]
                if level == 0 && accumulated * 100 >= neutral * 60 { level = value }
                if accumulated * 100 >= neutral * 88 {
                    return value - level <= max(17, level / 6) ? level : nil
                }
            }
            return nil
        }

        private static func sample(_ value: Int, length: Int, cells: Int) -> (Int, Int, Int) {
            let point = max(0, min(Double(cells - 1), (Double(value) + 0.5) * Double(cells) / Double(length) - 0.5))
            let first = Int(point)
            return (first, min(first + 1, cells - 1), Int(((point - Double(first)) * 256).rounded()))
        }

        func row(_ y: Int) -> [Int] {
            let (upper, lower, dy) = Self.sample(y, length: height, cells: rows)
            return xSamples.map { left, right, dx in
                let a = gains[upper * columns + left] * (256 - dx) + gains[upper * columns + right] * dx
                let b = gains[lower * columns + left] * (256 - dx) + gains[lower * columns + right] * dx
                return (a * (256 - dy) + b * dy + 32768) >> 16
            }
        }
    }
}
