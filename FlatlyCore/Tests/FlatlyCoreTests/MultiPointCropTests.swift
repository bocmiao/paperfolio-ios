import Foundation
import Testing
#if canImport(CoreGraphics)
import CoreGraphics
#endif
@testable import FlatlyCore

struct MultiPointCropTests {
    private var box: Quadrilateral {
        Quadrilateral(topLeft: CGPoint(x: 0.1, y: 0.9), topRight: CGPoint(x: 0.9, y: 0.9),
                      bottomRight: CGPoint(x: 0.9, y: 0.1), bottomLeft: CGPoint(x: 0.1, y: 0.1))
    }

    private func spread(vertical: Bool, bend: Double) -> Quadrilateral {
        var q = box
        if vertical {
            q.setPoints([CGPoint(x: 0.5, y: 0.9 - bend)], onEdge: 0)
            q.setPoints([CGPoint(x: 0.5, y: 0.1 + bend)], onEdge: 2)
        } else {
            q.setPoints([CGPoint(x: 0.9 - bend, y: 0.5)], onEdge: 1)
            q.setPoints([CGPoint(x: 0.1 + bend, y: 0.5)], onEdge: 3)
        }
        return q
    }

    @Test func oldJSONAndExtraPointRoundTrip() throws {
        let old = #"{"topLeft":[0.1,0.9],"topRight":[0.9,0.9],"bottomRight":[0.9,0.1],"bottomLeft":[0.1,0.1]}"#
        var q = try JSONDecoder().decode(Quadrilateral.self, from: Data(old.utf8))
        #expect(q == box && q.isValidCrop && !q.hasExtraPoints)
        #expect(!String(decoding: try JSONEncoder().encode(q), as: UTF8.self).contains("edgePoints"))
        q.setPoints([CGPoint(x: 0.5, y: 0.72)], onEdge: 0)
        #expect(q.outlinePoints.count == 5 && q.outlinePoints[1] == CGPoint(x: 0.5, y: 0.72))
        #expect(q.area < box.area && q.isValidCrop)
        #expect(q.scaled(to: CGSize(width: 120, height: 100)).outlinePoints[1] == CGPoint(x: 60, y: 72))
        #expect(abs(q.flippedVertically().outlinePoints[1].y - 0.28) < 1e-10)
        let data = try JSONEncoder().encode(q)
        let restored = try JSONDecoder().decode(Quadrilateral.self, from: data)
        #expect(restored == q)
        q.resetExtraPoints()
        #expect(q == box)
        let bad = old.dropLast() + #","edgePoints":[[]]}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Quadrilateral.self, from: Data(bad.utf8)) }
    }

    @Test func illegalVerticesAndFoldsAreRejected() {
        var q = box
        q.setPoints([CGPoint(x: 0.75, y: 0.8), CGPoint(x: 0.32, y: 0.75)], onEdge: 0)
        #expect(!q.isValidCrop)
        for point in [CGPoint(x: 0.3, y: CGFloat.nan), CGPoint(x: -0.1, y: 0.9),
                      CGPoint(x: 0.102, y: 0.9), CGPoint(x: 0.5, y: 0.06)] {
            q.setPoints([point], onEdge: 0)
            #expect(!q.isValidCrop)
        }
        q = spread(vertical: true, bend: 0.43)
        #expect(!q.isValidCrop)
        // Simple outline, but the two large adjacent dents fold the interior patch.
        q = box
        q.setPoints([CGPoint(x: 0.3, y: 0.5)], onEdge: 0)
        q.setPoints([CGPoint(x: 0.5, y: 0.7)], onEdge: 3)
        #expect(!q.isValidCrop)
        q = box
        q.setPoints([CGPoint(x: 0.4, y: 0.8)], onEdge: 5)
        #expect(!q.hasExtraPoints && q.points(onEdge: -1).isEmpty)
    }

    @Test func allSixteenVerticesAndRenderBounds() throws {
        var q = box
        for i in 0..<4 {
            let a = q.corners[i], b = q.corners[(i + 1) % 4]
            let points = [0.25, 0.5, 0.75, 0.95].map { s in
                CGPoint(x: a.x + (b.x - a.x) * s, y: a.y + (b.y - a.y) * s)
            }
            q.setPoints(points, onEdge: i)
        }
        #expect(q.isValidCrop && q.outlinePoints.count == 16)
        let layout = try PerspectiveCorrector.multiPointLayout(for: q, imageSize: CGSize(width: 4200, height: 2100),
                                                               focalLength35mm: nil, maxDimension: 1600)
        #expect(layout.width == 1600 && layout.height == 800)
        #expect(layout.mesh.patches.count == 16)
        #expect(throws: FlatlyCoreError.invalidImage) {
            try PerspectiveCorrector.multiPointLayout(for: q, imageSize: CGSize(width: 10, height: 20),
                                                       focalLength35mm: nil, maxDimension: 0)
        }
    }

    @Test func skewedSpreadSharesEveryPointOnSeam() throws {
        for vertical in [true, false] {
            var q = Quadrilateral(topLeft: CGPoint(x: 0.11, y: 0.9), topRight: CGPoint(x: 0.82, y: 0.86),
                                  bottomRight: CGPoint(x: 0.95, y: 0.12), bottomLeft: CGPoint(x: 0.07, y: 0.24))
            q.setPoints([vertical ? CGPoint(x: 0.39, y: 0.79) : CGPoint(x: 0.84, y: 0.4)], onEdge: vertical ? 0 : 1)
            q.setPoints([vertical ? CGPoint(x: 0.5, y: 0.14) : CGPoint(x: 0.19, y: 0.53)], onEdge: vertical ? 2 : 3)
            let layout = try PerspectiveCorrector.multiPointLayout(for: q, imageSize: CGSize(width: 1651, height: 1309),
                                                                   focalLength35mm: 26, maxDimension: 1024)
            let a = layout.mesh.patches[0], b = layout.mesh.patches[1]
            #expect(max(layout.width, layout.height) == 1024)
            for i in 0...100 {
                let t = Double(i) / 100
                let l = vertical ? a.source(u: a.u1, v: t) : a.source(u: t, v: a.v1)
                let r = vertical ? b.source(u: b.u0, v: t) : b.source(u: t, v: b.v0)
                #expect(hypot(l.x - r.x, l.y - r.y) < 1e-10)
            }
        }
    }

    @Test func straightHandlesKeepPerspectiveAndCurvedHandlesHitTheOutline() throws {
        var q = Quadrilateral(topLeft: CGPoint(x: 0.12, y: 0.84), topRight: CGPoint(x: 0.82, y: 0.93),
                              bottomRight: CGPoint(x: 0.91, y: 0.17), bottomLeft: CGPoint(x: 0.19, y: 0.09))
        let baseline = try #require(CropMesh(validating: q)).patches[0]
        q.setPoints([CGPoint(x: 0.47, y: 0.885)], onEdge: 0)
        let mesh = try #require(CropMesh(validating: q))
        for cell in mesh.patches {
            let u = (cell.u0 + cell.u1) / 2
            let a = baseline.source(u: u, v: 0.4), b = cell.source(u: u, v: 0.4)
            #expect(hypot(a.x - b.x, a.y - b.y) < 1e-10)
        }
        q = box
        let points = [CGPoint(x: 0.3, y: 0.84), CGPoint(x: 0.55, y: 0.79), CGPoint(x: 0.7, y: 0.94)]
        q.setPoints(points, onEdge: 0)
        q.setPoints([CGPoint(x: 0.85, y: 0.35)], onEdge: 1)
        let curve = try #require(CropMesh(validating: q))
        for (i, p) in points.enumerated() {
            let cell = curve.patches[i], hit = cell.source(u: cell.u1, v: 0)
            #expect(hypot(hit.x - Double(p.x), hit.y - Double(p.y)) < 1e-10)
        }
    }

    /// Synthetic double leaf, dark surroundings, white paper and coloured text
    /// baselines a quarter of the way across each leaf. The input is generated
    /// directly from edge equations, independently of our inverse transform.
    private func fixture(vertical: Bool, bend: Double, side: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let u = (Double(vertical ? x : y) + 0.5) / Double(side)
                let v = (Double(vertical ? y : x) + 0.5) / Double(side)
                let start = 0.1 + bend * max(0, 1 - abs(u - 0.5) / 0.4)
                let f = (v - start) / (1 - 2 * start)
                let i = (y * side + x) * 4
                if u < 0.1 || u > 0.9 || f < 0 || f > 1 {
                    pixels[i] = 0; pixels[i + 1] = 0; pixels[i + 2] = 0
                } else if abs(f - 0.25) < 0.012 {
                    pixels[i + 1] = 0; pixels[i + 2] = 0
                } else if abs(f - 0.75) < 0.012 {
                    pixels[i] = 0; pixels[i + 1] = 0
                }
            }
        }
        return pixels
    }

    @Test(arguments: [true, false], [0.13, -0.07])
    func rasterStraightensBothAxesAndBothBendDirections(vertical: Bool, bend: Double) throws {
        let q = spread(vertical: vertical, bend: bend)
        try verifyBands(q, vertical: vertical, bend: bend)
    }

    @Test func asymmetricEightPointMeshStraightensTheSameColourBands() throws {
        for vertical in [true, false] {
            var q = spread(vertical: vertical, bend: 0.13)
            // Subdivide only one side of the V to exercise the general mesh with
            // different knot sets on opposite boundaries.
            if vertical {
                q.setPoints([CGPoint(x: 0.3, y: 0.835), CGPoint(x: 0.5, y: 0.77),
                             CGPoint(x: 0.7, y: 0.835)], onEdge: 0)
            } else {
                q.setPoints([CGPoint(x: 0.835, y: 0.7), CGPoint(x: 0.77, y: 0.5),
                             CGPoint(x: 0.835, y: 0.3)], onEdge: 1)
            }
            #expect(q.outlinePoints.count == 8)
            try verifyBands(q, vertical: vertical, bend: 0.13)
        }
    }

    private func verifyBands(_ q: Quadrilateral, vertical: Bool, bend: Double) throws {
        let side = 321
        let mesh = try #require(CropMesh(validating: q))
        let input = fixture(vertical: vertical, bend: bend, side: side)
        let n = 233, stride = 4 * n + 12
        let raster = CropRaster(mesh: mesh, sourceWidth: side, sourceHeight: side, width: n, height: n)
        var out = [UInt8](repeating: 0, count: n * stride)
        try input.withUnsafeBytes { source in
            try out.withUnsafeMutableBytes { target in
                try raster.renderCPU(source: source, sourceStride: side * 4, output: target, outputStride: stride)
            }
        }
        func pixel(_ u: Int, _ v: Int) -> ArraySlice<UInt8> {
            let i = (vertical ? v : u) * stride + (vertical ? u : v) * 4
            return out[i..<(i + 4)]
        }
        var wrong = 0
        for u in 2..<(n - 2) {
            if !pixel(u, n / 4).elementsEqual([255, 0, 0, 255]) { wrong += 1 }
            if !pixel(u, 3 * n / 4).elementsEqual([0, 0, 255, 255]) { wrong += 1 }
            if !pixel(u, n / 2).elementsEqual([255, 255, 255, 255]) { wrong += 1 }
        }
        #expect(wrong == 0)
        #expect((0..<n).allSatisfy { out[$0 * stride + n * 4] == 0 })
        #expect((0..<n).allSatisfy { pixel(n / 2, $0).last == 255 })
    }

    @Test func cancelledRenderDoesNotWritePixels() async throws {
        let mesh = try #require(CropMesh(validating: spread(vertical: true, bend: 0.09)))
        let op = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let raster = CropRaster(mesh: mesh, sourceWidth: 1, sourceHeight: 1, width: 1, height: 1)
            var out = [UInt8](repeating: 0, count: 4)
            do {
                try [UInt8](repeating: 255, count: 4).withUnsafeBytes { source in
                    try out.withUnsafeMutableBytes { target in
                        try raster.renderCPU(source: source, sourceStride: 4, output: target, outputStride: 4)
                    }
                }
                return false
            } catch { return error is CancellationError && out == [0, 0, 0, 0] }
        }
        #expect(await op.value)
    }

    #if canImport(CoreImage)
    @Test func oddSizedSpreadKeepsOrientationAndOwnsItsFinalPixels() throws {
        let image = try autoreleasepool {
            let source = Synthetic.image(width: 727, height: 519, background: Synthetic.gray(1)) { ctx in
                ctx.setFillColor(Synthetic.red)
                ctx.fill(CGRect(x: 85, y: 285, width: 240, height: 160))
                ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 401, y: 64, width: 240, height: 170))
            }
            return try PerspectiveCorrector().correct(source, to: spread(vertical: true, bend: 0.06),
                                                      maxDimension: 479)
        }
        let copy = Bitmap(image)
        #expect(copy.width == 479)
        #expect(copy[copy.width / 4, copy.height / 4].isRed)
        let lower = copy[copy.width * 3 / 4, copy.height * 3 / 4]
        #expect(lower.b > 200 && lower.r < 30 && lower.a == 255)
        #expect(copy[copy.width / 2, copy.height / 2].luminance > 240)
    }

    @Test func correctedSpreadKeepsWhitePaperAndHonoursCap() throws {
        for vertical in [true, false] {
            let size = 720
            let q = spread(vertical: vertical, bend: 0.14)
            let source = Synthetic.image(width: size, height: size, background: Synthetic.gray(0)) { context in
                let outline = q.scaled(to: CGSize(width: size, height: size)).outlinePoints
                context.setFillColor(Synthetic.gray(1))
                context.move(to: outline[0])
                for p in outline.dropFirst() { context.addLine(to: p) }
                context.closePath()
                context.fillPath()
            }
            let image = try PerspectiveCorrector().correct(source, to: q, maxDimension: 460)
            #expect(max(image.width, image.height) == 460)
            let bmp = Bitmap(image)
            #expect(bmp.fraction { $0.luminance > 230 } > 0.98)
            #expect(throws: FlatlyCoreError.invalidQuadrilateral) {
                try PerspectiveCorrector().correct(source, to: spread(vertical: vertical, bend: 0.45))
            }
        }
    }
    #endif
}
