import Foundation

/// Page-space bounds and annotation-local points shared by construction and round-trip tests.
public enum MarkupGeometry {
    public static func highlightBounds(_ drag: CGRect, on page: CGRect) -> CGRect? {
        let box = drag.standardized.intersection(page)
        return box.isNull || box.width < 1 || box.height < 1 ? nil : box
    }
    public static func localQuad(for bounds: CGRect) -> [CGPoint] {
        [CGPoint(x: 0, y: bounds.height), CGPoint(x: bounds.width, y: bounds.height),
         .zero, CGPoint(x: bounds.width, y: 0)]
    }
    public static func localInk(_ points: [CGPoint], on page: CGRect) -> (bounds: CGRect, path: [CGPoint])? {
        guard let first = points.first, points.count >= 2 else { return nil }
        var extent = CGRect(origin: first, size: .zero)
        for point in points.dropFirst() { extent = extent.union(CGRect(origin: point, size: .zero)) }
        let box = extent.insetBy(dx: -2, dy: -2).intersection(page)
        guard !box.isNull, !box.isEmpty else { return nil }
        return (box, points.map { p in
            CGPoint(x: min(max(p.x, page.minX), page.maxX) - box.minX,
                    y: min(max(p.y, page.minY), page.maxY) - box.minY)
        })
    }
}
