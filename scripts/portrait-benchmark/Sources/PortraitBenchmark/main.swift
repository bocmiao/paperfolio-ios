import CoreGraphics
import CoreText
import CryptoKit
import FlatlyCore
import Foundation

private struct Measurement: Codable {
    let sourceSHA256: String
    let inputWidth: Int
    let inputHeight: Int
    let mixedRegions: [String: [Int]]
    let files: [String: ImageRecord]
}

private struct ImageRecord: Codable {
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

/// Fixed synthetic layout. All recorded rectangles use PNG top-left [x, y, width, height].
/// Fit the full frame rather than cutting off a subject near the border.
private func mixedPage(_ portrait: CGImage) throws -> (CGImage, [String: [Int]]) {
    let ctx = try canvas(1100, 780)
    let ink = CGColor(srgbRed: 0.12, green: 0.15, blue: 0.17, alpha: 1)
    let red = CGColor(srgbRed: 0.79, green: 0.09, blue: 0.13, alpha: 1)
    func text(_ value: String, _ x: CGFloat, _ baseline: CGFloat, _ size: CGFloat, _ color: CGColor) {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("PingFangSC-Regular" as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
        ctx.setFillColor(color)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: 780 - baseline)
        CTLineDraw(line, ctx)
    }
    func rule(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat) {
        ctx.setFillColor(gray: 0.56, alpha: 1)
        ctx.fill(CGRect(x: x, y: 780 - top - 1, width: width, height: 1))
    }
    ctx.setStrokeColor(gray: 0.48, alpha: 1)
    ctx.setLineWidth(2)
    ctx.stroke(CGRect(x: 26, y: 24, width: 1048, height: 732))
    text("人像与文字混排测试", 60, 79, 34, ink)
    text("合成版面  /  非真实证件", 790, 74, 21, ink)
    rule(60, 97, 980)
    let scale = min(270.0 / Double(portrait.width), 330.0 / Double(portrait.height))
    let w = max(1, Int((Double(portrait.width) * scale).rounded()))
    let h = max(1, Int((Double(portrait.height) * scale).rounded()))
    let x = 60 + (270 - w) / 2, y = 121 + (330 - h) / 2
    ctx.draw(portrait, in: CGRect(x: x, y: 780 - y - h, width: w, height: h))
    ctx.stroke(CGRect(x: 58, y: 780 - 453, width: 274, height: 334))
    let lines = [
        "样本用途    检查人像高光与面部细节",
        "对照内容    左侧照片、细字、表格与红色印记",
        "文字样例    春风吹过河岸，树影落在白纸上。",
        "数字样例    0123456789   10.5%   2026 / 12",
        "混合字符    Aa Bb Cc  口日目田  己已巳  8B0O",
        "备注说明    版面不含姓名、地址和证件号码。"
    ]
    for (index, value) in lines.enumerated() {
        let baseline = CGFloat(154 + 54 * index)
        text(value, 365, baseline, index == 4 ? 18 : 22, ink)
        rule(365, baseline + 14, 670)
    }
    rule(60, 488, 980)
    for (index, size) in [24, 20, 17, 14, 12].enumerated() {
        text("印刷细字测试  清晰保留横竖撇捺与字间空隙  0123456789", 64,
             CGFloat(535 + 40 * index), CGFloat(size), ink)
    }
    ctx.setStrokeColor(red)
    ctx.setLineWidth(6)
    ctx.strokeEllipse(in: CGRect(x: 845, y: 780 - 696, width: 168, height: 168))
    ctx.setLineWidth(2)
    ctx.strokeEllipse(in: CGRect(x: 854, y: 780 - 687, width: 150, height: 150))
    text("测试", 885, 628, 44, red)
    guard let result = ctx.makeImage() else { throw FlatlyCoreError.invalidImage }
    return (result, ["photo": [x, y, w, h], "text": [356, 117, 687, 334], "fineText": [59, 506, 730, 208],
                     "stamp": [838, 521, 182, 182], "paper": [357, 453, 675, 30]])
}

private func measure(_ file: URL, in root: URL) throws {
    let name = file.deletingPathExtension().lastPathComponent
    let folder = root.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let codec = ImageCodec()
    let data = try Data(contentsOf: file, options: .mappedIfSafe)
    let decoded = try codec.decode(data, maxDimension: 1100)
    guard max(decoded.width, decoded.height) <= 1100,
          let input = try rgbCanvas(decoded).makeImage() else { throw FlatlyCoreError.invalidImage }
    let renderer = PageRenderer()
    var records: [String: ImageRecord] = [:]
    func run(_ source: CGImage, _ name: String, _ recipe: PageRenderRecipe) throws {
        try autoreleasepool {
            let rendered = try renderer.render(source, recipe: recipe)
            let key = name + ".png"
            let url = folder.appendingPathComponent(key)
            try codec.writePNG(rendered, to: url)
            let png = try Data(contentsOf: url)
            let reopened = try codec.decode(png)
            guard reopened.width == source.width, reopened.height == source.height else {
                throw FlatlyCoreError.processingFailed("Unexpected output dimensions")
            }
            let pixels = try pixelDigest(reopened)
            if recipe.filter == .original && recipe.adjustments == .none {
                guard pixels == (try pixelDigest(source)) else {
                    throw FlatlyCoreError.processingFailed("Unfiltered pixels changed")
                }
            }
            records[key] = ImageRecord(width: reopened.width, height: reopened.height, bytes: png.count,
                                       pngSHA256: digest(png), decodedSRGBPixelSHA256: pixels)
        }
    }
    for filter in [ScanFilter.original, .color, .enhanceAndSharpen, .lightText, .grayscale] {
        try run(input, filter.rawValue, PageRenderRecipe(filter: filter, captureQuality: .standard))
    }
    var manual = PageRenderRecipe(filter: .original, captureQuality: .standard)
    manual.adjustments.shadows = .strong
    manual.adjustments.brightness = .standard
    try run(input, "shadowsBrightness", manual)
    let (mixed, regions) = try mixedPage(input)
    try run(mixed, "mixed-original", PageRenderRecipe(filter: .original, captureQuality: .standard))
    try run(mixed, "mixed-enhanceAndSharpen", PageRenderRecipe(filter: .enhanceAndSharpen, captureQuality: .standard))
    let record = Measurement(sourceSHA256: digest(data), inputWidth: input.width, inputHeight: input.height,
                             mixedRegions: regions, files: records)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(record).write(to: folder.appendingPathComponent("measurements.json"), options: .atomic)
}

private func main() throws {
    guard CommandLine.arguments.count == 3 else { throw CocoaError(.fileReadInvalidFileName) }
    let inputs = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let results = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    let files = try FileManager.default.contentsOfDirectory(at: inputs, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "sample" }.sorted { $0.path < $1.path }
    guard !files.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
    for file in files { try autoreleasepool { try measure(file, in: results) } }
    print("Verified \(files.count) inputs and \(files.count * 8) PNG files.")
}

try main()
