import Testing
import CoreGraphics
@testable import FlatlyCore

struct DocumentDetectorTests {
    static let band = Quadrilateral(
        topLeft: CGPoint(x: 0.01, y: 0.66), topRight: CGPoint(x: 0.99, y: 0.66),
        bottomRight: CGPoint(x: 0.99, y: 0.40), bottomLeft: CGPoint(x: 0.01, y: 0.40)
    )

    @Test func checksPaperEdgesBeforeAcceptingFrameSpanningBands() throws {
        let image = Synthetic.image(width: 400, height: 400, background: Synthetic.gray(0.12)) { ctx in
            ctx.setFillColor(Synthetic.gray(0.88))
            ctx.fill(CGRect(x: 80, y: 40, width: 220, height: 300))
        }
        let raster = try #require(DocumentDetector.grayscaleThumbnail(image))
        let replacement = try #require(raster.replacement(for: Self.band))
        let expected = Quadrilateral(topLeft: CGPoint(x: 0.20, y: 0.85), topRight: CGPoint(x: 0.75, y: 0.85),
                                     bottomRight: CGPoint(x: 0.75, y: 0.10), bottomLeft: CGPoint(x: 0.20, y: 0.10))
        #expect(QuadStabilityTracker.maxCornerDistance(expected, replacement.quad) < 0.02)
    }

    @Test func acceptsRealLongReceiptAndKeepsAmbiguousSceneForVision() throws {
        let receipt = Synthetic.image(width: 400, height: 400, background: Synthetic.gray(0.1)) { ctx in
            ctx.setFillColor(Synthetic.gray(0.94))
            ctx.fill(CGRect(x: 4, y: 160, width: 392, height: 104))
        }
        let receiptRaster = try #require(DocumentDetector.grayscaleThumbnail(receipt))
        #expect(PhotometricPaperOutline.shouldCheck(Self.band))
        #expect(receiptRaster.replacement(for: Self.band) == nil)
        let blank = Synthetic.image(width: 160, height: 160, background: Synthetic.gray(0.7))
        let blankRaster = try #require(DocumentDetector.grayscaleThumbnail(blank))
        #expect(blankRaster.replacement(for: Self.band) == nil)
    }

    @Test func blankImageFallsBackToFullFrame() throws {
        let image = Synthetic.image(width: 400, height: 300, background: Synthetic.gray(0.5))
        let result = try DocumentDetector().detect(in: image)
        #expect(result.source == .fullFrame)
        #expect(result.quad == .fullFrame)
        #expect(result.confidence == 0)
    }
}

extension FixtureTests {
    @Suite struct DocumentDetectorFixtureTests {
        /// These checked-in photos have a complete sheet on a contrasting desk. The expected
        /// centers and coverage were measured on the original pictures, independently of Vision.
        @Test(arguments: ["hours-portrait.heic", "handover-landscape.heic"])
        func contrastingDeskShowsAllFourSheetEdges(name: String) throws {
            let photo = try Fixtures.photo(name)
            let raster = try #require(DocumentDetector.grayscaleThumbnail(photo))
            let replacement = try #require(raster.replacement(for: DocumentDetectorTests.band))
            let portrait = name == "hours-portrait.heic"
            let expected = portrait ? CGPoint(x: 0.51, y: 0.54) : CGPoint(x: 0.52, y: 0.48)
            let expectedArea: CGFloat = portrait ? 0.57 : 0.39
            let points = replacement.quad.corners
            let center = CGPoint(x: points.map(\.x).reduce(0, +) / 4, y: points.map(\.y).reduce(0, +) / 4)
            #expect(hypot(center.x - expected.x, center.y - expected.y) < 0.03)
            #expect(abs(replacement.quad.area - expectedArea) < 0.04)
        }

        @Test(arguments: Fixtures.names)
        func detectsSheet(name: String) throws {
            let photo = try Fixtures.photo(name)
            let result = try DocumentDetector().detect(in: photo)
            print("\(name): source \(result.source) confidence \(result.confidence) area \(result.quad.area)")
            #expect(result.source != .fullFrame)
            #expect(result.confidence >= 0.5)
            #expect(result.quad.isConvex)
            #expect(result.quad.area >= 0.1 && result.quad.area <= 0.95)
        }
    }
}
