import XCTest
import UIKit
import FlatlyCore
@testable import Paperfolio

final class CollageDraftTests: XCTestCase {
    private func ref() -> CollagePageRef { CollagePageRef(documentID: UUID(), id: UUID()) }

    @MainActor func testBookLayoutCountsMixedPagesAndRestoresTheirOwnDefaults() {
        let portrait = ScanPage(index: 0, widthPx: 900, heightPx: 1200)
        let spread = ScanPage(index: 1, widthPx: 1500, heightPx: 900)
        let square = ScanPage(index: 2, widthPx: 800, heightPx: 800)
        let unknown = ScanPage(index: 3, widthPx: 800, heightPx: 0)
        let pages = [portrait, spread, square, unknown]
        var layout = StudioBookLayout()
        XCTAssertTrue(layout.keepsWhole(portrait))
        XCTAssertFalse(layout.keepsWhole(spread))
        XCTAssertTrue(layout.keepsWhole(square))
        XCTAssertTrue(layout.keepsWhole(unknown))
        XCTAssertEqual(layout.outputCount(for: pages), 5)
        layout.setWhole(false, for: portrait)
        XCTAssertEqual(layout.outputCount(for: [portrait]), 2)
        XCTAssertEqual(layout.outputCount(for: pages), 6)
        layout.setWhole(true, for: spread)
        XCTAssertEqual(layout.outputCount(for: [spread, square, portrait]), 4)
        XCTAssertFalse(layout.keepsWhole(portrait))
        XCTAssertTrue(layout.keepsWhole(spread))
        layout.setWhole(true, for: portrait)
        layout.setWhole(false, for: spread)
        XCTAssertEqual(layout.outputCount(for: pages), 5)
        // A restored default follows a later rotation of the processed page.
        portrait.widthPx = 1200
        portrait.heightPx = 900
        XCTAssertFalse(layout.keepsWhole(portrait))
    }

    @MainActor func testBookStudioSavesAWholePortraitUnlessExplicitlySplit() async throws {
        let app = try AppServices.makeEphemeral()
        let files = app.store.imageStore
        defer { try? FileManager.default.removeItem(at: files.rootDirectory) }
        let size = CGSize(width: 480, height: 720)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            context.fill(CGRect(x: 40, y: 100, width: 400, height: 12))
        }.cgImage)
        let prepared = try await app.processor.preparePage(correctedImage: image, recipe: ScanQuality.standard.scanRecipe)
        let result = app.assembler.append([prepared], to: nil)
        let page = try XCTUnwrap(result.pages.first)
        let before = try files.read(for: page.id, kind: .processed)
        let service = StudioPageService(processor: app.processor)
        let operation = StudioOperation(mode: .book, ink: .none, rotation: .none, rightFirst: false,
                                        curvature: .flat, automaticCurve: true)
        var layout = StudioBookLayout()
        for pass in 0...2 {
            if pass > 0 { layout.setWhole(pass == 2, for: page) }
            let input = StudioInput(id: page.id, pageNumber: 1, recipe: page.recipe, seam: 0.5,
                                    keepWhole: layout.keepsWhole(page), regions: [], maskedImageDigest: nil)
            let preview = try await service.preview(input, operation: operation, comparison: .result)
            XCTAssertEqual(preview.image.width, 480)
            let output = try await service.prepare(input, operation: operation)
            XCTAssertEqual(output.count, layout.outputCount(for: [page]))
            XCTAssertEqual(output.map(\.widthPx), pass == 1 ? [240, 240] : [480])
            XCTAssertTrue(output.allSatisfy { $0.heightPx == 720 && $0.id != page.id })
            for copy in output { await app.processor.discardStagedImport(pageID: copy.id) }
        }
        XCTAssertEqual(try files.read(for: page.id, kind: .processed), before)
        XCTAssertEqual(result.document.orderedPages.map(\.id), [page.id])
    }

    func testCardSwapPreservesSelectionAcrossDocumentsAndReturnsToGrid() {
        let front = ref(), back = ref(), extra = ref()
        var draft = CollageDraft(mode: .grid, pages: [front, front, back, extra])
        draft.focused = extra.id
        draft.switchMode(.idCard)
        XCTAssertEqual(draft.visible, [front, back])
        XCTAssertEqual(draft.activeID, front.id)
        draft.move(1)
        XCTAssertEqual(draft.visible, [back, front])
        XCTAssertEqual(draft.activeID, front.id)
        draft.move(1)
        draft.switchMode(.grid)
        XCTAssertEqual(draft.visible, [back, front, extra])
    }

    func testCardOrientationIsRelativeToSourceAndManualRotationDoesNotMutateOrder() {
        let items = [ref(), ref()]
        let sizes = [CGSize(width: 54, height: 86), CGSize(width: 86, height: 54)]
        var draft = CollageDraft(mode: .idCard, pages: items)
        XCTAssertEqual(draft.options(for: sizes).transforms.map(\.turns), [1, 0])
        draft.rotate()
        XCTAssertEqual(draft.options(for: sizes).transforms.map(\.turns), [2, 0])
        draft.switchMode(.vertical)
        XCTAssertEqual(draft.options(for: sizes).transforms.map(\.turns), [1, 0])
        XCTAssertEqual(draft.order, items)
    }

    func testFreePlacementIsBoundedAndCanResetWithoutLosingRotation() {
        let a = ref(), b = ref()
        var draft = CollageDraft(mode: .freeform, pages: [a, b])
        draft.rotate()
        let sizes = [CGSize(width: 900, height: 560), CGSize(width: 900, height: 560)]
        draft.commitPlacement(for: a.id, sizes: sizes, translation: CGSize(width: 3, height: -4), magnification: 20)
        let value = draft.adjustments[a.id]
        XCTAssertNotNil(value)
        XCTAssertLessThanOrEqual(value?.scale ?? 20, 4)
        XCTAssertGreaterThanOrEqual(value?.offsetY ?? -4, -1)
        XCTAssertLessThanOrEqual(value?.offsetX ?? 3, 1)
        draft.commitPlacement(for: a.id, sizes: sizes, magnification: .nan)
        XCTAssertEqual(draft.adjustments[a.id], value)
        draft.resetPositions()
        XCTAssertEqual(draft.adjustments[a.id], CollageExporter.Transform(turns: 1))
        draft.replace([b])
        XCTAssertTrue(draft.adjustments.isEmpty)
        XCTAssertEqual(draft.activeID, b.id)
    }

    func testPageLimitTrimsOnlyTheDraftAndMissingSourcesFailClosed() async {
        let batch = (0...CollageExporter.maxPages).map { _ in ref() }
        let draft = CollageDraft(mode: .grid, pages: batch)
        XCTAssertEqual(draft.order, Array(batch.dropLast()))
        for rendering in [false, true] {
            let item = CollageInput.Item(ref: batch[0], url: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString), version: 0, rendering: rendering)
            do {
                _ = try await CollageInput(items: [item]).sizes()
                XCTFail("A missing or changing processed page must not be exported.")
            } catch {}
        }
    }

    @MainActor func testReviewColourAndAdjustmentsUseTheSavedPageRendererWithoutMutatingOriginal() async throws {
        let app = try AppServices.makeEphemeral()
        defer { try? FileManager.default.removeItem(at: app.store.imageStore.rootDirectory) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 320, height: 400)
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.82, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.systemRed.setFill()
            context.fill(CGRect(x: 54, y: 50, width: 190, height: 42))
            UIColor.black.setFill()
            context.fill(CGRect(x: 35, y: 130, width: 201, height: 5))
        }.cgImage)
        let source = try await app.processor.previewScan(source: image, focalLength35mm: nil, quad: .fullFrame)
        let codec = ImageCodec()
        let original = try codec.pngData(source)
        var recipe = ScanQuality.standard.scanRecipe
        recipe.filter = .grayscale
        recipe.adjustments.brightness = .standard
        recipe.adjustments.contrast = .light
        let proof = try await app.processor.previewScanStyle(source, recipe: recipe)
        let expected = try PageRenderer().render(source, recipe: recipe)
        XCTAssertEqual(try codec.pngData(proof), try codec.pngData(expected))
        XCTAssertNotEqual(try codec.pngData(proof), original)
        XCTAssertEqual(try codec.pngData(source), original)
        let reset = try await app.processor.previewScanStyle(source, recipe: ScanQuality.standard.scanRecipe)
        XCTAssertEqual(try codec.pngData(reset), original)
    }

    @MainActor func testFoldedSpreadSurvivesImportBackupAndSingleImageExport() async throws {
        let app = try AppServices.makeEphemeral()
        let files = app.store.imageStore
        defer { try? FileManager.default.removeItem(at: files.rootDirectory) }
        let id = UUID()
        let size = CGSize(width: 960, height: 640)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.blue.setFill()
            context.fill(CGRect(x: 110, y: 140, width: 300, height: 36))
            UIColor.red.setFill()
            context.fill(CGRect(x: 560, y: 160, width: 300, height: 36))
        }.cgImage)
        let bytes = try ImageCodec().jpegData(image, quality: 0.95)
        try files.write(bytes, for: id, kind: .source)
        var q = Quadrilateral.fullFrame
        q.setPoints([CGPoint(x: 0.47, y: 0.91)], onEdge: 0)
        q.setPoints([CGPoint(x: 0.52, y: 0.07)], onEdge: 2)
        XCTAssertTrue(q.isValidCrop)
        let preview = try await app.processor.previewScan(source: image, focalLength35mm: nil, quad: q)
        let prepared = try await app.processor.finishImport(pageID: id, quad: q, recipe: ScanQuality.standard.scanRecipe)
        let result = app.assembler.append([prepared], to: nil)
        let page = try XCTUnwrap(result.pages.first)
        XCTAssertEqual(page.detectedQuad, q)
        XCTAssertEqual(Double(preview.width) / Double(preview.height),
                       Double(page.widthPx) / Double(page.heightPx), accuracy: 0.01)
        let snapshot = try XCTUnwrap(app.store.archiveSnapshot().documents.first?.pages.first?.quad)
        XCTAssertEqual(try JSONDecoder().decode(Quadrilateral.self, from: snapshot), q)
        let input = CollageInput(items: [.init(ref: .init(documentID: result.document.id, id: id),
            url: files.url(for: id, kind: .processed), version: 0, rendering: false)])
        let sizes = try await input.sizes()
        XCTAssertEqual(sizes, [CGSize(width: page.widthPx, height: page.heightPx)])
        let layout = try CollageExporter.layout(sizes: sizes, options: .init(mode: .vertical))
        let url = files.rootDirectory.appendingPathComponent("spread.jpg")
        let exported = try await input.generate(layout, url: url, format: .jpeg, compression: .low)
        XCTAssertEqual(exported.urls, [url])
        XCTAssertEqual(exported.totalBytes, Int64(try Data(contentsOf: url).count))
        XCTAssertEqual(try Data(contentsOf: files.url(for: id, kind: .source)), bytes)
    }
}
