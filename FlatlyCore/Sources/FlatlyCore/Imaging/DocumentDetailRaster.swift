import Foundation

/// Refinement on paper-relative, display-encoded RGBA. The ring buffer holds the
/// *original* luminance, including rows already written back, so the result is
/// independent of scan direction. Extra storage is bounded by a few scanlines.
enum DocumentDetailRaster {
    static func apply(_ pixels: UnsafeMutableBufferPointer<UInt8>, width: Int, height: Int,
                      pencil: Bool, extra: Int, tintedStock: Bool = false) throws {
        guard width > 0, height > 0, width <= pixels.count / 4 / height else {
            throw FlatlyCoreError.invalidImage
        }
        let radius = min(7, max(2, (max(width, height) + 360) / 720))
        let diameter = 2 * radius + 1
        let amount = min(3, max(0, extra))
        let strength = (pencil ? 384 : 102) + amount * 29
        let limit = (pencil ? 42 : 22) + amount * 4
        let fine = (pencil ? 94 : 152) + amount * 26
        let gamma = pencil ? 86 : 26
        let tone = (0...255).map { y in
            // The shoulder tends to zero on white paper. Fade the gain near
            // black to avoid filling the interior of characters and numerals.
            (gamma * y * (255 - y) + 32768) >> 16
        }
        var rows = [UInt8](repeating: 0, count: width * diameter)
        var sums = [Int](repeating: 0, count: width)
        for y in 0..<height {
            if y.isMultiple(of: 32) { try Task.checkCancellation() }
            let last = min(height - 1, y + radius)
            let first = max(0, y - radius)
            if y > radius {
                let slot = (y - radius - 1) % diameter * width
                for x in 0..<width { sums[x] -= Int(rows[slot + x]) }
            }
            if y == 0 || y + radius < height {
                for incoming in (y == 0 ? 0 : last)...last {
                    let slot = incoming % diameter * width
                    for x in 0..<width {
                        let p = (incoming * width + x) * 4
                        let rgb = 54 * Int(pixels[p]) + 183 * Int(pixels[p + 1]) + 19 * Int(pixels[p + 2])
                        let value = (rgb + 128) >> 8
                        rows[slot + x] = UInt8(value)
                        sums[x] += value
                    }
                }
            }
            let upper = max(0, y - 1) % diameter * width
            let middle = y % diameter * width
            let lower = min(height - 1, y + 1) % diameter * width
            var window = sums.prefix(radius).reduce(0, +)
            for x in 0..<width {
                if x + radius < width { window += sums[x + radius] }
                if x > radius { window -= sums[x - radius - 1] }
                let p = (y * width + x) * 4
                guard pixels[p + 3] == 255 else { continue }
                let value = Int(rows[middle + x])
                let count = (min(width - 1, x + radius) - max(0, x - radius) + 1) * (last - first + 1)
                let mean = (window + count / 2) / count
                let sides = Int(rows[middle + max(0, x - 1)]) + Int(rows[middle + min(width - 1, x + 1)])
                let vertical = Int(rows[upper + x]) + Int(rows[lower + x])
                let close = (sides + vertical + 2) / 4
                let broadInk = max(0, mean - value - (pencil ? 3 : 6))
                let narrowInk = max(0, close - value - 3)
                // Only a modest lift on the bright side of an edge. This keeps
                // letter counters open without a bright outer halo on dark bands.
                let lift = min(10 + 2 * amount, max(0, value - max(close, mean) - 4) / 3)
                let ink = min(limit, (broadInk * strength + narrowInk * fine + 128) >> 8)
                let darken = tone[value] + ink - lift
                let r = Int(pixels[p]), g = Int(pixels[p + 1]), b = Int(pixels[p + 2])
                let minimum = min(r, g, b), maximum = max(r, g, b)
                if tintedStock {
                    // The input already has the photo curve. Lift mid-light stock
                    // gradually, and darken only the ink side of fine edges. Keep
                    // the same headroom in all channels, even on pale red stamps.
                    let stock = (value - 110) * value * (255 - value) / 86000
                    // Taper amplification of low-level paper grain. The small
                    // shoulder preserves highlight texture even when only the
                    // red channel is close to white on a strongly coloured seal.
                    let support = min(12, max(0, mean - value - 2))
                    let inkGain = min(26, ink * support / 12 + max(0, mean - value - 9) / 8)
                    let change = stock + lift / 2 - inkGain
                    let headroom = max(0, 240 - maximum) / 2
                    let delta = max(-minimum * 3 / 4, min(headroom, change))
                    // A small chroma adjustment follows existing red ink only.
                    // A grey stroke crossing the seal must stay grey.
                    let red = max(0, r - max(g, b) - 16)
                    let deepen = min((minimum + delta) / 4, min(10, red / 5))
                    pixels[p] = UInt8(r + delta)
                    pixels[p + 1] = UInt8(g + delta - deepen)
                    pixels[p + 2] = UInt8(b + delta - deepen)
                    continue
                }
                // Move channels together to protect the hue of stamps and marks.
                let weight = max(56, 256 - 2 * (maximum - minimum))
                let shift = min(minimum, value * 3 / 5, max(maximum - 255, darken * weight / 256))
                // Lift blank paper only when local measurements do not support
                // a mark. A gradual transition leaves faint graphite grey.
                let flat = max(0, 15 - max(mean - value, close - value))
                let neutral = max(0, min(16, 36 - (maximum - minimum)))
                let pale = min(24, max(0, value - (pencil ? 216 : 224)))
                let white = min(256, (flat * neutral * pale) / (pencil ? 18 : 20))
                for channel in p..<(p + 3) {
                    let adjusted = Int(pixels[channel]) - shift
                    pixels[channel] = UInt8(adjusted + ((255 - adjusted) * white + 128) / 256)
                }
            }
        }
    }
}
