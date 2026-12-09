import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins

/// Estimates, for every point of a page photo, the linear RGB colour the *paper* has there
/// (illumination × paper tint). Dividing the page by this estimate flattens uneven lighting and
/// removes colour casts while leaving ink, stamps and pictures alone.
///
/// Pipeline:
/// 1. Downsample to `workingSide` and erase thin dark strokes (text, table lines) with a small
///    `CIMorphologyMaximum` (Core Image).
/// 2. Restore shadow boundaries with a slightly smaller erosion, then average onto a grid.
/// 3. On the CPU, weight every grid cell by how paper-like it is: bright relative to its
///    neighbourhood's upper envelope, not near-black relative to the page's paper white, and
///    neutral relative to the paper's tint. Large dark regions (photos, floor plans, black boxes)
///    and saturated regions (stamps, logos) get weight ≈ 0, so they never darken or tint the
///    estimate — that is what prevents halos and keeps colours.
/// 4. Normalised convolution (box-blur³ ≈ Gaussian) of the weighted grid at a near and a far
///    scale; the far scale and finally the global paper white fill holes with no paper nearby.
/// 5. Refine steep lighting changes using nearby paper, then upscale the grid to the input extent.
///
/// Only built-in Core Image filters plus plain Swift on a ~224 px grid; no kernels.
struct PaperBackgroundEstimator: Sendable {
    /// Longest side of the copy the max filter runs on.
    var workingSide: CGFloat = 600
    /// `CIMorphologyMaximum` radius at `workingSide` (≈ 15 px at full size for a 2500 px page).
    /// Kept small: it only needs to erase strokes; large dark areas are handled by the weights.
    var maxFilterRadius: Float = 3.5
    /// Longest side of the grid the weighting and smoothing run on.
    var gridSide: Int = 224
    /// Radius of the local upper envelope (fraction of the grid's longest side).
    var envelopeRadiusFraction: Double = 1.0 / 8.0
    /// A cell darker than this fraction of its local envelope is not paper (soft ramp ±0.1).
    var envelopeRatio: Double = 0.6
    /// A cell darker than this fraction of the global paper white is not paper (soft ramp ±0.03).
    var absoluteRatio: Double = 0.09
    /// Chroma (relative to the paper tint) above which a cell is not paper (soft ramp ±0.08).
    var maximumChroma: Double = 0.25
    /// Smoothing scales (Gaussian sigma as a fraction of the grid's longest side).
    var nearSigmaFraction: Double = 1.0 / 32.0
    var farSigmaFraction: Double = 1.0 / 5.0
    /// The estimate never drops below paper white / `maximumGain` (bounds the brightening).
    var maximumGain: Double = 56

    /// Returns the paper estimate with `image`'s extent (linear working-space RGB, alpha 1).
    func estimate(_ image: CIImage) throws -> CIImage {
        let extent = image.extent
        let longest = max(extent.width, extent.height)
        guard longest >= 1 else { throw FlatlyCoreError.processingFailed("Empty image") }
        let origin = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))

        // 1. Working copy with dark strokes erased.
        var small = origin
        let scale = min(1, workingSide / longest)
        if scale < 1 {
            let lanczos = CIFilter.lanczosScaleTransform()
            lanczos.inputImage = origin
            lanczos.scale = Float(scale)
            lanczos.aspectRatio = 1
            guard let out = lanczos.outputImage else { throw FlatlyCoreError.processingFailed("CILanczosScaleTransform failed") }
            small = out
        }
        let smallExtent = small.extent
        let maxFilter = CIFilter.morphologyMaximum()
        maxFilter.inputImage = small.clampedToExtent()
        maxFilter.radius = maxFilterRadius
        guard let dilated = maxFilter.outputImage?.cropped(to: smallExtent) else {
            throw FlatlyCoreError.processingFailed("CIMorphologyMaximum failed")
        }

        // Dilation alone spreads the bright side of a cast shadow over the dark side.
        // Close the gaps left by strokes without moving the light boundary as far.
        let minFilter = CIFilter.morphologyMinimum()
        minFilter.inputImage = dilated.clampedToExtent()
        minFilter.radius = max(0, maxFilterRadius - 0.5)
        guard let closed = minFilter.outputImage?.cropped(to: smallExtent) else {
            throw FlatlyCoreError.processingFailed("CIMorphologyMinimum failed")
        }

        // 2. Coarse grid, exactly covering the page.
        let gw = max(1, Int((extent.width / longest * CGFloat(gridSide)).rounded()))
        let gh = max(1, Int((extent.height / longest * CGFloat(gridSide)).rounded()))
        let gridImage = closed
            .transformed(by: CGAffineTransform(translationX: -smallExtent.minX, y: -smallExtent.minY))
            .transformed(
                by: CGAffineTransform(scaleX: CGFloat(gw) / smallExtent.width, y: CGFloat(gh) / smallExtent.height),
                highQualityDownsample: true
            )
        var rgba = [Float](repeating: 0, count: gw * gh * 4)
        rgba.withUnsafeMutableBytes { buffer in
            CIContextProvider.shared.render(
                gridImage, toBitmap: buffer.baseAddress!, rowBytes: gw * 4 * MemoryLayout<Float>.size,
                bounds: CGRect(x: 0, y: 0, width: gw, height: gh), format: .RGBAf, colorSpace: nil
            )
        }

        // 3–4. Weighted smoothing on the CPU.
        let background = estimateGrid(rgba, width: gw, height: gh)

        // 5. Back to a CIImage at full size.
        let data = background.withUnsafeBufferPointer { Data(buffer: $0) }
        let grid = CIImage(
            bitmapData: data, bytesPerRow: gw * 4 * MemoryLayout<Float>.size,
            size: CGSize(width: gw, height: gh), format: .RGBAf, colorSpace: nil
        )
        let coarse = grid.samplingLinear().clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: extent.width / CGFloat(gw), y: extent.height / CGFloat(gh)))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
        guard min(extent.width, extent.height) >= 160, longest >= 400 else { return coarse }
        return try refineLightField(image, coarse: coarse)
    }

    /// The coarse estimate is reliable for paper colour and large regions of ink,
    /// but each cell can span several strokes. Resolve penumbras and fold valleys
    /// on a second grid before dividing. Never sample the foreground as a gain map.
    private func refineLightField(_ image: CIImage, coarse: CIImage) throws -> CIImage {
        let extent = image.extent
        let scale = min(1, 1000 / max(extent.width, extent.height))
        let w = max(1, Int((extent.width * scale).rounded()))
        let h = max(1, Int((extent.height * scale).rounded()))
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        func sample(_ input: CIImage) -> CIImage {
            input.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                .transformed(by: CGAffineTransform(scaleX: CGFloat(w) / extent.width, y: CGFloat(h) / extent.height),
                             highQualityDownsample: true)
                .cropped(to: rect)
        }
        func buffer(_ field: CIImage) -> [Float] {
            var result = [Float](repeating: 0, count: w * h * 4)
            result.withUnsafeMutableBytes { bytes in
                CIContextProvider.shared.render(field, toBitmap: bytes.baseAddress!,
                    rowBytes: w * 4 * MemoryLayout<Float>.size, bounds: rect, format: .RGBAf, colorSpace: nil)
            }
            return result
        }
        let radius = max(Float(2), Float(max(w, h)) * 0.0036)
        let expansion = CIFilter.morphologyMaximum()
        expansion.inputImage = sample(image).clampedToExtent()
        expansion.radius = radius
        guard let expanded = expansion.outputImage else { return coarse }
        let erosion = CIFilter.morphologyMinimum()
        erosion.inputImage = expanded.cropped(to: rect).clampedToExtent()
        erosion.radius = radius
        guard let detail = erosion.outputImage else { return coarse }
        var base = buffer(sample(coarse))
        try PaperLightField.refine(&base, detail: buffer(detail.cropped(to: rect)), width: w, height: h)
        let raw = base.withUnsafeBufferPointer { Data(buffer: $0) }
        let refined = CIImage(bitmapData: raw, bytesPerRow: w * 4 * MemoryLayout<Float>.size,
                              size: rect.size, format: .RGBAf, colorSpace: nil)
        return refined.samplingLinear().clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: extent.width / CGFloat(w), y: extent.height / CGFloat(h)))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
    }

    // MARK: - Grid maths

    /// `rgba`: linear RGBA floats, row-major. Returns the RGBA background grid (alpha 1).
    func estimateGrid(_ rgba: [Float], width: Int, height: Int) -> [Float] {
        let n = width * height
        var r = [Double](repeating: 0, count: n), g = r, b = r, lum = r
        for i in 0..<n {
            r[i] = Double(max(0, rgba[i * 4]))
            g[i] = Double(max(0, rgba[i * 4 + 1]))
            b[i] = Double(max(0, rgba[i * 4 + 2]))
            lum[i] = 0.2126 * r[i] + 0.7152 * g[i] + 0.0722 * b[i]
        }

        // Global paper white: mean colour of the brightest 10 % of cells.
        let sorted = lum.indices.sorted { lum[$0] > lum[$1] }
        let top = sorted.prefix(max(1, n / 10))
        var white = (r: 0.0, g: 0.0, b: 0.0)
        for i in top { white.r += r[i]; white.g += g[i]; white.b += b[i] }
        let count = Double(top.count)
        white = (max(white.r / count, 1e-3), max(white.g / count, 1e-3), max(white.b / count, 1e-3))
        let whiteLum = max(1e-3, 0.2126 * white.r + 0.7152 * white.g + 0.0722 * white.b)

        // Daylight shadows may be much bluer than indoor paper. Accept this
        // second illuminant only over a large area at several light levels,
        // not from a single cyan header, coloured stamp or marginal note.
        var cool = [Double](repeating: 0, count: n)
        var dim = 0, midtone = 0, total = 0
        for i in 0..<n {
            let rr = r[i] / white.r, gg = g[i] / white.g, bb = b[i] / white.b
            let relative = lum[i] / whiteLum
            guard relative > 0.045, relative < 0.98, bb > gg, gg > rr, bb > 0.01 else { continue }
            let balance = (gg - rr) / max(0.001, bb - rr)
            guard balance > 0.16, balance < 0.84 else { continue }
            let ratio = rr / bb
            cool[i] = Self.ramp(ratio, from: 0.085, to: 0.16) * (1 - Self.ramp(ratio, from: 0.64, to: 0.77))
            if cool[i] > 0.75 {
                total += 1
                if relative < 0.29 { dim += 1 }
                if relative > 0.34 { midtone += 1 }
            }
        }
        let broadCast = total > n / 12 && dim > n / 80 && midtone > n / 80
        if broadCast {
            let coherence = Self.coverage(cool, width: width, height: height, sigma: 2.4)
            for i in 0..<n { cool[i] *= Self.ramp(coherence[i], from: 0.18, to: 0.50) }
        }

        // A shaded half sheet has bright paper on one side. A dark table heading or
        // reverse-print total has paper on opposite sides. Fill only the latter in
        // the illumination model so the actual foreground is never divided by itself.
        let longest = max(width, height)
        let anchors = Self.enclosingPaper(lum, width: width, height: height)
        for (index, anchor) in anchors.enumerated() where anchor != index {
            if broadCast && cool[index] >= 0.68 { continue }
            r[index] = Double(rgba[anchor * 4])
            g[index] = Double(rgba[anchor * 4 + 1])
            b[index] = Double(rgba[anchor * 4 + 2])
            lum[index] = 0.2126 * r[index] + 0.7152 * g[index] + 0.0722 * b[index]
        }

        // Local upper envelope of luminance.
        let envelopeRadius = max(1, Int((Double(longest) * envelopeRadiusFraction).rounded()))
        let envelope = Self.maxFilter(lum, width: width, height: height, radius: envelopeRadius)

        // Paper-likeness weights.
        var weight = [Double](repeating: 0, count: n)
        var localPaper = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let relative = lum[i] / max(envelope[i], 1e-6)
            let wEnvelope = Self.ramp(relative, from: envelopeRatio - 0.1, to: envelopeRatio + 0.1)
            let wAbsolute = Self.ramp(lum[i] / whiteLum, from: absoluteRatio - 0.03, to: absoluteRatio + 0.03)
            let nr = r[i] / white.r, ng = g[i] / white.g, nb = b[i] / white.b
            let hi = max(nr, ng, nb), lo = min(nr, ng, nb)
            let chroma = hi > 1e-6 ? (hi - lo) / hi : 0
            let wChroma = 1 - Self.ramp(chroma, from: maximumChroma - 0.08, to: maximumChroma + 0.08)
            weight[i] = wEnvelope * wAbsolute * wChroma
            // A phone shadow can be much dimmer and bluer than the rest of the paper.
            // Its interior remains consistent over neighbouring cells. Exclude solid black
            // and coloured areas before letting them influence the local white point.
            let neutral = 1 - Self.ramp(chroma, from: 0.49, to: 0.68)
            let paperConfidence = broadCast ? max(neutral, cool[i]) : neutral
            localPaper[i] = paperConfidence * Self.ramp(lum[i] / whiteLum, from: 0.010, to: 0.021)
        }

        // Normalised convolution at two scales.
        func smoothed(_ sigmaFraction: Double) -> (r: [Double], g: [Double], b: [Double], w: [Double]) {
            let sigma = max(0.5, Double(longest) * sigmaFraction)
            func blur(_ v: [Double]) -> [Double] { Self.gaussianApprox(v, width: width, height: height, sigma: sigma) }
            var wr = r, wg = g, wb = b
            for i in 0..<n { wr[i] *= weight[i]; wg[i] *= weight[i]; wb[i] *= weight[i] }
            return (blur(wr), blur(wg), blur(wb), blur(weight))
        }
        let near = smoothed(nearSigmaFraction)
        let far = smoothed(farSigmaFraction)
        let farWeight = 0.02, globalWeight = 1e-4

        // Recover the sharp illumination transition that a broad blur cannot represent.
        // Use relative luminance so the same threshold works in both dim and bright regions.
        let local = Self.coverage(localPaper, width: width, height: height, sigma: 1.4)

        var out = [Float](repeating: 1, count: n * 4)
        for i in 0..<n {
            let den = near.w[i] + farWeight * far.w[i] + globalWeight
            let nearLum = 0.2126 * near.r[i] + 0.7152 * near.g[i] + 0.0722 * near.b[i]
            let farLum = 0.2126 * far.r[i] + 0.7152 * far.g[i] + 0.0722 * far.b[i]
            let smoothLum = (nearLum + farWeight * farLum + globalWeight * whiteLum) / den
            let change = abs(lum[i] - smoothLum) / max(lum[i], smoothLum, 1e-6)
            let support = localPaper[i] * Self.ramp(local[i], from: 0.35, to: 0.8)
            let correction = support * Self.ramp(change, from: 0.04, to: 0.18)
            func channel(_ nearValue: Double, _ farValue: Double, _ globalValue: Double, _ detail: Double) -> Float {
                let v = (nearValue + farWeight * farValue + globalWeight * globalValue) / den
                return Float(max(v + correction * (detail - v), globalValue / maximumGain, 1e-3))
            }
            out[i * 4] = channel(near.r[i], far.r[i], white.r, r[i])
            out[i * 4 + 1] = channel(near.g[i], far.g[i], white.g, g[i])
            out[i * 4 + 2] = channel(near.b[i], far.b[i], white.b, b[i])
            out[i * 4 + 3] = 1
        }
        return out
    }

    /// Look for narrow printed bands along both axes. Sample multiple widths because a
    /// dark panel can contain bright digits, and its borders need not be perfectly level.
    private static func enclosingPaper(_ values: [Double], width: Int, height: Int) -> [Int] {
        var anchors = Array(values.indices)
        let radius = max(2, max(width, height) / 16)
        for i in values.indices {
            let x = i % width, y = i / width
            var brightest = values[i] * 1.6
            for distance in stride(from: 2, through: radius, by: 2) {
                func inspect(_ offset: Int) {
                    let left = i - offset, right = i + offset
                    let darker = values[left] < values[right] ? left : right
                    if values[darker] > brightest {
                        brightest = values[darker]
                        anchors[i] = darker
                    }
                }
                if x >= distance && x + distance < width { inspect(distance) }
                if y >= distance && y + distance < height { inspect(distance * width) }
            }
        }
        return anchors
    }

    /// 0 below `a`, 1 above `b`, linear in between.
    static func ramp(_ x: Double, from a: Double, to b: Double) -> Double {
        min(1, max(0, (x - a) / (b - a)))
    }

    /// A corner has fewer neighbours, not less paper. Divide out the zero
    /// padding of the blur so an open shadow can be removed all the way to
    /// the edge of the scan instead of leaving a narrow coloured frame.
    static func coverage(_ v: [Double], width: Int, height: Int, sigma: Double) -> [Double] {
        var result = gaussianApprox(v, width: width, height: height, sigma: sigma)
        let mask = gaussianApprox([Double](repeating: 1, count: v.count), width: width, height: height, sigma: sigma)
        for i in result.indices { result[i] /= max(1e-8, mask[i]) }
        return result
    }

    /// Separable square max filter (window clipped at the borders).
    static func maxFilter(_ v: [Double], width: Int, height: Int, radius: Int) -> [Double] {
        var tmp = v
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                var m = -Double.infinity
                for k in max(0, x - radius)...min(width - 1, x + radius) { m = max(m, v[row + k]) }
                tmp[row + x] = m
            }
        }
        var out = tmp
        for x in 0..<width {
            for y in 0..<height {
                var m = -Double.infinity
                for k in max(0, y - radius)...min(height - 1, y + radius) { m = max(m, tmp[k * width + x]) }
                out[y * width + x] = m
            }
        }
        return out
    }

    /// Three box-blur passes per axis (≈ Gaussian of `sigma`), zero padding outside the grid —
    /// correct for normalised convolution, where values and weights are blurred alike.
    static func gaussianApprox(_ v: [Double], width: Int, height: Int, sigma: Double) -> [Double] {
        // Box radius r such that three passes have variance ≈ sigma²: 3·((2r+1)² − 1)/12 = sigma².
        let radius = max(1, Int(((sqrt(4 * sigma * sigma + 1) - 1) / 2).rounded()))
        var data = v
        for _ in 0..<3 {
            data = boxBlur(data, count: width, lines: height, stride: 1, lineStride: width, radius: radius)
            data = boxBlur(data, count: height, lines: width, stride: width, lineStride: 1, radius: radius)
        }
        return data
    }

    /// 1-D box blur (sum / (2r+1), zero padding) along `lines` lines of `count` samples.
    private static func boxBlur(_ v: [Double], count: Int, lines: Int, stride: Int, lineStride: Int, radius: Int) -> [Double] {
        var out = v
        let norm = 1 / Double(2 * radius + 1)
        var prefix = [Double](repeating: 0, count: count + 1)
        for line in 0..<lines {
            let base = line * lineStride
            for i in 0..<count { prefix[i + 1] = prefix[i] + v[base + i * stride] }
            for i in 0..<count {
                let lo = max(0, i - radius), hi = min(count, i + radius + 1)
                out[base + i * stride] = (prefix[hi] - prefix[lo]) * norm
            }
        }
        return out
    }
}
