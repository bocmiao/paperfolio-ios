#if canImport(CoreGraphics) && canImport(CoreImage)
import Foundation
import CoreGraphics

extension PerspectiveCorrector.MultiPointLayout {
    func render(_ image: CGImage) throws -> CGImage {
        try Task.checkCancellation()
        // Downsample once when the selected output is small. Keep a little
        // oversampling for perspective variation across the two panels.
        let reduction = min(1.0, scale * 1.16, sqrt(32_000_000 / (Double(image.width) * Double(image.height))))
        let w = max(1, Int((Double(image.width) * reduction).rounded()))
        let h = max(1, Int((Double(image.height) * reduction).rounded()))
        let raster = CropRaster(mesh: mesh, sourceWidth: w, sourceHeight: h, width: width, height: height)
        let colorSpace = image.rgbOutputColorSpace
        // Core Graphics owns both allocations, including their row alignment. Keep
        // one deterministic sampler on devices, simulator and macOS. Do not wrap
        // these allocations in a no-copy Metal buffer or transfer their ownership.
        func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw FlatlyCoreError.processingFailed("无法创建多点裁边画布。")
            }
            return context
        }
        let input = try bitmap(w, h)
        input.setBlendMode(.copy)
        input.interpolationQuality = .high
        input.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        input.flush()
        try Task.checkCancellation()
        let output = try bitmap(width, height)
        guard let inputBytes = input.data, let outputBytes = output.data else { throw FlatlyCoreError.invalidImage }
        try withExtendedLifetime((input, output)) {
            try raster.renderCPU(source: UnsafeRawBufferPointer(start: inputBytes, count: input.bytesPerRow * h),
                                 sourceStride: input.bytesPerRow,
                                 output: UnsafeMutableRawBufferPointer(start: outputBytes, count: output.bytesPerRow * height),
                                 outputStride: output.bytesPerRow)
        }
        try Task.checkCancellation()
        guard let image = output.makeImage() else { throw FlatlyCoreError.invalidImage }
        return image
    }
}
#endif
