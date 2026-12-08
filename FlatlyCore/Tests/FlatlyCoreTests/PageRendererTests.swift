import Testing
import CoreGraphics
import Foundation
@testable import FlatlyCore

struct PageRendererTests {
    @Test func cropFilterRotateRecipe() throws {
        // 1000×800, red square in the top-left 200×200, dark grey elsewhere at the bottom.
        let original = Synthetic.image(width: 1000, height: 800, background: Synthetic.gray(1)) { ctx in
            ctx.setFillColor(Synthetic.red)
            ctx.fill(Synthetic.flip(CGRect(x: 0, y: 0, width: 200, height: 200), height: 800))
            ctx.setFillColor(Synthetic.gray(0.2))
            ctx.fill(Synthetic.flip(CGRect(x: 0, y: 700, width: 1000, height: 100), height: 800))
        }
        // Crop the top half (500×400 px from the top-left), grayscale, quarter turn clockwise.
        let recipe = PageRenderRecipe(cropRect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), filter: .grayscale, rotation: .quarter)
        let out = try PageRenderer().render(original, recipe: recipe)
        #expect(out.width == 400 && out.height == 500)
        let bmp = Bitmap(out)
        // The (former red, now grey) square is in the top-right after the clockwise turn.
        let corner = bmp[out.width - 30, 30]
        #expect(corner.luminance < 200)
        #expect(abs(Int(corner.r) - Int(corner.g)) <= 2)
        // The dark bottom strip was cropped away, so the rest is white.
        #expect(bmp[30, out.height - 30].luminance > 240)
    }

    @Test func fullCropRectIsIgnored() throws {
        let original = Synthetic.redCornerImage(width: 300, height: 200)
        let recipe = PageRenderRecipe(cropRect: CGRect(x: 0, y: 0, width: 1, height: 1), filter: .original, rotation: .none)
        let out = try PageRenderer().render(original, recipe: recipe)
        #expect(out === original)
    }

    @Test func defaultRecipeKeepsSize() throws {
        let original = Synthetic.redCornerImage(width: 300, height: 200)
        let out = try PageRenderer().render(original, recipe: .default)
        #expect(out.width == 300 && out.height == 200)
        #expect(out === original)
        #expect(Bitmap(out)[10, 10].isRed)
    }

    @Test func manualAdjustmentsReachTheRenderedPageAndLeaveOriginalReusable() throws {
        let original = Synthetic.image(width: 50, height: 30, background: Synthetic.gray(0.40)) { _ in }
        var recipe = PageRenderRecipe(rotation: .quarter)
        let before = try PageRenderer().render(original, recipe: recipe)
        recipe.adjustments.brightness = .standard
        let after = try PageRenderer().render(original, recipe: recipe)
        #expect(before.width == after.width && before.height == after.height)
        #expect(Bitmap(after)[5, 5].luminance > Bitmap(before)[5, 5].luminance + 10)
        let jpeg = try ImageCodec().decode(ImageCodec().jpegData(after, quality: 0.9))
        #expect(abs(Bitmap(jpeg)[5, 5].luminance - Bitmap(after)[5, 5].luminance) < 6)
        let pdf = try PDFExporter().makePDF(pages: [ExportPage(image: after, ocr: nil)], pageSize: .fitToContent,
                                            compression: .low, title: "Image adjustments")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try pdf.write(to: url)
        let pdfImage = try PDFPageRasterizer().render(pageAt: 0, of: url, maxDimension: 100)
        let pdfCentre = Bitmap(pdfImage)[pdfImage.width / 2, pdfImage.height / 2].luminance
        #expect(abs(pdfCentre - Bitmap(after)[5, 5].luminance) < 8)
        recipe.adjustments = .none
        let restored = try PageRenderer().render(original, recipe: recipe)
        #expect(Bitmap(restored)[5, 5].luminance == Bitmap(before)[5, 5].luminance)
    }
}
