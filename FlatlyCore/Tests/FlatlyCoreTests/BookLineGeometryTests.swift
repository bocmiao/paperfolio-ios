import Foundation
import Testing
#if canImport(CoreGraphics)
import CoreGraphics
#endif
@testable import FlatlyCore

struct BookLineGeometryTests {
    private let width = 560, height = 800

    // Repeated glyph-like strokes and variable word gaps. Top and bottom
    // baselines curve in opposite directions as on a photographed book.
    private func sheet(bend: Double, skew: Double = 0) -> [UInt8] {
        var page = [UInt8](repeating: 238, count: width * height)
        for (row, baseline) in stride(from: 56, through: height - 56, by: 25).enumerated() {
            for x in 35..<(width - 35) {
                let u = Double(x) / Double(width - 1) - 0.5
                let shift = 4 * bend * u * u * (1 - 2 * Double(baseline) / Double(height))
                let y = baseline + Int((shift + skew * u).rounded())
                let glyph = x / 14, dx = x % 14
                guard dx <= 10, (row + 2 * glyph) % 13 != 0 else { continue }
                for z in -6...6 {
                    if abs(z) == 5 || dx == 1 || dx == 9 || (z == 0 && (row + glyph) % 3 != 1) {
                        page[(y + z) * width + x] = 44
                    }
                }
            }
        }
        return page
    }

    @Test(arguments: [-26.0, 26.0])
    func straightensOppositePageCurlsWithoutCropping(bend: Double) throws {
        var page = sheet(bend: bend, skew: 4)
        let geometry = try #require(BookLineGeometry.estimate(gray: page, width: width, height: height))
        for x in stride(from: 0, to: width, by: 11) {
            let shift = geometry.column(at: x, width: width, height: height)
            var previous = -1.0
            var ordered = true
            for row in 0..<height {
                let mapped = geometry.sourceY(row, height: height, shift: shift)
                if mapped <= previous { ordered = false }
                previous = mapped
            }
            #expect(ordered)
            #expect(geometry.sourceY(0, height: height, shift: shift) == 0)
            #expect(previous == Double(height - 1))
        }
        try page.withUnsafeMutableBufferPointer {
            try geometry.apply(pixels: $0, width: width, height: height, rowBytes: width, channels: 1)
        }

        // Centroids are measured from corrected ink, independently of the fit.
        for baseline in [81, 681] {
            var centers: [Double] = []
            for start in stride(from: 42, to: width - 70, by: 35) {
                var total = 0, count = 0
                for y in (baseline - 11)...(baseline + 11) {
                    for x in start..<(start + 28) where page[y * width + x] < 140 {
                        total += y
                        count += 1
                    }
                }
                if count > 0 { centers.append(Double(total) / Double(count)) }
            }
            #expect(centers.count >= 10)
            #expect((centers.max() ?? 0) - (centers.min() ?? 0) < 3.0)
        }
    }

    @Test func skipsFlatTypeSlantedTypeAndSparsePages() {
        for skew in [0.0, 31.0, -34.0] {
            #expect(BookLineGeometry.estimate(gray: sheet(bend: 0, skew: skew), width: width, height: height) == nil)
        }
        var grid = [UInt8](repeating: 250, count: width * height)
        for y in 0..<height {
            for x in 0..<width where y % 30 == 0 || x % 65 == 0 { grid[y * width + x] = 20 }
        }
        #expect(BookLineGeometry.estimate(gray: grid, width: width, height: height) == nil)
        #expect(BookLineGeometry.estimate(gray: [UInt8](repeating: 180, count: width * height),
                                          width: width, height: height) == nil)
        #expect(BookLineGeometry.estimate(gray: [], width: width, height: height) == nil)
    }

    #if canImport(CoreGraphics)
    @Test func publicFlattenerPreservesDimensionsAndFlatImageIdentity() throws {
        func page(_ bend: Double) throws -> CGImage {
            let data = Data(sheet(bend: bend))
            let source = try #require(CGDataProvider(data: data as CFData))
            return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                        bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                        provider: source, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        }
        let flattener = BookPageFlattener()
        let straight = try page(0), curled = try page(26)
        let unchanged = try flattener.flatten(straight)
        #expect(unchanged === straight)
        let output = try flattener.flatten(curled)
        #expect(output !== curled)
        #expect(output.width == width && output.height == height)
        let sideways = try ImageTransforms().rotate(curled, by: .quarter)
        let upright = try ImageTransforms().rotate(sideways, by: .threeQuarters)
        let expected = try flattener.flatten(upright)
        let result = try PageRenderer().render(sideways, recipe: .init(rotation: .threeQuarters, flattenBook: true))
        #expect(expected !== upright)
        #expect(Bitmap(result).bytes == Bitmap(expected).bytes)
    }
    #endif

    @Test func scratchStripHonorsStrideAndAllColorChannels() throws {
        let curve = BookLineGeometry(columns: [.init(top: 2, bottom: -2), .init(top: -2, bottom: 2)], analysisHeight: 49)
        let w = 47, h = 49, stride = 200
        var rgba = [UInt8](repeating: 193, count: h * stride)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * stride + 4 * x
                rgba[i] = UInt8(2 * y)
                rgba[i + 1] = UInt8(x)
                rgba[i + 2] = 99
                rgba[i + 3] = 255
            }
        }
        try rgba.withUnsafeMutableBufferPointer {
            try curve.apply(pixels: $0, width: w, height: h, rowBytes: stride, channels: 4)
        }
        #expect(rgba[10 * stride] > 20)
        #expect(rgba[10 * stride + (w - 1) * 4] < 20)
        for y in 0..<h {
            #expect(rgba[(y * stride + w * 4)..<((y + 1) * stride)].allSatisfy { $0 == 193 })
            #expect(rgba[(y * stride + 33 * 4 + 1)...(y * stride + 33 * 4 + 3)].elementsEqual([33, 99, 255]))
        }
    }
}
