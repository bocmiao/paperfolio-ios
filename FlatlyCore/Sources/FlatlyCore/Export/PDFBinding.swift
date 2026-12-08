import Foundation
import PDFKit

public enum PDFBinding {
    public struct Source: Sendable {
        public var url: URL
        public var pages: String
        public var rotation: Int
        public var password: String
        public init(url: URL, pages: String, rotation: Int, password: String = "") {
            self.url = url
            self.pages = pages
            self.rotation = rotation
            self.password = password
        }
    }

    public static func write(inputs: [Source], title: String, into directory: URL) throws -> (url: URL, pages: Int, bytes: Int64) {
        let result = PDFDocument()
        // PDFKit resolves fonts and content streams lazily while writing the destination.
        var backingDocuments: [PDFDocument] = []
        for input in inputs {
            try Task.checkCancellation()
            guard let document = PDFDocument(url: input.url),
                  !document.isLocked || document.unlock(withPassword: input.password) else { throw CocoaError(.fileReadCorruptFile) }
            for index in try PDFPageSelection.parse(input.pages, pages: document.pageCount) {
                try Task.checkCancellation()
                // A copied PDFPage can resolve the *destination* page index in the old document
                // after insertion. Isolate the selected page, including its native vector resources.
                guard let selected = document.page(at: index), let bytes = selected.dataRepresentation,
                      let backing = PDFDocument(data: bytes), backing.pageCount == 1,
                      let page = backing.page(at: 0) else { throw CocoaError(.fileReadCorruptFile) }
                backingDocuments.append(backing)
                page.rotation = ((selected.rotation + input.rotation % 360) % 360 + 360) % 360
                result.insert(page, at: result.pageCount)
            }
        }
        let output = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let clean = String(title.unicodeScalars.filter { allowed.contains($0) }.prefix(80))
        let url = output.appendingPathComponent((clean.isEmpty ? "合并文稿" : clean) + ".pdf")
        guard result.pageCount > 0, withExtendedLifetime(backingDocuments, { result.write(to: url) }),
              let check = PDFDocument(url: url), check.pageCount == result.pageCount,
              let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw CocoaError(.fileWriteUnknown) }
        return (url, result.pageCount, Int64(bytes))
    }
}
