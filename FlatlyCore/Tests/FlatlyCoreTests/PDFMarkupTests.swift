import Foundation
import PDFKit
import Testing
@testable import FlatlyCore

@MainActor struct PDFMarkupTests {
    @Test func nativeAnnotationsSurviveSaveAndReopenWithoutChangingTheOriginal() throws {
        let base = try PDFExporter().makePDF(pages: PDFExporterTests.makePages(), pageSize: .fitToContent,
                                              compression: .medium, title: "校对记录")
        let original = try #require(PDFDocument(data: base))
        let edited = try #require(PDFDocument(data: base))
        let page = try #require(edited.page(at: 0))
        let selection = try #require(edited.findString("Invoice", withOptions: []).first)
        let selected = try #require(selection.selectionsByLine().first)
        let target = selected.bounds(for: page)
        let highlight = try #require(PDFMarkup.highlight(on: page, rect: target))
        let note = try #require(PDFMarkup.note(on: page, at: CGPoint(x: 80, y: 270), text: "待核对"))
        PDFMarkup.editNote(note, on: page, text: "金额已复核")
        _ = try #require(PDFMarkup.ink(on: page, points: [CGPoint(x: 100, y: 100), CGPoint(x: 122, y: 114), CGPoint(x: 139, y: 106)]))
        let disposable = try #require(PDFMarkup.highlight(on: page, rect: CGRect(x: 10, y: 10, width: 50, height: 12)))
        page.removeAnnotation(disposable) // Same PDFKit operation used by Undo.
        let savedBytes = try #require(edited.dataRepresentation())
        let reopened = try #require(PDFDocument(data: savedBytes))
        let output = try #require(reopened.page(at: 0))
        #expect(reopened.pageCount == original.pageCount)
        #expect(original.page(at: 0)?.annotations.isEmpty == true)
        #expect(reopened.findString("Invoice", withOptions: []).count == original.findString("Invoice", withOptions: []).count)
        #expect(output.annotations.count == 3)
        let savedNote = try #require(output.annotations.first { $0.type == PDFAnnotationSubtype.freeText.rawValue })
        #expect(savedNote.contents == "金额已复核")
        let savedHighlight = try #require(output.annotations.first { $0.type == PDFAnnotationSubtype.highlight.rawValue })
        #expect(savedHighlight.bounds.intersects(highlight.bounds))
        #expect(savedHighlight.quadrilateralPoints?.count == 4)
        let savedInk = try #require(output.annotations.first { $0.type == PDFAnnotationSubtype.ink.rawValue })
        #expect(savedInk.paths?.isEmpty == false)
        PDFMarkup.editNote(savedNote, on: output, text: "收件方再次修改")
        let finalData = try #require(reopened.dataRepresentation())
        #expect(PDFDocument(data: finalData)?.page(at: 0)?.annotations.contains { $0.contents == "收件方再次修改" } == true)
    }
}
