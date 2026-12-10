import Foundation
import CoreGraphics
import PDFKit
import FlatlyCore

/// Drives FlatlyCore for the app off the main actor: writes page image files, renders recipes,
/// runs OCR and produces export files. It never touches SwiftData; the main-actor
/// `DocumentAssembler` turns its results into `ScanPage`s.
///
/// Declared as an actor for a single shared identity, but every operation is `nonisolated` and
/// `@concurrent`, so they run on the cooperative pool in parallel: a long export or OCR must not
/// stall thumbnail loads or filter previews. `@concurrent` keeps that true if
/// NonisolatedNonsendingByDefault / Approachable Concurrency (or Swift 7 mode) is ever enabled;
/// without it, those settings would silently move all Vision and Core Image work onto the caller's
/// actor, which is the main actor. The `#if hasAttribute(concurrent)` guard lets pre-6.2 compilers
/// (Xcode 16) build; their default `nonisolated async` semantics already run off the main actor.
/// All stored state is immutable and `Sendable`.
actor ScanProcessor {
    /// A page whose image files are on disk and which is ready to be inserted into a document.
    struct PreparedPage: Sendable, Identifiable {
        let id: UUID
        let recipe: PageRenderRecipe
        let widthPx: Int
        let heightPx: Int
        let hasSource: Bool
        let quad: Quadrilateral?
    }

    /// An imported photo that has been saved and analysed but whose corners the user may still adjust.
    struct StagedImport: Sendable, Identifiable {
        let id: UUID
        /// Downsampled (at most `previewMaxDimension`, by default `reviewMaxDimension`),
        /// orientation-normalised source image for on-screen corner adjustment.
        /// `finishImport` re-reads the stored `source` instead, so confirmed pages waiting to be
        /// corrected don't each keep a decoded photo in memory.
        let image: CGImage
        let detection: DetectedDocument
        /// The 35 mm-equivalent focal length of the full camera frame, if known (EXIF of a camera
        /// photo). Also stored in `source`, where `finishImport` / `readjustCorners` read it.
        let focalLength35mm: Double?
    }

    /// Earlier recipes lack a resolution tier. Only legacy PDF rasterization used this limit.
    static let importMaxDimension = 3500
    /// Longest side of the image shown in the corner editor (import review, camera review, Adjust
    /// Edges). Detection uses a bounded frame and stores normalized corners. Correction reloads
    /// the retained source and is independent of the on-screen preview dimensions.
    static let reviewMaxDimension = 2000

    let imageStore: PageImageStore
    private let codec = ImageCodec()
    private let detector = DocumentDetector()
    private let corrector = PerspectiveCorrector()
    private let renderer = PageRenderer()
    private let thumbnails = ThumbnailGenerator()
    private let transforms = ImageTransforms()
    private let rasterizer = PDFPageRasterizer()

    init(imageStore: PageImageStore) {
        self.imageStore = imageStore
    }

    // MARK: Camera

    /// Stores a camera-corrected image as a new page's `original` and renders it with `recipe`.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func preparePage(correctedImage: CGImage, recipe: PageRenderRecipe = .default) async throws -> PreparedPage {
        let id = UUID()
        do {
            if recipe.captureQuality != nil {
                // VisionKit only returns the already cropped image. Keep every pixel it supplied.
                try imageStore.write(try codec.pngData(correctedImage), for: id, kind: .source)
            }
            let original = try sizedForScan(correctedImage, recipe: recipe)
            try imageStore.write(try codec.jpegData(original, quality: 0.92), for: id, kind: .original)
            let size = try renderProcessed(pageID: id, original: original, recipe: recipe)
            return PreparedPage(id: id, recipe: recipe, widthPx: size.width, heightPx: size.height,
                                hasSource: recipe.captureQuality != nil, quad: nil)
        } catch {
            try? imageStore.delete(pageID: id)
            throw error
        }
    }

    /// VisionKit already cropped the image. Keep exactly the supplied pixels, and initially outline the full frame.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func stageSystemPage(_ image: CGImage, thumbnailDimension: Int) async throws -> StagedImport {
        let id = UUID()
        let thumb = try transforms.resized(image, maxDimension: thumbnailDimension)
        do {
            try imageStore.write(try codec.pngData(image), for: id, kind: .source)
        } catch {
            try? imageStore.delete(pageID: id)
            throw error
        }
        return StagedImport(id: id, image: thumb,
                            detection: DetectedDocument(quad: .fullFrame, confidence: 1, source: .fullFrame),
                            focalLength35mm: nil)
    }

    /// Use the review canvas's upright, downsampled source. Normalized corners and 35 mm-equivalent
    /// focal length keep the same paper proportions at preview and final resolution.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func previewScan(source: CGImage, focalLength35mm: Double?, quad: Quadrilateral,
                                 quality: ScanQuality = .standard) async throws -> CGImage {
        try Task.checkCancellation()
        let limit = min(Self.reviewMaxDimension, quality.maxPixelDimension)
        if quad == .fullFrame { return try transforms.resized(source, maxDimension: limit) }
        return try corrector.correct(source, to: quad, focalLength35mm: focalLength35mm, maxDimension: limit)
    }

    /// Both sides of the comparison share the same perspective correction. Reuse the
    /// bounded upright image when a user tries another style or changes its strength.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func previewScanStyle(_ corrected: CGImage, recipe: PageRenderRecipe) async throws -> CGImage {
        try Task.checkCancellation()
        let rendered = try renderer.render(corrected, recipe: recipe)
        try Task.checkCancellation()
        return rendered
    }

    // MARK: Import

    /// Detects the quad using a bounded preview and retains the original photo or selected TIFF
    /// frame for the final correction. Only the small review preview is returned to the UI.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func stageImport(imageData: Data, index: Int = 0, previewMaxDimension: Int = ScanProcessor.reviewMaxDimension) async throws -> StagedImport {
        let id = UUID()
        // Read before decoding (camera photos only; it describes the first image). Downsampling
        // keeps the frame's aspect, so `source` stays valid for it.
        let focal = index == 0 ? codec.focalLength35mm(of: imageData) : nil
        let image = try codec.decode(imageData, index: index, maxDimension: Self.reviewMaxDimension)
        let detection = try detector.detect(in: image)
        let preview = try transforms.resized(image, maxDimension: previewMaxDimension)
        do {
            try imageStore.write(try codec.sourceFrameData(imageData, index: index), for: id, kind: .source)
        } catch {
            try? imageStore.delete(pageID: id)
            throw error
        }
        return StagedImport(id: id, image: preview, detection: detection, focalLength35mm: focal)
    }

    /// Applies the (possibly user-adjusted) quad to the staged import's stored `source` and renders
    /// the page. Needs a few hundred MB at full size, so callers should run one at a time.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func finishImport(pageID: UUID, quad: Quadrilateral, recipe: PageRenderRecipe = .default) async throws -> PreparedPage {
        let original = try correctedSource(pageID: pageID, quad: quad, recipe: recipe)
        try imageStore.write(try codec.jpegData(original, quality: 0.92), for: pageID, kind: .original)
        let size = try renderProcessed(pageID: pageID, original: original, recipe: recipe)
        return PreparedPage(id: pageID, recipe: recipe, widthPx: size.width, heightPx: size.height, hasSource: true, quad: quad)
    }

    /// Rasterizes the chosen PDF page at the requested scan size. Retains a standalone PDF page
    /// with its vector content so previews and later edge edits can render the source again.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func preparePDFPage(at url: URL, index: Int, recipe: PageRenderRecipe) async throws -> PreparedPage {
        let id = UUID()
        do {
            let image = try rasterizer.render(pageAt: index, of: url, maxDimension: recipe.captureQuality?.maxPixelDimension ?? Self.importMaxDimension)
            if recipe.captureQuality != nil {
                guard let pdf = PDFDocument(url: url), let page = pdf.page(at: index)
                else { throw FlatlyCoreError.decodingFailed }
                let source: Data
                if pdf.pageCount == 1 {
                    source = try Data(contentsOf: url, options: .mappedIfSafe)
                } else {
                    guard let pageData = page.dataRepresentation else { throw FlatlyCoreError.encodingFailed }
                    source = pageData
                }
                try imageStore.write(source, for: id, kind: .source)
            }
            try imageStore.write(try codec.jpegData(image, quality: 0.92), for: id, kind: .original)
            let size = try renderProcessed(pageID: id, original: image, recipe: recipe)
            return PreparedPage(id: id, recipe: recipe, widthPx: size.width, heightPx: size.height,
                                hasSource: recipe.captureQuality != nil, quad: nil)
        } catch {
            try? imageStore.delete(pageID: id)
            throw error
        }
    }

    /// Discards a staged import the user cancelled.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func discardStagedImport(pageID: UUID) async {
        try? imageStore.delete(pageID: pageID)
    }

    /// Re-runs perspective correction on the stored `source` with a new quad. Pages that have no
    /// source (including older VisionKit scans) get one on first use: the
    /// current `original` is promoted to `source`, so edges can be refined repeatedly without
    /// compounding quality loss.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func readjustCorners(pageID: UUID, quad: Quadrilateral, recipe: PageRenderRecipe) async throws -> (width: Int, height: Int) {
        try ensureSource(pageID: pageID)
        // A source promoted from `original` has no EXIF, so it falls back to the average edges.
        let original = try correctedSource(pageID: pageID, quad: quad, recipe: recipe)
        // An edit of an existing page: never bring back the folder of a page deleted meanwhile.
        try imageStore.write(try codec.jpegData(original, quality: 0.92), for: pageID, kind: .original, createsPageFolder: false)
        return try renderProcessed(pageID: pageID, original: original, recipe: recipe)
    }

    /// Loads the image corner adjustment should be performed on (`source`, created from
    /// `original` if missing).
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func loadCornerAdjustSource(pageID: UUID, maxDimension: Int? = nil) async throws -> CGImage {
        try ensureSource(pageID: pageID)
        return try decodedSource(pageID: pageID, maxDimension: maxDimension).image
    }

    nonisolated private func sizedForScan(_ image: CGImage, recipe: PageRenderRecipe) throws -> CGImage {
        guard let quality = recipe.captureQuality else { return image }
        return try transforms.resized(image, maxDimension: quality.maxPixelDimension)
    }

    nonisolated private func decodedSource(pageID: UUID, maxDimension: Int?) throws -> (image: CGImage, focal: Double?) {
        let url = imageStore.url(for: pageID, kind: .source)
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let pdfHeader = Data("%PDF-".utf8)
        if !data.starts(with: pdfHeader) {
            do {
                return (try codec.decode(data, maxDimension: maxDimension), codec.focalLength35mm(of: data))
            } catch {
                // Some readable PDFs have leading bytes before their header; only try Core
                // Graphics when the leading block actually contains a PDF signature.
                guard data.prefix(1024).range(of: pdfHeader) != nil else { throw error }
            }
        }
        let limit = maxDimension ?? ScanQuality.detailed.maxPixelDimension
        return (try rasterizer.render(pageAt: 0, of: url, maxDimension: limit), nil)
    }

    nonisolated private func correctedSource(pageID: UUID, quad: Quadrilateral, recipe: PageRenderRecipe) throws -> CGImage {
        // The disk source stays intact. Full-frame economy scans decode only 1600 px, while a
        // smaller document inside the photo can use a larger (bounded) source for correction.
        let limit = recipe.captureQuality?.sourceDecodeLimit(pageArea: Double(quad.area))
        let source = try decodedSource(pageID: pageID, maxDimension: limit)
        if quad == .fullFrame { return try sizedForScan(source.image, recipe: recipe) }
        return try corrector.correct(source.image, to: quad, focalLength35mm: source.focal,
                                     maxDimension: recipe.captureQuality?.maxPixelDimension)
    }

    nonisolated private func ensureSource(pageID: UUID) throws {
        guard !imageStore.exists(for: pageID, kind: .source) else { return }
        try imageStore.write(try imageStore.read(for: pageID, kind: .original), for: pageID, kind: .source, createsPageFolder: false)
    }

    // MARK: Editing

    /// Re-renders `processed` + `thumb` from `original` with a new recipe. Returns the processed size.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func rerender(pageID: UUID, recipe: PageRenderRecipe) async throws -> (width: Int, height: Int) {
        let original = try codec.decode(try imageStore.read(for: pageID, kind: .original))
        return try renderProcessed(pageID: pageID, original: original, recipe: recipe)
    }

    /// Runs OCR on the page's processed image.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func recognizeText(pageID: UUID) async throws -> OCRResult {
        let processed = try codec.decode(try imageStore.read(for: pageID, kind: .processed))
        return try TextRecognizer().recognize(processed)
    }

    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func loadImage(pageID: UUID, kind: PageImageStore.Kind, maxDimension: Int? = nil) async throws -> CGImage {
        if kind == .source { return try decodedSource(pageID: pageID, maxDimension: maxDimension).image }
        return try codec.decode(contentsOf: imageStore.url(for: pageID, kind: kind), maxDimension: maxDimension)
    }

    /// Render a choice on the small, shared geometry preview. No additional
    /// decoding or book-line detection is needed for the other thumbnails.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func prepareFilterPreview(_ geometry: CGImage, rotation: Rotation) async throws -> PageRenderer.FilterPreview {
        try Task.checkCancellation()
        return try PageRenderer.FilterPreview(source: geometry, rotation: rotation)
    }

    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func filterThumbnail(_ preview: PageRenderer.FilterPreview, recipe: PageRenderRecipe) async throws -> CGImage {
        try Task.checkCancellation()
        return try preview.render(filter: recipe.filter, adjustments: recipe.adjustments)
    }

    /// Preview the draft at screen size. Fine-stroke filters need the same
    /// input pixels as save, before any reduction for display.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func preview(pageID: UUID, recipe: PageRenderRecipe, maxDimension: Int = 1200) async throws -> CGImage {
        if recipe.filter == .enhanceAndSharpen || recipe.filter == .lightText {
            try Task.checkCancellation()
            let source = try codec.decode(try imageStore.read(for: pageID, kind: .original))
            try Task.checkCancellation()
            let rendered = try renderer.render(source, recipe: recipe)
            try Task.checkCancellation()
            return try transforms.resized(rendered, maxDimension: maxDimension)
        }
        if recipe.flattenBook {
            // Detect on the same cropped page as save. A thumbnail of the full
            // camera image can otherwise hide the very lines being corrected.
            let source = try codec.decode(try imageStore.read(for: pageID, kind: .original))
            try Task.checkCancellation()
            var geometry = PageRenderRecipe(cropRect: recipe.cropRect, rotation: recipe.rotation, flattenBook: true)
            geometry.captureQuality = recipe.captureQuality
            let flat = try renderer.render(source, recipe: geometry)
            try Task.checkCancellation()
            let reduced = try ImageTransforms().resized(flat, maxDimension: maxDimension)
            var colour = recipe
            colour.cropRect = nil
            colour.rotation = .none
            colour.flattenBook = false
            return try renderer.render(reduced, recipe: colour)
        }
        let original = try codec.decode(try imageStore.read(for: pageID, kind: .original), maxDimension: maxDimension)
        return try renderer.render(original, recipe: recipe)
    }

    // MARK: Export

    /// Writes a PDF to a temporary file, optionally embedding the supplied text and returns its URL. Pages are loaded,
    /// downsampled and written one at a time, so memory stays flat for long documents.
    /// A `password` encrypts the PDF (AES-128); it is used for this file only and never stored.
    /// Throws `CancellationError` (checked before every page) when the calling task is cancelled.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func exportPDF(
        pageIDs: [UUID],
        ocr: [UUID: OCRResult],
        pageSize: PageSizeOption,
        compression: CompressionLevel,
        title: String,
        password: String? = nil,
        documentID: UUID? = nil
    ) async throws -> URL {
        let directory = try Self.makeExportDirectory(for: documentID)
        let url = directory.appendingPathComponent(DocumentNaming.fileName(for: title, pathExtension: "pdf"))
        do {
            try PDFExporter().writePDF(
                to: url, pageCount: pageIDs.count, pageSize: pageSize, compression: compression,
                title: title, password: password
            ) { index in
                try Task.checkCancellation()
                let id = pageIDs[index]
                let file = imageStore.url(for: id, kind: .processed)
                let data = try Data(contentsOf: file, options: .mappedIfSafe)
                return try ExportPage(processedData: data, compression: compression, ocr: ocr[id])
            }
        } catch {
            // The whole folder: no empty export folder is left behind.
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return url
    }

    /// Writes one edited image per page to temporary files. Throws `CancellationError` (checked before
    /// every page) when the calling task is cancelled. On error or cancellation, nothing is left
    /// behind.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    nonisolated func exportImages(pageIDs: [UUID], compression: CompressionLevel, asPNG: Bool,
                                  pngResolution: PNGExportResolution = .original,
                                  title: String, documentID: UUID? = nil) async throws -> [URL] {
        let directory = try Self.makeExportDirectory(for: documentID)
        var urls: [URL] = []
        do {
            for (i, id) in pageIDs.enumerated() {
                try Task.checkCancellation()
                let name = DocumentNaming.fileName(for: title, suffix: pageIDs.count == 1 ? "" : " \(i + 1)",
                                                   pathExtension: asPNG ? "png" : "jpg")
                let url = directory.appendingPathComponent(name)
                try autoreleasepool {
                    let file = imageStore.url(for: id, kind: .processed)
                    if asPNG {
                        let image = try codec.decode(contentsOf: file, maxDimension: pngResolution.maxPixelDimension)
                        try codec.writePNG(image, to: url)
                    } else {
                        let data = try Data(contentsOf: file, options: .mappedIfSafe)
                        let jpeg = try JPEGExporter().makeJPEG(processedData: data, compression: compression)
                        try jpeg.write(to: url, options: .atomic)
                    }
                }
                urls.append(url)
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return urls
    }

    // MARK: Private

    /// Writes `processed` and `thumb` into the page's existing folder (every caller wrote the
    /// page's `original` first). The writes never create the folder: an edit render of a page that
    /// was deleted (and trashed) meanwhile fails instead of bringing the deleted scan's images back.
    nonisolated private func renderProcessed(pageID: UUID, original: CGImage, recipe: PageRenderRecipe) throws -> (width: Int, height: Int) {
        let processed = try renderer.render(original, recipe: recipe)
        try imageStore.write(try codec.processedData(processed, recipe: recipe), for: pageID, kind: .processed, createsPageFolder: false)
        let thumb = try thumbnails.thumbnail(for: processed, maxDimension: 400)
        try imageStore.write(try codec.jpegData(thumb, quality: 0.8), for: pageID, kind: .thumb, createsPageFolder: false)
        return (processed.width, processed.height)
    }

    private static var exportsRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("FlatlyExports", isDirectory: true)
    }

    /// A new, empty folder for one export's files. Files keep the document's name, so exports of
    /// the same document would collide in a shared folder: a cancelled export that is still
    /// finishing could replace the file the share sheet is about to send.
    static func makeExportDirectory(for documentID: UUID? = nil) throws -> URL {
        let owner = documentID.map { $0.uuidString + "." } ?? ""
        let directory = exportsRoot.appendingPathComponent(owner + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// At startup, clean up files left by the preceding app session.
    nonisolated static func cleanTemporaryExports() {
        try? FileManager.default.removeItem(at: exportsRoot)
    }

    /// A document deletion retires only that document's temporary exports. Another scene
    /// can still be writing or handing a different document to Files or AirDrop.
    nonisolated static func removeExports(for documentIDs: Set<UUID>) {
        guard !documentIDs.isEmpty, let jobs = try? FileManager.default.contentsOfDirectory(
            at: exportsRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return }
        for job in jobs {
            let parts = job.lastPathComponent.split(separator: ".", maxSplits: 1)
            guard parts.count == 2, let owner = UUID(uuidString: String(parts[0])),
                  documentIDs.contains(owner), UUID(uuidString: String(parts[1])) != nil else { continue }
            try? FileManager.default.removeItem(at: job)
        }
    }

    /// Deletes the per-export folder(s) holding `urls` (one export's files). Only removes folders
    /// directly inside the exports root, so it can never touch anything else.
    nonisolated static func removeTemporaryExport(_ urls: [URL]) {
        let root = exportsRoot.standardizedFileURL.path
        for folder in Set(urls.map { $0.deletingLastPathComponent() })
        where folder.deletingLastPathComponent().standardizedFileURL.path == root {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
