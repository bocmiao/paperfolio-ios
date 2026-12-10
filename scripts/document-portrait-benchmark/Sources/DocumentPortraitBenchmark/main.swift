import CoreGraphics
import CryptoKit
import FlatlyCore
import Foundation
import ImageIO

private struct Measurement: Codable {
    let sourceSHA256: String
    let rawWidth: Int
    let rawHeight: Int
    let exifOrientation: Int
    let clockwiseDegrees: Int
    let inputWidth: Int
    let inputHeight: Int
    var files: [String: ImageRecord]
}

private struct ImageRecord: Codable, Equatable {
    let width: Int
    let height: Int
    let bytes: Int
    let pngSHA256: String
    let decodedSRGBPixelSHA256: String
}

private func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func canvas(_ width: Int, _ height: Int) throws -> CGContext {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                              space: space, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw FlatlyCoreError.invalidImage }
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.interpolationQuality = .high
    return ctx
}

private func rgbCanvas(_ image: CGImage) throws -> CGContext {
    let ctx = try canvas(image.width, image.height)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return ctx
}

private func pixelDigest(_ image: CGImage) throws -> String {
    let ctx = try rgbCanvas(image)
    guard let start = ctx.data else { throw FlatlyCoreError.invalidImage }
    return withExtendedLifetime(ctx) {
        digest(Data(bytes: start, count: ctx.bytesPerRow * ctx.height))
    }
}

private func record(_ png: Data, image: CGImage) throws -> ImageRecord {
    ImageRecord(width: image.width, height: image.height, bytes: png.count, pngSHA256: digest(png),
                decodedSRGBPixelSHA256: try pixelDigest(image))
}

private func write(_ measurement: Measurement, in folder: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(measurement).write(to: folder.appendingPathComponent("measurements.json"), options: .atomic)
}

/// Only the fixed baseline performs orientation correction and source downsampling.
/// ImageCodec applies EXIF, including mirrored orientations. A manifest override
/// rotates already-upright pixels clockwise, without a second lossy compression.
private func prepare(_ file: URL, degrees: Int, folder: URL) throws {
    let codec = ImageCodec()
    let raw = try Data(contentsOf: file, options: .mappedIfSafe)
    guard let source = CGImageSourceCreateWithData(raw as CFData, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
          let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
          width > 0, height > 0,
          [0, 90, 180, 270].contains(degrees), let rotation = Rotation(rawValue: degrees / 90)
    else { throw FlatlyCoreError.invalidImage }
    let declared = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    let orientation = (1...8).contains(declared) ? declared : 1
    let decoded = try codec.decode(raw, maxDimension: 2300)
    let upright = try ImageTransforms().rotate(decoded, by: rotation)
    let swapped = (5...8).contains(orientation) != rotation.swapsDimensions
    let scale = min(1.0, 2300.0 / Double(max(width, height)))
    let expectedWidth = Double(swapped ? height : width) * scale
    let expectedHeight = Double(swapped ? width : height) * scale
    guard max(upright.width, upright.height) <= 2300,
          abs(Double(upright.width) - expectedWidth) <= 2,
          abs(Double(upright.height) - expectedHeight) <= 2,
          let input = try rgbCanvas(upright).makeImage()
    else { throw FlatlyCoreError.processingFailed("Unexpected upright dimensions") }
    let original = try codec.pngData(input)
    let reopened = try codec.decode(original)
    let originalRecord = try record(original, image: reopened)
    guard input.width == reopened.width, input.height == reopened.height,
          originalRecord.decodedSRGBPixelSHA256 == (try pixelDigest(input))
    else { throw FlatlyCoreError.processingFailed("Canonical PNG changed the source pixels") }
    let measurement = Measurement(sourceSHA256: digest(raw), rawWidth: width, rawHeight: height,
                                  exifOrientation: orientation, clockwiseDegrees: degrees,
                                  inputWidth: input.width, inputHeight: input.height,
                                  files: ["original.png": originalRecord])
    try original.write(to: folder.appendingPathComponent("original.png"), options: .atomic)
    try write(measurement, in: folder)
}

/// Always read the exact same PNG for both arms, including the baseline.
private func render(_ prepared: URL, folder: URL) throws {
    let metadata = try Data(contentsOf: prepared.appendingPathComponent("measurements.json"))
    var measurement = try JSONDecoder().decode(Measurement.self, from: metadata)
    let codec = ImageCodec()
    let original = try Data(contentsOf: prepared.appendingPathComponent("original.png"), options: .mappedIfSafe)
    let input = try codec.decode(original)
    let engine = PageRenderer()
    let unfiltered = try engine.render(input, recipe: PageRenderRecipe(filter: .original, captureQuality: .standard))
    let before = try record(original, image: unfiltered)
    guard before == measurement.files["original.png"], before.decodedSRGBPixelSHA256 == (try pixelDigest(input)) else {
        throw FlatlyCoreError.processingFailed("Engine did not receive matching source pixels")
    }
    let result = try engine.render(input, recipe: PageRenderRecipe(filter: .enhanceAndSharpen, captureQuality: .standard))
    let enhanced = try codec.pngData(result)
    let reopened = try codec.decode(enhanced)
    guard reopened.width == before.width, reopened.height == before.height else {
        throw FlatlyCoreError.processingFailed("Filter changed the coordinate system")
    }
    measurement.files["enhanced.png"] = try record(enhanced, image: reopened)
    try original.write(to: folder.appendingPathComponent("original.png"), options: .atomic)
    try enhanced.write(to: folder.appendingPathComponent("enhanced.png"), options: .atomic)
    try write(measurement, in: folder)
}

private func main() throws {
    let arguments = CommandLine.arguments
    guard arguments.count == 4, ["prepare", "render"].contains(arguments[1]) else {
        throw CocoaError(.fileReadInvalidFileName)
    }
    let input = URL(fileURLWithPath: arguments[2], isDirectory: true)
    let output = URL(fileURLWithPath: arguments[3], isDirectory: true)
    let preparing = arguments[1] == "prepare"
    let turns: [String: Int]
    if preparing {
        let data = try Data(contentsOf: input.appendingPathComponent("turns.json"))
        turns = try JSONDecoder().decode([String: Int].self, from: data)
    } else {
        turns = [:]
    }
    let files = try FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: nil,
                                                           options: [.skipsHiddenFiles])
        .filter { !preparing || $0.pathExtension == "sample" }.sorted { $0.path < $1.path }
    guard !files.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
    for file in files {
        try autoreleasepool {
            let name = preparing ? file.deletingPathExtension().lastPathComponent : file.lastPathComponent
            let folder = output.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if preparing {
                guard let degrees = turns[name] else { throw CocoaError(.fileReadCorruptFile) }
                try prepare(file, degrees: degrees, folder: folder)
            } else {
                try render(file, folder: folder)
            }
        }
    }
    print("\(arguments[1]): \(files.count) document photographs.")
}

try main()
