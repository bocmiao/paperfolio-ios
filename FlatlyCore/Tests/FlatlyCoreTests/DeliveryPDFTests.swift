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
        let labels = ["Contract-27", "Front-221", "Back-991"]
        let bbox = CGRect(x: 0.1, y: 0.45, width: 0.7, height: 0.12)
        var images: [UUID: URL] = [:], results: [UUID: OCRResult] = [:]
        for i in ids.indices {
            let (image, ocr) = SyntheticImages.page(width: 856, height: 540, lines: [(labels[i], bbox)])
            let url = root.appendingPathComponent("\(i).jpg")
            try ImageCodec().jpegData(image).write(to: url)
            images[ids[i]] = url
            results[ids[i]] = ocr
        }
        let draft = DeliveryDraft(items: [
            DeliveryItem(name: "证件", layout: .identityCard, pages: Array(ids.suffix(2))),
            DeliveryItem(name: "合同", pages: [ids[0]])
        ], watermark: "仅供测试")
        let built = try DeliveryPDF.write(draft: draft, documentTitle: "材料", images: images, ocr: results, directory: root)
        #expect(built.bytes == Int64(try Data(contentsOf: built.url).count))
        let pdf = try #require(PDFDocument(url: built.url))
        #expect(pdf.pageCount == 3)
        let cover = try #require(pdf.page(at: 0))
        #expect(cover.string?.contains("合同") == true)
        #expect(cover.annotations.filter { $0.action is PDFActionGoTo }.count == 2)
        let secondDestination = try #require(pdf.outlineRoot?.child(at: 1)?.destination?.page)
        #expect(pdf.index(for: secondDestination) == 2)
        let card = try #require(pdf.page(at: 1))
        let front = try #require(pdf.findString(labels[1], withOptions: []).first).bounds(for: card)
        let back = try #require(pdf.findString(labels[2], withOptions: []).first).bounds(for: card)
        let pageBox = card.bounds(for: .mediaBox)
        #expect(abs(pageBox.width - 595.276) < 0.1)
        #expect(abs(front.midY / pageBox.height - 0.69) < 0.04)
        #expect(abs(back.midY / pageBox.height - 0.31) < 0.04)
        #expect(abs(front.width / pageBox.width - 0.7 * 85.60 / 210) < 0.05)
        #expect(pdf.page(at: 2)?.string?.contains(labels[0]) == true)
    }
}
