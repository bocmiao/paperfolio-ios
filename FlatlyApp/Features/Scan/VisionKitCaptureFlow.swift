import SwiftUI
import FlatlyCore

/// Apple's scanner exposes the corrected pages. Review them with those exact bounds selected.
struct VisionKitCaptureFlow: View {
    let targetDocument: ScanDocument?
    let onFinished: (ScanDocument?) -> Void

    @Environment(AppServices.self) private var services
    @AppStorage("scanQuality") private var scanQuality: ScanQuality = .standard
    @State private var batchQuality: ScanQuality = .standard
    @State private var opensSystemCamera = false
    @State private var isReviewing = false
    @State private var pages = CameraPageQueue()
    @State private var draft = CaptureReviewDraft()
    @State private var alert: CaptureAlert?
    @State private var isFinished = false

    init(targetDocument: ScanDocument? = nil, onFinished: @escaping (ScanDocument?) -> Void) {
        self.targetDocument = targetDocument
        self.onFinished = onFinished
    }

    var body: some View {
        ZStack { content }
            .interactiveDismissDisabled(isReviewing)
            .onDisappear {
                guard !isFinished else { return }
                discard()
            }
            .alert(
                alert?.title ?? "",
                isPresented: Binding(get: { alert != nil }, set: { if !$0 { dismissAlert() } }),
                presenting: alert
            ) { _ in
                Button("OK") { dismissAlert() }
                    .accessibilityIdentifier("scan.alert.ok")
            } message: { alert in
                Text(alert.message)
            }
    }

    @ViewBuilder
    private var content: some View {
        if isFinished {
            Color.clear
        } else if isReviewing {
            CaptureBatchReview(pages: pages, draft: draft, quality: batchQuality, targetDocument: targetDocument,
                               onCancel: discard, onSaved: { document in
                Haptics.success()
                finish(document)
            })
        } else if DocumentCameraView.isSupported && !opensSystemCamera {
            ContentUnavailableView {
                Label("系统文稿扫描", systemImage: "document.viewfinder")
            } description: {
                Text("本批页面使用同一清晰度。拍摄完成后，可在系统已裁好的范围内继续调整。")
            } actions: {
                ScanQualityMenu(selection: $scanQuality)
                Button("开始扫描") {
                    batchQuality = scanQuality
                    opensSystemCamera = true
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("scan.openSystemCamera")
                Button("取消") { finish(nil) }
            }
        } else if DocumentCameraView.isSupported {
            DocumentCameraView(
                onFinish: beginReview,
                onCancel: { finish(nil) },
                onError: { error in
                    alert = CaptureAlert(title: String(localized: "Camera Error"), message: error.localizedDescription, result: nil)
                }
            )
            .ignoresSafeArea()
            .accessibilityIdentifier("scan.camera")
        } else {
            CameraUnavailableView(onClose: { finish(nil) }, onUseSample: sampleAction)
        }
    }

    private var sampleAction: (() -> Void)? {
        #if DEBUG
        guard SampleScanPage.isEnabled else { return nil }
        return {
            batchQuality = scanQuality
            if let image = SampleScanPage.make() { beginReview(CapturedImageQueue(count: 1) { _ in image }) }
        }
        #else
        return nil
        #endif
    }

    private func beginReview(_ images: CapturedImageQueue) {
        guard !isReviewing, !isFinished else { return }
        guard images.count > 0 else { finish(nil); return }
        pages.addSystemPages(images, processor: services.processor)
        isReviewing = true
    }

    private func discard() {
        draft.discard(pages, processor: services.processor)
        finish(nil)
    }

    private func dismissAlert() {
        guard let current = alert else { return }
        alert = nil
        finish(current.result)
    }

    private func finish(_ document: ScanDocument?) {
        guard !isFinished else { return }
        isFinished = true
        onFinished(document)
    }
}
