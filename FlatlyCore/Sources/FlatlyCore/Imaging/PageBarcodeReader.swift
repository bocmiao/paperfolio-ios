import Foundation
#if canImport(Vision)
import CoreGraphics
import CoreML
import Vision
#endif

/// One physical symbol. Identical payloads at different locations remain separate results.
public struct PageBarcode: Identifiable, Sendable {
    public let id: UUID
    public let symbology: String
    public let text: String?
    public let bytes: Data?
    public let supplementalText: String?
    public let supplementalBytes: Data?

    public init(id: UUID = UUID(), symbology: String, text: String?, bytes: Data?,
                supplementalText: String? = nil, supplementalBytes: Data? = nil) {
        self.id = id
        self.symbology = symbology
        self.text = text
        self.bytes = bytes
        self.supplementalText = supplementalText
        self.supplementalBytes = supplementalBytes
    }

    /// Known Apple raw type names get conventional spelling. Unknown types retain their name.
    public var typeName: String {
        let name = symbology.hasPrefix("VNBarcodeSymbology") ? String(symbology.dropFirst("VNBarcodeSymbology".count)) : symbology
        switch name.uppercased() {
        case "QR": return "QR Code"
        case "MICROQR": return "Micro QR"
        case "CODE39": return "Code 39"
        case "CODE93": return "Code 93"
        case "CODE128": return "Code 128"
        case "EAN8": return "EAN-8"
        case "EAN13": return "EAN-13"
        case "UPCE": return "UPC-E"
        case "DATAMATRIX": return "Data Matrix"
        case "PDF417": return "PDF417"
        default: return name
        }
    }
}

public struct BarcodePage: Identifiable, Sendable {
    public let id: UUID
    public let number: Int

    public init(id: UUID, number: Int) {
        self.id = id
        self.number = number
    }
}

public struct BarcodePageResult: Identifiable, Sendable {
    public let page: BarcodePage
    public let codes: [PageBarcode]
    public let errorMessage: String?
    public var id: UUID { page.id }
}

public enum PageBarcodeReader {
    /// Read just one page image at a time and report partial successes in document order.
    public static func scan(_ pages: [BarcodePage],
                            read: @Sendable (UUID) async throws -> [PageBarcode],
                            completed: @Sendable (BarcodePageResult) async -> Void) async throws {
        for page in pages {
            try Task.checkCancellation()
            let result: BarcodePageResult
            do {
                let codes = try await read(page.id)
                result = BarcodePageResult(page: page, codes: codes, errorMessage: nil)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result = BarcodePageResult(page: page, codes: [], errorMessage: error.localizedDescription)
            }
            try Task.checkCancellation()
            await completed(result)
        }
    }

    #if canImport(Vision)
    /// Accepts upright page pixels, already decoded by the caller. Vision's default is the full
    /// set of supported symbologies for the active request revision.
    #if hasAttribute(concurrent)
    @concurrent
    #endif
    public static func detect(in image: CGImage) async throws -> [PageBarcode] {
        let worker = BarcodeImageRequest()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let codes = try worker.read(image)
            try Task.checkCancellation()
            return codes
        } onCancel: {
            worker.cancel()
        }
    }
    #endif
}

#if canImport(Vision)
/// Vision permits cancellation from a different thread. Only cancel() accesses the request
/// concurrently with perform(); the results are read on the performing thread after it returns.
private final class BarcodeImageRequest: @unchecked Sendable {
    private let request = VNDetectBarcodesRequest()

    init() {
        #if targetEnvironment(simulator)
        // Newer barcode revisions compile Quagga's accelerator model, which can return
        // no observations in a hosted simulator. Use Vision's CPU barcode implementation there.
        if VNDetectBarcodesRequest.supportedRevisions.contains(VNDetectBarcodesRequestRevision1) {
            request.revision = VNDetectBarcodesRequestRevision1
        }
        if let stages = try? request.supportedComputeStageDevices {
            for (stage, devices) in stages {
                if let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) {
                    request.setComputeDevice(cpu, for: stage)
                }
            }
        }
        #endif
    }

    func cancel() { request.cancel() }

    func read(_ image: CGImage) throws -> [PageBarcode] {
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).sorted {
            if $0.boundingBox.midY != $1.boundingBox.midY { return $0.boundingBox.midY > $1.boundingBox.midY }
            return $0.boundingBox.minX < $1.boundingBox.minX
        }.map {
            PageBarcode(id: $0.uuid, symbology: $0.symbology.rawValue,
                        text: $0.payloadStringValue, bytes: $0.payloadData,
                        supplementalText: $0.supplementalPayloadString, supplementalBytes: $0.supplementalPayloadData)
        }
    }
}
#endif
