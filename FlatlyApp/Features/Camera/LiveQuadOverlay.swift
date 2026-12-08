import SwiftUI
import FlatlyCore

/// Draws the live document outline over the camera preview. Must be laid out with exactly the
/// preview layer's frame (see `CameraOverlayGeometry` for the mapping).
struct LiveQuadOverlay: View {
    /// Current outline, or nil when no sheet is tracked.
    let detection: LiveDetectionUpdate?

    var body: some View {
        GeometryReader { geo in
            if let detection, let quad = detection.quad {
                let corners = CameraOverlayGeometry.viewCorners(
                    of: quad,
                    imageSize: detection.uprightSize,
                    in: CGRect(origin: .zero, size: geo.size)
                )
                let shape = LiveQuadShape(corners: corners)
                let marks = LiveQuadShape(corners: corners, cornerLength: 19)
                ZStack {
                    shape.stroke(.white.opacity(0.62), lineWidth: 1)
                    marks.stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    marks.stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                }
                .animation(.easeOut(duration: 0.12), value: quad)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: detection?.quad == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
