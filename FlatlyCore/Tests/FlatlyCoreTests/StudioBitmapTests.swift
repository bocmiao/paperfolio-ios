import Foundation
import Testing
@testable import FlatlyCore

struct StudioBitmapTests {
    @Test func colourSeparationKeepsPrintedBlackAndNeutralGray() {
        let ink = WorksheetInk.redAndBlue
        #expect(ink.removes(red: 180, green: 44, blue: 65))
        #expect(ink.removes(red: 36, green: 49, blue: 178))
        #expect(!ink.removes(red: 32, green: 30, blue: 33))
        #expect(!ink.removes(red: 220, green: 221, blue: 216))
        #expect(!WorksheetInk.red.removes(red: 23, green: 65, blue: 180))
        #expect(!WorksheetInk.none.removes(red: 180, green: 44, blue: 65))
    }

    @Test func splitNeverDropsAnOddColumnAndRejectsInvalidSeams() {
        #expect(StudioGeometry.cutColumn(width: 101, seam: 0.5) == 51)
        #expect(StudioGeometry.cutColumn(width: 2, seam: 0.9) == 1)
        #expect(StudioGeometry.cutColumn(width: 1, seam: 0.5) == nil)
        #expect(StudioGeometry.cutColumn(width: 4, seam: .nan) == nil)
        #expect(StudioGeometry.cutColumn(width: 4, seam: 1) == nil)
    }

    @Test func redactionCoversFractionalEdgeIncludesAlphaAndHonoursStride() throws {
        // 4 × 3 pixels with four padding bytes on each row.
        var pixels = [UInt8](repeating: 109, count: 60)
        try pixels.withUnsafeMutableBufferPointer {
            try StudioBitmap.apply(to: $0, width: 4, height: 3, rowBytes: 20, ink: .none,
                                   regions: [CGRect(x: 0.26, y: 0, width: 0.26, height: 0.34)], fill: 0)
        }
        for y in 0..<3 {
            for x in 0..<4 {
                let i = y * 20 + x * 4
                let expected: [UInt8] = y < 2 && (1...2).contains(x) ? [0, 0, 0, 255] : [109, 109, 109, 109]
                #expect(Array(pixels[i..<(i + 4)]) == expected)
            }
            #expect(Array(pixels[(y * 20 + 16)..<(y * 20 + 20)]) == [109, 109, 109, 109])
        }
    }

    @Test func rejectsEmptySelectionBeforeWritingAnyPartOfBatch() {
        var pixels = [UInt8](repeating: 99, count: 16)
        let initial = pixels
        #expect(throws: StudioBitmap.Failure.self) {
            try pixels.withUnsafeMutableBufferPointer {
                try StudioBitmap.apply(to: $0, width: 2, height: 2, rowBytes: 8, ink: .none,
                                       regions: [.init(x: 0, y: 0, width: 1, height: 1), .zero], fill: 0)
            }
        }
        #expect(pixels == initial)
    }

    @Test func manualWhiteErasureAndBlueSeparationOperateIndependently() throws {
        var pixels: [UInt8] = [12, 34, 140, 255, 150, 40, 43, 255, 10, 10, 10, 255]
        try pixels.withUnsafeMutableBufferPointer {
            try StudioBitmap.apply(to: $0, width: 3, height: 1, rowBytes: 12, ink: .blue,
                                   regions: [.init(x: 0.8, y: 0, width: 0.2, height: 1)], fill: 255)
        }
        #expect(pixels == [255, 255, 255, 255, 150, 40, 43, 255, 255, 255, 255, 255])
    }
}
