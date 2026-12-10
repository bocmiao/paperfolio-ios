import XCTest
import UIKit
import PDFKit
import FlatlyCore
@testable import Paperfolio

final class PDFBindingTests: XCTestCase {
    @MainActor func testHeldImportTaskIsReusedAndDiscardedExactlyOnce() async {
        var cache = StagedImportTasks()
        var starts = 0
        func stage() -> StagedImportTasks.Work {
            starts += 1
            return Task { nil }
        }
        _ = await cache.task(at: 0, start: stage).value
        cache.received(at: 0, action: .hold)
        _ = await cache.task(at: 0, start: stage).value
        XCTAssertEqual(starts, 1)
        cache.received(at: 0, action: .save)
        XCTAssertTrue(cache.takeAll().isEmpty)
        _ = cache.task(at: 1, start: stage)
        cache.received(at: 1, action: .hold)
        XCTAssertEqual(cache.takeAll().count, 1)
        XCTAssertTrue(cache.takeAll().isEmpty)
        XCTAssertEqual(starts, 2)
    }
    func testImportOnlyAutomaticallyAcceptsReliableEdgesAfterDiscardDecision() {
        let reliable = DetectedDocument(quad: .fullFrame, confidence: 0.9, source: .segmentation)
        let weak = DetectedDocument(quad: .fullFrame, confidence: 0.1, source: .segmentation)
        let rectangle = DetectedDocument(quad: .fullFrame, confidence: 1, source: .rectangles)
        let missing = DetectedDocument(quad: .fullFrame, confidence: 0, source: .fullFrame)
        for detection in [reliable, weak, rectangle, missing, nil] {
            XCTAssertEqual(StagedPageAction(detection: detection, automaticallyAccepts: true, confirmingDiscard: true), .hold)
        }
        XCTAssertEqual(StagedPageAction(detection: reliable, automaticallyAccepts: true, confirmingDiscard: false), .save)
        XCTAssertEqual(StagedPageAction(detection: reliable, automaticallyAccepts: false, confirmingDiscard: false), .adjust)
        for detection in [weak, rectangle, missing] {
            XCTAssertEqual(StagedPageAction(detection: detection, automaticallyAccepts: true, confirmingDiscard: false), .adjust)
        }
        XCTAssertEqual(StagedPageAction(detection: nil, automaticallyAccepts: true, confirmingDiscard: false), .skip)
    }
    @MainActor func testScanQualityPreservesSourceAndRealPixelSizesThroughJPEGExport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PageImageStore(rootDirectory: root)
        let processor = ScanProcessor(imageStore: store)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 4400, height: 560)
        let input = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            context.fill(CGRect(x: 20, y: 20, width: 180, height: 60))
        }
        let staged = try await processor.stageImport(imageData: input, previewMaxDimension: 240)
        XCTAssertLessThanOrEqual(staged.image.width, 240)
        XCTAssertEqual(try store.read(for: staged.id, kind: .source), input)
        for (tier, pixels) in [(ScanQuality.compact, 1600), (.standard, 2800), (.detailed, 4032)] {
            let page = try await processor.finishImport(pageID: staged.id, quad: .fullFrame, recipe: tier.scanRecipe)
            XCTAssertEqual(page.widthPx, pixels)
            XCTAssertEqual(page.recipe.captureQuality, tier)
            let current = try ImageCodec().decode(try store.read(for: staged.id, kind: .processed))
            XCTAssertEqual(current.width, pixels)
            let jpeg = try await processor.exportImages(pageIDs: [page.id], compression: .medium, asPNG: false, title: "清晰度")
            defer { ScanProcessor.removeTemporaryExport(jpeg) }
            let file = try XCTUnwrap(jpeg.first)
            XCTAssertEqual(try ImageCodec().decode(contentsOf: file).width, pixels)
            let pdf = try await processor.exportPDF(pageIDs: [page.id], ocr: [:], pageSize: .a4, compression: .medium, title: "清晰度")
            defer { ScanProcessor.removeTemporaryExport([pdf]) }
            // Quartz writes the embedded JPEG's /Width in its image XObject dictionary.
            let body = String(decoding: try Data(contentsOf: pdf), as: UTF8.self)
            XCTAssertNotNil(body.range(of: "/Width\\s+\(pixels)\\b", options: .regularExpression))
        }
        let reset = try await processor.readjustCorners(pageID: staged.id, quad: .fullFrame, recipe: ScanQuality.compact.scanRecipe)
        XCTAssertEqual(reset.width, 1600)
        XCTAssertEqual(try store.read(for: staged.id, kind: .source), input)
        let legacyID = UUID()
        try store.write(input, for: legacyID, kind: .original)
        let legacyRecipe = try JSONDecoder().decode(PageRenderRecipe.self, from: Data(#"{"filter":"original","rotation":0}"#.utf8))
        XCTAssertNil(legacyRecipe.captureQuality)
        let oldPage = try await processor.readjustCorners(pageID: legacyID, quad: .fullFrame, recipe: legacyRecipe)
        XCTAssertEqual(oldPage.width, 4400)
        let oldFiles = try await processor.exportImages(pageIDs: [legacyID], compression: .low, asPNG: false, title: "已有大图")
        defer { ScanProcessor.removeTemporaryExport(oldFiles) }
        let oldJPEG = try XCTUnwrap(oldFiles.first)
        XCTAssertEqual(try ImageCodec().decode(contentsOf: oldJPEG).width, 4400)
        let initial = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 80, height: 40), format: format).image { _ in }.cgImage)
        let apple = try await processor.preparePage(correctedImage: initial, recipe: ScanQuality.detailed.scanRecipe)
        XCTAssertEqual(apple.widthPx, 80)
        XCTAssertTrue(apple.hasSource)
        XCTAssertEqual(try ImageCodec().decode(try store.read(for: apple.id, kind: .source)).width, 80)
    }

    @MainActor func testPDFImportRetainsChosenVectorPageAndScanSize() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("input.pdf")
        let writer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 400))
        try writer.writePDF(to: input) { context in
            for text in ["FIRST", "SECOND"] {
                context.beginPage()
                (text as NSString).draw(at: .zero, withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
            }
        }
        let store = PageImageStore(rootDirectory: root)
        let processor = ScanProcessor(imageStore: store)
        let page = try await processor.preparePDFPage(at: input, index: 1, recipe: ScanQuality.compact.scanRecipe)
        XCTAssertEqual(page.heightPx, 1600)
        let retained = try XCTUnwrap(PDFDocument(data: store.read(for: page.id, kind: .source)))
        XCTAssertEqual(retained.pageCount, 1)
        XCTAssertTrue(retained.page(at: 0)?.string?.contains("SECOND") == true)
        let preview = try await processor.loadCornerAdjustSource(pageID: page.id, maxDimension: 300)
        XCTAssertEqual(preview.height, 300)
    }

    @MainActor func testCameraPreservesEachShotsOptionsAndEstimatesOnlyCurrentPages() async throws {
        let services = try AppServices.makeEphemeral()
        defer { try? FileManager.default.removeItem(at: services.store.imageStore.rootDirectory) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 240, height: 320)
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            context.fill(CGRect(x: 24, y: 30, width: 80, height: 10))
        }.cgImage)
        let data = try ImageCodec().jpegData(image, quality: 0.9)
        let pages = CameraPageQueue()
        let first = PageRenderRecipe(filter: .grayscale, captureQuality: .compact)
        let second = PageRenderRecipe(filter: .original, captureQuality: .detailed)
        pages.add(data, processor: services.processor, isCameraPhoto: false, recipe: first)
        pages.add(data, processor: services.processor, isCameraPhoto: false, recipe: second)
        XCTAssertEqual(pages.shots.map(\.sourceByteCount), [data.count, data.count])
        XCTAssertEqual(pages.shots.map(\.recipe), [first, second])
        let ids = pages.shots.map(\.id)
        for id in ids {
            let staged = await pages.page(for: id)
            XCTAssertNotNil(staged)
        }
        XCTAssertEqual(pages.shots.map(\.sourceWidth), [240, 240])
        XCTAssertEqual(pages.shots.map(\.sourceHeight), [320, 320])
        let draft = CaptureReviewDraft()
        draft.outlines = [ids[0]: .fullFrame, ids[1]: .fullFrame]
        let unit = ScanPreferences.estimatedBytes(width: 240, height: 320)
        XCTAssertEqual(pages.estimatedBytes(outlines: draft.outlines), 2 * unit)
        var cropped = draft.outlines
        cropped[ids[1]] = Quadrilateral(topLeft: CGPoint(x: 0, y: 1), topRight: CGPoint(x: 0.5, y: 1),
                                       bottomRight: CGPoint(x: 0.5, y: 0.5), bottomLeft: CGPoint(x: 0, y: 0.5))
        XCTAssertEqual(pages.estimatedBytes(outlines: cropped), unit + ScanPreferences.estimatedBytes(width: 120, height: 160))
        var corrected = second
        corrected.filter = .color
        pages.setRecipe(corrected, for: ids[1])
        XCTAssertEqual(pages.recipe(for: ids[0]), first)
        var published: ScanDocument?
        let work = try XCTUnwrap(draft.save(pages, quality: .standard, services: services, target: nil) { published = $0 })
        await work.value
        let document = try XCTUnwrap(published)
        XCTAssertEqual(document.orderedPages.map(\.recipe), [first, corrected])
        XCTAssertTrue(document.orderedPages.allSatisfy { $0.hasSource && $0.ocr == nil })
    }

    @MainActor func testCameraProofUsesStagedEXIFFocalLengthAndMatchesFullResolutionSave() async throws {
        let services = try AppServices.makeEphemeral()
        defer { try? FileManager.default.removeItem(at: services.store.imageStore.rootDirectory) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let size = CGSize(width: 756, height: 1008)
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.cgImage)
        let pages = CameraPageQueue()
        let jpeg = try ImageCodec().jpegData(image, quality: 0.9, focalLength35mm: 26)
        pages.add(jpeg, processor: services.processor, isCameraPhoto: false)
        let staged = await pages.page(at: 0)
        let page = try XCTUnwrap(staged)
        XCTAssertEqual(page.focalLength35mm, 26)
        // A4 paper pitched 30° at a 26 mm-equivalent camera. Ignoring EXIF squashes the sheet.
        let quad = Quadrilateral(topLeft: CGPoint(x: 0.23868, y: 0.86570), topRight: CGPoint(x: 0.88429, y: 0.86570),
                                 bottomRight: CGPoint(x: 0.76396, y: 0.34383), bottomLeft: CGPoint(x: 0.32051, y: 0.34383))
        let canvas = try await services.processor.loadImage(pageID: page.id, kind: .source, maxDimension: 756)
        let preview = try await services.processor.previewScan(source: canvas, focalLength35mm: page.focalLength35mm, quad: quad)
        let saved = try await services.processor.finishImport(pageID: page.id, quad: quad, recipe: ScanQuality.detailed.scanRecipe)
        let ratio = Double(preview.height) / Double(preview.width)
        XCTAssertEqual(ratio, 297.0 / 210.0, accuracy: 0.015)
        XCTAssertEqual(ratio, Double(saved.heightPx) / Double(saved.widthPx), accuracy: 0.01)
        XCTAssertGreaterThan(saved.widthPx, preview.width * 2)
    }

    @MainActor func testCameraReviewRetriesTheWholeDraftInOrderAndKeepsItsOriginals() async throws {
        let services = try AppServices.makeEphemeral()
        let store = services.store.imageStore
        defer { try? FileManager.default.removeItem(at: store.rootDirectory) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 600, height: 300), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
        }.cgImage)
        let pages = CameraPageQueue()
        pages.addSystemPages(CapturedImageQueue(count: 2) { _ in image }, processor: services.processor)
        let first = await pages.page(at: 0)
        let second = await pages.page(at: 1)
        let a = try XCTUnwrap(first), b = try XCTUnwrap(second)
        let original = try store.read(for: a.id, kind: .source)
        let restored = try store.read(for: b.id, kind: .source)
        XCTAssertEqual(a.detection.quad, .fullFrame)
        let quad = Quadrilateral(topLeft: CGPoint(x: 0.2, y: 0.8), topRight: CGPoint(x: 0.8, y: 0.8),
                                 bottomRight: CGPoint(x: 0.8, y: 0.2), bottomLeft: CGPoint(x: 0.2, y: 0.2))
        let draft = CaptureReviewDraft()
        draft.outlines[pages.shots[0].id] = quad
        let target = services.store.createDocument(title: "已有文稿")
        var published = 0
        func save() -> Task<Void, Never>? {
            draft.save(pages, quality: .standard, services: services, target: target) { result in
                XCTAssertEqual(result.id, target.id)
                published += 1
            }
        }
        // Simulate an unreadable second source after the first page has rendered.
        try store.write(Data([0]), for: b.id, kind: .source)
        let failedAttempt = try XCTUnwrap(save())
        XCTAssertNil(save())
        await failedAttempt.value
        XCTAssertEqual(published, 0)
        XCTAssertTrue(target.pages.isEmpty)
        XCTAssertEqual(draft.selection, pages.shots[1].id)
        XCTAssertNotNil(draft.error)
        try store.write(restored, for: b.id, kind: .source)
        let retry = try XCTUnwrap(save())
        await retry.value
        XCTAssertEqual(published, 1)
        XCTAssertNil(save())
        let ordered = target.orderedPages
        XCTAssertEqual(ordered.map(\.id), [a.id, b.id])
        XCTAssertEqual(ordered.map(\.detectedQuad), [quad, .fullFrame])
        XCTAssertTrue(ordered.allSatisfy { $0.hasSource && $0.ocr == nil })
        XCTAssertEqual(try store.read(for: a.id, kind: .source), original)
        let reviewSource = try await services.processor.loadImage(pageID: a.id, kind: .source, maxDimension: ScanProcessor.reviewMaxDimension)
        let preview = try await services.processor.previewScan(source: reviewSource, focalLength35mm: a.focalLength35mm, quad: quad)
        XCTAssertEqual(preview.width, ordered[0].widthPx)
        XCTAssertEqual(preview.height, ordered[0].heightPx)
    }

    @MainActor func testStoppingSystemScanKeepsTheCurrentPageAndExcludesTheRest() async throws {
        let services = try AppServices.makeEphemeral()
        let store = services.store.imageStore
        defer { try? FileManager.default.removeItem(at: store.rootDirectory) }
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 64, height: 96)).image { _ in }.cgImage)
        let existing = try await services.processor.preparePage(correctedImage: image)
        let target = services.assembler.append([existing], to: nil).document
        let pages = CameraPageQueue()
        pages.addSystemPages(CapturedImageQueue(count: 3) { _ in image }, processor: services.processor)
        var stagedIDs: [UUID] = []
        for index in 0..<3 {
            let page = await pages.page(at: index)
            stagedIDs.append(try XCTUnwrap(page).id)
        }

        let draft = CaptureReviewDraft()
        var publications = 0
        let work = try XCTUnwrap(draft.save(pages, quality: .standard, services: services, target: target) { document in
            XCTAssertEqual(document.id, target.id)
            publications += 1
        })
        // The save begins on page 1; request the stop on the same actor before its render finishes.
        XCTAssertEqual(draft.savingPage, 1)
        draft.requestStopAfterCurrentPage()
        await work.value

        XCTAssertEqual(publications, 1)
        XCTAssertEqual(target.orderedPages.map(\.id), [existing.id, stagedIDs[0]])
        XCTAssertEqual(pages.count, 1)
        for unused in stagedIDs.dropFirst() {
            XCTAssertNil(services.store.page(id: unused))
            XCTAssertFalse(store.exists(for: unused, kind: .processed))
        }
        XCTAssertNil(draft.savingPage)
        XCTAssertNil(draft.error)
    }

    @MainActor func testSystemCameraQueuesPagesLazilyAndReportsFailedPages() throws {
        let fixture = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { _ in }.cgImage)
        var requested: [Int] = []
        let queue = CapturedImageQueue(count: 4) { index in
            requested.append(index)
            return index == 1 ? nil : fixture
        }
        XCTAssertTrue(requested.isEmpty)
        XCTAssertNoThrow(try XCTUnwrap(queue.next()).get())
        XCTAssertThrowsError(try XCTUnwrap(queue.next()).get())
        XCTAssertNoThrow(try XCTUnwrap(queue.next()).get())
        queue.discardRemaining()
        XCTAssertNil(queue.next())
        XCTAssertEqual(requested, [0, 1, 2])
    }
    @MainActor func testMarkupPDFCompressionKeepsEditableAnnotationsAndNativeText() async throws {
        // A large lossless image painted into a small page gives screen optimization work to do.
        let edge = 1600
        var noise = [UInt8](repeating: 0, count: edge * edge)
        var seed: UInt32 = 321
        for i in noise.indices {
            seed = 1_664_525 &* seed &+ 1_013_904_223
            noise[i] = UInt8(truncatingIfNeeded: seed >> 24)
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(noise) as CFData))
        let raster = try XCTUnwrap(CGImage(width: edge, height: edge, bitsPerComponent: 8, bitsPerPixel: 8,
                                           bytesPerRow: edge, space: CGColorSpaceCreateDeviceGray(),
                                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 320, height: 400)).pdfData { context in
            context.beginPage()
            context.cgContext.draw(raster, in: CGRect(x: 30, y: 40, width: 230, height: 230))
            ("Invoice 2026" as NSString).draw(at: CGPoint(x: 16, y: 12), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
        }
        let document = try XCTUnwrap(PDFDocument(data: data))
        let first = try XCTUnwrap(document.page(at: 0))
        let range = try XCTUnwrap(document.findString("Invoice", withOptions: []).first).bounds(for: first)
        let highlight = try XCTUnwrap(PDFMarkup.highlight(on: first, rect: range))
        _ = try XCTUnwrap(PDFMarkup.note(on: first, at: CGPoint(x: 25, y: 200), text: "保留校对意见"))
        _ = try XCTUnwrap(PDFMarkup.ink(on: first, points: [CGPoint(x: 50, y: 90), CGPoint(x: 70, y: 100)]))
        let snapshot = MarkupPDFFile(try XCTUnwrap(document.dataRepresentation()))
        let encoder = MarkupPDFEncoder()
        for level in CompressionLevel.allCases {
            let ready = try await encoder.compressed(snapshot, level: level)
            if level == .low { XCTAssertEqual(ready.bytes, snapshot.bytes) }
            if level == .high { XCTAssertLessThan(ready.bytes.count, snapshot.bytes.count) }
            XCTAssertLessThanOrEqual(ready.bytes.count, snapshot.bytes.count)
            let reopened = try XCTUnwrap(PDFDocument(data: ready.bytes))
            let page = try XCTUnwrap(reopened.page(at: 0))
            XCTAssertEqual(page.bounds(for: .mediaBox), first.bounds(for: .mediaBox))
            XCTAssertTrue(page.string?.contains("Invoice 2026") == true)
            XCTAssertEqual(page.annotations.count, 3)
            let mark = try XCTUnwrap(page.annotations.first { PDFMarkup.isAnnotation($0, ofType: .highlight) })
            XCTAssertTrue(mark.bounds.intersects(highlight.bounds))
            XCTAssertEqual(mark.quadrilateralPoints?.count, 4)
            let note = try XCTUnwrap(page.annotations.first { PDFMarkup.isAnnotation($0, ofType: .freeText) })
            XCTAssertEqual(note.contents, "保留校对意见")
            let ink = try XCTUnwrap(page.annotations.first { PDFMarkup.isAnnotation($0, ofType: .ink) })
            XCTAssertTrue(ink.paths?.isEmpty == false)
        }
        XCTAssertEqual(first.annotations.count, 3)
    }

    @MainActor func testRasterExportUsesEditedPageDimensionsAndPreservesPageOrder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PageImageStore(rootDirectory: root)
        let processor = ScanProcessor(imageStore: store)
        let ids = [UUID(), UUID()]
        let dimensions = [CGSize(width: 2100, height: 160), CGSize(width: 800, height: 960)]
        let drawing = UIGraphicsImageRendererFormat()
        drawing.scale = 1
        drawing.opaque = true
        for (id, size) in zip(ids, dimensions) {
            let png = UIGraphicsImageRenderer(size: size, format: drawing).pngData { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                UIColor.black.setFill()
                context.fill(CGRect(x: 20, y: 10, width: 100, height: 50))
            }
            try store.write(png, for: id, kind: .processed)
        }
        let urls = try await processor.exportImages(pageIDs: ids, compression: .high, asPNG: true, title: "扫描件")
        defer { ScanProcessor.removeTemporaryExport(urls) }
        XCTAssertEqual(urls.map(\.lastPathComponent), ["扫描件 1.png", "扫描件 2.png"])
        for (url, size) in zip(urls, dimensions) {
            let data = try Data(contentsOf: url)
            XCTAssertEqual(Array(data.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
            let image = try ImageCodec().decode(data)
            XCTAssertEqual(image.width, Int(size.width))
            XCTAssertEqual(image.height, Int(size.height))
        }
        let receipt = try await MeasuredExport.measure(urls)
        let bytes = try urls.map { Int64(try Data(contentsOf: $0).count) }
        XCTAssertEqual(receipt.urls, urls)
        XCTAssertEqual(receipt.files.map(\.bytes), bytes)
        XCTAssertEqual(receipt.totalBytes, bytes.reduce(0, +))
        let smallPNG = try await processor.exportImages(pageIDs: ids, compression: .low, asPNG: true,
                                                        pngResolution: .compact, title: "小尺寸 PNG")
        defer { ScanProcessor.removeTemporaryExport(smallPNG) }
        let firstSmall = try ImageCodec().decode(contentsOf: smallPNG[0])
        let secondSmall = try ImageCodec().decode(contentsOf: smallPNG[1])
        XCTAssertEqual(firstSmall.width, 1600)
        XCTAssertEqual(secondSmall.width, 800, "A small page must not be enlarged.")
        do {
            _ = try await MeasuredExport.measure([urls[1], root.appendingPathComponent("missing.png")])
            XCTFail("A partial result must not be shown as a measured batch.")
        } catch {
            XCTAssertFalse(error is CancellationError)
        }
        let jpeg = try await processor.exportImages(pageIDs: [ids[0]], compression: .high, asPNG: false, title: "压缩件")
        defer { ScanProcessor.removeTemporaryExport(jpeg) }
        let file = try XCTUnwrap(jpeg.first)
        XCTAssertEqual(file.pathExtension, "jpg")
        let compressed = try ImageCodec().decode(contentsOf: file)
        XCTAssertEqual(compressed.width, CompressionLevel.high.maxPixelDimension)
    }

    @MainActor func testLongJPEGQualityChangesMeasuredFileBytesWithoutChangingWidthOrHeight() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceURL = root.appendingPathComponent("textured.png")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let source = UIGraphicsImageRenderer(size: CGSize(width: 360, height: 180), format: format)
        let data = source.pngData { context in
            for y in stride(from: 0, to: 180, by: 2) {
                for x in stride(from: 0, to: 360, by: 2) {
                    let shade = ((x * 19) ^ (y * 71)) % 256
                    context.cgContext.setFillColor(gray: CGFloat(shade) / 255, alpha: 1)
                    context.fill(CGRect(x: x, y: y, width: 2, height: 2))
                }
            }
        }
        try data.write(to: sourceURL)
        let pages = [1, 2].map { LongImageExporter.Source(number: $0, url: sourceURL) }
        let width = 720
        var sizes: [CompressionLevel: Int64] = [:]
        for level in CompressionLevel.allCases {
            let url = root.appendingPathComponent(level.rawValue + ".jpg")
            _ = try await LongImageExporter.write(pages, width: width, compression: level, to: url) { _ in }
            let result = try await MeasuredExport.measure([url])
            let bytes = try Data(contentsOf: url)
            let image = try ImageCodec().decode(bytes)
            XCTAssertEqual(result.urls, [url])
            XCTAssertEqual(result.totalBytes, Int64(bytes.count))
            XCTAssertEqual(image.width, width)
            XCTAssertEqual(image.height, 720)
            sizes[level] = result.totalBytes
        }
        let best = try XCTUnwrap(sizes[.low])
        let balanced = try XCTUnwrap(sizes[.medium])
        XCTAssertGreaterThan(best, balanced)
        XCTAssertGreaterThan(balanced, try XCTUnwrap(sizes[.high]))
        let legacyURL = root.appendingPathComponent("default.jpg")
        _ = try await LongImageExporter.write(pages, width: width, to: legacyURL) { _ in }
        let legacy = try await MeasuredExport.measure([legacyURL])
        XCTAssertEqual(legacy.totalBytes, best)
    }

    @MainActor func testReorderingNativePDFPreservesUnicodeTextAndRotation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.pdf")
        let writer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 500))
        let titles = ["合同甲 0001", "合同乙 0002", "合同丙 0003"]
        let font = try XCTUnwrap(UIFont(name: "PingFangSC-Regular", size: 22))
        try writer.writePDF(to: source) { context in
            for (index, text) in titles.enumerated() {
                context.beginPage()
                context.cgContext.setFillColor(gray: [0.20, 0.50, 0.85][index], alpha: 1)
                context.cgContext.fill(CGRect(x: 0, y: 0, width: 400, height: 500))
                (text as NSString).draw(at: CGPoint(x: 25, y: 40), withAttributes: [.font: font])
                context.setURL(URL(string: "https://example.org/page/\(index + 1)")!, for: CGRect(x: 20, y: 200, width: 30, height: 20))
            }
        }
        // PDFKit can extract 乙 as its Unicode-compatible Kangxi radical ⼄ and add layout whitespace.
        func characters(on index: Int, in document: PDFDocument) throws -> String {
            try XCTUnwrap(document.page(at: index)?.string).precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
        }
        // An independent Quartz read of the vector background distinguishes page content
        // even if PDFKit's extracted-text cache behaves differently on a given OS.
        func centerGray(on index: Int, in url: URL) throws -> Int {
            let document = try XCTUnwrap(CGPDFDocument(url as CFURL))
            let page = try XCTUnwrap(document.page(at: index + 1))
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            let box = page.getBoxRect(.mediaBox)
            ctx.translateBy(x: -box.midX, y: -box.midY)
            ctx.drawPDFPage(page)
            return Int(try XCTUnwrap(ctx.data).load(as: UInt8.self))
        }
        let original = try XCTUnwrap(PDFDocument(url: source))
        XCTAssertGreaterThan(abs(try centerGray(on: 2, in: source) - centerGray(on: 0, in: source)), 60)
        for (index, title) in titles.enumerated() {
            XCTAssertEqual(try characters(on: index, in: original), title.filter { !$0.isWhitespace })
        }
        let result = try PDFBinding.write(inputs: [.init(url: source, pages: "3,1", rotation: 90)], title: "归档/副本", into: root)
        let control = try XCTUnwrap(PDFDocument(url: source))
        control.exchangePage(at: 0, withPageAt: 2)
        control.exchangePage(at: 1, withPageAt: 2)
        control.removePage(at: 2)
        for index in 0..<control.pageCount { control.page(at: index)?.rotation = 90 }
        let controlURL = root.appendingPathComponent("structural-control.pdf")
        XCTAssertTrue(control.write(to: controlURL))
        let stagedURL = root.appendingPathComponent("diagnostic-staged.pdf")
        let evidence = [("binding-source.pdf", source), ("binding-output.pdf", result.url),
                        ("binding-control.pdf", controlURL), ("binding-staged.pdf", stagedURL)]
        for (name, file) in evidence where FileManager.default.fileExists(atPath: file.path) {
            let attachment = XCTAttachment(data: try Data(contentsOf: file), uniformTypeIdentifier: "com.adobe.pdf")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let bound = try XCTUnwrap(PDFDocument(url: result.url))
        XCTAssertEqual(result.pages, 2)
        XCTAssertGreaterThan(result.bytes, 0)
        for (outputIndex, sourceIndex) in [2, 0].enumerated() {
            let label = "output page \(outputIndex + 1) must represent source page \(sourceIndex + 1)"
            let page = try XCTUnwrap(bound.page(at: outputIndex))
            XCTAssertEqual(page.rotation, 90, label)
            XCTAssertLessThanOrEqual(abs(try centerGray(on: outputIndex, in: result.url) - centerGray(on: sourceIndex, in: source)), 5, label)
            XCTAssertEqual(try characters(on: outputIndex, in: bound), try characters(on: sourceIndex, in: original), label)
            XCTAssertTrue(page.annotations.contains {
                ($0.url ?? ($0.action as? PDFActionURL)?.url)?.absoluteString == "https://example.org/page/\(sourceIndex + 1)"
            }, label)
        }
        XCTAssertTrue(bound.findString("0002", withOptions: []).isEmpty)
        XCTAssertEqual(PDFDocument(url: source)?.pageCount, 3)
    }
}

extension PDFBindingTests {
    @MainActor func testOrdinaryScansExportOnlyPixelsAndSearchablePDFReusesReviewedText() async throws {
        let services = try AppServices.makeEphemeral()
        defer { try? FileManager.default.removeItem(at: services.store.imageStore.rootDirectory) }
        let size = CGSize(width: 240, height: 340)
        let blank = try XCTUnwrap(UIGraphicsImageRenderer(size: size).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.cgImage)
        let first = try await services.processor.preparePage(correctedImage: blank)
        let second = try await services.processor.preparePage(correctedImage: blank)
        let result = services.assembler.append([first, second], to: nil, title: "按需提取")
        let doc = result.document, pages = result.pages
        XCTAssertNil(pages[0].ocr)
        XCTAssertNil(pages[1].ocr)
        let secret = "ONLY_IN_OLD_OCR_00123"
        let old = OCRResult(lines: [OCRLine(text: secret, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.8, height: 0.06), confidence: 1)])
        services.store.updateOCR(pages[0], result: old)
        var extractionStarted = false
        let defaultRequest = try await ExportService.prepareRequest(documentID: doc.id, format: .pdf,
            pageSize: .a4, compression: .medium, services: services, onRecognizing: { extractionStarted = true })
        let pixels = try XCTUnwrap(defaultRequest)
        XCTAssertTrue(pixels.ocr.isEmpty)
        XCTAssertFalse(extractionStarted)
        XCTAssertNil(pages[1].ocr)
        let images = try await ExportService.export(pixels, services: services)
        defer { ScanProcessor.removeTemporaryExport(images) }
        let ordinary = try XCTUnwrap(PDFDocument(url: try XCTUnwrap(images.first)))
        XCTAssertEqual(ordinary.pageCount, 2)
        XCTAssertEqual(ordinary.page(at: 0)?.numberOfCharacters, 0)
        XCTAssertTrue(ordinary.findString(secret, withOptions: []).isEmpty)
        let subsetRequest = try await ExportService.prepareRequest(documentID: doc.id, format: .pdf,
            pageSize: .a4, compression: .medium, textMode: .searchable, pageRange: "１", services: services,
            onRecognizing: { extractionStarted = true })
        let subset = try XCTUnwrap(subsetRequest)
        XCTAssertEqual(subset.pageIDs, [pages[0].id])
        XCTAssertNil(pages[1].ocr)
        XCTAssertFalse(extractionStarted)
        let subsetURLs = try await ExportService.export(subset, services: services)
        defer { ScanProcessor.removeTemporaryExport(subsetURLs) }
        XCTAssertEqual(PDFDocument(url: try XCTUnwrap(subsetURLs.first))?.pageCount, 1)
        let reverse = try await ExportService.prepareRequest(documentID: doc.id, format: .jpg,
            pageSize: .a4, compression: .medium, pageRange: "2-1,1", services: services)
        XCTAssertEqual(reverse?.pageIDs, [pages[1].id, pages[0].id])
        // A genuine blank recognition is complete and must not be run again.
        services.store.updateOCR(pages[1], result: .empty)
        let optedIn = try await ExportService.prepareRequest(documentID: doc.id, format: .pdf,
            pageSize: .a4, compression: .medium, textMode: .searchable, services: services,
            onRecognizing: { extractionStarted = true })
        let searchable = try XCTUnwrap(optedIn)
        XCTAssertFalse(extractionStarted)
        XCTAssertEqual(searchable.ocr[pages[0].id], old)
        let files = try await ExportService.export(searchable, services: services)
        defer { ScanProcessor.removeTemporaryExport(files) }
        let pdf = try XCTUnwrap(PDFDocument(url: try XCTUnwrap(files.first)))
        XCTAssertFalse(pdf.findString(secret, withOptions: []).isEmpty)
        try await services.assembler.applyDeferringOCR(recipe: pages[0].recipe, to: pages[0])
        XCTAssertNil(pages[0].ocr)
        XCTAssertFalse(doc.ocrText.contains(secret))
        XCTAssertFalse(services.assembler.isRecognizing(pageID: pages[0].id))
    }
}

extension PDFBindingTests {
    @MainActor func testSimultaneousPDFAndImageExportsKeepEachOtherAndOtherDocuments() async throws {
        let services = try AppServices.makeEphemeral()
        defer { try? FileManager.default.removeItem(at: services.store.imageStore.rootDirectory) }
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 140, height: 120)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 140, height: 120))
        }.cgImage)
        let pageA = try await services.processor.preparePage(correctedImage: image)
        let pageB = try await services.processor.preparePage(correctedImage: image)
        let a = services.assembler.append([pageA], to: nil).document
        let b = services.assembler.append([pageB], to: nil).document
        @MainActor func request(_ doc: ScanDocument, _ format: ExportFormat) async throws -> ExportService.Request {
            let request = try await ExportService.prepareRequest(documentID: doc.id, format: format, pageSize: .a4,
                compression: .medium, services: services)
            return try XCTUnwrap(request)
        }
        let pdf = try await request(a, .pdf), jpg = try await request(a, .jpg), png = try await request(b, .png)
        async let firstJob = ExportService.export(pdf, services: services)
        async let secondJob = ExportService.export(jpg, services: services)
        let (first, second) = try await (firstJob, secondJob)
        let third = try await ExportService.export(png, services: services)
        let urls = first + second + third
        defer { ScanProcessor.removeTemporaryExport(urls) }
        XCTAssertEqual(Set(urls.map { $0.deletingLastPathComponent() }).count, 3)
        XCTAssertTrue(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        ScanProcessor.removeTemporaryExport(second)
        XCTAssertTrue(first.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(second.first).path))
        ScanProcessor.removeExports(for: [a.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(first.first).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(third.first).path))
    }
}

extension PDFBindingTests {
    func testSharingEstimatesNeverUpscaleAndParseDecimalMegabytes() {
        XCTAssertEqual(ExportSizeEstimate.limitBytes("1.25"), 1_250_000)
        XCTAssertEqual(ExportSizeEstimate.limitBytes(" 0,5 "), 500_000)
        XCTAssertEqual(ExportSizeEstimate.limitBytes("0.000001"), 1)
        for value in ["", "0", "-1", "1.", "1.2.3", "1e5", "NaN", "0.0000001", "9999999999999999999"] {
            XCTAssertNil(ExportSizeEstimate.limitBytes(value), value)
        }
        let original = ExportSizeEstimate.dimensions(width: 5400, height: 2700, format: .jpg, compression: .low)
        XCTAssertEqual(original.width, 5400)
        let small = ExportSizeEstimate.dimensions(width: 900, height: 500, format: .png,
                                                  compression: .high, pngResolution: .compact)
        XCTAssertEqual(small.width, 900)
        XCTAssertEqual(small.height, 500)
        let balanced = ExportSizeEstimate.dimensions(width: 2000, height: 4000, format: .png,
                                                     compression: .high, pngResolution: .standard)
        XCTAssertEqual(balanced.width, 1400)
        XCTAssertEqual(balanced.height, 2800)
        for format in ExportFormat.allCases {
            let sizes = ExportTier.allCases.map {
                ExportSizeEstimate.bytes(width: 4200, height: 3000, format: format,
                                         compression: $0.compression, pngResolution: $0.png)
            }
            XCTAssertGreaterThan(sizes[0], sizes[1])
            XCTAssertGreaterThan(sizes[1], sizes[2])
        }
        XCTAssertEqual(ExportTier.balanced.candidates(limitBytes: nil), [.balanced])
        XCTAssertEqual(ExportTier.balanced.candidates(limitBytes: 1), [.balanced, .compact])
    }

    @MainActor func testStagedExportReusesMeasuredBatchAndHonorsOverLimitConfirmation() async throws {
        let services = try AppServices.makeEphemeral()
        defer { try? FileManager.default.removeItem(at: services.store.imageStore.rootDirectory) }
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 150, height: 90)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 150, height: 90))
        }.cgImage)
        let a = try await services.processor.preparePage(correctedImage: image)
        let b = try await services.processor.preparePage(correctedImage: image)
        let first = services.assembler.append([a], to: nil, title: "甲").document
        let second = services.assembler.append([b], to: nil, title: "乙").document
        let sources = try XCTUnwrap(ExportPlan.sources(ids: [first.id, second.id], range: "", services: services))
        let staging = ExportStaging()
        defer {
            staging.cancel()
            if let result = staging.result { ScanProcessor.removeTemporaryExport(result.urls) }
        }
        let text = ExportPlan(sources: sources, range: "", format: .pdf, pageSize: .a4, tier: .balanced,
                              limit: nil, searchable: true, password: nil)
        staging.update(text, services: services)
        try await Task.sleep(for: .milliseconds(370))
        XCTAssertNil(staging.staged)
        XCTAssertFalse(staging.recognizing)
        let plan = ExportPlan(sources: sources, range: "", format: .pdf, pageSize: .a4, tier: .balanced,
                              limit: 1, searchable: false, password: "sample")
        let known: [ExportTier: Int64] = [.balanced: 425_000]
        XCTAssertEqual(plan.estimate(.balanced, using: known), 425_000)
        XCTAssertLessThan(try XCTUnwrap(plan.estimate(.compact, using: known)), 425_000)
        XCTAssertGreaterThan(try XCTUnwrap(plan.estimate(.full, using: known)), 425_000)
        XCTAssertEqual(plan.estimate(.compact, using: [.balanced: 425_000, .compact: 281_333]), 281_333)
        staging.update(plan, services: services)
        for _ in 0..<400 {
            if staging.staged != nil || staging.previewFailed { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let measured = try XCTUnwrap(staging.staged)
        XCTAssertEqual(measured.files.count, 2)
        XCTAssertEqual(measured.totalBytes, measured.files.reduce(Int64(0)) { $0 + $1.bytes })
        XCTAssertEqual(staging.measurements.count, 2)
        XCTAssertEqual(measured.totalBytes, try XCTUnwrap(staging.measurements.values.min()))
        XCTAssertTrue(staging.exceedsLimit)
        XCTAssertTrue(measured.urls.allSatisfy { PDFDocument(url: $0)?.isEncrypted == true })
        XCTAssertNil(first.pages.first?.ocr)
        XCTAssertNil(second.pages.first?.ocr)
        staging.submit(plan, services: services)
        XCTAssertTrue(staging.confirmOverLimit)
        XCTAssertNil(staging.result)
        staging.present(plan, services: services, overrideLimit: true)
        XCTAssertEqual(staging.result?.id, measured.id)
        XCTAssertEqual(staging.result?.urls, measured.urls)
        XCTAssertNil(staging.staged)
        staging.cancel()
        XCTAssertTrue(measured.urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }
}
