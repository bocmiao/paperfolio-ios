import XCTest
import UIKit
import PDFKit
import FlatlyCore

final class PDFBindingTests: XCTestCase {
    @MainActor func testReorderingNativePDFPreservesUnicodeTextAndRotation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.pdf")
        let writer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 500))
        try writer.writePDF(to: source) { context in
            for text in ["合同甲 0001", "合同乙 0002", "合同丙 0003"] {
                context.beginPage()
                (text as NSString).draw(at: CGPoint(x: 25, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 22)])
            }
        }
        let result = try PDFBinding.write(inputs: [.init(url: source, pages: "3,1", rotation: 90)], title: "归档/副本", into: root)
        let bound = try XCTUnwrap(PDFDocument(url: result.url))
        XCTAssertEqual(result.pages, 2)
        XCTAssertGreaterThan(result.bytes, 0)
        XCTAssertEqual(bound.page(at: 0)?.rotation, 90)
        XCTAssertTrue(bound.page(at: 0)?.string?.contains("0003") == true)
        XCTAssertTrue(bound.page(at: 1)?.string?.contains("合同甲") == true)
        XCTAssertTrue(bound.findString("0002", withOptions: []).isEmpty)
        XCTAssertEqual(PDFDocument(url: source)?.pageCount, 3)
    }
}
