import Foundation
import Testing
@testable import FlatlyCore

#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

struct LongImageExporterTests {
    @Test func preservesExplicitPageOrderAndRoundsEachStrip() throws {
        let pages: [LongImageExporter.PageSize] = [.init(width: 400, height: 300), .init(width: 200, height: 400),
                                                    .init(width: 1000, height: 333)]
        let selection = try PDFPageSelection.parse("3,1–2,1", pages: pages.count)
        let result = try LongImageExporter.layout(width: 720, pages: selection.map { pages[$0] })
        #expect(result.width == 720)
        #expect(result.slots.map(\.top) == [0, 240, 780])
        #expect(result.slots.map(\.height) == [240, 540, 1440])
        #expect(result.height == 2220)
    }

    @Test func rejectsDimensionsBeforeAllocatingAndEnforcesBothLimits() throws {
        typealias Size = LongImageExporter.PageSize
        #expect(throws: LongImageExporter.ExportError.self) { try LongImageExporter.layout(width: 0, pages: [Size(width: 1, height: 1)]) }
        #expect(throws: LongImageExporter.ExportError.self) { try LongImageExporter.layout(width: 1441, pages: [Size(width: 1, height: 1)]) }
        #expect(throws: LongImageExporter.ExportError.self) { try LongImageExporter.layout(width: 720, pages: []) }
        #expect(throws: LongImageExporter.ExportError.self) { try LongImageExporter.layout(width: 720, pages: [Size(width: 0, height: 15)]) }
        #expect(throws: LongImageExporter.ExportError.self) { try LongImageExporter.layout(width: 720, pages: [Size(width: 1, height: .max)]) }
        let tallest = try LongImageExporter.layout(width: 720, pages: [Size(width: 720, height: 16384)])
        #expect(tallest.height == 16384)
        #expect(throws: LongImageExporter.ExportError.self) {
            try LongImageExporter.layout(width: 720, pages: [Size(width: 720, height: 16385)])
        }
        let ceiling = try LongImageExporter.layout(width: 1440, pages: [Size(width: 1440, height: 8333)])
        #expect(ceiling.width * ceiling.height == 11_999_520)
        #expect(throws: LongImageExporter.ExportError.self) {
            try LongImageExporter.layout(width: 1440, pages: [Size(width: 1440, height: 8333), Size(width: 1440, height: 1)])
        }
    }

    @Test func thinPagesStillOccupyOnePixel() throws {
        let result = try LongImageExporter.layout(width: 720, pages: [.init(width: .max, height: 1)])
        #expect(result.height == 1)
    }

    #if canImport(ImageIO)
    @Test func jpegContainsBothEditedPageFilesFromTopToBottom() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func source(_ name: String, number: Int, height: Int, red: CGFloat, blue: CGFloat) throws -> LongImageExporter.Source {
            let url = directory.appendingPathComponent(name + ".png")
            let context = try #require(CGContext(data: nil, width: 40, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(red: red, green: 0, blue: blue, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 40, height: height))
            let image = try #require(context.makeImage())
            let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(dest, image, nil)
            try #require(CGImageDestinationFinalize(dest))
            return .init(number: number, url: url)
        }
        let pages = [try source("marked", number: 3, height: 40, red: 1, blue: 0),
                     try source("rotated", number: 1, height: 80, red: 0, blue: 1)]
        let estimate = try await LongImageExporter.measure(pages, width: 40)
        let output = directory.appendingPathComponent("ordered.jpg")
        let actual = try await LongImageExporter.write(pages, width: 40, to: output) { _ in }
        #expect(estimate.slots == actual.slots)
        let jpeg = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(jpeg, 0, nil))
        #expect(image.width == 40 && image.height == 120)
        func components(at y: Int) throws -> (UInt8, UInt8) {
            let pixel = try #require(image.cropping(to: CGRect(x: 20, y: y, width: 1, height: 1)))
            let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
            let sample = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags))
            sample.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let bytes = try #require(sample.data).assumingMemoryBound(to: UInt8.self)
            return (bytes[0], bytes[2])
        }
        let top = try components(at: 20), bottom = try components(at: 80)
        #expect(top.0 > 230 && top.1 < 25)
        #expect(bottom.1 > 230 && bottom.0 < 25)
    }
    #endif
}
