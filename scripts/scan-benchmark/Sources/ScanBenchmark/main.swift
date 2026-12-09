import CoreGraphics
import CryptoKit
import FlatlyCore
import Foundation

// Run on a Mac with two directories as arguments, containing the named input JPEGs and results.
let inputs = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let results = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let files = try FileManager.default.contentsOfDirectory(at: inputs, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "jpg" }.sorted { $0.path < $1.path }
guard !files.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
for photo in files {
    try autoreleasepool { try measure(photo, results: results) }
}

func measure(_ photo: URL, results: URL) throws {
    let codec = ImageCodec()
    let compact = ProcessInfo.processInfo.environment["COMPACT"] == "true"
    let compareDetail = ProcessInfo.processInfo.environment["COMPARE_DETAIL"] == "true"
    let name = photo.deletingPathExtension().lastPathComponent
    let folder = results.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let data = try Data(contentsOf: photo)
    let preview = try codec.decode(data, maxDimension: 2000)
    let detection = try DocumentDetector().detect(in: preview)
    // Shadow close-ups already fill the frame and don't show four paper corners.
    let full = name.hasPrefix("shade") || name.hasPrefix("cn")
    let quad = full ? Quadrilateral.fullFrame : detection.quad
    let quality = ScanQuality.standard
    let source = try codec.decode(data, maxDimension: quality.sourceDecodeLimit(pageArea: Double(quad.area)))
    let corrected: CGImage
    if quad == .fullFrame {
        corrected = try ImageTransforms().resized(source, maxDimension: quality.maxPixelDimension)
    } else {
        corrected = try PerspectiveCorrector().correct(source, to: quad, focalLength35mm: codec.focalLength35mm(of: data),
                                                       maxDimension: quality.maxPixelDimension)
    }
    let upright = name.hasPrefix("cnTurn") ? try ImageTransforms().rotate(corrected, by: .threeQuarters) : corrected
    let original = try codec.jpegData(upright, quality: 0.92)
    if !compact { try original.write(to: folder.appendingPathComponent("crop.jpg")) }
    let digest = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
    let metadata: [String: Any] = [
        "method": detection.source.rawValue, "confidence": detection.confidence,
        "cropSHA256": digest,
        "corners": detection.quad.flippedVertically().corners.map { [$0.x, $0.y] },
        "fullFrameInput": full, "width": upright.width, "height": upright.height,
        "sourceBytes": data.count
    ]
    try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
        .write(to: folder.appendingPathComponent("scan.json"))
    // Selecting a filter in the editor reloads the stored corrected original.
    let edited = try codec.decode(original)
    #if MEASURE_GEOMETRY
    if !compareDetail && (full || name == "book2" || name.hasPrefix("page")) {
        let flat = try BookPageFlattener().flatten(edited)
        let changed = !(edited === flat)
        try Data((changed ? "applied" : "unchanged").utf8).write(to: folder.appendingPathComponent("geometry.txt"))
        if changed {
            try codec.jpegData(flat, quality: 0.92).write(to: folder.appendingPathComponent("flat.jpg"))
            let combined = try PageRenderer().render(edited, recipe: .init(filter: .color, captureQuality: quality, flattenBook: true))
            try codec.jpegData(combined, quality: 0.90).write(to: folder.appendingPathComponent("flat-color.jpg"))
        }
    }
    #endif
    // Separate controls on the same corrected pixels for visual inspection.
    if !compact && (name.hasPrefix("shade") || name == "page00411" || name == "invoice_02") {
        let controls: [(String, WritableKeyPath<PageAdjustments, AdjustmentStrength>)] = [
            ("brightness", \.brightness), ("shadows", \.shadows), ("sharpness", \.sharpness)
        ]
        for (control, key) in controls {
            var recipe = PageRenderRecipe(captureQuality: quality)
            recipe.adjustments[keyPath: key] = control == "brightness" ? .standard : .strong
            let preview = try PageRenderer().render(edited, recipe: recipe)
            try codec.jpegData(preview, quality: 0.90).write(to: folder.appendingPathComponent(control + ".jpg"))
        }
    }
    #if BUILD_THREE || REFERENCE_BUILD
    let filters: [ScanFilter] = [.color, .blackAndWhite]
    #else
    let filters: [ScanFilter] = compareDetail ? [.color, .enhanceAndSharpen, .lightText] : [.color, .blackAndWhite]
    #endif
    for filter in filters {
        let recipe = PageRenderRecipe(filter: filter, captureQuality: quality)
        let raster = try PageRenderer().render(edited, recipe: recipe)
        #if REFERENCE_BUILD
        let stored = try codec.jpegData(raster, quality: 0.9)
        #else
        let stored = try codec.processedData(raster, recipe: recipe)
        #endif
        let levels: [CompressionLevel] = !compact && filter == .color && !name.hasPrefix("cn") ? [.low, .medium, .high] : [.medium]
        for level in levels {
            let stem = filter.rawValue + "-" + level.rawValue
            #if REFERENCE_BUILD
            let decoded = try codec.decode(stored, maxDimension: level.exportPixelLimit)
            let jpeg = try JPEGExporter().makeJPEG(decoded, compression: level)
            let page = ExportPage(image: decoded, ocr: nil)
            #else
            let jpeg = try JPEGExporter().makeJPEG(processedData: stored, compression: level)
            let page = try ExportPage(processedData: stored, compression: level, ocr: nil)
            #endif
            let pdf = try PDFExporter().makePDF(pages: [page], pageSize: .fitToContent, compression: level, title: "Scan")
            if !compact { try jpeg.write(to: folder.appendingPathComponent(stem + ".jpg")) }
            try pdf.write(to: folder.appendingPathComponent(stem + ".pdf"))
            guard let document = CGPDFDocument(folder.appendingPathComponent(stem + ".pdf") as CFURL),
                  document.numberOfPages == 1, document.page(at: 1) != nil else { throw CocoaError(.fileReadCorruptFile) }
            print("\(name) \(stem) \(raster.width)x\(raster.height) JPEG \(jpeg.count) PDF \(pdf.count)")
        }
    }
}
