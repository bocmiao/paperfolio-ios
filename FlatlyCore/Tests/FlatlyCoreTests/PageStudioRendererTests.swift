import Foundation
import Testing
import CoreGraphics
import ImageIO
@testable import FlatlyCore

struct PageStudioRendererTests {
    @Test func bookCorrectionPreservesTopBottomOrientationAndBothOuterEdges() throws {
        let ctx = SyntheticImages.makeContext(width: 200, height: 120)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 80, width: 200, height: 40))
        let image = try #require(ctx.makeImage())
        let flat = try PageStudioRenderer().flattenSpread(image, seam: 0.43, curvature: .init(bend: 0.9, pinch: 0.5))
        let input = PixelBuffer(image), output = PixelBuffer(flat)
        for x in [0, 199] {
            for y in [5, 24, 55, 105] {
                #expect(input.rgba(x: x, y: y).r == output.rgba(x: x, y: y).r)
            }
        }
        #expect(input.rgba(x: 85, y: 35).r == 0)
        #expect(output.rgba(x: 85, y: 35).r > 240)
    }

    @Test func redactedExportContainsOneOpaqueImageAndNoTextPayload() throws {
        let sourceText = "privateAccount1234"
        let (page, _) = SyntheticImages.page(width: 320, height: 180,
                                             lines: [(sourceText, CGRect(x: 0.1, y: 0.7, width: 0.8, height: 0.24))])
        let png = try PageStudioRenderer().redactedPNG(page, masks: [.init(x: 0, y: 0, width: 1, height: 0.4)])
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        #expect(CGImageSourceGetCount(source) == 1)
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let original = PixelBuffer(page), flat = PixelBuffer(decoded)
        for y in 0..<72 {
            for x in 0..<320 {
                let p = flat.rgba(x: x, y: y)
                guard p.r == 0 && p.g == 0 && p.b == 0 && p.a == 255 else {
                    Issue.record("An upper-page pixel was not fully covered at \(x), \(y)")
                    return
                }
            }
        }
        #expect(flat.rgba(x: 177, y: 140).r == original.rgba(x: 177, y: 140).r)
        #expect(png.range(of: Data(sourceText.utf8)) == nil)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary?
        #expect(properties?[kCGImagePropertyExifDictionary] == nil)
        #expect(properties?[kCGImagePropertyGPSDictionary] == nil)
    }

    @Test func pageSplitRespectsReadingOrderAndPreservesAllPixels() throws {
        let context = SyntheticImages.makeContext(width: 101, height: 60)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 101, height: 60))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
        let image = try #require(context.makeImage())
        let halves = try PageStudioRenderer().split(image, seam: 0.4, rightFirst: true)
        #expect(halves.map(\.width) == [61, 40])
        #expect(PixelBuffer(halves[0]).rgba(x: 0, y: 20).r == 255)
        #expect(PixelBuffer(halves[1]).rgba(x: 0, y: 20).r == 0)
    }
}
