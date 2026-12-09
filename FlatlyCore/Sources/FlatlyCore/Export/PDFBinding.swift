import Foundation
import CoreGraphics
import PDFKit

public enum PDFComponentNotices {
    public static var text: String {
        guard let file = Bundle.module.url(forResource: "LICENSES", withExtension: "txt",
                                           subdirectory: "PDFBindingResources"),
              let notices = try? String(contentsOf: file, encoding: .utf8) else { return "" }
        return notices
    }
}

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
        guard !inputs.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let fm = FileManager.default
        let output = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        var completed = false
        defer { if !completed { try? fm.removeItem(at: output) } }
        let privateInputs = output.appendingPathComponent(".unlocked", isDirectory: true)
        var sources: [StructuralPDFBridge.Source] = []
        for input in inputs {
            try Task.checkCancellation()
            guard input.rotation.isMultiple(of: 90),
                  let pdf = PDFDocument(url: input.url),
                  !pdf.isLocked || pdf.unlock(withPassword: input.password) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let indices = try PDFPageSelection.parse(input.pages, pages: pdf.pageCount)
            var sourceURL = input.url
            if pdf.isEncrypted {
                // Password handling stays in Apple's native PDFKit. The bundled page copier
                // only receives unlocked PDF data, and never receives the user's password.
                try fm.createDirectory(at: privateInputs, withIntermediateDirectories: true)
                sourceURL = privateInputs.appendingPathComponent(UUID().uuidString + ".pdf")
                try writeUnlocked(pdf, to: sourceURL)
            }
            sources.append(.init(url: sourceURL, indices: indices, rotation: input.rotation % 360))
        }
        let bundle = Bundle.module
        guard let library = bundle.url(forResource: "pdf-lib.min", withExtension: "js", subdirectory: "PDFBindingResources"),
              let script = bundle.url(forResource: "StructuralPDF", withExtension: "js", subdirectory: "PDFBindingResources") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let clean = String(title.unicodeScalars.filter { allowed.contains($0) }.prefix(80))
        let url = output.appendingPathComponent((clean.isEmpty ? "合并文稿" : clean) + ".pdf")
        try StructuralPDFBridge.write(sources: sources, title: title, to: url, libraryURL: library, scriptURL: script)
        if fm.fileExists(atPath: privateInputs.path) { try fm.removeItem(at: privateInputs) }
        let pages = sources.reduce(0) { $0 + $1.indices.count }
        guard let check = CGPDFDocument(url as CFURL), check.numberOfPages == pages, !check.isEncrypted,
              let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        completed = true
        return (url, pages, Int64(bytes))
    }

    private static func writeUnlocked(_ document: PDFDocument, to url: URL) throws {
        let options: [PDFDocumentWriteOption: Any] = [.saveTextFromOCROption: false]
        func isReadable() -> Bool {
            guard let pdf = CGPDFDocument(url as CFURL) else { return false }
            return pdf.numberOfPages == document.pageCount && !pdf.isEncrypted
        }
        if document.write(to: url, withOptions: options), isReadable() { return }
        // Some inputs carry encryption forward on an unchanged document. Assemble a fresh
        // native document in original order solely for decryption, then verify the result.
        let unlocked = PDFDocument()
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { throw CocoaError(.fileReadCorruptFile) }
            unlocked.insert(page, at: unlocked.pageCount)
        }
        guard withExtendedLifetime(document, { unlocked.write(to: url, withOptions: options) }), isReadable() else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
