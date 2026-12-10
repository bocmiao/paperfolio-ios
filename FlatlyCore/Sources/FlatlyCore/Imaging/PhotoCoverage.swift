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
    let tintedStock: Bool
    static let document = PhotoCoverage(kind: .document, width: 0, height: 0, mask: [], tintedStock: false)
    static let photograph = PhotoCoverage(kind: .photograph, width: 0, height: 0, mask: [], tintedStock: false)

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
        var tones = [UInt8](repeating: 255, count: n)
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
                        tones[y * width + x] = UInt8(l)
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
        // Security patterns, yellowed paper and uneven illumination can make
        // nearly every tile colourful. Look for repeated dark, narrow strokes
        // on a common light ground before treating the whole page as a photo.
        let printed = chromatic * 5 >= n && hasPrintedStructure(tones, width: width, height: height)
        let fullColour = chromatic * 100 >= n * 45 && pale * 100 < n * 32 && spread >= 6 &&
            (rich * 8 >= tiles.count || chromatic * 100 >= n * 78 && spread >= 7)
        if lowKey || largest >= 0.115 || (largest >= 0.038 && pale * 3 < n && chromatic * 5 > n) ||
            (fullColour && !printed) {
            return .photograph
        }

        // Require an island of continuous tone, not an isolated coloured logo.
        // A document can include a rotated portrait or a photo too small for Vision.
        var core = [Int]()
        if rich >= 5 && !printed {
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
        // Small prints occupy too little of a form to affect the global histogram.
        // Keep their whole photograph together, even when the face is tiny, in
        // profile, or almost completely in shade.
        let prints: [CGRect]
        if printed {
            // A single near-white cutoff joins a faded print to all of the paper.
            // Recover compact dark and light photographs on either side of the fold.
            prints = try [174, 204].flatMap {
                try photoPrints(tones, width: width, height: height, cutoff: $0, printed: true)
            }
        } else {
            prints = try photoPrints(tones, width: width, height: height, cutoff: 211, printed: false)
        }
        let tinted = printed && fullColour
        guard !boxes.isEmpty || core.count >= 3 || !prints.isEmpty else {
            return PhotoCoverage(kind: .document, width: 0, height: 0, mask: [], tintedStock: tinted)
        }
        var mask = [UInt8](repeating: 0, count: n)
        for rect in prints {
            for y in max(0,Int(rect.minY) - 3)..<min(height,Int(rect.maxY) + 3) {
                for x in max(0,Int(rect.minX) - 3)..<min(width,Int(rect.maxX) + 3) {
                    mask[y * width + x] = 255
                }
            }
        }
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
        }
        if core.count >= 3 || !prints.isEmpty { mask = try feather(mask, width: width, height: height) }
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
        return PhotoCoverage(kind: .mixed, width: width, height: height, mask: mask, tintedStock: tinted)
    }

    /// A stroke has similar, lighter neighbours on opposite sides. Count it
    /// only once and require support in many different parts of the page.
    /// The reverse-polarity count rejects photographic texture and noise.
    private static func hasPrintedStructure(_ luma: [UInt8], width: Int, height: Int) -> Bool {
        let columns = (width + 15) / 16
        var cells = [Int](repeating: 0, count: columns * ((height + 15) / 16))
        var dark = 0, bright = 0, paper = 0
        let strides = [1, 2, width, 2 * width]
        for y in 2..<(height - 2) {
            for x in 2..<(width - 2) {
                let i = y * width + x, centre = Int(luma[i])
                var low = false, high = false
                for stride in strides {
                    let a = Int(luma[i - stride]), b = Int(luma[i + stride])
                    guard abs(a - b) <= 17 else { continue }
                    if min(a, b) >= 125 && min(a, b) >= centre + 22 { low = true }
                    if min(a, b) >= 100 && max(a, b) <= centre - 22 { high = true }
                }
                if low {
                    dark += 1
                    cells[y / 16 * columns + x / 16] += 1
                }
                if high { bright += 1 }
                if centre >= 140 && abs(centre - Int(luma[i-2])) < 10 &&
                    abs(centre - Int(luma[i-2*width])) < 10 { paper += 1 }
            }
        }
        let n = luma.count
        guard dark * 1000 >= n * 13, dark * 4 >= bright * 5,
              cells.filter({ $0 >= 5 }).count * 4 >= cells.count else { return false }
        return (dark * 100 >= n * 3 && paper * 10 >= n) || paper * 2 >= n
    }

    /// Look for compact, filled islands with a wide local tonal range and
    /// multiple intermediate steps. A line of text is sparse, a solid seal
    /// has few midtones, and an ordinary paper shadow has few local edges.
    private static func photoPrints(_ luma: [UInt8], width: Int, height: Int,
                                    cutoff: UInt8, printed: Bool) throws -> [CGRect] {
        var visited = [Bool](repeating: false, count: luma.count)
        var queue = [Int](), result = [CGRect]()
        for start in luma.indices where !visited[start] && luma[start] < cutoff {
            if start % width == 0 { try Task.checkCancellation() }
            queue.removeAll(keepingCapacity: true)
            queue.append(start)
            visited[start] = true
            var index = 0, x0 = width, y0 = height, x1 = 0, y1 = 0
            while index < queue.count {
                let i = queue[index], x = i % width, y = i / width
                x0 = min(x0,x); y0 = min(y0,y); x1 = max(x1,x); y1 = max(y1,y)
                func add(_ j: Int) {
                    if !visited[j] && luma[j] < cutoff {
                        visited[j] = true
                        queue.append(j)
                    }
                }
                if x > 0 { add(i - 1) }
                if x + 1 < width { add(i + 1) }
                if y > 0 { add(i - width) }
                if y + 1 < height { add(i + width) }
                index += 1
            }
            let w = x1 - x0 + 1, h = y1 - y0 + 1, area = w * h
            guard min(w,h) >= 11, max(w,h) <= 3 * min(w,h),
                  area * 5 <= luma.count * 2, queue.count * 5 >= area * 3 else { continue }
            if printed && (area * 5 > luma.count || w > 2 * h || h > 2 * w) { continue }
            var bins = [Int](repeating: 0, count: 16)
            var detail = 0
            for y in y0...y1 {
                for x in x0...x1 {
                    let i = y * width + x
                    bins[Int(luma[i]) >> 4] += 1
                    if x > x0 && (4...55).contains(abs(Int(luma[i]) - Int(luma[i - 1]))) { detail += 1 }
                }
            }
            if detail * 7 >= area && bins.filter({ $0 * 80 >= area }).count >= (printed ? 5 : 6) {
                result.append(CGRect(x: x0, y: y0, width: w, height: h))
            }
        }
        return result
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
