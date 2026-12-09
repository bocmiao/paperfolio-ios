import Foundation

/// Correct only the illumination field. All first-order detail, including fine
/// text crossing a shadow or crease, comes from the untouched, full-size page.
enum PaperLightField {
    static func refine(_ base: inout [Float], detail: [Float], width: Int, height: Int) throws {
        guard width > 8, height > 8, base.count == detail.count,
              base.count == width * height * 4 else { return }
        let n = width * height
        var light = [Float](repeating: 0, count: n)
        var paper = light
        for i in 0..<n {
            let j = i * 4
            light[i] = detail[j] * 0.2126 + detail[j+1] * 0.7152 + detail[j+2] * 0.0722
            paper[i] = base[j] * 0.2126 + base[j+1] * 0.7152 + base[j+2] * 0.0722
        }
        let span = max(5, max(width, height) / 70)
        let near = max(2, span / 3)
        for y in 0..<height {
            if y % 32 == 0 { try Task.checkCancellation() }
            let row = y * width
            let top = max(0, y - span) * width, bottom = min(height - 1, y + span) * width
            let up = max(0, y - near) * width, down = min(height - 1, y + near) * width
            for x in 0..<width {
                let i = row + x, j = i * 4
                let target = light[i], current = paper[i]
                // A lower local white brightens shadow residue. The opposite
                // direction could darken already clean paper or exaggerate noise.
                guard current > 0.002, target > 0.004, target < current * 0.973 else { continue }
                let a = row + max(0, x - span), b = row + min(width - 1, x + span)
                let c = top + x, d = bottom + x
                let lo = min(paper[a], paper[b], paper[c], paper[d])
                let hi = max(paper[a], paper[b], paper[c], paper[d])
                let flank = min(light[row + max(0, x - near)], light[row + min(width - 1, x + near)],
                                light[up + x], light[down + x])
                let ratio = target / current
                let r = detail[j] / max(0.001, base[j])
                let g = detail[j+1] / max(0.001, base[j+1])
                let bRatio = detail[j+2] / max(0.001, base[j+2])
                let chroma = (max(r, g, bRatio) - min(r, g, bRatio)) / max(0.001, max(r, g, bRatio))
                // Dark panels are surrounded by brighter paper. A shadow has
                // support on one side; smooth fold valleys are usually shallower.
                let edge = ramp((hi - lo) / max(0.001, hi), 0.10, 0.38)
                    * ramp(target / max(0.001, lo), 0.45, 0.94)
                let shallow = ramp(ratio, 0.49, 0.75)
                let neutral = 1 - ramp(chroma, 0.19 + 0.16 * edge, 0.45 + 0.20 * edge)
                let support = ramp(target / max(flank, 0.001), 0.54, 0.86)
                let weight = max(edge, shallow) * neutral * support * ramp(1 - ratio, 0.027, 0.095)
                guard weight > 0.01 else { continue }
                for channel in 0..<3 {
                    let v = base[j + channel]
                    let candidate = max(v * 0.06, detail[j + channel])
                    base[j + channel] = v + weight * 0.965 * (candidate - v)
                }
            }
        }
    }

    private static func ramp(_ v: Float, _ a: Float, _ b: Float) -> Float {
        let t = min(1, max(0, (v - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
