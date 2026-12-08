import Foundation
import CoreGraphics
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

    private struct Selection {
        let quartz: CGPDFDocument
        let original: PDFDocument
        let indices: [Int]
        let rotation: Int
    }

    public static func write(inputs: [Source], title: String, into directory: URL) throws -> (url: URL, pages: Int, bytes: Int64) {
        let selections = try inputs.map { input -> Selection in
            try Task.checkCancellation()
            guard input.rotation.isMultiple(of: 90),
                  let quartz = CGPDFDocument(input.url as CFURL),
                  !quartz.isEncrypted || quartz.isUnlocked || input.password.withCString({ quartz.unlockWithPassword($0) }),
                  let original = PDFDocument(url: input.url),
                  !original.isLocked || original.unlock(withPassword: input.password),
                  original.pageCount == quartz.numberOfPages else { throw CocoaError(.fileReadCorruptFile) }
            return Selection(quartz: quartz, original: original,
                             indices: try PDFPageSelection.parse(input.pages, pages: quartz.numberOfPages),
                             rotation: input.rotation % 360)
        }
        let pageCount = selections.reduce(0) { $0 + $1.indices.count }
        guard pageCount > 0 else { throw CocoaError(.fileReadCorruptFile) }

        let output = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        var completed = false
        defer { if !completed { try? fm.removeItem(at: output) } }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let clean = String(title.unicodeScalars.filter { allowed.contains($0) }.prefix(80))
        let url = output.appendingPathComponent((clean.isEmpty ? "合并文稿" : clean) + ".pdf")
        let staged = output.appendingPathComponent(".pages")
        try writePageStreams(selections, to: staged, title: title)
        guard let result = PDFDocument(url: staged), result.pageCount == pageCount else { throw CocoaError(.fileWriteUnknown) }
        let edited = try restorePageProperties(selections, in: result)
        if edited {
            guard withExtendedLifetime(selections, { result.write(to: url) }) else { throw CocoaError(.fileWriteUnknown) }
            try fm.removeItem(at: staged)
        } else {
            try fm.moveItem(at: staged, to: url)
        }
        guard let check = CGPDFDocument(url as CFURL), check.numberOfPages == pageCount,
              let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        completed = true
        return (url, pageCount, Int64(bytes))
    }

    /// Write the selected original page's graphics directly into the next destination page.
    /// Quartz uses a PDF context, preserving vector paths and font drawing operations.
    private static func writePageStreams(_ selections: [Selection], to url: URL, title: String) throws {
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: nil,
                                      [kCGPDFContextTitle: title] as CFDictionary) else { throw CocoaError(.fileWriteUnknown) }
        defer { context.closePDF() }
        let boxes: [(CGPDFBox, CFString)] = [(.mediaBox, kCGPDFContextMediaBox), (.cropBox, kCGPDFContextCropBox),
                                              (.bleedBox, kCGPDFContextBleedBox), (.trimBox, kCGPDFContextTrimBox),
                                              (.artBox, kCGPDFContextArtBox)]
        for selection in selections {
            for index in selection.indices {
                try Task.checkCancellation()
                guard let page = selection.quartz.page(at: index + 1) else { throw CocoaError(.fileReadCorruptFile) }
                var properties: [CFString: Data] = [:]
                for (box, key) in boxes {
                    var bounds = page.getBoxRect(box)
                    if !bounds.isEmpty {
                        properties[key] = Data(bytes: &bounds, count: MemoryLayout<CGRect>.size)
                    }
                }
                context.beginPDFPage(properties as CFDictionary)
                context.drawPDFPage(page)
                context.endPDFPage()
            }
        }
    }

    /// Quartz page content excludes interactive annotations and the /Rotate entry. Apply these
    /// to each already-ordered page, mapping links to other selected pages in the same input.
    private static func restorePageProperties(_ selections: [Selection], in result: PDFDocument) throws -> Bool {
        var offset = 0
        var changed = false
        for selection in selections {
            let destinations = Dictionary(uniqueKeysWithValues: selection.indices.enumerated().map { ($0.element, offset + $0.offset) })
            for (position, sourceIndex) in selection.indices.enumerated() {
                try Task.checkCancellation()
                guard let source = selection.original.page(at: sourceIndex), let page = result.page(at: offset + position),
                      let rawPage = selection.quartz.page(at: sourceIndex + 1) else { throw CocoaError(.fileReadCorruptFile) }
                let rotation = ((Int(rawPage.rotationAngle) + selection.rotation) % 360 + 360) % 360
                if page.rotation != rotation {
                    page.rotation = rotation
                    changed = true
                }
                for annotation in source.annotations {
                    let originalTarget = (annotation.action as? PDFActionGoTo)?.destination ?? annotation.destination
                    guard let copy = annotation.copy() as? PDFAnnotation else { throw CocoaError(.fileWriteUnknown) }
                    if let originalTarget, let originalPage = originalTarget.page {
                        guard let index = destinations[selection.original.index(for: originalPage)],
                              let target = result.page(at: index) else { continue }
                        let dest = PDFDestination(page: target, at: originalTarget.point)
                        dest.zoom = originalTarget.zoom
                        if annotation.action is PDFActionGoTo {
                            copy.action = PDFActionGoTo(destination: dest)
                        } else {
                            copy.destination = dest
                        }
                    } else if let url = annotation.url ?? (annotation.action as? PDFActionURL)?.url {
                        copy.url = url
                    }
                    page.addAnnotation(copy)
                    changed = true
                }
            }
            offset += selection.indices.count
        }
        return changed
    }
}
