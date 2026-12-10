import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// Evaluated after geometry, before any paper normalization. Detection is local,
/// needs no OCR and stores neither face rectangles nor image data on disk.
enum PhotographicTreatment {
    static func analyse(_ source: CGImage, rotation: Rotation) throws -> PhotoCoverage {
        guard min(source.width, source.height) >= 32 else { return .document }
        try Task.checkCancellation()
        let thumbnail = try ImageTransforms().resized(source, maxDimension: 192)
        let w = thumbnail.width, h = thumbnail.height
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CIContextProvider.sRGB,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pointer = context.data else { return .document }
        context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: w, height: h))
        context.flush()
        func read(_ boxes: [CGRect]) throws -> PhotoCoverage {
            try withExtendedLifetime(context) {
                try PhotoCoverage.analyse(UnsafeBufferPointer(start: pointer.assumingMemoryBound(to: UInt8.self),
                                                              count: context.bytesPerRow * h),
                                          width: w, height: h, rowBytes: context.bytesPerRow, faces: boxes)
            }
        }
        let content = try read([])
        guard content.kind != .photograph else { return content }
        try Task.checkCancellation()
        // Rotation in a regular page recipe is applied after filtering. Detect on
        // an upright copy and return the boxes to the original coordinate system.
        let small = try ImageTransforms().resized(source, maxDimension: 1024)
        let upright = try ImageTransforms().rotate(small, by: rotation)
        let faces = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: upright, options: [:])
        do {
            try handler.perform([faces])
        } catch {
            try Task.checkCancellation()
            return content
        }
        try Task.checkCancellation()
        let boxes = (faces.results ?? []).filter { $0.confidence >= 0.5 }.prefix(32).map {
            originalBox($0.boundingBox, rotation: rotation)
        }
        return boxes.isEmpty ? content : try read(boxes)
    }

    static func originalBox(_ vision: CGRect, rotation: Rotation) -> CGRect {
        let x = vision.minX, y = 1 - vision.maxY, width = vision.width, height = vision.height
        switch rotation {
        case .none: return CGRect(x: x, y: y, width: width, height: height)
        case .quarter: return CGRect(x: y, y: 1 - x - width, width: height, height: width)
        case .half: return CGRect(x: 1 - x - width, y: 1 - y - height, width: width, height: height)
        case .threeQuarters: return CGRect(x: 1 - y - height, y: x, width: height, height: width)
        }
    }

    static func render(source: CGImage, filter: ScanFilter, adjustments: PageAdjustments,
                       coverage: PhotoCoverage, paper: () throws -> CGImage) throws -> CGImage {
        guard coverage.kind != .document || coverage.tintedStock else { return try paper() }
        try Task.checkCancellation()
        let natural = try photo(source, filter: filter, adjustments: adjustments)
        let space = filter == .grayscale ? CIContextProvider.sRGB : source.rgbOutputColorSpace
        if coverage.kind == .photograph || (coverage.tintedStock && filter != .enhanceAndSharpen) {
            return try CIContextProvider.render(natural, colorSpace: space)
        }
        // Dividing a coloured form by estimated paper white erases pale ink,
        // and can blow out a low-contrast portrait missed by Vision. Start from
        // the bounded photographic curve and recover local print detail instead.
        let document: CGImage
        if coverage.tintedStock {
            document = try FilterEngine().rasterDetail(natural, space: space, pencil: false,
                                                        extra: adjustments.sharpness.rawValue, tintedStock: true)
            if coverage.kind == .document { return document }
        } else {
            document = try paper()
        }
        try Task.checkCancellation()
        guard let provider = CGDataProvider(data: Data(coverage.mask) as CFData),
              let bitmap = CGImage(width: coverage.width, height: coverage.height, bitsPerComponent: 8,
                                   bitsPerPixel: 8, bytesPerRow: coverage.width, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw FlatlyCoreError.invalidImage }
        let mask = CIImage(cgImage: bitmap, options: [.colorSpace: NSNull()])
        let scale = CGAffineTransform(scaleX: CGFloat(source.width) / CGFloat(coverage.width),
                                      y: CGFloat(source.height) / CGFloat(coverage.height))
        let blend = CIFilter.blendWithMask()
        blend.inputImage = natural
        blend.backgroundImage = CIImage(cgImage: document)
        blend.maskImage = mask.clampedToExtent().transformed(by: scale).cropped(to: natural.extent)
        guard let result = blend.outputImage else { throw FlatlyCoreError.invalidImage }
        return try CIContextProvider.render(result, from: natural.extent, colorSpace: space)
    }

    /// A bounded curve in display values. Black and white stay pinned. The
    /// manual lift fades at the highlights instead of multiplying by paper white.
    private static func photo(_ source: CGImage, filter: ScanFilter, adjustments: PageAdjustments) throws -> CIImage {
        var image = CIImage(cgImage: source)
        let extent = image.extent
        if filter == .grayscale {
            let gray = CIFilter.colorControls()
            gray.inputImage = image
            gray.saturation = 0
            guard let result = gray.outputImage else { throw FlatlyCoreError.invalidImage }
            image = result
        }
        let encode = CIFilter.linearToSRGBToneCurve()
        encode.inputImage = image
        guard let encoded = encode.outputImage else { throw FlatlyCoreError.invalidImage }
        let sharpness = [0.0, 0.09, 0.16, 0.24][adjustments.sharpness.rawValue]
            + (filter == .enhanceAndSharpen ? 0.22 : filter == .lightText ? 0.09 : 0.0)
        var input = encoded
        if sharpness > 0 {
            let detail = CIFilter.unsharpMask()
            detail.inputImage = encoded.clampedToExtent()
            detail.radius = Float(min(1.5, max(0.7, max(extent.width, extent.height) / 1900)))
            detail.intensity = Float(sharpness)
            guard let result = detail.outputImage else { throw FlatlyCoreError.invalidImage }
            input = result.cropped(to: extent)
        }
        let lift = [0.0, 0.10, 0.19, 0.29][adjustments.brightness.rawValue]
        let shadow = [0.0, 0.10, 0.19, 0.29][adjustments.shadows.rawValue]
        let contrast = [0.0, 0.07, 0.14, 0.21][adjustments.contrast.rawValue]
            + (filter == .original ? 0.0 : 0.07)
        // x + lift*x*(1-x) + shadow*x*(1-x)^2 + contrast*x*(1-x)*(2*x-1)
        // is monotone for every supported combination. In particular the strong
        // shadow slider contributes almost nothing to a bright forehead.
        let linear = 1.0 + lift + shadow - contrast
        let quadratic = -lift - 2.0 * shadow + 3.0 * contrast
        let cubic = shadow - 2.0 * contrast
        let coefficients = CIVector(x: 0, y: CGFloat(linear), z: CGFloat(quadratic), w: CGFloat(cubic))
        let curve = CIFilter.colorPolynomial()
        let clamp = CIFilter.colorClamp()
        clamp.inputImage = input
        clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        curve.inputImage = clamp.outputImage
        curve.redCoefficients = coefficients
        curve.greenCoefficients = coefficients
        curve.blueCoefficients = coefficients
        curve.alphaCoefficients = CIVector(x: 0, y: 1, z: 0, w: 0)
        let decode = CIFilter.sRGBToneCurveToLinear()
        decode.inputImage = curve.outputImage
        guard let output = decode.outputImage else { throw FlatlyCoreError.invalidImage }
        return output.cropped(to: extent)
    }
}
