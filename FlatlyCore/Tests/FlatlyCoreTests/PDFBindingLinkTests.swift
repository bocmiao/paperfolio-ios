import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import FlatlyCore

struct PDFBindingLinkTests {
    // Both documents deliberately reuse a destination name. Links must stay within their source.
    private func makeSource(in folder: URL, label: String, password: String? = nil) throws -> URL {
        let url = folder.appendingPathComponent(label + ".pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 300)
        var options: [CFString: Any] = [:]
        if let password {
            options[kCGPDFContextOwnerPassword] = password
            options[kCGPDFContextUserPassword] = password
            options[kCGPDFContextEncryptionKeyLength] = 128
        }
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, options as CFDictionary))
        for index in 0..<3 {
            context.beginPDFPage(nil)
            context.setFillColor(gray: CGFloat(index + 1) / 4, alpha: 1)
            context.fill(box)
            context.setURL(URL(string: "https://example.org/\(label)/\(index)")! as CFURL,
                           for: CGRect(x: 60, y: 100, width: 20, height: 20))
            if index == 0 { context.addDestination("shared-first" as CFString, at: CGPoint(x: 20, y: 50)) }
            if index == 1 { context.addDestination("missing" as CFString, at: CGPoint(x: 10, y: 30)) }
            if index == 2 {
                context.setDestination("shared-first" as CFString, for: CGRect(x: 5, y: 10, width: 15, height: 15))
                context.setDestination("missing" as CFString, for: CGRect(x: 5, y: 40, width: 15, height: 15))
            }
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    @Test func mergesPagesAndRemapsInternalAndExternalLinksAcrossSources() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let left = try makeSource(in: folder, label: "left")
        let right = try makeSource(in: folder, label: "right")
        let result = try PDFBinding.write(inputs: [.init(url: left, pages: "3,1", rotation: 90),
                                                  .init(url: right, pages: "1,3", rotation: -90)],
                                          title: "两份合同", into: folder)
        let document = try #require(PDFDocument(url: result.url))
        #expect(document.pageCount == 4)
        for (index, target, location, angle) in [(0, 1, "left/2", 90), (3, 2, "right/2", 270)] {
            let page = try #require(document.page(at: index))
            #expect(page.rotation == angle)
            let urls = page.annotations.compactMap { $0.url ?? ($0.action as? PDFActionURL)?.url }
            #expect(urls.map(\.absoluteString) == ["https://example.org/\(location)"])
            let targets = page.annotations.compactMap { (($0.action as? PDFActionGoTo)?.destination ?? $0.destination)?.page }
            #expect(targets.map { document.index(for: $0) } == [target])
            #expect(page.annotations.count == 2)
        }
    }

    @Test func unlocksWithNativePDFKitAndDiscardsPlaintextStagingFiles() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let source = try makeSource(in: folder, label: "locked", password: "fixture-password")
        let locked = try #require(CGPDFDocument(source as CFURL))
        #expect(locked.isEncrypted)
        #expect(throws: (any Error).self) {
            try PDFBinding.write(inputs: [.init(url: source, pages: "2", rotation: 0, password: "wrong")],
                                 title: "failed", into: folder)
        }
        let output = try PDFBinding.write(inputs: [.init(url: source, pages: "2", rotation: 0, password: "fixture-password")],
                                          title: "result", into: folder)
        let pdf = try #require(PDFDocument(url: output.url))
        #expect(!pdf.isEncrypted && pdf.pageCount == 1)
        let links = pdf.page(at: 0)?.annotations.compactMap { $0.url ?? ($0.action as? PDFActionURL)?.url }
        #expect(links?.map(\.absoluteString) == ["https://example.org/locked/1"])
        #expect(try fm.contentsOfDirectory(atPath: output.url.deletingLastPathComponent().path) == ["result.pdf"])
    }
}
