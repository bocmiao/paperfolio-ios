import Foundation
import Observation
import FlatlyCore

/// Image-based exports use only the selected page images. Searchable PDF is an explicit option.
@MainActor
enum ExportService {
    /// Everything needed to export a document, detached from its model objects.
    struct Request: Sendable {
        let documentID: UUID
        let versions: [UUID: Int]
        let sourceOrder: [UUID]
        let pageIDs: [UUID]
        let ocr: [UUID: OCRResult]
        let title: String
        let format: ExportFormat
        let pageSize: PageSizeOption
        let compression: CompressionLevel
        let pngResolution: PNGExportResolution
        /// Encrypts the PDF when set; always nil for JPG. Lives only as long as the request.
        let password: String?
    }

    static func prepareRequest(
        documentID: UUID,
        format: ExportFormat,
        pageSize: PageSizeOption,
        compression: CompressionLevel,
        pngResolution: PNGExportResolution = .original,
        password: String? = nil,
        textMode: PDFTextLayerMode = .imageOnly,
        pageRange: String = "",
        services: AppServices,
        onRecognizing: () -> Void = {}
    ) async throws -> Request? {
        guard let document = services.store.document(id: documentID), !document.pages.isEmpty else { return nil }
        let mode: PDFTextLayerMode = format == .pdf ? textMode : .imageOnly
        let originalPages = document.orderedPages
        let sourceOrder = originalPages.map(\.id)
        let selection = try PDFPageSelection.parse(pageRange, pages: originalPages.count)
        let ids = selection.map { originalPages[$0].id }
        if mode == .searchable {
            let pending = selection.filter { mode.requiresExtraction(originalPages[$0].ocr) }.map { originalPages[$0].id }
            if !pending.isEmpty {
                onRecognizing()
                await services.assembler.recognizePendingText(forPageIDs: pending)
            }
        }
        try Task.checkCancellation()
        guard let current = services.store.document(id: documentID), !current.pages.isEmpty else { return nil }
        let latestPages = current.orderedPages
        guard latestPages.map(\.id) == sourceOrder else {
            throw FlatlyCoreError.processingFailed("页序已改变，请核对页码后重新导出。")
        }
        let pages = selection.map { latestPages[$0] }
        guard !pages.contains(where: { services.assembler.isRendering(pageID: $0.id) }) else {
            throw FlatlyCoreError.processingFailed("扫描页正在更新，请稍后再导出。")
        }
        var text: [UUID: OCRResult] = [:]
        if mode == .searchable {
            for page in pages {
                guard let result = mode.embeddedText(page.ocr) else {
                    throw FlatlyCoreError.processingFailed("第 \(page.index + 1) 页文字提取未完成。可以重试，或关闭「可搜索 PDF」直接导出图片。")
                }
                text[page.id] = result
            }
        }
        return Request(
            documentID: documentID,
            versions: Dictionary(uniqueKeysWithValues: ids.map { ($0, services.assembler.imageVersion(pageID: $0)) }),
            sourceOrder: sourceOrder, pageIDs: ids, ocr: text, title: current.title, format: format, pageSize: pageSize,
            compression: compression, pngResolution: pngResolution, password: format == .pdf ? password : nil
        )
    }

    /// Each export owns its directory. Completed share jobs may still be read by AirDrop or
    /// Files after the share sheet closes. Failed and cancelled jobs remove only their own files.
    static func export(_ request: Request, services: AppServices) async throws -> [URL] {
        let processor = services.processor
        let urls: [URL]
        switch request.format {
        case .pdf:
            urls = [try await processor.exportPDF(
                pageIDs: request.pageIDs,
                ocr: request.ocr,
                pageSize: request.pageSize,
                compression: request.compression,
                title: request.title,
                password: request.password,
                documentID: request.documentID
            )]
        case .jpg, .png:
            urls = try await processor.exportImages(
                pageIDs: request.pageIDs, compression: request.compression, asPNG: request.format == .png,
                pngResolution: request.pngResolution, title: request.title, documentID: request.documentID
            )
        }
        if Task.isCancelled {
            ScanProcessor.removeTemporaryExport(urls)
            throw CancellationError()
        }
        guard let latest = services.store.document(id: request.documentID), latest.orderedPages.map(\.id) == request.sourceOrder,
              latest.orderedPages.allSatisfy({ page in
                  guard let version = request.versions[page.id] else { return true }
                  return !services.assembler.isRendering(pageID: page.id)
                      && services.assembler.imageVersion(pageID: page.id) == version
                      && (request.ocr[page.id] == nil || page.ocr == request.ocr[page.id])
              }) else {
            ScanProcessor.removeTemporaryExport(urls)
            throw FlatlyCoreError.processingFailed("页面在导出期间已发生变化，请重新导出。")
        }
        return urls
    }

    static func discardTemporaryFiles(for documentIDs: [UUID]) {
        let ids = Set(documentIDs)
        Task.detached(priority: .utility) { ScanProcessor.removeExports(for: ids) }
    }
}

/// Snapshot the exact inputs before scheduling a preview. A changed page or different order
/// invalidates a staged export even when the visible file name and dimensions are identical.
struct ExportPlan: Equatable, Sendable {
    struct Page: Equatable, Sendable {
        let id: UUID
        let version: Int
        let width: Int
        let height: Int
        let rendering: Bool
    }

    struct Source: Equatable, Sendable {
        let id: UUID
        let title: String
        let order: [UUID]
        let pages: [Page]
    }

    let sources: [Source]
    let range: String
    let format: ExportFormat
    let pageSize: PageSizeOption
    let tier: ExportTier
    let limit: Int64?
    let searchable: Bool
    let password: String?

    @MainActor static func sources(ids: [UUID], range: String, services: AppServices) -> [Source]? {
        var result: [Source] = []
        for id in ids {
            guard let document = services.store.document(id: id) else { return nil }
            let pages = document.orderedPages
            guard let indices = try? PDFPageSelection.parse(range, pages: pages.count) else { return nil }
            let selected = indices.map { index in
                let page = pages[index]
                return Page(id: page.id, version: services.assembler.imageVersion(pageID: page.id),
                            width: page.widthPx, height: page.heightPx,
                            rendering: services.assembler.isRendering(pageID: page.id))
            }
            result.append(Source(id: id, title: document.title, order: pages.map(\.id), pages: selected))
        }
        return result.isEmpty ? nil : result
    }

    @MainActor func isCurrent(_ services: AppServices) -> Bool {
        Self.sources(ids: sources.map(\.id), range: range, services: services) == sources
    }

    var pages: [Page] { sources.flatMap(\.pages) }
    var fileCount: Int { format == .pdf ? sources.count : pages.count }

    /// Generic bytes-per-pixel estimates can overstate text-heavy pages by several
    /// times. Calibrate other tiers against this very document as measurements arrive.
    /// A measured file always wins, including unusual non-monotonic encoder results.
    func estimate(_ tier: ExportTier, using measurements: [ExportTier: Int64] = [:]) -> Int64? {
        if let measured = measurements[tier] { return measured }
        guard let target = pixelEstimate(tier) else { return nil }
        let nearest = ExportTier.allCases.filter { measurements[$0] != nil }.min {
            abs($0.rawValue - tier.rawValue) < abs($1.rawValue - tier.rawValue)
        }
        guard let anchor = nearest, let actual = measurements[anchor], actual > 0,
              let baseline = pixelEstimate(anchor), baseline > 0 else { return target }
        let value = (Double(target) / Double(baseline) * Double(actual)).rounded()
        guard value.isFinite, value < Double(Int64.max) else { return nil }
        return max(1, Int64(value))
    }

    func sameOutputContent(as other: Self) -> Bool {
        sources == other.sources && range == other.range && format == other.format &&
            pageSize == other.pageSize && searchable == other.searchable && password == other.password
    }

    private func pixelEstimate(_ tier: ExportTier) -> Int64? {
        var bytes: Int64 = 0
        for page in pages {
            let value = ExportSizeEstimate.bytes(width: page.width, height: page.height,
                                                 format: format, compression: tier.compression,
                                                 pngResolution: tier.png)
            guard value > 0, bytes <= Int64.max - value else { return nil }
            bytes += value
        }
        return bytes
    }
}

/// A sheet owns a single cancellable job. Pressing Export while a measurement is running
/// joins the same job. The result presenter takes ownership of exactly the measured files.
@MainActor @Observable
final class ExportStaging {
    private(set) var plan: ExportPlan?
    private(set) var staged: MeasuredExport?
    private(set) var actualTier: ExportTier?
    private(set) var measurements: [ExportTier: Int64] = [:]
    private(set) var exporting = false
    private(set) var recognizing = false
    private(set) var previewFailed = false
    var result: MeasuredExport?
    var errorMessage: String?
    var confirmOverLimit = false
    @ObservationIgnored private var job: Task<Void, Never>?

    var exceedsLimit: Bool {
        guard let limit = plan?.limit, let bytes = staged?.totalBytes else { return false }
        return bytes > limit
    }

    func update(_ next: ExportPlan?, services: AppServices) {
        guard plan != next else { return }
        let previousMeasurements = measurements
        let old = plan
        cancel()
        plan = next
        if let old, let next, old.sameOutputContent(as: next) {
            measurements = previousMeasurements
        }
        // No speculative OCR. A searchable export may only start from the explicit action.
        guard let next, !next.searchable, !next.pages.contains(where: \.rendering) else { return }
        start(next, services: services, debounce: true)
    }

    func submit(_ next: ExportPlan, services: AppServices) {
        guard !exporting, result == nil else { return }
        if plan != next {
            cancel()
            plan = next
        }
        if staged != nil {
            present(next, services: services)
            return
        }
        exporting = true
        if job == nil { start(next, services: services, debounce: false) }
    }

    func present(_ next: ExportPlan, services: AppServices, overrideLimit: Bool = false) {
        exporting = false
        guard let files = staged, plan == next, next.isCurrent(services) else {
            cancel()
            errorMessage = "页面已变化，请重新导出。"
            return
        }
        if exceedsLimit && !overrideLimit {
            confirmOverLimit = true
            return
        }
        staged = nil
        result = files
    }

    func cancel() {
        job?.cancel()
        job = nil
        if let staged { Self.discard(staged.urls) }
        plan = nil
        staged = nil
        actualTier = nil
        measurements = [:]
        exporting = false
        recognizing = false
        previewFailed = false
        confirmOverLimit = false
    }

    private static func discard(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task.detached(priority: .utility) { ScanProcessor.removeTemporaryExport(urls) }
    }

    private func start(_ next: ExportPlan, services: AppServices, debounce: Bool) {
        previewFailed = false
        actualTier = nil
        job = Task {
            var best: MeasuredExport?
            var bestTier: ExportTier?
            var pending: [URL] = []
            do {
                if debounce { try await Task.sleep(for: .milliseconds(320)) }
                for tier in next.tier.candidates(limitBytes: next.limit) {
                    try Task.checkCancellation()
                    for source in next.sources {
                        try Task.checkCancellation()
                        let request = try await ExportService.prepareRequest(
                            documentID: source.id, format: next.format, pageSize: next.pageSize,
                            compression: tier.compression, pngResolution: tier.png,
                            password: next.password, textMode: next.searchable ? .searchable : .imageOnly,
                            pageRange: next.range, services: services, onRecognizing: { self.recognizing = true }
                        )
                        try Task.checkCancellation()
                        recognizing = false
                        guard let request, request.pageIDs == source.pages.map(\.id) else {
                            throw FlatlyCoreError.processingFailed("页面已变化，请重新导出。")
                        }
                        pending += try await ExportService.export(request, services: services)
                    }
                    let files = try await MeasuredExport.measure(pending)
                    try Task.checkCancellation()
                    guard next.isCurrent(services) else {
                        throw FlatlyCoreError.processingFailed("页面已变化，请重新导出。")
                    }
                    pending = []
                    measurements[tier] = files.totalBytes
                    if let previous = best, previous.totalBytes <= files.totalBytes {
                        Self.discard(files.urls)
                    } else {
                        if let previous = best { Self.discard(previous.urls) }
                        best = files
                        bestTier = tier
                    }
                    if let limit = next.limit, files.totalBytes > limit { continue }
                    break
                }
                try Task.checkCancellation()
                job = nil
                staged = best
                actualTier = bestTier
                if exporting { present(next, services: services) }
            } catch {
                if let best { Self.discard(best.urls) }
                Self.discard(pending)
                guard !Task.isCancelled else { return }
                job = nil
                recognizing = false
                previewFailed = true
                if exporting { errorMessage = error.localizedDescription }
                exporting = false
            }
        }
    }
}
