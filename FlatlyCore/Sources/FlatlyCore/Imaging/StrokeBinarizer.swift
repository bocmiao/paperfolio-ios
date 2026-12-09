import Foundation

/// A local ink detector working on display-referred luminance. The input mask is
/// the illumination-corrected broad-ink decision, so table fills and reverse print
/// do not disappear where a text-scale window sees no contrast.
enum StrokeBinarizer {
    static func apply(luma: [UInt8], mask: inout [UInt8], width: Int, height: Int) throws {
        precondition(width > 0 && height > 0 && luma.count == mask.count && luma.count == width * height)
        // Rolling column sums keep scratch space proportional to the row width.
        // The radius covers a few strokes, not an entire paragraph.
        let radius = max(5, min(19, max(width, height) / 225))
        // A wider window distinguishes isolated paper relief from a patch of
        // interleaved strokes. Track only the initial broad-ink decisions.
        let supportRadius = radius * 3
        var counts = [Int](repeating: 0, count: width)
        for y in 0..<min(supportRadius, height) {
            for x in 0..<width where mask[y * width + x] < 128 { counts[x] += 1 }
        }
        var sums = [Int](repeating: 0, count: width)
        var squares = sums
        for y in 0..<min(radius, height) {
            for x in 0..<width {
                let v = Int(luma[y * width + x])
                sums[x] += v
                squares[x] += v * v
            }
        }
        // 0 = background, 1 = faint trace, 2 = local seed, 3 = broad-ink seed.
        for y in 0..<height {
            if y.isMultiple(of: 32) { try Task.checkCancellation() }
            let enter = (y + radius) * width, leave = (y - radius - 1) * width
            let rows = min(height, y + radius + 1) - max(0, y - radius)
            let ahead = (y + supportRadius) * width, behind = (y - supportRadius - 1) * width
            let supportRows = min(height, y + supportRadius + 1) - max(0, y - supportRadius)
            for x in 0..<width {
                // Unvisited rows still contain bilevel pixels, visited rows contain seed classes.
                if ahead < mask.count && mask[ahead + x] < 128 { counts[x] += 1 }
                if behind >= 0 && mask[behind + x] == 3 { counts[x] -= 1 }
                let a = enter < luma.count ? Int(luma[enter + x]) : 0
                let b = leave >= 0 ? Int(luma[leave + x]) : 0
                sums[x] += a - b
                squares[x] += a * a - b * b
            }
            var ink = counts.prefix(supportRadius).reduce(0, +)
            var total = 0, total2 = 0
            for x in 0..<min(radius, width) { total += sums[x]; total2 += squares[x] }
            for x in 0..<width {
                let right = x + supportRadius, left = x - supportRadius - 1
                if right < width { ink += counts[right] }
                if left >= 0 { ink -= counts[left] }
                let high = x + radius, low = x - radius - 1
                if high < width { total += sums[high]; total2 += squares[high] }
                if low >= 0 { total -= sums[low]; total2 -= squares[low] }
                let i = y * width + x
                if mask[i] < 128 { mask[i] = 3; continue }
                let n = Double((min(width, high + 1) - max(0, low + 1)) * rows)
                let mean = Double(total) / n
                let delta = mean - Double(luma[i])
                guard delta >= max(2.6, mean * 0.048) else { mask[i] = 0; continue }
                let sd = max(0, Double(total2) / n - mean * mean).squareRoot()
                // Scale the threshold with the paper level. A fixed floor rejects
                // camera noise in dark regions and the bounded deviation term
                // gives a small allowance to strokes in dense, high-contrast type.
                // Sparse, low-contrast relief on bright paper is often a crease.
                // In a text neighbourhood the stronger variance restores the
                // more sensitive threshold, including faint narrow connectors.
                let relief = max(0, min(1, (mean * 0.095 - sd) / max(1, mean * 0.06)))
                let strong = max(5.8, mean * (0.13 + 0.048 * relief)) - min(2.4, sd * 0.13)
                guard delta >= strong else { mask[i] = 1; continue }
                let area = (min(width, right + 1) - max(0, left + 1)) * supportRows
                let sparse = ink * 30 < area
                if sparse && delta < strong + mean * 0.125
                    && !thinStroke(luma, at: i, row: width, x: x, y: y, height: height) {
                    mask[i] = 1
                } else {
                    mask[i] = 2
                }
            }
        }

        // Write the final decision into bit 2. Preserve both seed bits until every
        // neighbor has been visited, so weak links cannot grow across white gaps.
        for y in 0..<height {
            if y.isMultiple(of: 64) { try Task.checkCancellation() }
            for x in 0..<width {
                let i = y * width + x
                if mask[i] == 0 { continue }
                if luma[i] >= 15,
                   isLightBoundary(luma, mask, at: i, stride: width, radius: radius,
                                   dx: min(x, width - 1 - x), dy: min(y, height - 1 - y)) {
                    continue
                }
                if mask[i] == 3 { mask[i] |= 4; continue }
                guard x > 0, y > 0, x < width - 1, y < height - 1 else {
                    if mask[i] == 2 { mask[i] |= 4 }
                    continue
                }
                let a = mask[i - width - 1] & 3, b = mask[i - width] & 3, c = mask[i - width + 1] & 3
                let d = mask[i - 1] & 3, e = mask[i + 1] & 3
                let f = mask[i + width - 1] & 3, g = mask[i + width] & 3, h = mask[i + width + 1] & 3
                if mask[i] == 2 {
                    if (a | b | c | d | e | f | g | h) >= 2 { mask[i] |= 4 }
                } else if a >= 2 && h >= 2 || b >= 2 && g >= 2 || c >= 2 && f >= 2 || d >= 2 && e >= 2 {
                    mask[i] |= 4
                } else if x >= 2 && y >= 2 && x < width - 2 && y < height - 2 {
                    // A two-pixel fade is eligible only when both pixels retain a
                    // measurable trace and ink already exists beyond both ends.
                    func links(_ p: UInt8, _ q: UInt8, _ step: Int) -> Bool {
                        (p >= 2 && q == 1 && mask[i + 2 * step] & 3 >= 2)
                            || (q >= 2 && p == 1 && mask[i - 2 * step] & 3 >= 2)
                    }
                    if links(d, e, 1) || links(b, g, width) || links(a, h, width + 1) || links(c, f, width - 1) {
                        mask[i] |= 4
                    }
                }
            }
        }
        for i in mask.indices { mask[i] = mask[i] >= 4 ? 0 : 255 }
    }

    private static func thinStroke(_ gray: [UInt8], at i: Int, row: Int, x: Int, y: Int, height: Int) -> Bool {
        let center = Int(gray[i])
        let contrast = max(6, center / 8)
        func ridge(_ step: Int) -> Bool {
            min(Int(gray[i - step]), Int(gray[i + step])) >= center + contrast
        }
        let sx = x >= 1 && x + 1 < row, sy = y >= 1 && y + 1 < height
        return sx && ridge(1) || sy && ridge(row) || sx && sy && (ridge(row - 1) || ridge(row + 1))
    }

    // A steep cast shadow raises the local mean on its dark side. Require a
    // valley across at least one orientation before turning that ramp into ink.
    // The dim side must be paper, not the inside of a solid printed band.
    private static func isLightBoundary(_ gray: [UInt8], _ flags: [UInt8], at i: Int, stride: Int,
                                        radius: Int, dx: Int, dy: Int) -> Bool {
        let center = Int(gray[i])
        func isStep(_ d: Int) -> Bool {
            let a = i - d, b = i + d
            let dark = gray[a] < gray[b] ? a : b, light = a + b - dark
            let low = Int(gray[dark]), high = Int(gray[light])
            return flags[dark] & 3 != 3 && center >= low - max(5, low / 10)
                && high - low > max(14, low / 3)
        }
        if !(dx >= radius && isStep(radius) || dy >= radius && isStep(stride * radius)) { return false }
        let threshold = center + max(4, center / 12)
        func hasStroke(_ d: Int, _ room: Int) -> Bool {
            for r in 0..<min(5, room) {
                if min(gray[i - d * (r + 1)], gray[i + d * (r + 1)]) > threshold { return true }
            }
            return false
        }
        let diagonal = min(dx, dy)
        return !(hasStroke(1, dx) || hasStroke(stride, dy)
                 || hasStroke(stride - 1, diagonal) || hasStroke(stride + 1, diagonal))
    }
}
