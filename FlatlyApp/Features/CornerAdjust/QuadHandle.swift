import Foundation
import CoreGraphics
import FlatlyCore

/// A corner, the grip that moves an entire edge, or one editable point on that edge.
enum QuadHandle: Hashable, Sendable {
    case corner(QuadCorner)
    case edge(QuadEdge)
    case extra(QuadEdge, Int)

    /// The handle's position in normalised, bottom-left-origin coordinates.
    func point(in quad: Quadrilateral) -> CGPoint {
        switch self {
        case .corner(let corner):
            return quad[corner]
        case .edge(let edge):
            return quad.gripSegment(on: edge).midpoint
        case .extra(let edge, let index):
            let points = quad.points(onEdge: edge.rawValue)
            // SwiftUI may query an outgoing accessibility node just after a reset.
            return points.indices.contains(index) ? points[index] : quad.gripSegment(on: edge).midpoint
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .corner(let corner): corner.accessibilityIdentifier
        case .edge(let edge): edge.accessibilityIdentifier
        case .extra(let edge, let index): "corner.extra.\(edge.name).\(index + 1)"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .corner(let corner): corner.accessibilityLabel
        case .edge(let edge): edge.accessibilityLabel
        case .extra(let edge, let index): String(localized: "\(edge.accessibilityLabel)裁边点 \(index + 1)")
        }
    }
}
