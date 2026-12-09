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

    @Test func recoversOuterPaperWhenVisionFindsAnInnerTableOrMissesThePage() throws {
        let image = Synthetic.image(width: 200, height: 200, background: Synthetic.gray(0.2)) { context in
            context.setFillColor(Synthetic.gray(0.9))
            context.fill(CGRect(x: 30, y: 20, width: 140, height: 160))
            context.fill(CGRect(x: 3, y: 180, width: 12, height: 12)) // Glare away from the sheet.
            context.setStrokeColor(Synthetic.gray(0.15))
            context.stroke(CGRect(x: 50, y: 60, width: 100, height: 80), width: 1)
        }
        let raster = try #require(DocumentDetector.grayscaleThumbnail(image))
        let inner = Quadrilateral(topLeft: CGPoint(x: 0.25, y: 0.70), topRight: CGPoint(x: 0.75, y: 0.70),
                                  bottomRight: CGPoint(x: 0.75, y: 0.30), bottomLeft: CGPoint(x: 0.25, y: 0.30))
        let sheet = Quadrilateral(topLeft: CGPoint(x: 0.15, y: 0.90), topRight: CGPoint(x: 0.85, y: 0.90),
                                  bottomRight: CGPoint(x: 0.85, y: 0.10), bottomLeft: CGPoint(x: 0.15, y: 0.10))
        let expanded = try #require(raster.replacement(for: inner))
        let recovered = try #require(raster.replacement(for: nil))
        #expect(QuadStabilityTracker.maxCornerDistance(expanded.quad, sheet) < 0.005)
        #expect(recovered.quad == expanded.quad)
        #expect(raster.replacement(for: sheet) == nil)
    }

    @Test func shadowedPaperAgainstEquallyBrightWoodUsesColorContrast() throws {
        let wood = CGColor(srgbRed: 0.68, green: 0.43, blue: 0.22, alpha: 1)
        let image = Synthetic.image(width: 200, height: 200, background: wood) { context in
            context.setFillColor(Synthetic.gray(0.48))
            context.fill(CGRect(x: 20, y: 30, width: 160, height: 140))
            context.setFillColor(Synthetic.gray(0.86))
            context.fill(CGRect(x: 100, y: 30, width: 80, height: 140))
        }
        let raster = try #require(DocumentDetector.grayscaleThumbnail(image))
        let sheet = try #require(raster.replacement(for: nil))
        #expect(abs(sheet.quad.topLeft.x - 0.1) < 0.01)
        #expect(abs(sheet.quad.area - 0.56) < 0.01)
    }

    @Test func ambiguousSheetsAndSeparateObjectsDoNotReplaceTheSelectedPage() throws {
        let pair = Synthetic.image(width: 200, height: 200, background: Synthetic.gray(0.2)) { context in
            context.setFillColor(Synthetic.gray(0.9))
            context.fill(CGRect(x: 10, y: 20, width: 80, height: 160))
            context.fill(CGRect(x: 110, y: 20, width: 80, height: 160))
        }
        let ambiguous = try #require(DocumentDetector.grayscaleThumbnail(pair))
        #expect(ambiguous.replacement(for: nil) == nil)
        let single = Synthetic.image(width: 200, height: 200, background: Synthetic.gray(0.2)) { context in
            context.setFillColor(Synthetic.gray(0.9))
            context.fill(CGRect(x: 10, y: 20, width: 80, height: 160))
        }
        let unrelated = Quadrilateral(topLeft: CGPoint(x: 0.6, y: 0.7), topRight: CGPoint(x: 0.9, y: 0.7),
                                      bottomRight: CGPoint(x: 0.9, y: 0.3), bottomLeft: CGPoint(x: 0.6, y: 0.3))
        let isolated = try #require(DocumentDetector.grayscaleThumbnail(single))
        #expect(isolated.replacement(for: unrelated) == nil)
    }

    @Test func rejectsPhoneShadowOnTextButRetainsBlackPaperAndLightReceipts() {
        let quad = Quadrilateral(topLeft: CGPoint(x: 0.1, y: 0.6), topRight: CGPoint(x: 0.65, y: 0.6),
                                 bottomRight: CGPoint(x: 0.65, y: 0.02), bottomLeft: CGPoint(x: 0.10, y: 0.02))
        func raster(inside: UInt8, printed: Bool) -> PhotometricPaperOutline {
            var pixels = [UInt8](repeating: 210, count: 200 * 200)
            for index in pixels.indices {
                let x = index % 200, y = index / 200
                if (20..<130).contains(x), (80..<196).contains(y) {
                    pixels[index] = inside
                } else if printed, y % 4 < 2 {
                    pixels[index] = 145
                }
            }
            return PhotometricPaperOutline(pixels: pixels, width: 200, height: 200)
        }
        #expect(raster(inside: 48, printed: true).isShadowOnPrintedPage(quad))
        #expect(!raster(inside: 25, printed: false).isShadowOnPrintedPage(quad))
        #expect(!raster(inside: 235, printed: true).isShadowOnPrintedPage(quad))
    }

    @Test func aFrameCornerMovesOnlyWhenBothNewEdgesHaveContinuousSupport() throws {
        let pinned = Quadrilateral(topLeft: CGPoint(x: 0.01, y: 0.97), topRight: CGPoint(x: 0.68, y: 0.99),
                                   bottomRight: CGPoint(x: 0.98, y: 0.20), bottomLeft: CGPoint(x: 0.01, y: 0.01))
        var expected = pinned
        expected.bottomLeft.x = 0.30
        let points = expected.flippedVertically().scaled(to: CGSize(width: 200, height: 200)).corners
        var contrast = [UInt8](repeating: 135, count: 200 * 200)
        for index in contrast.indices {
            let x = CGFloat(index % 200) + 0.5, y = CGFloat(index / 200) + 0.5
            let inside = points.indices.allSatisfy { edge in
                let a = points[edge], b = points[(edge + 1) % 4]
                return (b.x - a.x) * (y - a.y) >= (b.y - a.y) * (x - a.x)
            }
            if inside { contrast[index] = 144 }
        }
        let plain = [UInt8](repeating: 170, count: contrast.count)
        let pale = PhotometricPaperOutline(pixels: plain, width: 200, height: 200, colorContrast: contrast)
        let fixed = try #require(pale.correctedFrameCorner(of: pinned))
        #expect(QuadStabilityTracker.maxCornerDistance(fixed, expected) < 0.02)
        let blank = PhotometricPaperOutline(pixels: plain, width: 200, height: 200, colorContrast: plain)
        #expect(blank.correctedFrameCorner(of: pinned) == nil)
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
