import Foundation
import Testing
@testable import FlatlyCore

struct PaperLightFieldTests {
    @Test func distinguishesBroadCoolShadowsFromASingleBluePanel() {
        let w = 160, h = 120
        var page = [Float](repeating: 1, count: w * h * 4)
        func paint(_ range: Range<Int>, rows: Range<Int>, scale: Float) {
            for y in rows {
                for x in range {
                    let pos = (y * w + x) * 4
                    page[pos] = 0.16 * scale
                    page[pos+1] = 0.34 * scale
                    page[pos+2] = 0.62 * scale
                }
            }
        }
        paint(15..<105, rows: 12..<20, scale: 1)
        let estimator = PaperBackgroundEstimator()
        let logo = estimator.estimateGrid(page, width: w, height: h)
        #expect(logo[(15 * w + 45)*4] > 0.90)
        paint(60..<w, rows: 38..<80, scale: 0.5)
        paint(60..<w, rows: 80..<h, scale: 1.4)
        let result = estimator.estimateGrid(page, width: w, height: h)
        #expect(abs(result[(64 * w + 110)*4] - 0.08) < 0.025)
        #expect(abs(result[(96 * w + 110)*4] - 0.224) < 0.025)
        #expect(abs(result[(w * h - 1)*4] - 0.224) < 0.025)
    }

    @Test func refinesFoldAndPenumbraButPreservesInkPanelsAndColour() throws {
        let w = 150, h = 65
        var coarse = [Float](repeating: 1, count: w * h * 4)
        var fine = coarse
        for i in 0..<(w * h) {
            let x = i % w
            for c in 0..<3 {
                coarse[4*i+c] = x < 20 ? 0.12 : 0.78
                if x < 23 { fine[4*i+c] = 0.12 }
                if (41...54).contains(x) { fine[4*i+c] = 0.54 }
                if (67...88).contains(x) { fine[4*i+c] = 0.06 }
                if (101...117).contains(x) { fine[4*i+c] = c == 0 ? 0.77 : 0.35 }
            }
        }
        try PaperLightField.refine(&coarse, detail: fine, width: w, height: h)
        let row = w * 32
        #expect(coarse[(row + 21)*4] < 0.16)
        #expect(coarse[(row + 47)*4] < 0.57)
        #expect(coarse[(row + 70)*4] == 0.78)
        #expect(coarse[(row + 112)*4+1] == 0.78)
        #expect(coarse[(row + 125)*4] == 0.78)
    }

    @Test func oldRecipesAndDefaultCaptureDoNotEnableDewarping() throws {
        let data = try JSONEncoder().encode(PageRenderRecipe.default)
        var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old.removeValue(forKey: "flattenBook")
        let migrated = try JSONDecoder().decode(PageRenderRecipe.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(!migrated.flattenBook)
        #expect(migrated == .default)
        let book = PageRenderRecipe(filter: .blackAndWhite, flattenBook: true)
        let saved = try JSONEncoder().encode(book)
        #expect(try JSONDecoder().decode(PageRenderRecipe.self, from: saved) == book)
    }
}
