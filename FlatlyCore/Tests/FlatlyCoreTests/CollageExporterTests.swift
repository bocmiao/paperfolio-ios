import Foundation
import Testing
@testable import FlatlyCore
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

@Suite(.serialized)
struct CollageExporterTests {
    private typealias Exporter = CollageExporter
    private let mm: CGFloat = 72 / 25.4

    @Test func cardBoxesHavePhysicalDimensionsAndDoNotDistortLooseCrops() throws {
        let sizes = [CGSize(width: 540, height: 856), CGSize(width: 856, height: 540)]
        let layout = try Exporter.layout(sizes: sizes, options: .init(spacingMM: 15, transforms: [
            .init(turns: 1, scale: 3, offsetY: 1)
        ]))
        #expect(abs(layout.size.width / mm - 210) < 0.001)
        #expect(abs(layout.size.height / mm - 297) < 0.001)
        for rect in layout.slots {
            #expect(abs(rect.width / mm - 85.6) < 0.001)
            #expect(abs(rect.height / mm - 54) < 0.001)
            #expect(abs(rect.midX - layout.size.width / 2) < 0.001)
        }
        #expect(abs((layout.slots[1].minY - layout.slots[0].maxY) / mm - 15) < 0.001)
        let loose = try Exporter.layout(sizes: [CGSize(width: 300, height: 200), sizes[0]], options: .init())
        #expect(abs(loose.slots[0].width / mm - 81) < 0.001)
        #expect(abs(loose.slots[1].height / mm - 85.6) < 0.001)
    }

    @Test func stripsPreservePageOrderMarginsAndSignedQuarterTurns() throws {
        let sizes = [CGSize(width: 300, height: 200), CGSize(width: 100, height: 200)]
        let vertical = try Exporter.layout(sizes: sizes, options: .init(mode: .vertical, marginMM: 8,
                                                                       spacingMM: 4, transforms: [.init(turns: -1)]))
        let horizontal = try Exporter.layout(sizes: sizes, options: .init(mode: .horizontal, marginMM: 8,
                                                                         spacingMM: 4, transforms: [.init(turns: 3)]))
        #expect(abs(vertical.slots[0].height / mm - 291) < 0.01)
        #expect(abs(vertical.slots[1].minY / mm - 303) < 0.01)
        #expect(abs(vertical.size.height / mm - 699) < 0.01)
        #expect(abs(horizontal.slots[1].width / mm - 97) < 0.01)
        #expect(abs((horizontal.slots[1].minX - horizontal.slots[0].maxX) / mm - 4) < 0.01)
        #expect(abs((horizontal.size.width - horizontal.slots[1].maxX) / mm - 8) < 0.01)
    }

    @Test func freeformStartsAtGridAndStaysInsidePrintableArea() throws {
        let sizes = Array(repeating: CGSize(width: 300, height: 400), count: 5)
        let grid = try Exporter.layout(sizes: sizes, options: .init(mode: .grid))
        let start = try Exporter.layout(sizes: sizes, options: .init(mode: .freeform))
        for (lhs, rhs) in zip(grid.slots, start.slots) {
            #expect(abs(lhs.minX - rhs.minX) < 0.001 && abs(lhs.minY - rhs.minY) < 0.001)
        }
        let edit = try Exporter.layout(sizes: sizes, options: .init(mode: .freeform, transforms: [
            .init(scale: 8, offsetX: -3, offsetY: 2), .init(scale: 0.01, offsetX: 1, offsetY: -1)
        ]))
        #expect(abs(edit.slots[0].minX - 10 * mm) < 0.001)
        #expect(abs(edit.slots[0].maxY - (edit.size.height - 10 * mm)) < 0.001)
        #expect(abs(edit.slots[1].maxX - (edit.size.width - 10 * mm)) < 0.001)
        #expect(abs(edit.slots[1].minY - 10 * mm) < 0.001)
        #expect(abs(edit.slots[1].width / grid.slots[1].width - 0.25) < 0.001)
        let dense = try Exporter.layout(sizes: Array(repeating: sizes[0], count: Exporter.maxPages),
                                        options: .init(mode: .grid, columns: 1, marginMM: 30, spacingMM: 30))
        #expect(dense.slots.allSatisfy { $0.height > 0 && $0.maxY < dense.size.height })
    }

    @Test func invalidDimensionsAreRejectedAndLargeSheetsHaveBoundedMemory() throws {
        let page = CGSize(width: 100, height: 140)
        let grid = Exporter.Options(mode: .grid)
        #expect(throws: Exporter.ExportError.self) { try Exporter.layout(sizes: [], options: grid) }
        #expect(throws: Exporter.ExportError.self) { try Exporter.layout(sizes: [page], options: .init()) }
        #expect(throws: Exporter.ExportError.self) {
            try Exporter.layout(sizes: Array(repeating: page, count: 17), options: grid)
        }
        #expect(throws: Exporter.ExportError.self) {
            try Exporter.layout(sizes: [CGSize(width: CGFloat.nan, height: 200)], options: grid)
        }
        #expect(throws: Exporter.ExportError.self) {
            try Exporter.layout(sizes: [page], options: .init(mode: .freeform, transforms: [.init(offsetY: .infinity)]))
        }
        #expect(throws: Exporter.ExportError.self) {
            try Exporter.layout(sizes: [CGSize(width: 1, height: 90)], options: .init(mode: .vertical))
        }
        for mode in [Exporter.Mode.vertical, .grid, .horizontal] {
            let layout = try Exporter.layout(sizes: Array(repeating: page, count: 16), options: .init(mode: mode))
            let bitmap = try Exporter.bitmapSize(layout, maxPixelDimension: .max)
            #expect(bitmap.width * bitmap.height <= CGFloat(Exporter.maxPixels))
            #expect(max(bitmap.width, bitmap.height) <= CGFloat(Exporter.maxEdge))
        }
    }

    #if canImport(ImageIO)
    private func checkMarkers(_ image: CGImage, layout: Exporter.Layout) {
        let raster = Bitmap(image)
        let top = layout.slots[0], bottom = layout.slots[1]
        func x(_ points: CGFloat) -> Int { Int(points / layout.size.width * CGFloat(raster.width)) }
        func y(_ points: CGFloat) -> Int { Int(points / layout.size.height * CGFloat(raster.height)) }
        // A red top-left annotation must end up at the top right after a clockwise turn.
        let row = y(top.minY + top.height * 0.1)
        #expect(raster[x(top.maxX - top.width * 0.07), row].isRed)
        #expect(raster[x(top.minX + top.width * 0.07), row].luminance > 230)
        #expect(raster[x(top.midX), y((top.maxY + bottom.minY) / 2)].luminance > 230)
        let blue = raster[x(bottom.midX), y(bottom.midY)]
        #expect(blue.b > 200 && blue.r < 40)
        // Measure the physical colour patch after encoding, independently of the planned slots.
        let across = (0..<raster.width).filter { raster[$0, y(bottom.midY)].r < 80 }.count
        let down = (0..<raster.height).filter { raster[x(bottom.midX), $0].r < 80 }.count
        #expect(abs(CGFloat(across) / CGFloat(raster.width) * 210 - 85.6) < 0.7)
        #expect(abs(CGFloat(down) / CGFloat(raster.height) * 297 - 54) < 0.7)
    }

    @Test func jpegPngAndRenderedPDFMatchPreviewWithPhysicalCardPlacement() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let front = Synthetic.redCornerImage(width: 270, height: 428, square: 60)
        let back = Synthetic.image(width: 428, height: 270, background: CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        let layout = try Exporter.layout(sizes: [front, back].map { CGSize(width: $0.width, height: $0.height) },
                                         options: .init(transforms: [.init(turns: 1)]))
        func load(_ index: Int, _ pixels: Int) -> ExportPage {
            ExportPage(image: index == 0 ? front : back, ocr: nil)
        }
        let preview = try Exporter.preview(layout, maxPixelDimension: 1188, page: load)
        checkMarkers(preview, layout: layout)
        for format in Exporter.Format.allCases {
            try autoreleasepool {
                let url = folder.appendingPathComponent("card." + format.rawValue)
                try Exporter.write(layout, to: url, format: format, compression: .high, page: load)
                if format == .pdf {
                    let doc = try #require(CGPDFDocument(url as CFURL))
                    #expect(doc.numberOfPages == 1)
                    let page = try #require(doc.page(at: 1))
                    let media = page.getBoxRect(.mediaBox)
                    #expect(abs(media.width / mm - 210) < 0.01)
                    #expect(abs(media.height / mm - 297) < 0.01)
                    let rendered = Synthetic.image(width: 1260, height: 1782, background: Synthetic.gray(1)) { ctx in
                        ctx.scaleBy(x: 1260 / media.width, y: 1782 / media.height)
                        ctx.drawPDFPage(page)
                    }
                    checkMarkers(rendered, layout: layout)
                } else {
                    let data = try Data(contentsOf: url)
                    let prefix: [UInt8] = format == .jpeg ? [0xff, 0xd8] : [0x89, 0x50, 0x4e, 0x47]
                    #expect(data.starts(with: prefix))
                    checkMarkers(try ImageCodec().decode(data), layout: layout)
                }
            }
        }
    }

    @Test func compressionChangesPNGResolutionWithoutChangingComposition() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = Synthetic.redCornerImage(width: 400, height: 100, square: 40)
        let layout = try Exporter.layout(sizes: [CGSize(width: 400, height: 100)],
                                         options: .init(mode: .vertical, marginMM: 0, spacingMM: 0))
        var widths: [Int] = []
        for level in [CompressionLevel.low, .medium, .high] {
            try autoreleasepool {
                let url = folder.appendingPathComponent(level.rawValue + ".png")
                try Exporter.write(layout, to: url, format: .png, compression: level) { _, _ in
                    ExportPage(image: image, ocr: nil)
                }
                let output = try ImageCodec().decode(contentsOf: url)
                widths.append(output.width)
                let bitmap = Bitmap(output)
                #expect(bitmap[output.width / 20, output.height / 5].isRed)
                #expect(bitmap[output.width / 2, output.height / 2].luminance > 240)
            }
        }
        #expect(widths[0] > widths[1] && widths[1] > widths[2])
    }

    @Test func cancelledOrChangedPageLeavesNoPartialOutputAndDoesNotOverwrite() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let out = folder.appendingPathComponent("result.pdf")
        let layout = try Exporter.layout(sizes: Array(repeating: CGSize(width: 100, height: 100), count: 2),
                                         options: .init(mode: .grid))
        #expect(throws: CancellationError.self) {
            try Exporter.write(layout, to: out, format: .pdf, compression: .high) { i, _ in
                if i == 1 { throw CancellationError() }
                return ExportPage(image: Synthetic.redCornerImage(width: 100, height: 100), ocr: nil)
            }
        }
        #expect(try fm.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(throws: Exporter.ExportError.self) {
            try Exporter.preview(layout) { _, _ in ExportPage(image: Synthetic.redCornerImage(width: 80, height: 180), ocr: nil) }
        }
        let previous = Data("keep".utf8)
        try previous.write(to: out)
        #expect(throws: Exporter.ExportError.self) {
            try Exporter.write(layout, to: out, format: .pdf, compression: .low) { _, _ in throw CancellationError() }
        }
        #expect(try Data(contentsOf: out) == previous)
    }
    #endif
}

#if canImport(ImageIO)
extension FixtureTests {
    struct CollageScans {
        @Test func decodedDocumentPhotosArePlacedInOrderWithTheirVisibleEdits() throws {
            let photos = try Fixtures.sampleNames.map { try Fixtures.photo($0, maxDimension: 600) }
            try #require(photos.count == 2)
            // Exercise actual EXIF-aware scan decoding, a non-destructive crop and a final
            // opaque edit. The original photo must never show through the edited region.
            let scans = try photos.map { photo in
                let cropped = try PageRenderer().render(photo, recipe: .init(cropRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)))
                return Synthetic.image(width: cropped.width, height: cropped.height) { ctx in
                    ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
                    let stamp = CGRect(x: 0, y: 0, width: CGFloat(cropped.width) / 4, height: CGFloat(cropped.height) / 4)
                    ctx.setFillColor(Synthetic.red)
                    ctx.fill(Synthetic.flip(stamp, height: cropped.height))
                }
            }
            let sizes = scans.map { CGSize(width: $0.width, height: $0.height) }
            let layout = try CollageExporter.layout(sizes: sizes, options: .init(mode: .horizontal, transforms: [
                .init(turns: 2), .init(turns: 3)
            ]))
            var order: [Int] = []
            let preview = try CollageExporter.preview(layout, maxPixelDimension: 1200) { index, pixels in
                order.append(index)
                #expect((1...1200).contains(pixels))
                return ExportPage(image: scans[index], ocr: nil)
            }
            #expect(order == [0, 1])
            let bitmap = Bitmap(preview)
            for (index, rect) in layout.slots.enumerated() {
                let x = rect.minX + rect.width * (index == 0 ? 0.9 : 0.1)
                let y = rect.minY + rect.height * 0.9
                #expect(bitmap[Int(x / layout.size.width * CGFloat(bitmap.width)),
                               Int(y / layout.size.height * CGFloat(bitmap.height))].isRed)
            }
        }
    }
}
#endif
