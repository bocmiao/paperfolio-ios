import Foundation
import Testing
@testable import FlatlyCore

#if canImport(Vision)
import CoreGraphics
import CoreImage
#endif

private actor BarcodeTestLog {
    private(set) var results: [BarcodePageResult] = []
    func append(_ result: BarcodePageResult) { results.append(result) }
}

struct PageBarcodeReaderTests {
    @Test func retainsTextWhitespaceBinaryBytesSupplementAndUnknownTypes() {
        let raw = Data([0x00, 0x0A, 0xFF])
        let code = PageBarcode(symbology: "VNBarcodeSymbologyQR", text: "  0012\n", bytes: raw,
                               supplementalText: "02", supplementalBytes: Data([2]))
        #expect(code.typeName == "QR Code")
        #expect(code.text == "  0012\n")
        #expect(code.bytes == raw)
        #expect(code.supplementalText == "02")
        #expect(code.supplementalBytes == Data([2]))
        let binary = PageBarcode(symbology: "FutureFormat", text: nil, bytes: raw)
        #expect(binary.typeName == "FutureFormat")
        #expect(binary.text == nil)
        #expect(binary.bytes == raw)
    }

    @Test func collectsIndividualSymbolsAndErrorsInOriginalPageOrder() async throws {
        struct MissingImage: LocalizedError { var errorDescription: String? { "Image could not be read" } }
        let pages = [4, 6, 8].map { BarcodePage(id: UUID(), number: $0) }
        let log = BarcodeTestLog()
        try await PageBarcodeReader.scan(pages) { id in
            if id == pages[1].id { throw MissingImage() }
            if id == pages[2].id { return [] }
            return [1, 2].map { _ in PageBarcode(symbology: "Code128", text: "0012", bytes: nil) }
        } completed: { result in await log.append(result) }
        let results = await log.results
        #expect(results.map(\.page.number) == [4, 6, 8])
        #expect(results[0].codes.map(\.text) == ["0012", "0012"])
        #expect(Set(results[0].codes.map(\.id)).count == 2)
        #expect(results[1].errorMessage == "Image could not be read")
        #expect(results[2].codes.isEmpty && results[2].errorMessage == nil)
    }

    @Test func cancellationDiscardsInFlightResultsAndKeepsCompletedPages() async {
        let pages = [1, 2, 3].map { BarcodePage(id: UUID(), number: $0) }
        let log = BarcodeTestLog()
        let work = Task {
            try await PageBarcodeReader.scan(pages) { id in
                if id == pages[1].id { withUnsafeCurrentTask { $0?.cancel() } }
                return []
            } completed: { result in await log.append(result) }
        }
        do {
            try await work.value
            Issue.record("Expected task cancellation")
        } catch {
            #expect(error is CancellationError)
        }
        #expect(await log.results.map(\.page.number) == [1])
    }

    #if canImport(Vision)
    @Test func decodesGeneratedQRAndCode128OnOneScannedPage() async throws {
        let qrText = "https://example.invalid/001?item=42"
        let barcodeText = "INV-00017"
        let context = try #require(CGContext(data: nil, width: 1000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1000, height: 1000))
        context.interpolationQuality = .none
        let ci = CIContext()
        func draw(_ name: String, _ value: String, x: Int, y: Int, scaleX: Int, scaleY: Int) throws {
            let filter = try #require(CIFilter(name: name))
            filter.setValue(Data(value.utf8), forKey: "inputMessage")
            let output = try #require(filter.outputImage)
            let symbol = try #require(ci.createCGImage(output, from: output.extent))
            context.draw(symbol, in: CGRect(x: x, y: y, width: symbol.width * scaleX, height: symbol.height * scaleY))
        }
        let blank = try #require(context.makeImage())
        let blankCodes = try await PageBarcodeReader.detect(in: blank)
        #expect(blankCodes.isEmpty)
        try draw("CIQRCodeGenerator", qrText, x: 80, y: 510, scaleX: 10, scaleY: 10)
        try draw("CICode128BarcodeGenerator", barcodeText, x: 125, y: 170, scaleX: 4, scaleY: 4)
        let page = try #require(context.makeImage())
        let codes = try await PageBarcodeReader.detect(in: page)
        #expect(codes.contains { $0.text == qrText && $0.typeName == "QR Code" })
        #expect(codes.contains { $0.text == barcodeText && $0.typeName == "Code 128" })
    }
    #endif
}
