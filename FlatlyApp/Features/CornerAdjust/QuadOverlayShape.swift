import SwiftUI
import FlatlyCore

/// Use the same clockwise contour in the full canvas, dimming mask and loupe.
struct QuadOverlayShape: Shape {
    var quad: Quadrilateral

    func path(in rect: CGRect) -> Path {
        func point(_ p: CGPoint) -> CGPoint {
            CGPoint(x: rect.minX + p.x * rect.width, y: rect.minY + (1 - p.y) * rect.height)
        }
        var path = Path()
        path.addLines(quad.outlinePoints.map(point))
        path.closeSubpath()
        return path
    }
}

/// A fold is a guide, not part of the outline or the exported image.
struct SpreadGuideShape: Shape {
    let quad: Quadrilateral

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if let spread = quad.spreadLayout {
            let (first, last) = spread.edges
            let ends = [first, last].compactMap { quad.points(onEdge: $0.rawValue).first }
            path.addLines(ends.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.maxY - $0.y * rect.height) })
        }
        return path
    }
}
