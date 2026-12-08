import Foundation
import Observation
import FlatlyCore

/// Main-actor glue between `ScanProcessor` results and `DocumentStore`.
///
/// Edit renders of one page (`applyDeferringOCR`, `readjustCornersDeferringOCR`) run one after
/// another, never in parallel: an editor left with Back keeps its render going, and a re-opened
/// editor must not start a second one whose image and recipe writes could interleave with it.
/// `isRendering(pageID:)` (observable) lets that editor show its overlay meanwhile. Their image
/// writes never recreate the folder of a page deleted while it was rendering (`ScanProcessor`).
@MainActor
@Observable
final class DocumentAssembler {
    private let store: DocumentStore
    private let processor: ScanProcessor
    /// Per page, how many times its processed image was replaced this session. A recognition that
    /// started before a re-render read the old image, so its result is dropped. In memory only: no recognition survives a relaunch.
    private var renderGeneration: [UUID: Int] = [:]
    /// Per page, the newest edit render: the next render of that page waits for it.
    @ObservationIgnored private var lastRender: [UUID: Task<Void, Error>] = [:]
    /// Per page, edit renders waiting or running (see `isRendering(pageID:)`).
    private var renderCounts: [UUID: Int] = [:]
    private struct Extraction {
        let token = UUID()
        let version: Int
        let original: Data?
        let task: Task<OCRResult, Error>
    }

    private var activeExtractions: [UUID: Extraction] = [:]
    func isRecognizing(pageID: UUID) -> Bool { activeExtractions[pageID] != nil }
    func imageVersion(pageID: UUID) -> Int { renderGeneration[pageID, default: 0] }

    init(store: DocumentStore, processor: ScanProcessor) {
        self.store = store
        self.processor = processor
    }

    /// True while an edit render of the page is waiting or running, e.g. one started by an editor
    /// the user has since left with Back. Observable, so an editor showing the page can keep its
    /// overlay up (and its tools disabled) until the render is done.
    func isRendering(pageID: UUID) -> Bool {
        renderCounts[pageID, default: 0] > 0
    }

    /// Default title for a new document, e.g. "Scan 2026-10-08 14.32".
    func defaultTitle(for date: Date = .now) -> String {
        DocumentNaming.defaultTitle(prefix: String(localized: "Scan", comment: "Prefix of the default document title"), date: date)
    }

    /// Appends prepared pages to `document`, or creates a new document when nil, titled `title`
    /// (e.g. an imported PDF's file name; blank or nil means `defaultTitle()`).
    /// Returns the document and the inserted pages.
    @discardableResult
    func append(_ prepared: [ScanProcessor.PreparedPage], to document: ScanDocument?, title: String? = nil) -> (document: ScanDocument, pages: [ScanPage]) {
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let target = document ?? store.createDocument(title: trimmedTitle.isEmpty ? defaultTitle() : trimmedTitle)
        let base = target.pages.count
        let pages = prepared.enumerated().map { offset, p in
            ScanPage(id: p.id, index: base + offset, recipe: p.recipe, hasSource: p.hasSource, quad: p.quad, widthPx: p.widthPx, heightPx: p.heightPx)
        }
        // One insert and one save for the whole batch.
        return (target, store.addPages(pages, to: target))
    }

    /// The searchable-PDF option reuses saved results and extracts only missing pages.
    func recognizePendingText(forPageIDs ids: [UUID]) async {
        for id in ids {
            guard !Task.isCancelled else { return }
            _ = await extractText(forPageID: id)
        }
    }

    /// Called only by a user's text extraction or searchable-PDF request. Concurrent readers
    /// can share a Vision operation while retaining independent cancellation and persistence.
    func extractText(forPageID id: UUID, replacing: Bool = false) async -> Bool {
        guard !Task.isCancelled, !isRendering(pageID: id), let page = store.page(id: id) else { return false }
        if !replacing, let result = page.ocr, result.recognitionFailed != true { return true }
        let version = imageVersion(pageID: id)
        let job: Extraction
        if let existing = activeExtractions[id], existing.version == version, existing.original == page.ocrData {
            job = existing
        } else {
            let processor = processor
            job = Extraction(version: version, original: page.ocrData,
                             task: Task { try await processor.recognizeText(pageID: id) })
            activeExtractions[id] = job
        }
        defer { if activeExtractions[id]?.token == job.token { activeExtractions[id] = nil } }
        let outcome = await job.task.result
        guard !Task.isCancelled, !isRendering(pageID: id), imageVersion(pageID: id) == job.version,
              let current = store.page(id: id) else { return false }
        if current.ocrData != job.original {
            return current.ocr.map { $0.recognitionFailed != true } ?? false
        }
        switch outcome {
        case let .success(result):
            store.updateOCR(current, result: result)
            return true
        case .failure:
            // A failed rerun leaves any existing, manually reviewed text and cells intact.
            if current.ocr == nil || current.ocr?.recognitionFailed == true {
                var failure = OCRResult.empty
                failure.recognitionFailed = true
                store.updateOCR(current, result: failure)
            }
            return false
        }
    }

    /// Renders the changed page, stores its recipe and invalidates its old text layer.
    func applyDeferringOCR(recipe: PageRenderRecipe, to page: ScanPage) async throws {
        let id = page.id
        let processor = processor
        try await serialisedRender(of: id) { [self] in
            let size = try await processor.rerender(pageID: id, recipe: recipe)
            // The page may have been deleted while rendering; never write to a stale model object.
            guard let page = store.page(id: id) else { return }
            store.updateRecipe(page, recipe: recipe, widthPx: size.width, heightPx: size.height)
        }
    }

    /// New corners change the page's shape, so any crop rectangle and signature placement made for
    /// the old shape are dropped. The recipe is read when the render starts (after any earlier
    /// edit render of the page), so a filter set just before is kept.
    func readjustCornersDeferringOCR(_ page: ScanPage, quad: Quadrilateral) async throws {
        let id = page.id
        let processor = processor
        try await serialisedRender(of: id) { [self] in
            guard let current = store.page(id: id) else { return }
            var recipe = current.recipe
            recipe.cropRect = nil
            recipe.signature = nil
            let size = try await processor.readjustCorners(pageID: id, quad: quad, recipe: recipe)
            guard let page = store.page(id: id) else { return }
            store.updateRecipe(page, recipe: recipe, widthPx: size.width, heightPx: size.height, quad: quad)
        }
    }

    /// Runs `work` (one edit render of page `id`) after the page's previous edit render has
    /// finished, successfully or not, and counts it in `renderCounts` while it waits and runs.
    /// The task is registered before anything is awaited, so a render requested right after this
    /// one always queues behind it. The render itself is never cancelled: a caller's cancellation
    /// (Apply to All) takes effect between pages.
    private func serialisedRender(of id: UUID, _ work: @escaping @MainActor @Sendable () async throws -> Void) async throws {
        let previous = lastRender[id]
        renderCounts[id, default: 0] += 1
        let task = Task<Void, Error> {
            _ = await previous?.result
            guard let current = store.page(id: id) else { return }
            renderGeneration[id, default: 0] += 1
            guard let original = current.ocr else {
                try store.invalidateTextForImageChange(current)
                try await work()
                return
            }
            // PageImageStore replaces the processed file atomically. Mapping the old file keeps
            // its bytes available only while editing a previously recognised page.
            let url = store.imageStore.url(for: id, kind: .processed)
            let snapshot = try? await Task.detached { try Data(contentsOf: url, options: .mappedIfSafe) }.value
            guard let ready = store.page(id: id) else { return }
            try store.invalidateTextForImageChange(ready)
            do { try await work() }
            catch {
                if let snapshot {
                    let unchanged = await Task.detached {
                        (try? Data(contentsOf: url, options: .mappedIfSafe)) == snapshot
                    }.value
                    if unchanged, let page = store.page(id: id), page.ocrData == nil {
                        store.updateOCR(page, result: original)
                    }
                }
                throw error
            }
        }
        lastRender[id] = task
        defer {
            let left = renderCounts[id, default: 1] - 1
            renderCounts[id] = left > 0 ? left : nil
            if lastRender[id] == task { lastRender[id] = nil }
        }
        try await task.value
    }

}
