import Foundation

/// Suggests a near-vertical shadow between two pages. An ambiguous pair of dark rules, a flat
/// blank sheet, or a portrait page gets no proposed position.
enum BookGutter {
    static func suggestion(source: UnsafeBufferPointer<UInt8>, width: Int, height: Int, stride: Int) -> Double? {
        guard width >= 80, height >= 50, Double(width) > Double(height) * 1.05,
              stride >= 4 * width, height <= source.count / stride else { return nil }
        let flank = max(4, width / 35)
        let radius = max(1, width / 400)
        let central = (Int(Double(width) * 0.28))...(Int(Double(width) * 0.72))
        func luminance(x: Int, y: Int) -> Int {
            var sum = 0
            for i in (x - radius)...(x + radius) {
                let n = y * stride + i * 4
                sum += (54 * Int(source[n]) + 183 * Int(source[n + 1]) + 19 * Int(source[n + 2])) / 256
            }
            return sum / (2 * radius + 1)
        }
        var candidates: [(x: Int, score: Int)] = []
        for x in central {
            var contrast: [Int] = []
            for row in 0..<27 {
                let y = height / 8 + row * (3 * height / 4) / 26
                let a = luminance(x: x - flank, y: y), b = luminance(x: x + flank, y: y)
                contrast.append(min(a, b) - luminance(x: x, y: y))
            }
            contrast.sort()
            // At least 75% of sampled rows need a darker middle than both neighboring regions.
            candidates.append((x, contrast[6]))
        }
        guard let best = candidates.max(by: { $0.score < $1.score }), best.score >= 12 else { return nil }
        let competing = candidates.filter { abs($0.x - best.x) > flank * 2 }.map(\.score).max() ?? 0
        guard best.score > max(0, competing) + 7 else { return nil }
        // Weighted centre of the contiguous shadow, for a wide gutter that has a flat centre.
        let threshold = max(9, Int(Double(best.score) * 0.65))
        var left = best.x, right = best.x
        while left > central.lowerBound && candidates[left - 1 - central.lowerBound].score >= threshold { left -= 1 }
        while right < central.upperBound && candidates[right + 1 - central.lowerBound].score >= threshold { right += 1 }
        var weightedX = 0.0, sum = 0.0
        for x in left...right {
            let weight = Double(candidates[x - central.lowerBound].score)
            weightedX += (Double(x) + 0.5) * weight
            sum += weight
        }
        return weightedX / (sum * Double(width))
    }
}
