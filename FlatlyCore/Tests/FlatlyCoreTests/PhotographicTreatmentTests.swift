import Foundation
import CoreGraphics
import Testing
@testable import FlatlyCore

struct PhotographicTreatmentTests {
    private func mask(width: Int = 160, height: Int = 120, faces: [CGRect] = [],
                      pixels: (Int, Int) -> (Int, Int, Int)) throws -> PhotoCoverage {
        let stride = width * 4 + 12
        var data = [UInt8](repeating: 239, count: stride * height)
        for y in 0..<height {
            for x in 0..<width {
                let c = pixels(x, y)
                let i = y * stride + x * 4
                data[i] = UInt8(clamping: c.0)
                data[i + 1] = UInt8(clamping: c.1)
                data[i + 2] = UInt8(clamping: c.2)
                data[i + 3] = 255
            }
        }
        return try data.withUnsafeBufferPointer {
            try PhotoCoverage.analyse($0, width: width, height: height, rowBytes: stride, faces: faces)
        }
    }

    @Test func shadowsPaperAndSolidInkDoNotTriggerPhotoTreatment() throws {
        let result = try mask { x, y in
            if x > 10 && x < 45 && y > 22 && y < 51 { return (190, 19, 30) }
            let l = (y % 13 == 2 && x < 144) ? 35 : 115 + (x * 135 / 160)
            return (l, l, l)
        }
        #expect(result.kind == .document)
        #expect(result.mask.isEmpty)
        let tinted = try mask { _, _ in (248, 231, 194) }
        #expect(tinted.kind == .document)
    }

    @Test func continuousTonesDoNotNeedFaceDetectionOrASpecificHue() throws {
        for cool in [false, true] {
            let result = try mask { x, y in
                let l = 38 + x * 144 / 160 + (x + y * 7) % 13
                return cool ? (l, l + 14, l + 50) : (l + 50, l + 14, l)
            }
            #expect(result.kind == .photograph)
        }
        let low = try mask { x, y in
            if x < 95 { return (3, 3, 6) }
            let l = 20 + (x - 95) * 2 + (x * 5 + y * 7) % 24
            return (l + 33, l, l - 16)
        }
        #expect(low.kind == .photograph)
    }

    @Test func tinyLowKeyPrintKeepsItsHighlightsWhenFaceDetectionIsUnavailable() throws {
        let result = try mask { x, y in
            if (24..<59).contains(x) && (15..<40).contains(y) {
                let l = x < 36 ? 5 : 15 + (x * 7 + y * 11) % 151
                return (l + 4, l, l + 1)
            }
            if x > 85 && y % 10 == 2 { return (32, 32, 32) }
            return (250, 250, 250)
        }
        try #require(result.kind == .mixed)
        #expect(result.mask[28 * 160 + 42] == 255)
        #expect(result.mask[32 * 160 + 91] == 0)
        #expect(result.mask[97 * 160 + 42] == 0)
    }

    @Test func severalFacesFeatherIndependentlyAndPreserveUnrelatedContent() throws {
        let a = CGRect(x: 0.1, y: 0.15, width: 0.13, height: 0.19)
        let b = CGRect(x: 0.76, y: 0.56, width: 0.13, height: 0.19)
        let treatment = try mask(faces: [a,b,a]) { _, _ in (230,230,230) }
        #expect(treatment.kind == .mixed)
        try #require(treatment.mask.count == 160 * 120)
        #expect(treatment.mask[29 * 160 + 26] == 255)
        #expect(treatment.mask[78 * 160 + 132] == 255)
        #expect(treatment.mask[60 * 160 + 80] == 0)
        #expect(treatment.mask.contains { $0 > 0 && $0 < 255 })
    }

    @Test func allQuarterTurnsMapBackToTheSameFace() {
        let face = CGRect(x: 0.125, y: 0.25, width: 0.25, height: 0.125)
        let boxes = [CGRect(x: 0.125, y: 0.625, width: 0.25, height: 0.125),
                     CGRect(x: 0.625, y: 0.625, width: 0.125, height: 0.25),
                     CGRect(x: 0.625, y: 0.25, width: 0.25, height: 0.125),
                     CGRect(x: 0.25, y: 0.125, width: 0.125, height: 0.25)]
        for rotation in Rotation.allCases {
            #expect(PhotographicTreatment.originalBox(boxes[rotation.rawValue], rotation: rotation) == face)
        }
    }

    @Test func embeddedFaceUsesOriginalTonesAtTheCorrectEdgeAndLeavesPaperAlone() throws {
        let box = CGRect(x: 0.125, y: 0.10, width: 0.20, height: 0.22)
        let source = Synthetic.image(width: 320, height: 240, background: Synthetic.gray(0.73)) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.82, green: 0.60, blue: 0.48, alpha: 1))
            ctx.fill(CGRect(x: 40, y: 162, width: 64, height: 54))
        }
        let plan = try mask(faces: [box]) { _, _ in (220,220,220) }
        var controls = PageAdjustments()
        controls.brightness = .standard
        controls.shadows = .strong
        controls.contrast = .strong
        for filter in [ScanFilter.color, .enhanceAndSharpen, .lightText, .grayscale, .original] {
            let paper = Synthetic.image(width: 320, height: 240, background: Synthetic.gray(1)) { ctx in
                ctx.setFillColor(Synthetic.gray(0))
                ctx.fill(CGRect(x: 210, y: 108, width: 50, height: 2))
            }
            let result = try PhotographicTreatment.render(source: source, filter: filter, adjustments: controls,
                                                          coverage: plan) { paper }
            let output = Bitmap(result)
            let pixel = output[72, 51]
            #expect(pixel.luminance < 210)
            #expect(pixel.luminance > 155)
            if filter == .grayscale {
                #expect(abs(Int(pixel.r) - Int(pixel.b)) < 3)
            } else {
                #expect(Int(pixel.r) - Int(pixel.b) > 55)
            }
            #expect(output[72, 185].luminance > 249)
            #expect(output[232, 131].luminance < 8)
        }
    }

    @Test func highlightShoulderPreservesLightAndDarkColoursWithStrongManualLift() throws {
        let image = Synthetic.image(width: 320, height: 240) { ctx in
            for (i, shade) in [0.18, 0.48, 0.78, 0.92].enumerated() {
                ctx.setFillColor(CGColor(srgbRed: CGFloat(shade), green: CGFloat(shade - 0.075),
                                        blue: CGFloat(shade - 0.13), alpha: 1))
                ctx.fill(CGRect(x: 80 * i, y: 0, width: 80, height: 240))
            }
        }
        var settings = PageAdjustments()
        settings.shadows = .strong
        settings.brightness = .strong
        settings.sharpness = .strong
        let corrected = try PhotographicTreatment.render(source: image, filter: .enhanceAndSharpen,
            adjustments: settings, coverage: .photograph) { throw FlatlyCoreError.invalidImage }
        let output = Bitmap(corrected), before = Bitmap(image)
        for x in [40,120,200,280] {
            let pixel = output[x,115]
            #expect(pixel.luminance > before[x,115].luminance)
            #expect(pixel.r < 252)
            #expect(Int(pixel.r) - Int(pixel.b) > 17)
        }
        #expect(output[280,115].luminance - before[280,115].luminance < 18)
    }
}
