import Foundation

@main struct MarkupGeometrySmoke {
    static func main() {
        let page = CGRect(x: 20, y: 30, width: 200, height: 300)
        let clipped = MarkupGeometry.highlightBounds(CGRect(x: 30, y: 45, width: -60, height: 30), on: page)
        precondition(clipped == CGRect(x: 20, y: 45, width: 10, height: 30))
        precondition(MarkupGeometry.highlightBounds(CGRect(x: -80, y: 50, width: 3, height: 9), on: page) == nil)
        let quad = MarkupGeometry.localQuad(for: clipped!)
        precondition(quad == [CGPoint(x: 0, y: 30), CGPoint(x: 10, y: 30), .zero, CGPoint(x: 10, y: 0)])
        let path = [CGPoint(x: 40, y: 60), CGPoint(x: 52, y: 78), CGPoint(x: 72, y: 68)]
        let ink = MarkupGeometry.localInk(path, on: page)!
        precondition(ink.bounds == CGRect(x: 38, y: 58, width: 36, height: 22))
        let restored = ink.path.map { CGPoint(x: $0.x + ink.bounds.minX, y: $0.y + ink.bounds.minY) }
        precondition(restored == path)
        precondition(MarkupGeometry.localInk([], on: page) == nil)
        print("PASS: reverse drag, clipping, nonzero page origin, Z-shaped highlight quad, local ink and page-space reconstruction")
    }
}
