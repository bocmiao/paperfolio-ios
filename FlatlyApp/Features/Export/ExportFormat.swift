import Foundation
#if canImport(FlatlyCore)
import FlatlyCore
#endif

/// File format offered by the export sheet.
enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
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

#if canImport(FlatlyCore) || EXPORT_SIZE_TESTS
/// This is a fast, content-independent hint only. Limits are enforced against finished bytes.
enum ExportSizeEstimate {
    static func dimensions(width: Int, height: Int, format: ExportFormat,
                           compression: CompressionLevel, pngResolution: PNGExportResolution = .original)
    -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (0, 0) }
        let cap = format == .png ? pngResolution.maxPixelDimension : compression.exportPixelLimit
        guard let cap, max(width, height) > cap else { return (width, height) }
        let scale = Double(cap) / Double(max(width, height))
        return (max(1, Int((Double(width) * scale).rounded())),
                max(1, Int((Double(height) * scale).rounded())))
    }

    static func bytes(width: Int, height: Int, format: ExportFormat, compression: CompressionLevel,
                      pngResolution: PNGExportResolution = .original) -> Int64 {
        let output = dimensions(width: width, height: height, format: format,
                                compression: compression, pngResolution: pngResolution)
        guard output.width > 0, output.height > 0 else { return 0 }
        let density: Double
        if format == .png {
            density = 1.05
        } else {
            switch compression {
            case .low: density = 0.23
            case .medium: density = 0.135
            case .high: density = 0.095
            }
        }
        let pixels = Double(output.width) * Double(output.height)
        return Int64(min(Double(1 << 50), (pixels * density).rounded())) + (format == .pdf ? 4096 : 1024)
    }

    /// Decimal MB as used by the iOS file picker. Don't silently round invalid user input.
    static func limitBytes(_ text: String) -> Int64? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "。", with: ".")
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !parts[0].isEmpty,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let whole = Int64(parts[0]), whole <= 999_999 else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= 6, parts.count == 1 || !fraction.isEmpty,
              let rest = Int64(fraction + String(repeating: "0", count: 6 - fraction.count)) else { return nil }
        let bytes = whole * 1_000_000 + rest
        return bytes > 0 ? bytes : nil
    }
}

/// Each tier changes PNG dimensions only. PDF and JPG use the encoder's normal presets.
enum ExportTier: Int, CaseIterable, Sendable {
    case full, balanced, compact

    init(_ compression: CompressionLevel) {
        switch compression {
        case .low: self = .full
        case .medium: self = .balanced
        case .high: self = .compact
        }
    }

    init(_ png: PNGExportResolution) {
        switch png {
        case .original: self = .full
        case .standard: self = .balanced
        case .compact: self = .compact
        }
    }

    var compression: CompressionLevel {
        switch self {
        case .full: .low
        case .balanced: .medium
        case .compact: .high
        }
    }

    var png: PNGExportResolution {
        switch self {
        case .full: .original
        case .balanced: .standard
        case .compact: .compact
        }
    }

    func candidates(limitBytes: Int64?) -> [Self] {
        guard limitBytes != nil else { return [self] }
        return Self.allCases.filter { $0.rawValue >= rawValue }
    }
}
#endif
