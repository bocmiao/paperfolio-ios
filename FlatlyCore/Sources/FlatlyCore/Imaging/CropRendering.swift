#if canImport(CoreGraphics) && canImport(CoreImage)
import Foundation
import CoreGraphics
import Darwin
#if canImport(Metal)
import Metal
#endif

extension PerspectiveCorrector.MultiPointLayout {
    func render(_ image: CGImage) throws -> CGImage {
        try Task.checkCancellation()
        // Downsample once with a proper reconstruction filter when the selected
        // output is small. Keep a little oversampling for perspective variation.
        let reduction = min(1.0, scale * 1.16, sqrt(32_000_000 / (Double(image.width) * Double(image.height))))
        let w = max(1, Int((Double(image.width) * reduction).rounded()))
        let h = max(1, Int((Double(image.height) * reduction).rounded()))
        let raster = CropRaster(mesh: mesh, sourceWidth: w, sourceHeight: h, width: width, height: height)
        let input = try CropBuffer(count: w * h * 4)
        let output = try CropBuffer(count: width * height * 4)
        let colorSpace = image.rgbOutputColorSpace
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: input.address, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: colorSpace, bitmapInfo: info) else {
            throw FlatlyCoreError.processingFailed("无法创建多点裁边画布。")
        }
        context.setBlendMode(.copy)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        context.flush()
        try Task.checkCancellation()
        try withExtendedLifetime((input, output, context)) {
            #if canImport(Metal)
            if width * height >= 256 * 256, let device = CropMetal.shared,
               device.render(raster, source: input, output: output) { return }
            #endif
            try raster.renderCPU(source: UnsafeRawBufferPointer(start: input.address, count: input.count),
                                 sourceStride: w * 4,
                                 output: UnsafeMutableRawBufferPointer(start: output.address, count: output.count),
                                 outputStride: width * 4)
        }
        try Task.checkCancellation()
        // The CGImage directly owns its final pixels. No third full-page bitmap.
        let owner = Unmanaged.passRetained(output).toOpaque()
        guard let provider = CGDataProvider(dataInfo: owner, data: output.address, size: output.count,
                                             releaseData: { owner, _, _ in
            if let owner { Unmanaged<CropBuffer>.fromOpaque(owner).release() }
        }) else {
            Unmanaged<CropBuffer>.fromOpaque(owner).release()
            throw FlatlyCoreError.invalidImage
        }
        guard let result = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: info),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw FlatlyCoreError.invalidImage }
        return result
    }
}

/// Page-aligned allocations are also eligible for zero-copy shared Metal buffers.
/// A failed Metal allocation or an unavailable device uses the same bytes on CPU.
private final class CropBuffer {
    let address: UnsafeMutableRawPointer
    let count: Int
    let capacity: Int
    init(count: Int) throws {
        let alignment = Int(getpagesize())
        self.count = count
        capacity = ((count + alignment - 1) / alignment) * alignment
        var storage: UnsafeMutableRawPointer?
        guard posix_memalign(&storage, alignment, capacity) == 0, let storage else { throw FlatlyCoreError.invalidImage }
        address = storage
    }
    deinit { free(address) }
}

#if canImport(Metal)
/// Immutable pipeline; each call owns its buffers and command encoder. The command
/// completes before the backing pages may be released or accessed on the CPU.
private final class CropMetal: @unchecked Sendable {
    static let shared = CropMetal()
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let lib = try? device.makeLibrary(source: Self.shader, options: nil),
              let kernel = lib.makeFunction(name: "paperfolioCrop"),
              let pipeline = try? device.makeComputePipelineState(function: kernel) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
    }

    func render(_ raster: CropRaster, source: CropBuffer, output: CropBuffer) -> Bool {
        guard let input = device.makeBuffer(bytesNoCopy: source.address, length: source.capacity,
                                            options: .storageModeShared, deallocator: nil),
              let dest = device.makeBuffer(bytesNoCopy: output.address, length: output.capacity,
                                           options: .storageModeShared, deallocator: nil),
              let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder()
        else { return false }
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(input, offset: 0, index: 0)
        encoder.setBuffer(dest, offset: 0, index: 1)
        var sizes = SIMD4<UInt32>(UInt32(raster.sourceWidth), UInt32(raster.sourceHeight),
                                  UInt32(raster.width), UInt32(raster.height))
        encoder.setBytes(&sizes, length: MemoryLayout.size(ofValue: sizes), index: 2)
        for tile in raster.tiles {
            var bounds = SIMD4<UInt32>(UInt32(tile.x0), UInt32(tile.y0), UInt32(tile.x1), UInt32(tile.y1))
            encoder.setBytes(&bounds, length: MemoryLayout.size(ofValue: bounds), index: 3)
            let map = [tile.origin, tile.dx, tile.dy, tile.dxy].map {
                SIMD4<Float>(Float($0.x), Float($0.y), Float($0.z), 0)
            }
            map.withUnsafeBytes { bytes in
                encoder.setBytes(bytes.baseAddress!, length: bytes.count, index: 4)
            }
            // Rounded-up groups also work on GPUs without nonuniform threadgroups.
            let grid = MTLSize(width: (tile.x1 - tile.x0 + 7) / 8, height: (tile.y1 - tile.y0 + 7) / 8, depth: 1)
            encoder.dispatchThreadgroups(grid, threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        encoder.endEncoding()
        guard !Task.isCancelled else { return false }
        commands.commit()
        commands.waitUntilCompleted()
        return commands.status == .completed
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void paperfolioCrop(device const uchar4 *src [[buffer(0)]],
                               device uchar4 *dst [[buffer(1)]],
                               constant uint4 &size [[buffer(2)]],
                               constant uint4 &box [[buffer(3)]],
                               constant float4 *m [[buffer(4)]],
                               uint2 gid [[thread_position_in_grid]]) {
        uint2 at = gid + box.xy;
        if (any(at >= box.zw)) return;
        float x = float(gid.x), y = float(gid.y);
        float3 p = (m[0] + m[1] * x + (m[2] + m[3] * x) * y).xyz;
        uint2 last = size.xy - uint2(1);
        float2 uv = clamp(p.xy / p.z, float2(0), float2(last));
        uint2 a = uint2(uv), b = min(a + uint2(1), last);
        float2 f = uv - float2(a);
        float4 top = mix(float4(src[a.y * size.x + a.x]), float4(src[a.y * size.x + b.x]), f.x);
        float4 bottom = mix(float4(src[b.y * size.x + a.x]), float4(src[b.y * size.x + b.x]), f.x);
        dst[at.y * size.z + at.x] = uchar4(round(mix(top, bottom, f.y)));
    }
    """
}
#endif
#endif
