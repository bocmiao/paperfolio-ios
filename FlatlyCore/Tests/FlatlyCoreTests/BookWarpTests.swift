import Foundation
import Testing
@testable import FlatlyCore

struct BookWarpTests {
    private let width = 160
    private let height = 90

    private func run(_ pixels: [UInt8], seam: Double, curve: BookCurvature) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: pixels.count)
        try pixels.withUnsafeBufferPointer { input in
            try output.withUnsafeMutableBufferPointer { dest in
                try BookWarp.apply(source: input, output: dest, width: width, height: height,
                                   sourceStride: width * 4, outputStride: width * 4, seam: seam, curvature: curve)
            }
        }
        return output
    }

    @Test func zeroStrengthIsPixelIdenticalAtAnOffCentreGutter() throws {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for n in 0..<(width * height) {
            pixels[4 * n] = UInt8(n % 251)
            pixels[4 * n + 1] = UInt8((n * 3) % 251)
        }
        #expect(try run(pixels, seam: 0.44, curve: .flat) == pixels)
    }

    @Test func maximalWarpsCannotReadAcrossTheGutter() throws {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width { pixels[(y * width + x) * 4] = x < 65 ? 0 : 255 }
        }
        for bend in [-1.0, 1.0] {
            #expect(try run(pixels, seam: 65.0 / Double(width), curve: .init(bend: bend, pinch: 1)) == pixels)
        }
    }

    @Test func mirroredPagesReceiveMirroredCorrection() throws {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                pixels[(y * width + x) * 4] = UInt8((min(x, width - 1 - x) * 7 + y) % 220)
            }
        }
        let output = try run(pixels, seam: 0.5, curve: .init(bend: -0.8, pinch: 0.4))
        for y in 0..<height {
            for x in 0..<(width / 2) {
                let a = Int(output[(y * width + x) * 4])
                let b = Int(output[(y * width + width - 1 - x) * 4])
                guard abs(a - b) <= 1 else { Issue.record("Asymmetric mapping at \(x), \(y)"); return }
            }
        }
    }

    @Test func gutterSuggestionDeclinesAmbiguousRulesAndCentresASingleValley() {
        var paper = [UInt8](repeating: 255, count: width * height * 4)
        func suggestion() -> Double? {
            paper.withUnsafeBufferPointer {
                BookGutter.suggestion(source: $0, width: width, height: height, stride: width * 4)
            }
        }
        func mark(_ center: Int) {
            for y in 0..<height {
                for x in (center - 1)...(center + 1) {
                    for channel in 0..<3 { paper[(y * width + x) * 4 + channel] = 70 }
                }
            }
        }
        #expect(suggestion() == nil)
        mark(72)
        let single = suggestion()
        #expect(single.map { abs($0 - 72.5 / Double(width)) < 0.012 } == true)
        mark(100)
        #expect(suggestion() == nil)
    }
}
