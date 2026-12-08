import Foundation

/// Maximum long edge of a captured, corrected scan. Raster inputs are never enlarged.
public enum ScanQuality: String, CaseIterable, Sendable, Codable, Hashable {
    case compact, standard, detailed

    public var maxPixelDimension: Int {
        switch self {
        case .compact: 1600
        case .standard: 2800
        case .detailed: 4032
        }
    }

    /// Keep more of the uncropped input for a small document inside a big frame. The 5120 px
    /// bound limits one photo decode even for a tiny selection in a high-megapixel image.
    public func sourceDecodeLimit(pageArea: Double) -> Int {
        guard pageArea.isFinite, pageArea > 0 else { return maxPixelDimension }
        let coverage = min(1, pageArea).squareRoot()
        return Int(min(5120, (Double(maxPixelDimension) / coverage).rounded(.up)))
    }
}

/// Trade-off between file size and image quality for exports.
public enum CompressionLevel: String, CaseIterable, Sendable, Codable, Hashable {
    /// Best quality, biggest file.
    case low
    case medium
    /// Smallest file.
    case high

    public var jpegQuality: CGFloat {
        switch self {
        case .low: return 0.9
        case .medium: return 0.7
        case .high: return 0.5
        }
    }

    /// Longest image side in pixels after downsampling for export.
    public var maxPixelDimension: Int {
        switch self {
        case .low: return ScanQuality.detailed.maxPixelDimension
        case .medium: return ScanQuality.detailed.maxPixelDimension
        case .high: return 1600
        }
    }

    /// Highest quality preserves even historical scans larger than the current capture tiers.
    public var exportPixelLimit: Int? { self == .low ? nil : maxPixelDimension }
}
