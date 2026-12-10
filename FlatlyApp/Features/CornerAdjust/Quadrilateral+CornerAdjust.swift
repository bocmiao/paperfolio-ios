import Foundation
import CoreGraphics
import FlatlyCore

enum CropSpreadLayout: Equatable, Sendable {
    case leftRight, topBottom

    var edges: (QuadEdge, QuadEdge) {
        self == .leftRight ? (.top, .bottom) : (.right, .left)
    }

    var opposite: Self { self == .leftRight ? .topBottom : .leftRight }
}

struct CropEdgeSegment: Identifiable, Sendable {
    let edge: QuadEdge
    let index: Int
    let start: CGPoint
    let end: CGPoint

    var id: QuadHandle { .extra(edge, index) }
    var midpoint: CGPoint { CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2) }
    var length: CGFloat { hypot(end.x - start.x, end.y - start.y) }
}

extension Quadrilateral {
    /// Access a corner by name (normalised, bottom-left origin).
    subscript(corner: QuadCorner) -> CGPoint {
        get {
            switch corner {
            case .topLeft: topLeft
            case .topRight: topRight
            case .bottomRight: bottomRight
            case .bottomLeft: bottomLeft
            }
        }
        set {
            switch corner {
            case .topLeft: topLeft = newValue
            case .topRight: topRight = newValue
            case .bottomRight: bottomRight = newValue
            case .bottomLeft: bottomLeft = newValue
            }
        }
    }

    var extraHandles: [QuadHandle] {
        QuadEdge.allCases.flatMap { edge in
            points(onEdge: edge.rawValue).indices.map { QuadHandle.extra(edge, $0) }
        }
    }

    /// Estimate the aspect of the outlined booklet in pixels, not the camera frame.
    func suggestedSpread(in size: CGSize) -> CropSpreadLayout {
        func length(_ edge: QuadEdge) -> CGFloat {
            let (a, b) = edge.corners
            return hypot((self[a].x - self[b].x) * size.width, (self[a].y - self[b].y) * size.height)
        }
        return length(.top) + length(.bottom) > length(.left) + length(.right) ? .leftRight : .topBottom
    }

    var spreadLayout: CropSpreadLayout? {
        guard hasExtraPoints, outlinePoints.count == 6 else { return nil }
        for layout in [CropSpreadLayout.leftRight, .topBottom] {
            let (a, b) = layout.edges
            if points(onEdge: a.rawValue).count == 1, points(onEdge: b.rawValue).count == 1 { return layout }
        }
        return nil
    }

    func spread(_ layout: CropSpreadLayout) -> Quadrilateral {
        var result = self
        result.resetExtraPoints()
        let (a, b) = layout.edges
        for edge in [a, b] {
            let midpoint = result.gripSegment(on: edge).midpoint
            result.setPoints([midpoint], onEdge: edge.rawValue)
        }
        return result
    }

    func segments(on edge: QuadEdge) -> [CropEdgeSegment] {
        let (a, b) = edge.corners
        let vertices = [self[a]] + points(onEdge: edge.rawValue) + [self[b]]
        return vertices.indices.dropLast().map {
            CropEdgeSegment(edge: edge, index: $0, start: vertices[$0], end: vertices[$0 + 1])
        }
    }

    /// Put the edge grip between vertices. A new midpoint should never cover it.
    func gripSegment(on edge: QuadEdge) -> CropEdgeSegment {
        let parts = segments(on: edge)
        // Prefer the earlier equal-length segment even after floating-point translation.
        return parts.dropFirst().reduce(parts[0]) { $1.length > $0.length + 1e-9 ? $1 : $0 }
    }

    var availableSegments: [CropEdgeSegment] {
        QuadEdge.allCases.flatMap { edge -> [CropEdgeSegment] in
            guard points(onEdge: edge.rawValue).count < Self.maxExtraPointsPerEdge else { return [] }
            return segments(on: edge).filter { $0.length >= 2 * Self.minimumEdgeLength }
        }
    }

    /// Re-read the segment before editing so a tap during a reset cannot insert a stale vertex.
    func addingPoint(on edge: QuadEdge, segment index: Int) -> Quadrilateral? {
        var points = points(onEdge: edge.rawValue)
        guard points.count < Self.maxExtraPointsPerEdge, (0...points.count).contains(index) else { return nil }
        let segment = segments(on: edge)[index]
        guard segment.length >= 2 * Self.minimumEdgeLength else { return nil }
        points.insert(segment.midpoint, at: index)
        var result = self
        result.setPoints(points, onEdge: edge.rawValue)
        return result.isValidCrop ? result : nil
    }

    func removingPoint(_ handle: QuadHandle) -> Quadrilateral {
        guard case .extra(let edge, let index) = handle else { return self }
        var points = points(onEdge: edge.rawValue)
        guard points.indices.contains(index) else { return self }
        points.remove(at: index)
        var result = self
        result.setPoints(points, onEdge: edge.rawValue)
        return result
    }

    /// Clamp the entire moved edge as one unit, including the displaced points.
    func moving(_ handle: QuadHandle, by delta: CGVector) -> Quadrilateral {
        var result = self
        switch handle {
        case .corner(let corner):
            let p = self[corner]
            result[corner] = CGPoint(x: Self.clampUnit(p.x + delta.dx), y: Self.clampUnit(p.y + delta.dy))
        case .edge(let edge):
            let (a, b) = edge.corners
            let points = points(onEdge: edge.rawValue)
            var dx = delta.dx, dy = delta.dy
            for p in [self[a], self[b]] + points {
                dx = min(max(dx, -p.x), 1 - p.x)
                dy = min(max(dy, -p.y), 1 - p.y)
            }
            func translated(_ p: CGPoint) -> CGPoint {
                CGPoint(x: Self.clampUnit(p.x + dx), y: Self.clampUnit(p.y + dy))
            }
            result[a] = translated(self[a])
            result[b] = translated(self[b])
            if !points.isEmpty { result.setPoints(points.map(translated), onEdge: edge.rawValue) }
        case .extra(let edge, let index):
            var points = points(onEdge: edge.rawValue)
            guard points.indices.contains(index) else { return self }
            let p = points[index]
            points[index] = CGPoint(x: Self.clampUnit(p.x + delta.dx), y: Self.clampUnit(p.y + delta.dy))
            result.setPoints(points, onEdge: edge.rawValue)
        }
        return result
    }

    private static func clampUnit(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }
}
