import SwiftUI
import CoreGraphics
import FlatlyCore

/// Circular magnifier shown while dragging a corner handle: a zoomed region of the image centred
/// on `focus`, with the quad outline and a crosshair.
struct MagnifierLoupe: View {
    let image: CGImage
    /// Size of the image as displayed on screen (points).
    let displayedSize: CGSize
    /// Focus point relative to the displayed image's top-left corner (points).
    let focus: CGPoint
    let quad: Quadrilateral
    var diameter: CGFloat = 120
    var zoom: CGFloat = 2.5

    var body: some View {
        let zoomedSize = CGSize(width: displayedSize.width * zoom, height: displayedSize.height * zoom)
        Color.black
            .overlay {
                ZStack {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                    QuadOverlayShape(quad: quad)
                        .stroke(quad.isValidCrop ? Color.accentColor : Color.red, lineWidth: 2)
                    SpreadGuideShape(quad: quad)
                        .stroke(.yellow, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }
                .frame(width: zoomedSize.width, height: zoomedSize.height)
                .offset(x: zoomedSize.width / 2 - focus.x * zoom, y: zoomedSize.height / 2 - focus.y * zoom)
            }
            .overlay { crosshair }
            .frame(width: diameter, height: diameter)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 3))
            .shadow(color: .black.opacity(0.5), radius: 6)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var crosshair: some View {
        ZStack {
            Rectangle().frame(width: 18, height: 1.5)
            Rectangle().frame(width: 1.5, height: 18)
        }
        .foregroundStyle(.white)
        .shadow(color: .black, radius: 1)
    }

    static func diameter(in size: CGSize) -> CGFloat {
        max(0, min(120, min(size.width, size.height) - 16))
    }

    /// Prefer a vertical offset. In a short pane, move to the side of the finger
    /// with the most available room so the lens never covers the toolbar.
    static func center(for point: CGPoint, in size: CGSize, diameter: CGFloat = 120) -> CGPoint {
        let radius = min(diameter, Self.diameter(in: size)) / 2
        let inset = radius + 8
        let offset = radius + 56
        func clamped(_ value: CGFloat, length: CGFloat) -> CGFloat {
            length < 2 * inset ? length / 2 : min(max(inset, value), length - inset)
        }
        let x = clamped(point.x, length: size.width)
        if point.y - offset >= inset { return CGPoint(x: x, y: point.y - offset) }
        if point.y + offset <= size.height - inset { return CGPoint(x: x, y: point.y + offset) }
        let adjacent = point.x < size.width / 2 ? point.x + offset : point.x - offset
        return CGPoint(x: clamped(adjacent, length: size.width), y: clamped(point.y, length: size.height))
    }
}
