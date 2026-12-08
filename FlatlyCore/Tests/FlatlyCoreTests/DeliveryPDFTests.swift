import Foundation
import Testing
import CoreGraphics
import PDFKit
@testable import FlatlyCore

struct DeliveryPDFTests {
    @Test func linkedChineseDirectoryCardGeometryAndRealBytesSurviveWriting() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let ids = [UUID(), UUID(), UUID()]
        var images: [UUID: URL] = [:]
        for i in ids.indices {
            let image = SyntheticImages.solid(width: 856, height: 540, gray: [0.4, 0.2, 0.5][i])
            let url = root.appendingPathComponent("\(i).jpg")
            try ImageCodec().jpegData(image, quality: 0.9).write(to: url)
            images[ids[i]] = url
        }
        let draft = DeliveryDraft(items: [
            DeliveryItem(name: "证件", layout: .identityCard, pages: Array(ids.suffix(2))),
            DeliveryItem(name: "合同", pages: [ids[0]])
        ], watermark: "仅供测试")
        let built = try DeliveryPDF.write(draft: draft, documentTitle: "材料", images: images, directory: root)
        #expect(built.bytes == Int64(try Data(contentsOf: built.url).count))
        let pdf = try #require(PDFDocument(url: built.url))
        #expect(pdf.pageCount == 3)
        let cover = try #require(pdf.page(at: 0))
        #expect(cover.string?.contains("合同") == true)
        #expect(cover.annotations.filter { $0.action is PDFActionGoTo }.count == 2)
        let secondDestination = try #require(pdf.outlineRoot?.child(at: 1)?.destination?.page)
        #expect(pdf.index(for: secondDestination) == 2)
        let card = try #require(pdf.page(at: 1))
        #expect(card.numberOfCharacters == 0)
        #expect(pdf.page(at: 2)?.numberOfCharacters == 0)
        let pageBox = card.bounds(for: .mediaBox)
        #expect(abs(pageBox.width - 595.276) < 0.1)
        let raster = SyntheticImages.makeContext(width: 595, height: 842)
        card.draw(with: .mediaBox, to: raster)
        let pixels = Bitmap(try #require(raster.makeImage()))
        for fraction in [0.31, 0.69] {
            let row = Int(Double(pixels.height) * fraction)
            let cardPixels = (0..<pixels.width).filter { pixels[$0, row].luminance < 180 }
            #expect(abs(Double(cardPixels.count) / Double(pixels.width) - 85.60 / 210) < 0.02)
        }
        #expect(pixels[297, 421].luminance > 245)
    }
}
