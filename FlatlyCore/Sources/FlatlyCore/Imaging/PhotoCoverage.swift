import Foundation

/// Analyses the untouched, top-row-first sRGB thumbnail. This is a content mask,
/// not a skin-colour model: all hues and all complexions use the same tests.
/// A soft mask is retained only during rendering. It contains no image pixels.
struct PhotoCoverage: Sendable {
    enum Kind: Sendable, Equatable { case document, mixed, photograph }
    let kind: Kind
    let width: Int
    let height: Int
    let mask: [UInt8]
    static let document = PhotoCoverage(kind: .document, width: 0, height: 0, mask: [])
    static let photograph = PhotoCoverage(kind: .photograph, width: 0, height: 0, mask: [])

    /// Face rectangles, when available, are upright normalized bounds converted
    /// to the *unrotated* thumbnail's top-left coordinate system.
    static func analyse(_ rgba: UnsafeBufferPointer<UInt8>, width: Int, height: Int,
                        rowBytes: Int, faces: [CGRect]) throws -> PhotoCoverage {
        guard width >= 12, height >= 12, width <= 256, height <= 256,
              rowBytes >= width * 4, height <= rgba.count / rowBytes else { return .document }
        let side = 8, cols = (width + side - 1) / side, rows = (height + side - 1) / side
        let n = width * height
        var chromatic = 0, pale = 0
        var levels = [Int](repeating: 0, count: 16)
        var tiles = [Bool](repeating: false, count: rows * cols)
        for ty in 0..<rows {
            try Task.checkCancellation()
            for tx in 0..<cols {
                let x0 = tx * side, y0 = ty * side
                let x1 = min(width, x0 + side), y1 = min(height, y0 + side)
                var colour = 0, texture = 0, dark = 255, light = 0
                for y in y0..<y1 {
                    var previous = -1
                    for x in x0..<x1 {
                        let i = y * rowBytes + x * 4
                        guard rgba[i+3] > 220 else { continue }
                        let r = Int(rgba[i]), g = Int(rgba[i+1]), b = Int(rgba[i+2])
                        let l = (54 * r + 183 * g + 19 * b + 128) >> 8
                        let range = max(r,g,b) - min(r,g,b)
                        levels[l >> 4] += 1
                        if range < 18 && l > 214 { pale += 1 }
                        if range >= 15 && l > 18 && l < 245 {
                            colour += 1
                            dark = min(dark, l)
                            light = max(light, l)
                        }
                        // Many small differences are typical of a continuous-tone print.
                        // A few large transitions are more typical of text or a stamp.
                        if previous >= 0, (2...44).contains(abs(l - previous)) { texture += 1 }
                        previous = l
                    }
                }
                let count = (x1 - x0) * (y1 - y0)
                chromatic += colour
                tiles[ty * cols + tx] = colour * 5 >= 2 * count && light - dark >= 9 && texture * 5 >= count
            }
        }

        // Give a large portrait one coherent treatment, including hair and clothing.
        // A small ID image must never switch the rest of its page into photo mode.
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let boxes = faces.compactMap { rect -> CGRect? in
            let r = rect.intersection(unit)
            guard !r.isNull, r.width >= 0.018, r.height >= 0.018 else { return nil }
            return r
        }
        let largest = boxes.map { $0.width * $0.height }.max() ?? 0
        let rich = tiles.filter { $0 }.count
        let spread = levels.filter { $0 * 100 >= n }.count
        let lowKey = levels[0] * 4 > n && pale * 20 < n && spread >= 7 &&
            rich * 12 >= tiles.count && chromatic * 5 >= n
        if lowKey || largest >= 0.115 || (largest >= 0.038 && pale * 3 < n && chromatic * 5 > n) ||
            (chromatic * 100 >= n * 45 && pale * 100 < n * 32 && spread >= 6 &&
             (rich * 8 >= tiles.count || chromatic * 100 >= n * 78 && spread >= 7)) {
            return .photograph
        }

        // Require an island of continuous tone, not an isolated coloured logo.
        // A document can include a rotated portrait or a photo too small for Vision.
        var core = [Int]()
        if rich >= 5 && spread >= 4 {
            for ty in 0..<rows {
                for tx in 0..<cols where tiles[ty * cols + tx] {
                    var hits = 0
                    for y in max(0,ty - 1)...min(rows - 1,ty + 1) {
                        for x in max(0,tx - 1)...min(cols - 1,tx + 1) where tiles[y * cols + x] { hits += 1 }
                    }
                    if hits >= 5 { core.append(ty * cols + tx) }
                }
            }
        }
        guard !boxes.isEmpty || core.count >= 3 else { return .document }
        var mask = [UInt8](repeating: 0, count: n)
        if core.count >= 3 {
            for index in core {
                let left = (index % cols) * side, top = (index / cols) * side
                for y in max(0,top - 5)..<min(height,top + side + 5) {
                    for x in max(0,left - 5)..<min(width,left + side + 5) { mask[y * width + x] = 255 }
                }
            }
            // Close small holes over eyes, smooth cheeks and highlights.
            for y in 0..<height {
                var last = -width
                for x in 0..<width where mask[y * width + x] == 255 {
                    if last >= 0 && x - last <= side * 3 {
                        for j in (last + 1)..<x { mask[y * width + j] = 255 }
                    }
                    last = x
                }
            }
            mask = try feather(mask, width: width, height: height)
        }
        // Extend from the face to the hairline and neck, feathering only outside
        // the face itself. Use max, so overlapping faces never double the effect.
        for box in boxes {
            try Task.checkCancellation()
            let w = Double(width), h = Double(height)
            let cx = Double(box.midX) * w, cy = Double(box.midY) * h
            let dx = Double(box.width) * w, dy = Double(box.height) * h
            for y in max(0, Int(cy - dy * 1.6))..<min(height, Int(ceil(cy + dy * 1.65))) {
                let v = (Double(y) + 0.5 - cy) / dy
                for x in max(0, Int(cx - dx * 1.35))..<min(width, Int(ceil(cx + dx * 1.35))) {
                    let u = (Double(x) + 0.5 - cx) / dx
                    let radius = max(abs(u) * 0.94, abs(v) * 0.76, hypot(u, v * 0.81) * 0.82)
                    let t = min(1.0, max(0.0, (1.19 - radius) / 0.53))
                    let value = UInt8(clamping: Int((255 * t * t * (3 - 2 * t)).rounded()))
                    let i = y * width + x
                    mask[i] = max(mask[i], value)
                }
            }
        }
        return PhotoCoverage(kind: .mixed, width: width, height: height, mask: mask)
    }

    private static func feather(_ input: [UInt8], width: Int, height: Int) throws -> [UInt8] {
        var a = input, b = input
        for step in [1, width, 1, width] {
            try Task.checkCancellation()
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * width + x
                    let start = min(3, step == 1 ? x : y)
                    let end = min(3, step == 1 ? width - 1 - x : height - 1 - y)
                    var total = 0
                    for j in -start...end { total += Int(a[i + j * step]) }
                    b[i] = UInt8(total / (start + end + 1))
                }
            }
            swap(&a, &b)
        }
        return a
    }
}
