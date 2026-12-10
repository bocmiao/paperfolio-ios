import CoreGraphics
import FlatlyCore
import XCTest
@testable import Paperfolio

final class CornerAdjustPointTests: XCTestCase {
    func testPresetUsesCroppedAspectAndSwitchesBetweenBothBookletDirections() throws {
        let image = CGSize(width: 1800, height: 1200)
        let full = Quadrilateral.fullFrame
        XCTAssertEqual(full.suggestedSpread(in: image), .leftRight)
        let tall = Quadrilateral(topLeft: CGPoint(x: 0.3, y: 0.9), topRight: CGPoint(x: 0.7, y: 0.9),
                                 bottomRight: CGPoint(x: 0.7, y: 0.1), bottomLeft: CGPoint(x: 0.3, y: 0.1))
        XCTAssertEqual(tall.suggestedSpread(in: image), .topBottom)
        let stacked = tall.spread(.topBottom)
        XCTAssertTrue(stacked.isValidCrop)
        XCTAssertEqual(stacked.spreadLayout, .topBottom)
        XCTAssertEqual(stacked.extraHandles, [.extra(.right, 0), .extra(.left, 0)])
        XCTAssertEqual(stacked.outlinePoints.count, 6)
        XCTAssertEqual(stacked.points(onEdge: 1).first, CGPoint(x: 0.7, y: 0.5))
        let rotated = stacked.spread(try XCTUnwrap(stacked.spreadLayout).opposite)
        XCTAssertTrue(rotated.isValidCrop)
        XCTAssertEqual(rotated.spreadLayout, .leftRight)
        XCTAssertEqual(rotated.extraHandles, [.extra(.top, 0), .extra(.bottom, 0)])
        XCTAssertEqual(rotated.corners, tall.corners)
        XCTAssertEqual(rotated.outlinePoints.count, 6)
        XCTAssertEqual(rotated.points(onEdge: 0).first, CGPoint(x: 0.5, y: 0.9))
        XCTAssertEqual(rotated.points(onEdge: 2).first, CGPoint(x: 0.5, y: 0.1))
    }

    func testInsertAtChosenClockwiseSegmentAndRemoveOnlyThatPoint() throws {
        for edge in QuadEdge.allCases {
            let first = try XCTUnwrap(Quadrilateral.fullFrame.addingPoint(on: edge, segment: 0))
            let second = try XCTUnwrap(first.addingPoint(on: edge, segment: 0))
            let third = try XCTUnwrap(second.addingPoint(on: edge, segment: 2))
            let original = first.points(onEdge: edge.rawValue)[0]
            let list = third.points(onEdge: edge.rawValue)
            XCTAssertEqual(list.count, 3)
            XCTAssertEqual(list[1], original)
            XCTAssertEqual(list[0], first.segments(on: edge)[0].midpoint)
            XCTAssertEqual(list[2], first.segments(on: edge)[1].midpoint)
            XCTAssertFalse(third.availableSegments.contains(where: { $0.edge == edge }))
            XCTAssertNil(third.addingPoint(on: edge, segment: 1))
            XCTAssertNil(first.addingPoint(on: edge, segment: -1))
            XCTAssertNil(first.addingPoint(on: edge, segment: 2))
            XCTAssertEqual(third.removingPoint(.extra(edge, 2)), second)
            XCTAssertEqual(first.removingPoint(.extra(edge, 0)), .fullFrame)
            XCTAssertEqual(first.removingPoint(.corner(.topLeft)), first)
            XCTAssertEqual(first.removingPoint(.edge(edge)), first)
            XCTAssertEqual(first.removingPoint(.extra(edge, 5)), first)
        }
    }

    func testExtraPointDragsIndependentlyAndWholeEdgeClampsAtOutermostPoint() throws {
        let inset = Quadrilateral(topLeft: CGPoint(x: 0.1, y: 0.8), topRight: CGPoint(x: 0.9, y: 0.8),
                                  bottomRight: CGPoint(x: 0.9, y: 0.1), bottomLeft: CGPoint(x: 0.1, y: 0.1))
        let spread = inset.spread(.leftRight)
        let extra = QuadHandle.extra(.top, 0)
        XCTAssertNotEqual(QuadHandle.edge(.top).point(in: spread), extra.point(in: spread))
        let moved = spread.moving(extra, by: CGVector(dx: 0.01, dy: 0.15))
        XCTAssertTrue(moved.isValidCrop)
        XCTAssertEqual(moved.corners, spread.corners)
        XCTAssertEqual(moved.points(onEdge: 2), spread.points(onEdge: 2))
        let translated = moved.moving(.edge(.top), by: CGVector(dx: 0.4, dy: 0.3))
        XCTAssertEqual(translated.topLeft.y, 0.85, accuracy: 1e-8)
        XCTAssertEqual(translated.topRight.x, 1, accuracy: 1e-8)
        XCTAssertEqual(extra.point(in: translated).y, 1, accuracy: 1e-8)
        XCTAssertEqual(extra.point(in: translated).x, 0.61, accuracy: 1e-8)
        XCTAssertEqual(translated.bottomLeft, inset.bottomLeft)
        XCTAssertEqual(translated.bottomRight, inset.bottomRight)
        XCTAssertEqual(translated.points(onEdge: 2), spread.points(onEdge: 2))
        var corrected = translated.moving(.corner(.topLeft), by: CGVector(dx: 0.02, dy: -0.03))
        XCTAssertNotEqual(corrected.topLeft, translated.topLeft)
        XCTAssertEqual(corrected.extraHandles, translated.extraHandles)
        let corners = corrected.corners
        corrected.resetExtraPoints()
        XCTAssertEqual(corrected.corners, corners)
        XCTAssertFalse(corrected.hasExtraPoints)
        XCTAssertNil(corrected.spreadLayout)
    }

    func testStaleHandlesAndInvalidDragCannotBeSavedAsAValidOutline() throws {
        let first = try XCTUnwrap(Quadrilateral.fullFrame.addingPoint(on: .top, segment: 0))
        let second = try XCTUnwrap(first.addingPoint(on: .top, segment: 1))
        let crossed = second.moving(.extra(.top, 0), by: CGVector(dx: 0.44, dy: 0))
        XCTAssertFalse(crossed.isValidCrop)
        let retired = QuadHandle.extra(.top, 1)
        XCTAssertEqual(first.moving(retired, by: CGVector(dx: 0, dy: 0.4)), first)
        XCTAssertEqual(retired.point(in: first), first.gripSegment(on: .top).midpoint)
        XCTAssertEqual(retired.accessibilityIdentifier, "corner.extra.top.2")
        XCTAssertEqual(QuadHandle.edge(.top).accessibilityIdentifier, "edge.top")
        XCTAssertEqual(QuadHandle.corner(.topLeft).accessibilityIdentifier, "corner.topLeft")
    }

    func testSubdividingAShortEdgeKeepsItsGripClearOfControlPoints() throws {
        let frame = CGRect(x: 28, y: 28, width: 160, height: 204)
        let fit = FittedImageRect(imageSize: frame.size, in: frame)
        for edge in QuadEdge.allCases {
            var q = Quadrilateral.fullFrame
            let straight = q.gripSegment(on: edge)
            XCTAssertEqual(fit.gripPosition(for: straight, hasExtraPoints: false), fit.viewPoint(straight.midpoint))
            for index in [0, 0, 2] { q = try XCTUnwrap(q.addingPoint(on: edge, segment: index)) }
            let grip = fit.gripPosition(for: q.gripSegment(on: edge), hasExtraPoints: true)
            XCTAssertTrue(frame.contains(grip))
            for vertex in q.outlinePoints {
                let p = fit.viewPoint(vertex)
                XCTAssertGreaterThanOrEqual(hypot(grip.x - p.x, grip.y - p.y), 30)
            }
        }
    }

    @MainActor func testLoupeStaysInsideShortAndPortraitCanvases() {
        for size in [CGSize(width: 380, height: 112), CGSize(width: 320, height: 530)] {
            let diameter = MagnifierLoupe.diameter(in: size)
            for focus in [CGPoint(x: 28, y: 28), CGPoint(x: size.width / 2, y: size.height / 2),
                          CGPoint(x: size.width - 28, y: size.height - 28)] {
                let center = MagnifierLoupe.center(for: focus, in: size, diameter: diameter)
                XCTAssertGreaterThanOrEqual(center.x - diameter / 2, 0)
                XCTAssertGreaterThanOrEqual(center.y - diameter / 2, 0)
                XCTAssertLessThanOrEqual(center.x + diameter / 2, size.width)
                XCTAssertLessThanOrEqual(center.y + diameter / 2, size.height)
            }
        }
    }
}


final class ScanPreferenceTests: XCTestCase {
    func testDefaultsAreIndependentAndDoNotCarryPageGeometry() throws {
        let suite = "scan.preferences." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ScanPreferences.recipe(in: defaults), PageRenderRecipe(captureQuality: .standard))
        var settings = PageAdjustments()
        settings.brightness = .light
        settings.shadows = .strong
        var page = PageRenderRecipe(cropRect: CGRect(x: 0.05, y: 0.1, width: 0.8, height: 0.7),
                                    filter: .enhanceAndSharpen, rotation: .quarter, adjustments: settings,
                                    captureQuality: .detailed, flattenBook: true)
        ScanPreferences.setDefault(page, style: true, quality: false, in: defaults)
        var expected = PageRenderRecipe(filter: .enhanceAndSharpen, adjustments: settings, captureQuality: .standard)
        XCTAssertEqual(ScanPreferences.recipe(in: defaults), expected)
        page.filter = .blackAndWhite
        ScanPreferences.setDefault(page, style: false, quality: true, in: defaults)
        expected.captureQuality = .detailed
        XCTAssertEqual(ScanPreferences.recipe(in: defaults), expected)
        XCTAssertFalse(ScanPreferences.savePreset(name: "  ", recipe: page, in: defaults))
        XCTAssertTrue(ScanPreferences.savePreset(name: " 合同 ", recipe: page, in: defaults))
        XCTAssertTrue(ScanPreferences.savePreset(name: "合同", recipe: expected, in: defaults))
        let items = ScanPreferences.presets(in: defaults)
        XCTAssertEqual(items.count, 1)
        let first = try XCTUnwrap(items.first)
        XCTAssertEqual(first.filter, .enhanceAndSharpen)
        XCTAssertEqual(first.adjustments, settings)
        ScanPreferences.removePreset(first.id, in: defaults)
        XCTAssertTrue(ScanPreferences.presets(in: defaults).isEmpty)
        XCTAssertEqual(ScanPreferences.recipe(in: defaults), expected)
    }
}
