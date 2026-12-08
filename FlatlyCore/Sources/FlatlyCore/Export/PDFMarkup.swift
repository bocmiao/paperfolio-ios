import Foundation
import PDFKit
#if canImport(UIKit)
import UIKit
private typealias MarkupFont = UIFont
private typealias MarkupColor = UIColor
private typealias MarkupPath = UIBezierPath
#else
import AppKit
private typealias MarkupFont = NSFont
private typealias MarkupColor = NSColor
private typealias MarkupPath = NSBezierPath
#endif

/// These annotations live on a separate PDFDocument with its original page streams and OCR text.
@MainActor
public enum PDFMarkup {
    /// PDFKit can expose the PDF name as "FreeText" on a page and "/FreeText" in its subtype constants.
    public static func isAnnotation(_ annotation: PDFAnnotation, ofType subtype: PDFAnnotationSubtype) -> Bool {
        guard let name = annotation.type else { return false }
        let slash = CharacterSet(charactersIn: "/")
        return name.trimmingCharacters(in: slash).caseInsensitiveCompare(
            subtype.rawValue.trimmingCharacters(in: slash)
        ) == .orderedSame
    }

    public static func note(on page: PDFPage, at point: CGPoint, text: String) -> PDFAnnotation? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let pageBox = page.bounds(for: .cropBox)
        let annotation = PDFAnnotation(bounds: noteBounds(pageBox, at: point, text: text), forType: .freeText, withProperties: nil)
        annotation.contents = text
        annotation.font = noteFont(text)
        annotation.fontColor = .black
        annotation.color = MarkupColor(red: 1, green: 0.97, blue: 0.74, alpha: 1)
        let border = PDFBorder()
        border.lineWidth = 0
        annotation.border = border
        annotation.shouldPrint = true
        page.addAnnotation(annotation)
        return annotation
    }

    public static func editNote(_ note: PDFAnnotation, on page: PDFPage, text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let topLeft = CGPoint(x: note.bounds.minX, y: note.bounds.maxY)
        note.contents = text
        note.font = noteFont(text)
        note.bounds = noteBounds(page.bounds(for: .cropBox), at: topLeft, text: text)
    }

    private static func noteFont(_ text: String) -> MarkupFont {
        if text.contains(where: OCRResult.isHan),
           let chinese = MarkupFont(name: "PingFangSC-Regular", size: 14) { return chinese }
        return MarkupFont.systemFont(ofSize: 14)
    }

    private static func noteBounds(_ box: CGRect, at point: CGPoint, text: String) -> CGRect {
        let width = min(225, box.width)
        let measured = (text as NSString).boundingRect(with: CGSize(width: max(1, width - 12), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: noteFont(text)], context: nil)
        let height = min(box.height, max(32, ceil(measured.height) + 14))
        let x = min(max(point.x, box.minX), box.maxX - width)
        let y = min(max(point.y - height, box.minY), box.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    @discardableResult public static func highlight(on page: PDFPage, rect: CGRect) -> PDFAnnotation? {
        guard let bounds = MarkupGeometry.highlightBounds(rect, on: page.bounds(for: .cropBox)) else { return nil }
        let marker = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
        // PDFKit specifies quadrilateral points relative to the annotation bounds.
        let corners = MarkupGeometry.localQuad(for: bounds)
        #if canImport(UIKit)
        marker.quadrilateralPoints = corners.map { NSValue(cgPoint: $0) }
        #else
        marker.quadrilateralPoints = corners.map { NSValue(point: $0) }
        #endif
        marker.color = MarkupColor(red: 1, green: 0.82, blue: 0, alpha: 0.48)
        marker.shouldPrint = true
        page.addAnnotation(marker)
        return marker
    }

    @discardableResult public static func ink(on page: PDFPage, points: [CGPoint]) -> PDFAnnotation? {
        guard let shape = MarkupGeometry.localInk(points, on: page.bounds(for: .cropBox)),
              let start = shape.path.first else { return nil }
        let path = MarkupPath()
        path.move(to: start)
        for p in shape.path.dropFirst() {
            #if canImport(UIKit)
            path.addLine(to: p)
            #else
            path.line(to: p)
            #endif
        }
        let annotation = PDFAnnotation(bounds: shape.bounds, forType: .ink, withProperties: nil)
        let border = PDFBorder()
        border.lineWidth = 2
        annotation.border = border
        annotation.color = MarkupColor(red: 0.08, green: 0.16, blue: 0.42, alpha: 1)
        annotation.shouldPrint = true
        annotation.add(path)
        page.addAnnotation(annotation)
        return annotation
    }
}
