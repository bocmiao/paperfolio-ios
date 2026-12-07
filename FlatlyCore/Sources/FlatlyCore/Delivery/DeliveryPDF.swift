import CoreGraphics
import CoreText
import Foundation
import PDFKit

public struct DeliveryOutput: Sendable {
    public let url: URL
    public let bytes: Int64
    public let pageCount: Int
}

public enum DeliveryPDF {
    private static let a4 = CGSize(width: 595.276, height: 841.89)

    /// Each body page goes through the app's normal searchable PDF exporter. PDFKit then inserts
    /// vector cover pages and attaches destinations without rasterizing the body or its text layer.
    public static func write(
        draft: DeliveryDraft,
        documentTitle: String,
        images: [UUID: URL],
        ocr: [UUID: OCRResult],
        directory: URL
    ) throws -> DeliveryOutput {
        let plan = try draft.plan(available: Set(images.keys))
        try Task.checkCancellation()
        let fm = FileManager.default
        // Each job has its own folder. Keep shared files available for delayed AirDrop or Files reads.
        if let old = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]) {
            let cutoff = Date().addingTimeInterval(-86400)
            for folder in old where UUID(uuidString: folder.lastPathComponent) != nil {
                if let created = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate, created < cutoff {
                    try? fm.removeItem(at: folder)
                }
            }
        }
        let job = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: job, withIntermediateDirectories: true)
        let bodyURL = job.appendingPathComponent(".body.pdf")
        let outputURL = job.appendingPathComponent(draft.fileName(documentTitle: documentTitle, pageCount: plan.pageCount))
        var finished = false
        defer {
            if finished { try? fm.removeItem(at: bodyURL) }
            else { try? fm.removeItem(at: job) }
        }
        let codec = ImageCodec()
        let quality = draft.quality
        let watermark = draft.watermark.trimmingCharacters(in: .whitespacesAndNewlines)
        try PDFExporter().writePDF(to: bodyURL, pageCount: plan.sheets.count, pageSize: .a4, compression: quality, title: documentTitle) { index in
            try Task.checkCancellation()
            let sheet = plan.sheets[index]
            let parts = try sheet.pages.map { id -> ExportPage in
                guard let url = images[id] else { throw DeliveryError.invalid("未找到材料页面。") }
                let image = try codec.decode(contentsOf: url, maxDimension: quality.maxPixelDimension)
                return ExportPage(image: image, ocr: ocr[id])
            }
            if sheet.layout == .identityCard {
                return try cardPage(parts, longestSide: quality.maxPixelDimension, watermark: watermark)
            }
            let part = parts[0]
            guard !watermark.isEmpty else { return part }
            let size = CGSize(width: part.image.width, height: part.image.height)
            let canvas = try bitmap(size)
            let bounds = CGRect(origin: .zero, size: size)
            canvas.draw(part.image, in: bounds)
            mark(watermark, in: bounds, on: canvas)
            guard let image = canvas.makeImage() else { throw DeliveryError.invalid("无法生成带水印的图片。") }
            return ExportPage(image: image, ocr: part.ocr)
        }
        try Task.checkCancellation()
        let covers = try makeCovers(plan: plan, title: documentTitle)
        guard let body = PDFDocument(url: bodyURL), let coverDoc = PDFDocument(data: covers), body.pageCount == plan.sheets.count else {
            throw DeliveryError.invalid("无法读取刚生成的 PDF。")
        }
        for i in 0..<plan.coverCount {
            guard let page = coverDoc.page(at: i) else { throw DeliveryError.invalid("目录页生成失败。") }
            body.insert(page, at: i)
        }
        let outline = PDFOutline()
        for (index, entry) in plan.entries.enumerated() {
            guard let page = body.page(at: entry.first - 1), let cover = body.page(at: index / DeliveryPlan.entriesPerCover) else {
                throw DeliveryError.invalid("目录页码与材料不符。")
            }
            let destination = PDFDestination(page: page, at: CGPoint(x: 0, y: page.bounds(for: .mediaBox).maxY))
            let node = PDFOutline()
            node.label = entry.name
            node.destination = destination
            outline.insertChild(node, at: index)
            let link = PDFAnnotation(bounds: rowRect(index % DeliveryPlan.entriesPerCover), forType: .link, withProperties: nil)
            link.action = PDFActionGoTo(destination: destination)
            let border = PDFBorder()
            border.lineWidth = 0
            link.border = border
            cover.addAnnotation(link)
        }
        body.outlineRoot = outline
        try Task.checkCancellation()
        guard body.write(to: outputURL),
              let verification = PDFDocument(url: outputURL),
              verification.pageCount == plan.pageCount,
              let bytes = try outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
            throw DeliveryError.invalid("交付文件校验失败，请重新生成。")
        }
        try Task.checkCancellation()
        finished = true
        return DeliveryOutput(url: outputURL, bytes: Int64(bytes), pageCount: plan.pageCount)
    }

    private static func rowRect(_ index: Int) -> CGRect {
        CGRect(x: 44, y: a4.height - 154 - CGFloat(index) * 33, width: a4.width - 88, height: 31)
    }

    private static func makeCovers(plan: DeliveryPlan, title: String) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: a4)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw DeliveryError.invalid("无法创建目录。")
        }
        for page in 0..<plan.coverCount {
            try Task.checkCancellation()
            context.beginPDFPage(nil)
            context.setFillColor(gray: 0.12, alpha: 1)
            text("材料目录", size: 27, at: CGPoint(x: 44, y: a4.height - 68), width: a4.width - 88, context: context)
            text(title, size: 14, at: CGPoint(x: 44, y: a4.height - 98), width: a4.width - 88, context: context)
            let start = page * DeliveryPlan.entriesPerCover
            let end = min(start + DeliveryPlan.entriesPerCover, plan.entries.count)
            for i in start..<end {
                let entry = plan.entries[i]
                let rect = rowRect(i - start)
                text(entry.name, size: 13, at: CGPoint(x: rect.minX, y: rect.minY + 9), width: rect.width - 90, context: context)
                let range = entry.first == entry.last ? "\(entry.first)" : "\(entry.first)–\(entry.last)"
                text(range, size: 13, at: CGPoint(x: rect.maxX - 75, y: rect.minY + 9), width: 75, rightAligned: true, context: context)
                context.setStrokeColor(gray: 0.85, alpha: 1)
                context.setLineWidth(0.5)
                context.move(to: CGPoint(x: rect.minX, y: rect.minY))
                context.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                context.strokePath()
            }
            text("目录 \(page + 1)/\(plan.coverCount)   ·   全文 \(plan.pageCount) 页", size: 10, at: CGPoint(x: 44, y: 42), width: 420, context: context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private static func text(_ value: String, size: CGFloat, at point: CGPoint, width: CGFloat, rightAligned: Bool = false, context: CGContext) {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("PingFangSC-Regular" as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        let original = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
        let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        let line = CTLineCreateTruncatedLine(original, Double(width), .end, ellipsis) ?? original
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: point.x + (rightAligned ? max(0, width - lineWidth) : 0), y: point.y)
        CTLineDraw(line, context)
    }

    private static func bitmap(_ size: CGSize) throws -> CGContext {
        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw DeliveryError.invalid("页面太大，无法分配图像内存。")
        }
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        canvas.interpolationQuality = .high
        return canvas
    }

    /// A crop already flush with an ID-1 card is required. The physical card box is prescribed
    /// in millimetres on A4; canvas coordinates and OCR boxes are both bottom-left based.
    private static func cardPage(_ parts: [ExportPage], longestSide: Int, watermark: String) throws -> ExportPage {
        let height = CGFloat(longestSide)
        let width = (height * 210 / 297).rounded()
        let canvas = try bitmap(CGSize(width: width, height: height))
        var lines: [OCRLine] = []
        for (i, part) in parts.enumerated() {
            let ratio = CGFloat(part.image.width) / CGFloat(part.image.height)
            let landscape = ratio >= 1
            let longToShort = landscape ? ratio : 1 / ratio
            guard abs(longToShort / (85.60 / 53.98) - 1) <= 0.05 else {
                throw DeliveryError.invalid("证件页宽高比不符。请先将四角裁到卡片边缘，或改为逐页输出。")
            }
            let w = width * (landscape ? 85.60 : 53.98) / 210
            let h = height * (landscape ? 53.98 : 85.60) / 297
            let centerY = parts.count == 1 ? height / 2 : height * (i == 0 ? 0.69 : 0.31)
            let rect = CGRect(x: (width - w) / 2, y: centerY - h / 2, width: w, height: h)
            canvas.draw(part.image, in: rect)
            if !watermark.isEmpty { mark(watermark, in: rect, on: canvas) }
            for var line in part.ocr?.lines ?? [] {
                let box = line.boundingBox
                line.boundingBox = CGRect(x: (rect.minX + box.minX * w) / width, y: (rect.minY + box.minY * h) / height,
                                          width: box.width * w / width, height: box.height * h / height)
                lines.append(line)
            }
        }
        guard let image = canvas.makeImage() else { throw DeliveryError.invalid("证件排版失败。") }
        return ExportPage(image: image, ocr: OCRResult(lines: lines))
    }

    /// Burn the purpose into the pixels. Standard searchable OCR remains on the visible material.
    private static func mark(_ value: String, in rect: CGRect, on canvas: CGContext) {
        canvas.saveGState()
        defer { canvas.restoreGState() }
        canvas.clip(to: rect)
        canvas.setFillColor(gray: 0.34, alpha: 0.33)
        let width = rect.width * 0.78
        let preferred = min(rect.width, rect.height) * 0.052
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, preferred, nil)
        let attr = NSAttributedString(string: value, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let measured = CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attr), nil, nil, nil))
        let size = preferred * min(1, width * 0.97 / max(measured, 1))
        for fraction: CGFloat in [0.28, 0.68] {
            canvas.saveGState()
            canvas.translateBy(x: rect.midX - width * 0.45, y: rect.minY + rect.height * fraction)
            canvas.rotate(by: .pi / 9)
            text(value, size: size, at: .zero, width: width, context: canvas)
            canvas.restoreGState()
        }
    }
}
