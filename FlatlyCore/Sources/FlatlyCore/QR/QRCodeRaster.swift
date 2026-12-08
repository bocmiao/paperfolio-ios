import Foundation
import CQRCode

public enum QRCodeMakerError: LocalizedError {
    case empty, tooLong, imageEncoding

    public var errorDescription: String? {
        switch self {
        case .empty: "请输入要写入二维码的文本或网址。"
        case .tooLong: "这段内容超过单个二维码的容量，请缩短后重试。"
        case .imageEncoding: "无法生成二维码图片，请重试。"
        }
    }
}

/// An opaque, square grayscale raster. The four-module white margin is part of the exported image.
public struct QRCodeRaster: Sendable {
    public let side: Int
    public let moduleCount: Int
    public let pixels: Data

    public static func encode(_ text: String) throws -> Self {
        // 7089 numeric digits is an upper bound for a single symbol, even at the lowest ECC.
        let length = text.utf8.count
        guard length <= 7089 else { throw QRCodeMakerError.tooLong }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw QRCodeMakerError.empty }
        var symbol = [UInt8](repeating: 0, count: paperfolio_qr_buffer_size())
        let encoded = text.withCString { paperfolio_qr_encode($0, length, &symbol) }
        guard encoded else { throw QRCodeMakerError.tooLong }

        let modules = Int(qrcodegen_getSize(symbol))
        let quietZone = 4
        let scale = max(1, 1024 / (modules + 2 * quietZone))
        let side = (modules + 2 * quietZone) * scale
        var pixels = Data(repeating: 255, count: side * side)
        pixels.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            let bytes = buffer.bindMemory(to: UInt8.self)
            guard let start = bytes.baseAddress else { return }
            symbol.withUnsafeBufferPointer { packed in
                for y in 0..<modules {
                    let row = start.advanced(by: (y + quietZone) * scale * side)
                    for x in 0..<modules where qrcodegen_getModule(packed.baseAddress, Int32(x), Int32(y)) {
                        let offset = (x + quietZone) * scale
                        for column in offset..<(offset + scale) { row[column] = 0 }
                    }
                    for copy in 1..<scale {
                        row.advanced(by: copy * side).update(from: row, count: side)
                    }
                }
            }
        }
        return Self(side: side, moduleCount: modules, pixels: pixels)
    }
}

#if canImport(ImageIO) && canImport(UniformTypeIdentifiers)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

extension QRCodeRaster {
    public func pngData() throws -> Data {
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let output = CFDataCreateMutable(nil, 0),
              let encoder = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { throw QRCodeMakerError.imageEncoding }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder) else { throw QRCodeMakerError.imageEncoding }
        return output as Data
    }
}
#endif
