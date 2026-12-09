import Foundation
import CoreGraphics

/// Everything needed to turn a page's stored *original* image into its displayed/exported image.
/// Book pages are rotated into reading orientation before fitting curves. Signatures are applied last.
public struct PageRenderRecipe: Sendable, Hashable, Codable {
    /// Normalised crop rectangle with **top-left** origin, relative to the original. `nil` = no crop.
    public var cropRect: CGRect?
    public var filter: ScanFilter
    public var adjustments: PageAdjustments
    public var flattenBook: Bool
    public var captureQuality: ScanQuality?
    public var rotation: Rotation
    /// Signature composited last, so its frame is relative to the rotated, cropped image.
    public var signature: SignaturePlacement?

    public init(cropRect: CGRect? = nil, filter: ScanFilter = .original, rotation: Rotation = .none, signature: SignaturePlacement? = nil, adjustments: PageAdjustments = .none, captureQuality: ScanQuality? = nil, flattenBook: Bool = false) {
        self.cropRect = cropRect
        self.filter = filter
        self.adjustments = adjustments
        self.flattenBook = flattenBook
        self.captureQuality = captureQuality
        self.rotation = rotation
        self.signature = signature
    }

    public static let `default` = PageRenderRecipe()

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(cropRect: try fields.decodeIfPresent(CGRect.self, forKey: .cropRect),
                  filter: try fields.decode(ScanFilter.self, forKey: .filter),
                  rotation: try fields.decode(Rotation.self, forKey: .rotation),
                  signature: try fields.decodeIfPresent(SignaturePlacement.self, forKey: .signature),
                  adjustments: try fields.decodeIfPresent(PageAdjustments.self, forKey: .adjustments) ?? .none,
                  captureQuality: try fields.decodeIfPresent(ScanQuality.self, forKey: .captureQuality),
                  flattenBook: try fields.decodeIfPresent(Bool.self, forKey: .flattenBook) ?? false)
    }
}
