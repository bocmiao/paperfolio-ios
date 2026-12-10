import Foundation
import FlatlyCore
import XCTest
@testable import Paperfolio

final class CollagePlacementTests: XCTestCase {
    private func item() -> CollagePageRef { .init(documentID: UUID(), id: UUID()) }

    func testZoomLimitMatchesActualFrameAndPinchStartsAtVisibleScale() throws {
        let only = item()
        let sizes = [CGSize(width: 300, height: 400)]
        var draft = CollageDraft(mode: .freeform, pages: [only])
        draft.adjustments[only.id] = .init(scale: 4, offsetX: 1)
        let visible = try XCTUnwrap(draft.placement(for: only.id, sizes: sizes))
        XCTAssertEqual(visible.maximumScale, 1, accuracy: 0.0001)
        XCTAssertEqual(visible.transform.scale, 1, accuracy: 0.0001)
        XCTAssertEqual(visible.transform.offsetX, 0, accuracy: 0.0001)
        draft.commitPlacement(for: only.id, sizes: sizes, magnification: 0.75)
        let smaller = try XCTUnwrap(draft.adjustments[only.id])
        XCTAssertEqual(smaller.scale, 0.75, accuracy: 0.0001)
        draft.commitPlacement(for: only.id, sizes: sizes, absoluteScale: 4)
        XCTAssertEqual(try XCTUnwrap(draft.adjustments[only.id]).scale, 1, accuracy: 0.0001)
    }

    func testCancelledMotionCannotWriteBackOldDraftAndFinishedEditsStayOnOnePage() throws {
        let a = item(), b = item()
        let sizes = [CGSize(width: 800, height: 600), CGSize(width: 400, height: 600)]
        var draft = CollageDraft(mode: .freeform, pages: [a, b])
        draft.adjustments[b.id] = .init(turns: 1, scale: 0.6, offsetY: 0.1)
        let untouched = draft
        let transient = try XCTUnwrap(draft.placement(for: a.id, sizes: sizes,
                                                      translation: CGSize(width: 0.3, height: 0.2), magnification: 1.4))
        XCTAssertEqual(draft, untouched)
        draft.commitPlacement(for: a.id, sizes: sizes, translation: CGSize(width: 0.3, height: 0.2))
        draft.commitPlacement(for: a.id, sizes: sizes, magnification: 1.4)
        let committed = try XCTUnwrap(draft.placement(for: a.id, sizes: sizes))
        XCTAssertEqual(committed.frame.midX, transient.frame.midX, accuracy: 0.0001)
        XCTAssertEqual(committed.frame.midY, transient.frame.midY, accuracy: 0.0001)
        XCTAssertEqual(committed.frame.width, transient.frame.width, accuracy: 0.0001)
        XCTAssertEqual(draft.adjustments[b.id], untouched.adjustments[b.id])
        draft.replace([b])
        let updated = draft
        draft.commitPlacement(for: a.id, sizes: sizes, magnification: 2)
        XCTAssertEqual(draft, updated)
    }

    func testPanImmediatelyLeavesEdgeAndInvalidGestureValuesAreIgnored() throws {
        let page = item()
        let sizes = [CGSize(width: 500, height: 600)]
        var draft = CollageDraft(mode: .freeform, pages: [page])
        draft.commitPlacement(for: page.id, sizes: sizes, translation: CGSize(width: 10, height: 10), absoluteScale: 0.5)
        let atEdge = try XCTUnwrap(draft.placement(for: page.id, sizes: sizes))
        draft.commitPlacement(for: page.id, sizes: sizes, translation: CGSize(width: -0.01, height: -0.01))
        let after = try XCTUnwrap(draft.placement(for: page.id, sizes: sizes))
        XCTAssertTrue(after.frame.maxX < atEdge.frame.maxX && after.frame.maxY < atEdge.frame.maxY)
        let valid = draft
        draft.commitPlacement(for: page.id, sizes: sizes, translation: CGSize(width: CGFloat.nan, height: 0))
        draft.commitPlacement(for: page.id, sizes: sizes, magnification: .infinity)
        draft.commitPlacement(for: page.id, sizes: [], absoluteScale: 1)
        XCTAssertEqual(draft, valid)
    }
}
