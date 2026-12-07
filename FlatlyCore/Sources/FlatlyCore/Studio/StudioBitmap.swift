import Foundation

/// Applies normalized top-left selections to an opaque, top-row-first RGBA8 bitmap.
enum StudioBitmap {
    enum Failure: Error { case badDimensions, invalidArea }

    static func apply(to bytes: UnsafeMutableBufferPointer<UInt8>, width: Int, height: Int,
                      rowBytes: Int, ink: WorksheetInk, regions: [CGRect], fill: UInt8) throws {
        guard width > 0, height > 0, rowBytes > 0, width <= rowBytes / 4,
              height <= bytes.count / rowBytes else { throw Failure.badDimensions }
        let boxes = try regions.map { region -> (Range<Int>, Range<Int>) in
            guard region.origin.x.isFinite, region.origin.y.isFinite, region.width.isFinite, region.height.isFinite
            else { throw Failure.invalidArea }
            let unit = region.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !unit.isNull, unit.width > 0, unit.height > 0 else { throw Failure.invalidArea }
            let x0 = max(0, Int(floor(unit.minX * CGFloat(width))))
            let x1 = min(width, Int(ceil(unit.maxX * CGFloat(width))))
            let y0 = max(0, Int(floor(unit.minY * CGFloat(height))))
            let y1 = min(height, Int(ceil(unit.maxY * CGFloat(height))))
            guard x0 < x1, y0 < y1 else { throw Failure.invalidArea }
            return (x0..<x1, y0..<y1)
        }
        if ink != .none {
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * rowBytes + 4 * x
                    if ink.removes(red: bytes[i], green: bytes[i + 1], blue: bytes[i + 2]) {
                        bytes[i] = 255
                        bytes[i + 1] = 255
                        bytes[i + 2] = 255
                    }
                }
            }
        }
        for (columns, rows) in boxes {
            for y in rows {
                for x in columns {
                    let i = y * rowBytes + x * 4
                    bytes[i] = fill
                    bytes[i + 1] = fill
                    bytes[i + 2] = fill
                    bytes[i + 3] = 255
                }
            }
        }
    }
}
