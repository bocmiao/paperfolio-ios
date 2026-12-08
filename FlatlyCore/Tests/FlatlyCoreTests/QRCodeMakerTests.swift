import Foundation
import Testing
import Vision
import ImageIO
@testable import FlatlyCore

struct QRCodeMakerTests {
    @Test func pngDecodesTextAndURLs() throws {
        for original in ["  归档：验收单 №17 🧾\n保留换行  ", "https://example.org/p?id=7&rev=2"] {
            let raster = try QRCodeRaster.encode(original)
            let data = try raster.pngData()
            #expect(Array(data.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10])
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let barcode = VNDetectBarcodesRequest()
            barcode.symbologies = [.qr]
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([barcode])
            #expect(barcode.results?.first?.payloadStringValue == original)
        }
    }

    @Test func bordersAndCapacity() throws {
        let raster = try QRCodeRaster.encode("A")
        let scale = raster.side / (raster.moduleCount + 8)
        #expect(raster.pixels.prefix(4 * scale * raster.side).allSatisfy { $0 == 255 })
        #expect(raster.pixels[(4 * scale) * raster.side + 4 * scale] == 0)
        #expect(throws: QRCodeMakerError.self) { try QRCodeRaster.encode(" \n ") }
        #expect(throws: QRCodeMakerError.self) { try QRCodeRaster.encode(String(repeating: "中", count: 2000)) }
    }
}
