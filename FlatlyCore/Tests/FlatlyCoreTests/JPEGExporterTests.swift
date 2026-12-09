import Testing
import Foundation
import CoreGraphics
import ImageIO
@testable import FlatlyCore

struct JPEGExporterTests {
    @Test func bestQualityPreservesRenderedPixelsWithoutCameraMetadata() throws {
        let image = Synthetic.redCornerImage(width: 400, height: 300, square: 33)
        let codec = ImageCodec()
        let stored = try codec.jpegData(image, quality: 0.9, focalLength35mm: 26)
        let exported = try JPEGExporter().makeJPEG(processedData: stored, compression: .low)
        #expect(codec.focalLength35mm(of: stored) == 26)
        #expect(codec.focalLength35mm(of: exported) == nil)
        let before = Bitmap(try codec.decode(stored))
        let after = Bitmap(try codec.decode(exported))
        let pixelsMatch = before.bytes == after.bytes
        #expect(pixelsMatch)
        #expect(after[10, 10].isRed)
    }

    @Test func processedScanRetainsColourAndRespectsTheSmallFileLimit() throws {
        let codec = ImageCodec()
        let rendered = Synthetic.redCornerImage(width: 2100, height: 440, square: 120)
        let signature = SignaturePlacement(drawingData: Data(), frame: CGRect(x: 0, y: 0, width: 0.1, height: 0.3))
        let recipe = PageRenderRecipe(filter: .blackAndWhite, signature: signature)
        let stored = try codec.processedData(rendered, recipe: recipe)
        let small = try JPEGExporter().makeJPEG(processedData: stored, compression: .high)
        let decoded = try codec.decode(small)
        #expect(decoded.width == 1600)
        #expect(Bitmap(decoded)[15, 15].isRed)
        let page = try ExportPage(processedData: stored, compression: .high, ocr: nil)
        #expect(page.image.width == 1600)
        #expect(Bitmap(page.image)[15, 15].isRed)
    }

    @Test func outputDecodesWithSameSize() throws {
        let (image, _) = SyntheticImages.page(width: 800, height: 1000, lines: [("Faktura", CGRect(x: 0.1, y: 0.8, width: 0.5, height: 0.08))])
        let data = try JPEGExporter().makeJPEG(image, compression: .medium)
        #expect(data.starts(with: [0xFF, 0xD8, 0xFF]))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == "public.jpeg")
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == 800)
        #expect(decoded.height == 1000)
    }

    @Test func sizesAreOrderedByCompression() throws {
        let (image, _) = SyntheticImages.page(width: 1200, height: 1600, lines: [
            ("Faktura", CGRect(x: 0.1, y: 0.8, width: 0.5, height: 0.06)),
            ("Łódź 2026", CGRect(x: 0.1, y: 0.6, width: 0.6, height: 0.05))
        ])
        let exporter = JPEGExporter()
        let low = try exporter.makeJPEG(image, compression: .low).count
        let medium = try exporter.makeJPEG(image, compression: .medium).count
        let high = try exporter.makeJPEG(image, compression: .high).count
        #expect(high < medium, "high \(high) medium \(medium)")
        #expect(medium < low, "medium \(medium) low \(low)")
    }
}
