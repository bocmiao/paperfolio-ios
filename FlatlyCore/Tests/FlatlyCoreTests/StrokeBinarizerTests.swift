import CoreGraphics
import Testing
@testable import FlatlyCore

struct StrokeBinarizerTests {
    @Test func sparseReliefDoesNotTurnIntoInkButNarrowRuleSurvives() throws {
        let width = 105, height = 89
        var light = [UInt8](repeating: 230, count: width * height)
        var mask = [UInt8](repeating: 255, count: light.count)
        for y in 0..<height {
            for (i, gray) in [215, 194, 174, 174, 194, 215].enumerated() {
                light[y * width + 20 + i] = UInt8(gray)
            }
            light[y * width + 79] = 184
        }
        try StrokeBinarizer.apply(luma: light, mask: &mask, width: width, height: height)
        #expect((0..<height).allSatisfy { mask[$0 * width + 79] == 0 })
        #expect(mask.filter { $0 == 0 }.count == height)
    }

    @Test func weakStrokesCrossAShadowWithoutPrintingTheLightBoundary() throws {
        let w = 211, h = 115
        var source = [UInt8](repeating: 0, count: w * h)
        var coarse = [UInt8](repeating: 255, count: w * h)
        var expected = coarse
        for y in 0..<h {
            for x in 0..<w {
                let paper = min(214, 58 + max(0, x - 100) * 13)
                source[y * w + x] = UInt8(paper + ((x + y * 3) % 5) - 2)
            }
        }
        // A line spanning the penumbra, including a very faint midpoint.
        for x in 12..<194 {
            source[24 * w + x] -= x == 38 ? 5 : (x < 107 ? 14 : 43)
            expected[24 * w + x] = 0
        }
        // Thin adjacent uprights, diagonal pen mark and an upright in the light gradient.
        for y in 35..<84 {
            for x in [22, 26, 30, 50 + y / 2, 103] {
                source[y * w + x] = x == 103 ? 65 : (x < 40 ? 43 : 42)
                expected[y * w + x] = 0
            }
        }
        // A broad black field with white reverse print, plus a fine punctuation dot.
        for y in 88..<101 {
            for x in 142..<200 where x != 178 || !(90..<99).contains(y) {
                source[y * w + x] = 47
                coarse[y * w + x] = 0
                expected[y * w + x] = 0
            }
        }
        for y in 90..<99 { source[y * w + 178] = 214 }
        coarse[92 * w + 55] = 0
        expected[92 * w + 55] = 0
        source[92 * w + 55] = 17
        source[70 * w + 149] = 170 // isolated paper grain, no supporting stroke
        try StrokeBinarizer.apply(luma: source, mask: &coarse, width: w, height: h)
        let errors = expected.indices.filter { coarse[$0] != expected[$0] }
        #expect(errors.isEmpty, "First pixel mismatches: \(errors.prefix(12))")
    }

    @Test func bridgesOnlyFadedInkAndNeverAPurePaperGap() throws {
        let width = 79, height = 21
        var source = [UInt8](repeating: 223, count: width * height)
        var mask = [UInt8](repeating: 255, count: source.count)
        for x in 6..<73 {
            if x == 20 || x == 21 { continue }
            source[10 * width + x] = x == 50 || x == 51 ? 204 : 169
        }
        try StrokeBinarizer.apply(luma: source, mask: &mask, width: width, height: height)
        #expect(mask[10 * width + 20] == 255 && mask[10 * width + 21] == 255)
        #expect(mask[10 * width + 50] == 0 && mask[10 * width + 51] == 0)
        #expect(mask.filter { $0 == 0 }.count == 65)
    }

    @Test func narrowImagesUseClippedWindows() throws {
        for (width, height) in [(1, 1), (1, 50), (133, 1), (3, 4)] {
            let source = [UInt8](repeating: 133, count: width * height)
            var mask = [UInt8](repeating: 255, count: source.count)
            try StrokeBinarizer.apply(luma: source, mask: &mask, width: width, height: height)
            #expect(mask.allSatisfy { $0 == 255 })
        }
    }

    @Test func fullPipelineKeepsOddWidthFaintLinesInPlaceAndBilevel() throws {
        let width = 513, height = 247
        let paper = Synthetic.image(width: width, height: height, background: Synthetic.gray(0.91)) { ctx in
            ctx.setFillColor(Synthetic.gray(0.74))
            ctx.fill(CGRect(x: 95, y: 40, width: 225, height: 1))
            ctx.fill(CGRect(x: 216, y: 14, width: 1, height: 78))
        }
        let out = try FilterEngine().apply(.blackAndWhite, to: paper)
        let pixels = Bitmap(out)
        let row = height - 41
        #expect(pixels[148, row].r == 0)
        #expect(pixels[216, row - 22].r == 0)
        #expect(pixels[148, 40].r == 255)
        #expect(pixels[148, row + 1].r == 255)
        #expect(pixels.bytes.allSatisfy { $0 == 0 || $0 == 255 })
    }
}
