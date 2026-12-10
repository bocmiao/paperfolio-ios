import CoreGraphics
import Foundation
import FlatlyCore
import XCTest
@testable import Paperfolio

final class PortraitPipelineTests: XCTestCase {
    @MainActor func testWarmPhotoKeepsColourAcrossPreviewReeditingAndImageExports() async throws {
        let app = try AppServices.makeEphemeral()
        let processor = app.processor
        let files = app.store.imageStore
        defer { try? FileManager.default.removeItem(at: files.rootDirectory) }
        let image = try Self.warmPhoto()
        let prepared = try await processor.preparePage(correctedImage: image, recipe: ScanQuality.standard.scanRecipe)
        let result = app.assembler.append([prepared], to: nil)
        let page = try XCTUnwrap(result.pages.first)
        let id = page.id
        let source = try files.read(for: id, kind: .source)
        let original = try files.read(for: id, kind: .original)
        let baseline = try Self.sample(ImageCodec().decode(original))
        XCTAssertGreaterThan(baseline.range, 80)
        XCTAssertGreaterThan(baseline.warmth, 45)

        var enhanced = page.recipe
        enhanced.filter = .enhanceAndSharpen
        enhanced.adjustments.brightness = .standard
        let geometry = try await processor.preview(pageID: id, recipe: page.recipe, maxDimension: 480)
        let previewSource = try await processor.prepareFilterPreview(geometry, rotation: enhanced.rotation)
        let choice = try await processor.filterThumbnail(previewSource, recipe: enhanced)
        let preview = try await processor.preview(pageID: id, recipe: enhanced, maxDimension: 640)
        let draft = try Self.sample(preview)
        let strip = try Self.sample(choice)
        Self.checkPhoto(strip, against: baseline, stage: "filter strip")
        Self.checkPhoto(draft, against: baseline, stage: "adjustment preview")
        XCTAssertLessThan(strip.meanDifference(from: draft), 6, "Filter strip and adjustment preview should agree.")
        XCTAssertEqual(page.recipe.filter, .original, "Previewing a draft must not commit it.")

        try await app.assembler.applyDeferringOCR(recipe: enhanced, to: page)
        let first = try Self.sample(ImageCodec().decode(files.read(for: id, kind: .processed)))
        Self.checkPhoto(first, against: baseline, stage: "first save")
        XCTAssertGreaterThan(first.mean, baseline.mean + 2, "Manual brightness must still work on a photograph.")
        XCTAssertLessThan(first.meanDifference(from: draft), 5, "Preview and saved colour should agree.")
        let thumb = try await processor.loadImage(pageID: id, kind: .thumb)
        let library = try Self.sample(thumb)
        Self.checkPhoto(library, against: baseline, stage: "library thumbnail")
        XCTAssertLessThan(library.meanDifference(from: first), 6, "Library thumbnail must reflect the saved recipe.")

        // The ordinary filter switch preserves the manual brightness of this page.
        var colour = page.recipe
        colour.filter = .color
        try await app.assembler.applyDeferringOCR(recipe: colour, to: page)
        Self.checkPhoto(try Self.sample(ImageCodec().decode(files.read(for: id, kind: .processed))),
                        against: baseline, stage: "colour with existing brightness")
        var reset = page.recipe
        reset.filter = .original
        reset.adjustments = .none
        try await app.assembler.applyDeferringOCR(recipe: reset, to: page)
        let restored = try Self.sample(ImageCodec().decode(files.read(for: id, kind: .processed)))
        XCTAssertLessThan(restored.meanDifference(from: baseline), 3, "Reset must recover the original colours.")

        try await app.assembler.applyDeferringOCR(recipe: enhanced, to: page)
        let reapplied = try Self.sample(ImageCodec().decode(files.read(for: id, kind: .processed)))
        XCTAssertLessThan(reapplied.meanDifference(from: first), 2, "Reapplying must not compound the first enhancement.")
        XCTAssertEqual(page.recipe, enhanced)

        for format in [ExportFormat.jpg, .png] {
            let preparedRequest = try await ExportService.prepareRequest(
                documentID: result.document.id, format: format, pageSize: .a4, compression: .low, services: app)
            let request = try XCTUnwrap(preparedRequest)
            XCTAssertTrue(request.ocr.isEmpty)
            let urls = try await ExportService.export(request, services: app)
            defer { ScanProcessor.removeTemporaryExport(urls) }
            XCTAssertEqual(urls.count, 1)
            let exported = try ImageCodec().decode(contentsOf: XCTUnwrap(urls.first))
            XCTAssertEqual(exported.width, image.width)
            XCTAssertEqual(exported.height, image.height)
            let exportedTone = try Self.sample(exported)
            Self.checkPhoto(exportedTone, against: baseline, stage: "export \(format)")
            XCTAssertLessThan(exportedTone.meanDifference(from: first), 3, "Export must use the saved result once.")
        }
        XCTAssertNil(page.ocr)
        XCTAssertEqual(try files.read(for: id, kind: .source), source)
        XCTAssertEqual(try files.read(for: id, kind: .original), original)
    }

    /// Continuous warm tones with gentle irregular bands and a small patch of deep shadow.
    /// There is no white paper in this image, even at the brightest end of the gradient.
    private static func warmPhoto() throws -> CGImage {
        let w = 960, h = 640
        let context = try canvas(width: w, height: h)
        let p = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<h {
            let v = Double(y) / Double(h - 1)
            let wave = Int((7 * sin(v * 13) + 4 * cos(v * 29)).rounded())
            for x in 0..<w {
                let i = y * context.bytesPerRow + x * 4
                let u = Double(x) / Double(w - 1)
                let light = 0.70 * u + 0.30 * v
                let grain = ((x * 7 + y * 11) % 9) - 4
                let texture = wave + grain + ((x / 7 + y / 23).isMultiple(of: 2) ? 3 : -3)
                let dark = (100..<230).contains(x) && (120..<235).contains(y)
                let red = dark ? 50 : 85 + Int(148 * light)
                let green = dark ? 34 : 40 + Int(128 * light + 19 * v)
                let blue = dark ? 27 : 24 + Int(101 * light + 16 * (1 - v))
                p[i] = UInt8(clamping: red + texture)
                p[i + 1] = UInt8(clamping: green + texture)
                p[i + 2] = UInt8(clamping: blue + texture)
                p[i + 3] = 255
            }
        }
        return try XCTUnwrap(context.makeImage())
    }

    private struct Tone {
        let rgb: [Int]
        let mean: Double
        let range: Int
        let warmth: Double
        let whiteFraction: Double

        func meanDifference(from other: Tone) -> Double {
            let sum = zip(rgb, other.rgb).reduce(0) { $0 + abs($1.0 - $1.1) }
            return Double(sum) / Double(rgb.count)
        }
    }

    private static func canvas(width: Int, height: Int) throws -> CGContext {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        return try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space, bitmapInfo: info))
    }

    /// Compare the same grid in sRGB so JPEG quantisation and preview size don't dominate the result.
    private static func sample(_ image: CGImage) throws -> Tone {
        let w = 96, h = 64
        let context = try canvas(width: w, height: h)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        context.flush()
        defer { withExtendedLifetime(context) {} }
        let p = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var rgb: [Int] = [], values: [Int] = []
        var warmth = 0, white = 0
        for y in 0..<h {
            for x in 0..<w {
                let i = y * context.bytesPerRow + x * 4
                let r = Int(p[i]), g = Int(p[i + 1]), b = Int(p[i + 2])
                rgb.append(contentsOf: [r, g, b])
                values.append((54 * r + 183 * g + 19 * b + 128) / 256)
                warmth += r - b
                if min(r, g, b) >= 245 { white += 1 }
            }
        }
        values.sort()
        let count = Double(values.count)
        return Tone(rgb: rgb, mean: Double(values.reduce(0, +)) / count,
                    range: values[values.count * 95 / 100] - values[values.count * 5 / 100],
                    warmth: Double(warmth) / count, whiteFraction: Double(white) / count)
    }

    private static func checkPhoto(_ image: Tone, against original: Tone, stage: String,
                                   file: StaticString = #filePath, line: UInt = #line) {
        // The photographic curve lifts a midtone by about 12 levels at standard
        // brightness. Leave room for detail enhancement and encoder variation.
        XCTAssertLessThan(image.mean, original.mean + 30, stage, file: file, line: line)
        XCTAssertLessThan(image.whiteFraction, 0.01, stage, file: file, line: line)
        XCTAssertGreaterThan(image.warmth, original.warmth * 0.70, stage, file: file, line: line)
        XCTAssertGreaterThan(image.range, original.range * 3 / 4, stage, file: file, line: line)
    }
}
