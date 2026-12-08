import Foundation
import Testing
@testable import FlatlyCore

struct PaperAdjustmentRasterTests {
    @Test func legacyRecipePreservesGeometrySignatureAndColour() throws {
        let signature = SignaturePlacement(drawingData: Data([1, 2, 3]), frame: .init(x: 0.1, y: 0.5, width: 0.2, height: 0.1))
        var recipe = PageRenderRecipe(cropRect: .init(x: 0.1, y: 0.2, width: 0.8, height: 0.6),
                                      filter: .grayscale, rotation: .quarter, signature: signature)
        let encoded = try JSONEncoder().encode(recipe)
        var old = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        old.removeValue(forKey: "adjustments")
        old.removeValue(forKey: "captureQuality")
        let legacy = try JSONDecoder().decode(PageRenderRecipe.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(legacy == recipe)
        #expect(legacy.adjustments == .none)
        #expect(PageRenderRecipe.default.filter == .original)
        recipe.adjustments.shadows = .standard
        recipe.adjustments.sharpness = .strong
        recipe.captureQuality = .detailed
        #expect(try JSONDecoder().decode(PageRenderRecipe.self, from: JSONEncoder().encode(recipe)) == recipe)
    }

    private func render(_ data: [UInt8], width: Int, height: Int, rowBytes: Int, _ settings: PageAdjustments) throws -> [UInt8] {
        var result = data
        try result.withUnsafeMutableBufferPointer {
            try PaperAdjustmentRaster.apply(settings, pixels: $0, width: width, height: height, rowBytes: rowBytes)
        }
        return result
    }

    @Test func inactiveAdjustmentsPreserveEveryByteIncludingPadding() throws {
        let input: [UInt8] = [60, 45, 30, 255, 80, 95, 70, 255, 7, 9, 11, 13]
        let output = try render(input, width: 2, height: 1, rowBytes: 12, .none)
        #expect(output == input)
        var light = PageAdjustments()
        light.brightness = .standard
        let bright = try render(input, width: 2, height: 1, rowBytes: 12, light)
        #expect(bright[0] > input[0])
        #expect(bright[3] == 255)
        #expect(Array(bright.suffix(4)) == Array(input.suffix(4)))
    }

    @Test func shadowCorrectionReducesPaperGradientWithoutMakingTheScanMonochrome() throws {
        let width = 160, height = 40
        var input = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4, value = 120 + x * 100 / (width - 1)
                input[i] = UInt8(value + 5)
                input[i + 1] = UInt8(value)
                input[i + 2] = UInt8(value - 8)
            }
        }
        var settings = PageAdjustments()
        settings.shadows = .strong
        let result = try render(input, width: width, height: height, rowBytes: width * 4, settings)
        let left = (20 * width + 8) * 4, right = (20 * width + width - 9) * 4
        #expect(Int(result[right]) - Int(result[left]) < 30)
        #expect(result[left] > result[left + 1])
        #expect(result[left + 1] > result[left + 2])
    }

    @Test func sharpnessRespectsFlatAreasAndCanCombineWithBrightness() throws {
        let line: [UInt8] = [70, 70, 70, 95, 155, 190, 190, 190]
        let input = line.flatMap { [$0, $0, $0, UInt8(255)] }
        var sharp = PageAdjustments()
        sharp.sharpness = .strong
        let result = try render(input, width: 8, height: 1, rowBytes: 32, sharp)
        #expect(result[0] == 70 && result[28] == 190)
        #expect(result[12] < 95)
        #expect(result[16] > 155)
        sharp.brightness = .standard
        let combined = try render(input, width: 8, height: 1, rowBytes: 32, sharp)
        #expect(combined != result && combined[0] > result[0])
    }

    @Test func threeShadowStrengthsRecoverDeepPaperAndPreserveLowContrastMark() throws {
        let width = 180, height = 60
        var input = [UInt8](repeating: 255, count: width * height * 4)
        for x in 0..<width {
            let light = 1 - 0.65 * exp(-pow((Double(x) - 80) / 38, 2))
            for y in 0..<height {
                let reflectance = (x >= 76 && x < 84 && y >= 28 && y < 32) ? 171.0 : 248.0
                let value = UInt8((light * reflectance).rounded()), i = (y * width + x) * 4
                for c in 0..<3 { input[i+c] = value }
            }
        }
        var papers: [Int] = [], gaps: [Int] = []
        for strength in AdjustmentStrength.allCases {
            var settings = PageAdjustments()
            settings.shadows = strength
            let result = try render(input, width: width, height: height, rowBytes: width * 4, settings)
            let paper = Int(result[(22 * width + 80) * 4]), pencil = Int(result[(30 * width + 80) * 4])
            papers.append(paper)
            gaps.append(paper - pencil)
        }
        #expect(papers[0] < 95 && papers[1] - papers[0] >= 35)
        #expect(papers[2] > 220 && papers[2] - papers[1] >= 55)
        #expect(papers[3] > papers[2] + 5)
        #expect(gaps[2] > 63 && gaps[3] > gaps[2])
    }

    @Test func saturatedArtworkAloneDoesNotDefineAPaperShadow() throws {
        let width = 90, height = 45
        var input = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                input[i] = UInt8(62 + x)
                input[i+1] = UInt8(22 + x / 3)
                input[i+2] = UInt8(42 + x / 4)
            }
        }
        var settings = PageAdjustments()
        settings.shadows = .strong
        #expect(try render(input, width: width, height: height, rowBytes: width * 4, settings) == input)
    }

    @Test func contrastDarkensInkAndLiftsPaperAtEachIncreasingLevel() throws {
        let input: [UInt8] = [72, 72, 72, 255, 180, 180, 180, 255]
        var gaps: [Int] = []
        for value in AdjustmentStrength.allCases {
            var settings = PageAdjustments()
            settings.contrast = value
            let result = try render(input, width: 2, height: 1, rowBytes: 8, settings)
            gaps.append(Int(result[4]) - Int(result[0]))
        }
        #expect(zip(gaps, gaps.dropFirst()).allSatisfy { $0 < $1 })
    }
}
