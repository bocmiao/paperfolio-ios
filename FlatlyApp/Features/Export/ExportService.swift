import Foundation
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
