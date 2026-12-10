import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Inverse mapping from a rectangular, top-first output to normalized source
/// coordinates (Vision's bottom-left origin). Each patch is bilinear in homogeneous
/// coordinates, so the rasterizer only needs two endpoints per scanline.
struct CropMesh: Sendable {
    typealias H = SIMD3<Double>
    typealias V = SIMD2<Double>

    struct Patch: Sendable {
        var u0: Double, u1: Double, v0: Double, v1: Double
        let tl: H, tr: H, br: H, bl: H

        func row(_ v: Double) -> (H, H) {
            let f = (v - v0) / (v1 - v0)
            return (tl + (bl - tl) * f, tr + (br - tr) * f)
        }

        func source(u: Double, v: Double) -> V {
            let (a, b) = row(v)
            let p = a + (b - a) * ((u - u0) / (u1 - u0))
            return V(p.x, p.y) / p.z
        }
    }

    /// The two panels are ordered left/right or top/bottom. The renderer places
    /// the seam at their measured relative widths/heights, not necessarily 50%.
    enum Fold: Sendable { case vertical, horizontal }
    let fold: Fold?
    let panels: [Quadrilateral]
    private(set) var patches: [Patch]

    mutating func positionFold(at fraction: Double) {
        guard let fold, (0..<1).contains(fraction), fraction > 0 else { return }
        switch fold {
        case .vertical: patches[0].u1 = fraction; patches[1].u0 = fraction
        case .horizontal: patches[0].v1 = fraction; patches[1].v0 = fraction
        }
    }

    init?(validating q: Quadrilateral) {
        let vertices = q.outlinePoints
        guard q.isConvex, vertices.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }),
              Self.simple(vertices) else { return nil }
        let top = q.points(onEdge: 0), right = q.points(onEdge: 1)
        let bottom = q.points(onEdge: 2), left = q.points(onEdge: 3)
        if vertices.count == 6 && top.count == 1 && bottom.count == 1 {
            fold = .vertical
            panels = [
                Quadrilateral(topLeft: q.topLeft, topRight: top[0], bottomRight: bottom[0], bottomLeft: q.bottomLeft),
                Quadrilateral(topLeft: top[0], topRight: q.topRight, bottomRight: q.bottomRight, bottomLeft: bottom[0])
            ]
        } else if vertices.count == 6 && left.count == 1 && right.count == 1 {
            fold = .horizontal
            panels = [
                Quadrilateral(topLeft: q.topLeft, topRight: q.topRight, bottomRight: right[0], bottomLeft: left[0]),
                Quadrilateral(topLeft: left[0], topRight: right[0], bottomRight: q.bottomRight, bottomLeft: q.bottomLeft)
            ]
        } else {
            fold = nil
            panels = []
        }
        if let fold {
            guard panels.allSatisfy(\.isConvex), let a = Projection(panels[0]), let b = Projection(panels[1]) else { return nil }
            // The same physical crease must be sampled at exactly the same place
            // along both panels. Independent perspective filters generally disagree.
            // Reparameterizing one axis of each homography makes their seam weights
            // proportional without moving any corner or bending straight page rows.
            let vertical = fold == .vertical
            let ratioA = vertical ? a.br.z / a.tr.z : a.br.z / a.bl.z
            let ratioB = vertical ? b.bl.z / b.tl.z : b.tr.z / b.tl.z
            let k = sqrt(ratioB / ratioA)
            guard k.isFinite && k > 0 else { return nil }
            patches = [a.patch(vertical: vertical, scale: k), b.patch(vertical: vertical, scale: 1 / k)]
            positionFold(at: 0.5)
        } else {
            guard let projection = Projection(q),
                  let mesh = Self.coons(projection, top: top, right: right, bottom: bottom, left: left) else { return nil }
            patches = mesh
        }
    }

    private static func cross(_ a: V, _ b: V) -> Double { a.x * b.y - a.y * b.x }
    private static func vec(_ p: CGPoint) -> V { V(Double(p.x), Double(p.y)) }

    private static func simple(_ points: [CGPoint]) -> Bool {
        let p = points.map(vec)
        func side(_ a: V, _ b: V, _ c: V) -> Int {
            let d = cross(b - a, c - a)
            return d > 1e-10 ? 1 : (d < -1e-10 ? -1 : 0)
        }
        for i in p.indices {
            let a = p[i], b = p[(i + 1) % p.count]
            guard hypot(b.x - a.x, b.y - a.y) >= Double(Quadrilateral.minimumEdgeLength) else { return false }
            for j in (i + 1)..<p.count where j != i + 1 && !(i == 0 && j == p.count - 1) {
                let c = p[j], d = p[(j + 1) % p.count]
                if max(a.x, b.x) < min(c.x, d.x) || max(c.x, d.x) < min(a.x, b.x)
                    || max(a.y, b.y) < min(c.y, d.y) || max(c.y, d.y) < min(a.y, b.y) { continue }
                if side(a, b, c) * side(a, b, d) <= 0 && side(c, d, a) * side(c, d, b) <= 0 { return false }
            }
        }
        return true
    }

    /// A unit rectangle projected onto the four original corners.
    private struct Projection {
        let tl: H, tr: H, br: H, bl: H

        init?(_ q: Quadrilateral) {
            let a = vec(q.topLeft), b = vec(q.topRight), c = vec(q.bottomRight), d = vec(q.bottomLeft)
            let shift = (a - b) + (c - d)
            let det = cross(b - c, d - c)
            guard abs(det) > 1e-12 else { return nil }
            let g = cross(shift, d - c) / det, h = cross(b - c, shift) / det
            guard min(1 + g, 1 + h, 1 + g + h) > 1e-9 else { return nil }
            tl = H(a.x, a.y, 1)
            tr = H(b.x, b.y, 1) * (1 + g)
            br = H(c.x, c.y, 1) * (1 + g + h)
            bl = H(d.x, d.y, 1) * (1 + h)
        }

        func project(_ p: V) -> H { tl + (tr - tl) * p.x + (bl - tl) * p.y }

        func inverse(_ p: CGPoint) -> V? {
            let s = vec(p)
            func column(_ h: H) -> V { V(h.x, h.y) - s * h.z }
            let x = column(tr - tl), y = column(bl - tl), t = -column(tl)
            let det = cross(x, y)
            guard abs(det) > 1e-12 else { return nil }
            let r = V(cross(t, y), cross(x, t)) / det
            return project(r).z > 1e-8 ? r : nil
        }

        func patch(vertical: Bool, scale: Double) -> Patch {
            Patch(u0: 0, u1: 1, v0: 0, v1: 1, tl: tl, tr: vertical ? tr : tr * scale,
                  br: br * scale, bl: vertical ? bl * scale : bl)
        }
    }

    /// Work in the perspective-rectified plane so a point added to an already
    /// straight edge cannot change the perspective or stretch the text.
    private static func coons(_ projection: Projection, top: [CGPoint], right: [CGPoint],
                              bottom: [CGPoint], left: [CGPoint]) -> [Patch]? {
        // Store each boundary as (coordinate along the edge, transverse displacement).
        func edge(_ list: [CGPoint], vertical: Bool, offset: Double) -> [V]? {
            var knots = [V(0, 0)]
            for point in list {
                guard let p = projection.inverse(point) else { return nil }
                let t = vertical ? p.y : p.x
                guard t > knots[knots.count - 1].x + 1e-6, t < 1 - 1e-6 else { return nil }
                knots.append(V(t, (vertical ? p.x : p.y) - offset))
            }
            return knots + [V(1, 0)]
        }
        guard let t = edge(top, vertical: false, offset: 0), let b = edge(bottom.reversed(), vertical: false, offset: 1),
              let l = edge(left.reversed(), vertical: true, offset: 0), let r = edge(right, vertical: true, offset: 1)
        else { return nil }
        func union(_ a: [V], _ b: [V]) -> [Double] {
            (a + b).map(\.x).sorted().reduce(into: [Double]()) { result, x in
                if let last = result.last, x - last < 1e-9 { return }
                result.append(x)
            }
        }
        func sample(_ edge: [V], _ value: Double) -> Double {
            for i in 1..<edge.count where value <= edge[i].x {
                let a = edge[i - 1], b = edge[i]
                return a.y + (b.y - a.y) * ((value - a.x) / (b.x - a.x))
            }
            return 0
        }
        func point(_ u: Double, _ v: Double) -> V {
            let x = u + (1 - u) * sample(l, v) + u * sample(r, v)
            let y = v + (1 - v) * sample(t, u) + v * sample(b, u)
            return V(x, y)
        }
        let xs = union(t, b), ys = union(l, r)
        var cells: [Patch] = []
        for j in 1..<ys.count {
            for i in 1..<xs.count {
                let u = xs[i - 1], x = xs[i], v = ys[j - 1], y = ys[j]
                let nodes = [point(u, v), point(x, v), point(x, y), point(u, y)]
                // A bilinear map's Jacobian determinant is affine over this cell.
                // Checking all four corners excludes internal flips, not just edge crossings.
                for k in 0..<4 {
                    let a = nodes[k], b = nodes[(k + 1) % 4], c = nodes[(k + 2) % 4]
                    guard cross(b - a, c - b) > (x - u) * (y - v) * 1e-5 else { return nil }
                }
                let p = nodes.map(projection.project)
                guard p.allSatisfy({ $0.z > 1e-8 }) else { return nil }
                cells.append(Patch(u0: u, u1: x, v0: v, v1: y, tl: p[0], tr: p[1], br: p[2], bl: p[3]))
            }
        }
        return cells
    }
}
