import Foundation
#if canImport(CoreImage)
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
#endif

/// Warps the region inside a `Quadrilateral` into a flat, axis-aligned rectangle (CIPerspectiveCorrection).
public struct PerspectiveCorrector: Sendable {
    public init() {}

    #if canImport(CoreImage)
    /// - Parameters:
    ///   - quad: normalised corners, bottom-left origin.
    ///   - focalLength35mm: the 35 mm-equivalent focal length of the uncropped camera frame `image`
    ///     is, when known (EXIF `FocalLenIn35mmFilm`). With it the page's aspect ratio follows the
    ///     real sheet (Zhang–He rectangle recovery, principal point at the image centre), so a page
    ///     shot at an angle isn't squashed; implausible results fall back to the average edges.
    /// - Returns: the corrected image. Without a focal length its size follows the quad's average
    ///   edge lengths in pixels; with one, the longer of those is kept and the other side follows
    ///   the recovered aspect ratio (no side is smaller than without it).
    public func correct(_ image: CGImage, to quad: Quadrilateral, focalLength35mm: Double? = nil,
                        maxDimension: Int? = nil) throws -> CGImage {
        if quad.hasExtraPoints {
            try Task.checkCancellation()
            let layout = try Self.multiPointLayout(for: quad, imageSize: CGSize(width: image.width, height: image.height),
                                                   focalLength35mm: focalLength35mm, maxDimension: maxDimension)
            return try layout.render(image)
        }
        guard quad.isConvex, quad.area > 0 else { throw FlatlyCoreError.invalidQuadrilateral }
        if let maxDimension, maxDimension <= 0 { throw FlatlyCoreError.invalidImage }
        let size = CGSize(width: image.width, height: image.height)
        // Normalised bottom-left origin × pixel size = CIImage pixel space (also bottom-left).
        let px = quad.scaled(to: size)

        let input = CIImage(cgImage: image)
        let filter = CIFilter.perspectiveCorrection()
        // Clamp so corners lying on (or slightly beyond) the image border sample edge pixels
        // instead of transparent black.
        filter.inputImage = input.clampedToExtent()
        filter.topLeft = px.topLeft
        filter.topRight = px.topRight
        filter.bottomRight = px.bottomRight
        filter.bottomLeft = px.bottomLeft
        filter.crop = true
        guard var output = filter.outputImage else {
            throw FlatlyCoreError.processingFailed("CIPerspectiveCorrection produced no output")
        }

        // Scale to the size of the flattened sheet.
        let target = Self.targetSize(for: px, imageSize: size, focalLength35mm: focalLength35mm)
        guard target.width >= 1, target.height >= 1 else { throw FlatlyCoreError.invalidQuadrilateral }
        // Apply the final scan size before materializing the CI image. Rendering at the full
        // source width only to allocate a second, smaller bitmap wastes memory on large photos.
        let longEdge = max(target.width, target.height)
        let scale = maxDimension.map { min(1, CGFloat($0) / longEdge) } ?? 1
        let targetWidth = max(1, (target.width * scale).rounded())
        let targetHeight = max(1, (target.height * scale).rounded())

        var extent = output.extent
        guard !extent.isInfinite, !extent.isEmpty else {
            throw FlatlyCoreError.processingFailed("CIPerspectiveCorrection produced an unbounded image")
        }
        output = output.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let sx = targetWidth / extent.width, sy = targetHeight / extent.height
        let tolerance: CGFloat = maxDimension == nil ? 0.01 : 0
        if abs(sx - 1) > tolerance || abs(sy - 1) > tolerance {
            output = output.clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: sx, y: sy), highQualityDownsample: true)
        }
        extent = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
        return try CIContextProvider.render(output, from: extent, colorSpace: image.rgbOutputColorSpace)
    }
    #endif

    struct MultiPointLayout: Sendable {
        let mesh: CropMesh
        let width, height: Int
        let scale: Double
    }

    /// Use each panel's own perspective and aspect estimate. A common height
    /// (or width) preserves the larger panel's detail without stretching the seam.
    static func multiPointLayout(for quad: Quadrilateral, imageSize size: CGSize,
                                 focalLength35mm: Double?, maxDimension: Int?) throws -> MultiPointLayout {
        guard var mesh = CropMesh(validating: quad) else { throw FlatlyCoreError.invalidQuadrilateral }
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              maxDimension.map({ $0 > 0 }) ?? true else { throw FlatlyCoreError.invalidImage }
        func target(_ q: Quadrilateral) -> CGSize {
            targetSize(for: q.scaled(to: size), imageSize: size, focalLength35mm: focalLength35mm)
        }
        var w: Double, h: Double
        if let fold = mesh.fold {
            let a = target(mesh.panels[0]), b = target(mesh.panels[1])
            guard min(a.width, a.height, b.width, b.height) >= 1 else { throw FlatlyCoreError.invalidQuadrilateral }
            if fold == .vertical {
                w = Double(a.width + b.width)
                h = Double(max(a.height, b.height))
                mesh.positionFold(at: Double(a.width) / w)
            } else {
                w = Double(max(a.width, b.width))
                h = Double(a.height + b.height)
                mesh.positionFold(at: Double(a.height) / h)
            }
        } else {
            let px = quad.scaled(to: size), base = target(quad)
            func length(_ i: Int) -> Double {
                let line = [px.corners[i]] + px.points(onEdge: i) + [px.corners[(i + 1) % 4]]
                return zip(line, line.dropFirst()).reduce(0.0) { sum, pair in
                    sum + Double(hypot(pair.0.x - pair.1.x, pair.0.y - pair.1.y))
                }
            }
            w = max(Double(base.width), (length(0) + length(2)) / 2)
            h = max(Double(base.height), (length(1) + length(3)) / 2)
        }
        guard w.isFinite, h.isFinite, w >= 1, h >= 1 else { throw FlatlyCoreError.invalidQuadrilateral }
        let limit = Double(min(8192, maxDimension ?? 8192))
        let scale = min(1, limit / max(w, h), sqrt(24_000_000 / (w * h)))
        guard scale.isFinite, scale > 0 else { throw FlatlyCoreError.invalidImage }
        return MultiPointLayout(mesh: mesh, width: max(1, Int((w * scale).rounded())),
                                height: max(1, Int((h * scale).rounded())), scale: scale)
    }

    /// Largest accepted change of the aspect ratio by the focal-length correction. A genuine
    /// correction is about 20 % at a 40° tilt; anything larger means the focal length does not
    /// describe this frame (e.g. a cropped photo), so the average edges are used instead.
    static let maximumAspectCorrection: Double = 1.25

    /// Pixel size of the flattened sheet for the pixel-space quad `px` (bottom-left origin) in an
    /// image of `imageSize`.
    ///
    /// Without a usable focal length (nil, not finite or outside 8…400 mm) the size is the quad's
    /// average edge lengths, which squashes sheets shot at an angle (the far edge is foreshortened).
    /// With the 35 mm-equivalent focal length of the uncropped frame, the aspect ratio comes from
    /// Zhang & He's rectangle recovery ("Whiteboard scanning and image enhancement", 2007) with the
    /// principal point at the image centre; parallel-edged quads give exactly their edge ratio.
    static func targetSize(for px: Quadrilateral, imageSize: CGSize, focalLength35mm: Double?) -> CGSize {
        func dist(_ a: CGPoint, _ b: CGPoint) -> Double { Double(hypot(a.x - b.x, a.y - b.y)) }
        let avgW = (dist(px.topLeft, px.topRight) + dist(px.bottomLeft, px.bottomRight)) / 2
        let avgH = (dist(px.topLeft, px.bottomLeft) + dist(px.topRight, px.bottomRight)) / 2
        let fallback = CGSize(width: avgW.rounded(), height: avgH.rounded())
        guard let f35 = focalLength35mm, f35.isFinite, (8...400).contains(f35), avgW > 0, avgH > 0 else { return fallback }

        // Focal length in pixels: 43.27 mm is the diagonal of the 35 mm full frame.
        let fPx = f35 * Double(hypot(imageSize.width, imageSize.height)) / 43.27
        let cx = Double(imageSize.width) / 2, cy = Double(imageSize.height) / 2
        typealias Vec = (x: Double, y: Double, z: Double)
        func vec(_ p: CGPoint) -> Vec { (Double(p.x) - cx, Double(p.y) - cy, 1) }
        func cross(_ a: Vec, _ b: Vec) -> Vec { (a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
        func dot(_ a: Vec, _ b: Vec) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
        func minus(_ a: Vec, _ b: Vec) -> Vec { (a.x - b.x, a.y - b.y, a.z - b.z) }
        func scaled(_ a: Vec, _ k: Double) -> Vec { (a.x * k, a.y * k, a.z * k) }
        // Squared length of the sheet edge direction in camera space (A⁻¹ n), up to a common factor.
        func norm(_ n: Vec) -> Double { (n.x * n.x + n.y * n.y) / (fPx * fPx) + n.z * n.z }

        let m1 = vec(px.topLeft), m2 = vec(px.topRight), m3 = vec(px.bottomLeft), m4 = vec(px.bottomRight)
        let k2 = dot(cross(m1, m4), m3) / dot(cross(m2, m4), m3)
        let k3 = dot(cross(m1, m4), m2) / dot(cross(m3, m4), m2)
        let n2 = minus(scaled(m2, k2), m1)   // along the width (top-left → top-right)
        let n3 = minus(scaled(m3, k3), m1)   // along the height (top-left → bottom-left)
        let aspect = (norm(n3) / norm(n2)).squareRoot()   // height / width of the real sheet
        let avgAspect = avgH / avgW
        guard aspect.isFinite, aspect > 0,
              (1 / Self.maximumAspectCorrection...Self.maximumAspectCorrection).contains(aspect / avgAspect) else { return fallback }
        // Keep the longer measured side and stretch the other, so no side loses resolution.
        if aspect >= avgAspect {
            return CGSize(width: avgW.rounded(), height: (avgW * aspect).rounded())
        } else {
            return CGSize(width: (avgH / aspect).rounded(), height: avgH.rounded())
        }
    }
}
