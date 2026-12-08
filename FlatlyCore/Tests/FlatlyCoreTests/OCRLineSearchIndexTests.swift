import Foundation
import Testing
@testable import FlatlyCore

struct OCRLineSearchIndexTests {
    private let box = CGRect(x: 0.125, y: 0.625, width: 0.5, height: 0.125)

    private func saved(_ lines: [String], failed: Bool = false, plain: String = "") throws -> OCRLineSearchIndex.SavedPage {
        var result = OCRResult(lines: lines.map { OCRLine(text: $0, boundingBox: box, confidence: 1) })
        if failed { result.recognitionFailed = true }
        return .init(id: UUID(), data: try JSONEncoder().encode(result), plainText: plain)
    }

    @Test func matchesChineseCaseAndWidthAcrossPagesWithOneHitPerPhysicalLine() async throws {
        let first = try saved(["项目验收：ＡＢＣ１２ 项目验收", "无关文字"])
        let second = try saved(["封面", "项目验收：abc12"])
        let index = try await OCRLineSearchIndex.build([first, second])
        let chinese = try await index.matches(" 项目验收 ")
        #expect(chinese.hits.map(\.lineNumber) == [1, 2])
        #expect(chinese.groups.map(\.pageNumber) == [1, 2])
        #expect(chinese.groups.map(\.range) == [0..<1, 1..<2])
        let mixed = try await index.matches("验收:aBc１２")
        #expect(mixed.hits.map(\.pageID) == [first.id, second.id])
        #expect(mixed.hits[0].text == "项目验收：ＡＢＣ１２ 项目验收")
        #expect(mixed.hits[0].box == box)
        let empty = try await index.matches("　 \n")
        #expect(empty.hits.isEmpty)
    }

    @Test func skipsFailedPagesAndRetainsUnlocatedLegacyTranscripts() async throws {
        let failed = try saved(["失败页：验收"], failed: true, plain: "旧的验收")
        let empty = OCRLineSearchIndex.SavedPage(id: UUID(), data: nil, plainText: "")
        let old = OCRLineSearchIndex.SavedPage(id: UUID(), data: nil, plainText: "收件\r\n验收资料")
        let corrected = try saved(["已修正的文字"], plain: "验收旧字")
        let index = try await OCRLineSearchIndex.build([failed, empty, old, corrected])
        #expect(index.searchablePages == 2)
        let matches = try await index.matches("验收")
        #expect(matches.hits.count == 1)
        #expect(matches.hits[0].pageNumber == 3)
        #expect(matches.hits[0].lineNumber == 2)
        #expect(matches.hits[0].box == nil)
    }

    @Test func positionsVisionLinesInsidePortraitAndLandscapeLetterboxing() {
        let portrait = OCRLineSearchIndex.pageRect(pixels: .init(width: 600, height: 900),
                                                   viewport: CGRect(x: 12, y: 8, width: 400, height: 300))
        #expect(portrait == CGRect(x: 112, y: 8, width: 200, height: 300))
        #expect(OCRLineSearchIndex.displayRect(box, on: portrait) == CGRect(x: 137, y: 83, width: 100, height: 37.5))
        let landscape = OCRLineSearchIndex.pageRect(pixels: .init(width: 1200, height: 600),
                                                    viewport: CGRect(x: 0, y: 0, width: 300, height: 300))
        #expect(landscape == CGRect(x: 0, y: 75, width: 300, height: 150))
        #expect(OCRLineSearchIndex.displayRect(box, on: landscape) == CGRect(x: 37.5, y: 112.5, width: 150, height: 18.75))
        #expect(OCRLineSearchIndex.displayRect(.zero, on: portrait) == nil)
        #expect(OCRLineSearchIndex.clippedBox(CGRect(x: -0.25, y: 0.75, width: 0.5, height: 0.5))
                == CGRect(x: 0, y: 0.75, width: 0.25, height: 0.25))
        #expect(OCRLineSearchIndex.clippedBox(CGRect(x: 2, y: 2, width: 1, height: 1)) == nil)
    }

    @Test func cancelledWorkDoesNotPublishAPartialIndexOrStaleSearch() async throws {
        let page = try saved(["发票明细"])
        let index = try await OCRLineSearchIndex.build([page])
        let work = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await index.matches("发票")
        }
        do {
            _ = try await work.value
            Issue.record("A cancelled query returned a result")
        } catch { #expect(error is CancellationError) }
        let work2 = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await OCRLineSearchIndex.build([page])
        }
        do {
            _ = try await work2.value
            Issue.record("A cancelled build returned an index")
        } catch { #expect(error is CancellationError) }
    }
}
