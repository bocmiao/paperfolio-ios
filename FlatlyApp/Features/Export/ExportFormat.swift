import Foundation
#if canImport(FlatlyCore)
import FlatlyCore
#endif

/// File format offered by the export sheet.
enum ExportFormat: String, CaseIterable, Identifiable {
    /// A PDF made from the scanned images.
    case pdf
    /// One JPEG per page.
    case jpg
    case png

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pdf: "PDF"
        case .jpg: "JPG"
        case .png: "PNG"
        }
    }
}

/// PNG uses lossless encoding at the chosen pixel dimensions.
enum PNGExportResolution: String, CaseIterable, Sendable {
    case original, standard, compact

    var maxPixelDimension: Int? {
        switch self {
        case .original: nil
        case .standard: 2800
        case .compact: 1600
        }
    }
}

/// Only an explicit searchable PDF request may run recognition or embed stored text.
enum PDFTextLayerMode: Sendable {
    case imageOnly, searchable

    func requiresExtraction(_ result: OCRResult?) -> Bool {
        self == .searchable && (result == nil || result?.recognitionFailed == true)
    }

    func embeddedText(_ result: OCRResult?) -> OCRResult? {
        guard self == .searchable, let result, result.recognitionFailed != true else { return nil }
        return result
    }
}
