import AVFoundation
import AVKit
import FlatlyCore
import SwiftUI
import UIKit

/// Hosts an `AVCaptureVideoPreviewLayer` (`.resizeAspectFill`) for `session`, rotated to the
/// interface orientation. Reports orientation changes through `onOrientationChange` so photos and
/// live detection use the same orientation as the preview.
struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    /// Changes when the session (re)starts, so the preview connection's rotation is re-applied.
    let isRunning: Bool
    let onOrientationChange: (CameraOrientation) -> Void
    let isShutterEnabled: Bool
    let captureCountWhenReady: () -> Int?
    let onHardwareShutter: () -> Void

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.onOrientationChange = onOrientationChange
        view.configureShutter(enabled: isShutterEnabled, count: captureCountWhenReady, capture: onHardwareShutter)
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        view.onOrientationChange = onOrientationChange
        view.configureShutter(enabled: isShutterEnabled, count: captureCountWhenReady, capture: onHardwareShutter)
        view.applyOrientation()
    }

    /// A view whose backing layer is the preview layer, so it always matches the view's bounds.
    final class PreviewView: UIView {
        var onOrientationChange: ((CameraOrientation) -> Void)?
        private var reportedOrientation: CameraOrientation?
        private var shutterInteraction: (any UIInteraction)?
        private var shutterAllowed = false
        private var captureCountWhenReady: (() -> Int?)?
        private var onHardwareShutter: (() -> Void)?
        private var press = HardwareShutterPress()

        func configureShutter(enabled: Bool, count: @escaping () -> Int?, capture: @escaping () -> Void) {
            shutterAllowed = enabled
            captureCountWhenReady = count
            onHardwareShutter = capture
            if #available(iOS 17.2, *), shutterInteraction == nil {
                let interaction = AVCaptureEventInteraction { [weak self] event in
                    guard let self else { return }
                    guard self.window != nil, self.shutterAllowed, let count = self.captureCountWhenReady?() else {
                        self.press.cancel()
                        return
                    }
                    switch event.phase {
                    case .began: self.press.begin(at: count)
                    case .ended:
                        if self.press.release(at: count) { self.onHardwareShutter?() }
                    case .cancelled: self.press.cancel()
                    @unknown default: self.press.cancel()
                    }
                }
                interaction.isEnabled = false
                addInteraction(interaction)
                shutterInteraction = interaction
            }
            updateShutterAvailability()
        }

        private func updateShutterAvailability() {
            let enabled = shutterAllowed && window != nil
            if !enabled { press.cancel() }
            if #available(iOS 17.2, *), let interaction = shutterInteraction as? AVCaptureEventInteraction,
               interaction.isEnabled != enabled {
                interaction.isEnabled = enabled
            }
        }

        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var previewLayer: AVCaptureVideoPreviewLayer {
            // `layerClass` guarantees the type.
            layer as! AVCaptureVideoPreviewLayer
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateShutterAvailability()
            applyOrientation()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            applyOrientation()
        }

        /// Rotates the preview to the window scene's interface orientation and reports changes.
        func applyOrientation() {
            guard let interfaceOrientation = window?.windowScene?.interfaceOrientation else { return }
            let orientation = CameraOrientation(interfaceOrientation)
            if let connection = previewLayer.connection,
               connection.isVideoRotationAngleSupported(orientation.rotationAngle),
               connection.videoRotationAngle != orientation.rotationAngle {
                connection.videoRotationAngle = orientation.rotationAngle
            }
            if orientation != reportedOrientation {
                reportedOrientation = orientation
                // Deferred: this can run inside a SwiftUI update, which must not change state.
                let report = onOrientationChange
                Task { @MainActor in report?(orientation) }
            }
        }
    }
}
