import Foundation

/// Top-row-first RGBA inverse rasterizer. Both backends use the same half-open
/// pixel ownership rule: a seam passes through two adjacent tiles, never a gap.
struct CropRaster: Sendable {
    struct Tile: Sendable {
        let x0, x1, y0, y1: Int
        let origin, dx, dy, dxy: SIMD3<Double>
    }
    let sourceWidth, sourceHeight, width, height: Int
    let tiles: [Tile]

    init(mesh: CropMesh, sourceWidth: Int, sourceHeight: Int, width: Int, height: Int) {
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.width = width
        self.height = height
        let w = Double(width), h = Double(height)
        // Homogeneous pixel coordinates. Integer locations are source pixel centres.
        func pixel(_ p: CropMesh.H) -> CropMesh.H {
            let x = p.x * Double(sourceWidth) - 0.5 * p.z
            let y = (p.z - p.y) * Double(sourceHeight) - 0.5 * p.z
            return CropMesh.H(x, y, p.z)
        }
        tiles = mesh.patches.compactMap { patch in
            let x0 = Int(ceil(patch.u0 * w - 0.5)), x1 = Int(ceil(patch.u1 * w - 0.5))
            let y0 = Int(ceil(patch.v0 * h - 0.5)), y1 = Int(ceil(patch.v1 * h - 0.5))
            guard x1 > x0, y1 > y0 else { return nil }
            let tw = (patch.u1 - patch.u0) * w, th = (patch.v1 - patch.v0) * h
            let x = Double(x0) + 0.5 - patch.u0 * w, y = Double(y0) + 0.5 - patch.v0 * h
            let a = pixel(patch.tl), b = pixel(patch.tr), c = pixel(patch.br), d = pixel(patch.bl)
            let dx = (b - a) / tw, dy = (d - a) / th
            let dxy = ((c - b) - (d - a)) / (tw * th)
            let origin = a + dx * x + (dy + dxy * x) * y
            return Tile(x0: x0, x1: x1, y0: y0, y1: y1, origin: origin,
                        dx: dx + dxy * y, dy: dy + dxy * x, dxy: dxy)
        }
    }

    /// Works with padded rows and premultiplied channels. Do not use the input
    /// bitmap as output: a curved edge can reach pixels in a previously drawn row.
    func renderCPU(source: UnsafeRawBufferPointer, sourceStride: Int,
                   output: UnsafeMutableRawBufferPointer, outputStride: Int) throws {
        precondition(sourceWidth > 0 && sourceHeight > 0 && width > 0 && height > 0)
        precondition(sourceStride >= sourceWidth * 4 && source.count / sourceStride >= sourceHeight)
        precondition(outputStride >= width * 4 && output.count / outputStride >= height)
        let input = source.baseAddress!, dest = output.baseAddress!
        typealias RGBA = SIMD4<UInt8>
        typealias Wide = SIMD4<UInt32>
        @inline(__always) func read(_ offset: Int) -> Wide {
            Wide(truncatingIfNeeded: input.loadUnaligned(fromByteOffset: offset, as: RGBA.self))
        }
        let lastX = sourceWidth - 1, lastY = sourceHeight - 1
        for tile in tiles {
            for y in tile.y0..<tile.y1 {
                if (y - tile.y0) % 16 == 0 { try Task.checkCancellation() }
                let row = Double(y - tile.y0)
                var point = tile.origin + tile.dy * row
                let step = tile.dx + tile.dxy * row
                var offset = y * outputStride + tile.x0 * 4
                for _ in tile.x0..<tile.x1 {
                    let inverse = 1 / point.z
                    let u = min(Double(lastX), max(0, point.x * inverse))
                    let v = min(Double(lastY), max(0, point.y * inverse))
                    let x0 = Int(u), y0 = Int(v)
                    let x1 = min(x0 + 1, lastX), y1 = min(y0 + 1, lastY)
                    let fx = UInt32((u - Double(x0)) * 256 + 0.5)
                    let fy = UInt32((v - Double(y0)) * 256 + 0.5)
                    let a = read(y0 * sourceStride + x0 * 4) &* (256 - fx)
                    let b = read(y0 * sourceStride + x1 * 4) &* fx
                    let c = read(y1 * sourceStride + x0 * 4) &* (256 - fx)
                    let d = read(y1 * sourceStride + x1 * 4) &* fx
                    let value = ((a &+ b) &* (256 - fy)) &+ ((c &+ d) &* fy)
                    let result = RGBA(truncatingIfNeeded: (value &+ 32768) &>> 16)
                    dest.storeBytes(of: result, toByteOffset: offset, as: RGBA.self)
                    point += step
                    offset += 4
                }
            }
        }
        try Task.checkCancellation()
    }
}
