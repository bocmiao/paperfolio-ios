import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins

/// Applies a `ScanFilter` using Core Image and a text-scale monochrome pass.
///
/// The illumination estimate uses linear light. Fine strokes are resolved in display gray.
/// Outputs are 8-bit RGBA `CGImage`s with the same pixel size as the input.
public struct FilterEngine: Sendable {
    public init() {}

    // MARK: Tuning

    /// `.color`/`.grayscale`: after flattening, this luminance percentile is mapped to white.
    static let whitePercentile: Double = 0.97
    /// Upper bound for that white-point gain (the flattened paper is already ≈ 1).
    static let maximumWhiteGain: Double = 1.5
    /// `.color`/`.grayscale`: S-curve applied in sRGB-encoded space (x → y control points; with a
    /// shoulder at 0.975). Darkens ink a little and lifts near-white paper.
    static let toneCurve: [CGPoint] = [
        CGPoint(x: 0.25, y: 0.14),
        CGPoint(x: 0.5, y: 0.38),
        CGPoint(x: 0.78, y: 0.765),
    ]
    /// `.color`: mild saturation boost on top of the S-curve's own (≥ 1, never desaturate).
    static let colorSaturation: Float = 1.05
    /// `.blackAndWhite`: contrast boost of the shadow-free page before thresholding.
    static let blackAndWhiteContrast: Float = 1.3
    /// `.blackAndWhite`: CIColorThreshold level in the linear working space (≈ 0.73 in sRGB terms):
    /// pixels darker than half their local paper brightness become black. Tuned on TestFixtures.
    static let blackAndWhiteThreshold: Float = 0.5

    public func apply(_ filter: ScanFilter, to image: CGImage) throws -> CGImage {
        try PageRenderer().render(image, recipe: PageRenderRecipe(filter: filter))
    }

    // Internal paper-only treatment. PageRenderer owns the single decision
    // about which parts of the original can safely be normalized as paper.
    func applyToPaper(_ filter: ScanFilter, to image: CGImage) throws -> CGImage {
        switch filter {
        case .original:
            return image
        case .color:
            return try CIContextProvider.render(color(image), colorSpace: image.rgbOutputColorSpace)
        case .enhanceAndSharpen, .lightText:
            return try detail(image, pencil: filter == .lightText, additionalSharpness: .off)
        case .grayscale:
            return try CIContextProvider.render(grayscale(image))
        case .blackAndWhite:
            return try CIContextProvider.render(blackAndWhite(image))
        }
    }

    // MARK: - Pipelines

    /// Printed pages start from the same white point as smart colour. For pencil,
    /// sample the lighting-corrected signal *before* its white shoulder clips it.
    func detail(_ image: CGImage, pencil: Bool, additionalSharpness: AdjustmentStrength) throws -> CGImage {
        let normalised: CIImage
        if pencil {
            normalised = try clamped(flattened(CIImage(cgImage: image)))
        } else {
            normalised = try color(image)
        }
        return try rasterDetail(normalised, space: image.rgbOutputColorSpace, pencil: pencil,
                                extra: additionalSharpness.rawValue, tintedStock: false)
    }

    func rasterDetail(_ normalised: CIImage, space: CGColorSpace, pencil: Bool,
                      extra: Int, tintedStock: Bool) throws -> CGImage {
        let width = Int(normalised.extent.width), height = Int(normalised.extent.height), stride = width * 4
        var data = Data(count: stride * height)
        try data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            guard let start = bytes.baseAddress else { throw FlatlyCoreError.invalidImage }
            CIContextProvider.shared.render(normalised, toBitmap: start, rowBytes: stride,
                                            bounds: normalised.extent, format: .RGBA8, colorSpace: space)
            try DocumentDetailRaster.apply(bytes.bindMemory(to: UInt8.self), width: width, height: height,
                                           pencil: pencil, extra: extra, tintedStock: tintedStock)
        }
        let result = CIImage(bitmapData: data, bytesPerRow: stride, size: normalised.extent.size,
                             format: .RGBA8, colorSpace: space)
        return try CIContextProvider.render(result, colorSpace: space)
    }

    /// "Magic colour": illumination flattening (per channel, so colour casts go too), white point,
    /// gentle S-curve, mild saturation boost.
    func color(_ image: CGImage, saturation: Float = Self.colorSaturation) throws -> CIImage {
        let toned = try flattenedAndToned(CIImage(cgImage: image))
        guard saturation != 1 else { return toned }
        let controls = CIFilter.colorControls()
        controls.inputImage = toned
        controls.saturation = saturation
        controls.contrast = 1
        controls.brightness = 0
        return try clamped(output(of: controls, extent: toned.extent))
    }

    /// The `.color` pipeline (without the saturation boost), then luminance.
    func grayscale(_ image: CGImage) throws -> CIImage {
        let toned = try flattenedAndToned(CIImage(cgImage: image))
        let controls = CIFilter.colorControls()
        controls.inputImage = toned
        controls.saturation = 0
        controls.contrast = 1
        controls.brightness = 0
        return try output(of: controls, extent: toned.extent)
    }

    /// Keep solid ink and reverse print from the paper-relative threshold, then
    /// recover weak strokes from the original luminance before any clipping.
    func blackAndWhite(
        _ image: CGImage,
        contrast: Float = Self.blackAndWhiteContrast,
        threshold thresholdLevel: Float = Self.blackAndWhiteThreshold
    ) throws -> CIImage {
        let input = CIImage(cgImage: image)
        let extent = input.extent

        let toGray = CIFilter.colorControls()
        toGray.inputImage = input
        toGray.saturation = 0
        toGray.contrast = 1
        toGray.brightness = 0
        let gray = try output(of: toGray, extent: extent)

        let background = try PaperBackgroundEstimator().estimate(gray)

        // CIDivideBlendMode computes background / input, so the illumination goes in `inputImage`
        // and the page in `inputBackgroundImage` → page / illumination (paper ≈ 1).
        let divide = CIFilter.divideBlendMode()
        divide.inputImage = background
        divide.backgroundImage = gray
        let normalised = try output(of: divide, extent: extent)

        let boost = CIFilter.colorControls()
        boost.inputImage = normalised
        boost.saturation = 0
        boost.contrast = contrast
        boost.brightness = 0
        let boosted = try output(of: boost, extent: extent)

        let threshold = CIFilter.colorThreshold()
        threshold.inputImage = boosted
        threshold.threshold = thresholdLevel
        let coarse = try output(of: threshold, extent: extent)
        guard let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) else { return coarse }
        let width = image.width, height = image.height
        func plane(_ source: CIImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: width * height)
            bytes.withUnsafeMutableBytes { buffer in
                CIContextProvider.shared.render(source, toBitmap: buffer.baseAddress!, rowBytes: width,
                                                bounds: extent, format: .L8, colorSpace: space)
            }
            return bytes
        }
        var mask = plane(coarse)
        try StrokeBinarizer.apply(luma: plane(gray), mask: &mask, width: width, height: height)
        return CIImage(bitmapData: Data(mask), bytesPerRow: width, size: extent.size, format: .L8, colorSpace: space)
    }

    // MARK: - Helpers

    /// Strong manual shadow removal uses the same paper field without changing
    /// the user's contrast, saturation or sharpening controls.
    func removingCastShadows(_ image: CGImage) throws -> CGImage {
        let corrected = try flattened(CIImage(cgImage: image))
        return try CIContextProvider.render(clamped(corrected), colorSpace: image.rgbOutputColorSpace)
    }

    private func flattened(_ input: CIImage) throws -> CIImage {
        let background = try PaperBackgroundEstimator().estimate(input)

        // CIDivideBlendMode computes background / input → page / paper estimate.
        let divide = CIFilter.divideBlendMode()
        divide.inputImage = background
        divide.backgroundImage = input
        return try output(of: divide, extent: input.extent)
    }

    func flattenedAndToned(_ input: CIImage) throws -> CIImage {
        let extent = input.extent
        let flattened = try flattened(input)

        // White point: the `whitePercentile` luminance of the flattened page → 1.
        let level = try luminancePercentile(flattened, Self.whitePercentile)
        let gain = CGFloat(min(Self.maximumWhiteGain, max(1, 1 / max(level, 1e-3))))
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = flattened
        matrix.rVector = CIVector(x: gain, y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: gain, z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: 0, z: gain, w: 0)
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        matrix.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        let levelled = try clamped(output(of: matrix, extent: extent))

        // S-curve in sRGB-encoded space (perceptually even), then back to linear.
        let encode = CIFilter.linearToSRGBToneCurve()
        encode.inputImage = levelled
        // Sharpen only after illumination correction. A sub-stroke radius avoids
        // wide halos, and the soft white shoulder suppresses bright paper grain.
        let sharpen = CIFilter.unsharpMask()
        sharpen.inputImage = try output(of: encode, extent: extent).clampedToExtent()
        sharpen.radius = Float(min(1.65, max(0.65, max(extent.width, extent.height) / 1800)))
        sharpen.intensity = 0.34
        let curve = CIFilter.toneCurve()
        curve.inputImage = try clamped(output(of: sharpen, extent: extent))
        curve.point0 = .zero
        curve.point1 = Self.toneCurve[0]
        curve.point2 = Self.toneCurve[1]
        curve.point3 = Self.toneCurve[2]
        curve.point4 = CGPoint(x: 0.975, y: 1)
        let decode = CIFilter.sRGBToneCurveToLinear()
        decode.inputImage = try clamped(output(of: curve, extent: extent))
        return try output(of: decode, extent: extent)
    }

    /// Clamps every channel to [0, 1].
    private func clamped(_ image: CIImage) throws -> CIImage {
        let clamp = CIFilter.colorClamp()
        clamp.inputImage = image
        clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        return try output(of: clamp, extent: image.extent)
    }

    /// Luminance at percentile `p` (0…1) of a ≤ 256 px copy of `input`.
    private func luminancePercentile(_ input: CIImage, _ p: Double) throws -> Double {
        let extent = input.extent
        let scale = min(1, 256 / max(extent.width, extent.height))
        let small = input
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
        let w = max(1, Int(small.extent.width.rounded(.down)))
        let h = max(1, Int(small.extent.height.rounded(.down)))
        var pixels = [Float](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { buffer in
            CIContextProvider.shared.render(
                small, toBitmap: buffer.baseAddress!, rowBytes: w * 4 * MemoryLayout<Float>.size,
                bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: nil
            )
        }
        var luminance = [Double](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r: Float = pixels[i * 4]
            let g: Float = pixels[i * 4 + 1]
            let b: Float = pixels[i * 4 + 2]
            let y: Float = 0.2126 * r + 0.7152 * g + 0.0722 * b
            luminance[i] = Double(y)
        }
        luminance.sort()
        return luminance[min(luminance.count - 1, Int(Double(luminance.count) * p))]
    }

    private func output(of filter: CIFilter, extent: CGRect?) throws -> CIImage {
        guard let image = filter.outputImage else {
            throw FlatlyCoreError.processingFailed("\(filter.name) produced no output")
        }
        if let extent { return image.cropped(to: extent) }
        return image
    }
}
