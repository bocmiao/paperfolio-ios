import CoreGraphics
import Foundation

/// Convert the checked-in tiled HEICs on the native Mac. Vision fixtures use the same
/// upright pixels in the hosted simulator, where the tiled HEIC rendering differs.
@main
struct PrepareSimulatorPhotos {
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let output = arguments.first, arguments.count > 1 else {
            throw FlatlyCoreError.processingFailed("Expected an output directory and HEIC inputs")
        }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let codec = ImageCodec()
        for path in arguments.dropFirst() {
            try autoreleasepool {
                let source = URL(fileURLWithPath: path)
                let upright = try codec.decode(contentsOf: source)
                let original = try bitmap(upright)
                guard let image = original.makeImage() else { throw FlatlyCoreError.invalidImage }
                let png = try codec.pngData(image)
                let reopened = try bitmap(codec.decode(png))
                guard reopened.width == original.width, reopened.height == original.height,
                      let a = original.data, let b = reopened.data,
                      memcmp(a, b, original.bytesPerRow * original.height) == 0 else {
                    throw FlatlyCoreError.processingFailed("PNG round-trip changed pixels for \(source.lastPathComponent)")
                }
                let name = source.deletingPathExtension().lastPathComponent
                try png.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
                print("Prepared simulator Vision fixture: \(name), \(image.width)x\(image.height)")
            }
        }
    }

    private static func bitmap(_ image: CGImage) throws -> CGContext {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw FlatlyCoreError.invalidImage }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context
    }
}
