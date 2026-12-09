import Foundation

/// A batch of exported temporary files to hand to the share sheet or the document picker.
struct ExportedFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// The byte counts belong to these specific finished files, in export order.
struct MeasuredExport: Identifiable, Sendable {
    struct File: Identifiable, Sendable {
        let url: URL
        let bytes: Int64
        var id: URL { url }
    }

    let id = UUID()
    let files: [File]
    let totalBytes: Int64
    var urls: [URL] { files.map(\.url) }

    static func sizeLabel(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    #if hasAttribute(concurrent)
    @concurrent
    #endif
    static func measure(_ urls: [URL]) async throws -> Self {
        guard !urls.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
        var files: [File] = []
        var total: Int64 = 0
        for url in urls {
            try Task.checkCancellation()
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let bytes = (attributes[.size] as? NSNumber)?.int64Value else {
                throw CocoaError(.fileReadUnknown)
            }
            files.append(File(url: url, bytes: bytes))
            total += bytes
        }
        return Self(files: files, totalBytes: total)
    }
}
