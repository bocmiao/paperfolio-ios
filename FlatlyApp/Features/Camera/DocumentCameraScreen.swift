import SwiftUI
import UIKit
import PhotosUI
import FlatlyCore

/// Isolate size calculations from the live overlay's frame-by-frame updates.
private struct CameraSizeReadout: View {
    let pages: CameraPageQueue
    let outlines: [UUID: Quadrilateral]
    let sourceByteCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("本张原片 \(MeasuredExport.sizeLabel(Int64(sourceByteCount)))")
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("camera.sourceSize")
            Text("整批 \(ScanPreferences.outputLabel) 约 \(MeasuredExport.sizeLabel(pages.estimatedBytes(outlines: outlines)))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("camera.estimatedSize")
        }
        .monospacedDigit()
    }
}

/// Offscan's full-screen document camera: live preview with the detected sheet outlined, flash and
/// auto-capture toggles, a shutter that fills a ring while a steady sheet counts down to an
/// auto-capture, and a thumbnail of the latest page. Photos are handed to `pages` for staging.
/// For 3 s after each photo the hint becomes an Undo button (`onDelete`); the thumbnail opens the
/// "Scanned Pages" sheet over the live camera (delete single pages; auto-capture pauses while it is
/// open). Only `onDone` (the camera's Done, or Finish Scanning in the pages sheet) ends shooting
/// and starts the review; `onCancel` leaves (after confirming when pages would be lost).
///
/// With VoiceOver running, a settled change in detection ("Document detected" / "No document
/// detected") and every capture ("Captured") are announced.
///
/// The session stops while the app is locked or in the background; auto-capture pauses under
/// dialogs and alerts and while the scene is inactive; the screen stays awake only for 2 minutes
/// after opening the camera or the last capture, then normal auto-lock applies.
struct DocumentCameraScreen: View {
    @Bindable var controller: CameraController
    let pages: CameraPageQueue
    let outlines: [UUID: Quadrilateral]
    /// The host shows an alert over the camera (auto-capture pauses).
    let isAlertPresented: Bool
    let onCancel: () -> Void
    let onDone: () -> Void
    /// Removes one photo (a `CameraPageQueue.Shot` id).
    let onDelete: (UUID) -> Void
    let onAlbumError: (Int) -> Void

    @Environment(AppServices.self) private var services

    @Environment(AppLockManager.self) private var lock
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverEnabled

    @AppStorage("autoCapture") private var autoCapture = false
    @State private var isStylePresented = false
    @State private var albumRecipe = ScanPreferences.defaultRecipe
    @AppStorage("cameraFlash") private var flashMode: CameraFlashMode = .auto
    @State private var flashOpacity = 0.0
    @State private var showsCapturedHint = false
    @State private var capturedHintTask: Task<Void, Never>?
    @State private var isCancelDialogPresented = false
    @State private var isPagesSheetPresented = false
    @State private var selectedShotID: UUID?
    @State private var isAlbumPresented = false
    @State private var albumSelection: [PhotosPickerItem] = []
    @State private var pendingAlbumSelection: [PhotosPickerItem] = []
    @State private var albumTask: Task<Void, Never>?
    @State private var albumProgress: Int = 0
    @State private var albumTotal: Int = 0
    /// Finish Scanning was tapped in the pages sheet: Done runs once the sheet has closed.
    @State private var finishesAfterPagesSheet = false
    /// The photo the Undo button would remove (for 3 s after it was added).
    @State private var undoableShotID: UUID?
    @State private var undoTask: Task<Void, Never>?
    @State private var undoCount = 0
    @State private var detectionAnnouncementTask: Task<Void, Never>?
    /// The last detection state spoken. False at first: the camera opens with nothing detected,
    /// so there is nothing to say.
    @State private var announcedDocument = false

    /// Detection must stay unchanged this long before VoiceOver hears about it, so flickering
    /// frames and the brief gap while pages are swapped (longer than `CameraController.rearmGap`)
    /// don't chatter.
    private static let detectionAnnouncementDelay: Duration = .milliseconds(800)

    /// Restarts the awake window: each capture, and the camera being allowed again.
    private struct AwakeKey: Equatable {
        let captureCount: Int
        let isCameraAllowed: Bool
    }

    /// Screen stays on this long after opening the camera or the last capture; then normal
    /// auto-lock applies.
    private static let awakeWindow: Duration = .seconds(120)

    /// The camera may run: the app is unlocked and not in the background.
    private var isCameraAllowed: Bool { !lock.isLocked && scenePhase != .background }

    private var isAutoCapturePaused: Bool {
        !isCameraAllowed || scenePhase != .active || isCancelDialogPresented || isAlertPresented
            || isStylePresented || isPagesSheetPresented || finishesAfterPagesSheet || isAlbumPresented || !pendingAlbumSelection.isEmpty || albumTask != nil
    }

    /// The photo Undo would remove: the one just taken, while it is still in the session (it may
    /// have been deleted in the Scanned Pages sheet).
    private var undoableShot: UUID? {
        guard let id = undoableShotID, pages.shots.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.07, blue: 0.095).ignoresSafeArea()
            switch controller.status {
            case .denied:
                CameraPermissionView(onClose: onCancel)
            case .failed:
                CameraUnavailableView(onClose: onCancel)
            case .idle, .starting, .running:
                camera
            }
        }
        .preferredColorScheme(.dark)
        .task {
            controller.setAutoCaptureEnabled(autoCapture)
            controller.flashMode = flashMode
            if isCameraAllowed { await controller.start() }
        }
        .onChange(of: isCameraAllowed) { _, allowed in
            // start() resumes from .idle (which stop() sets) and retries after .failed.
            if allowed { Task { await controller.start() } } else { controller.stop() }
        }
        .onChange(of: isAutoCapturePaused, initial: true) { _, paused in
            controller.setAutoCapturePaused(paused)
        }
        .task(id: AwakeKey(captureCount: controller.captureCount, isCameraAllowed: isCameraAllowed)) {
            guard isCameraAllowed else {
                UIApplication.shared.isIdleTimerDisabled = false
                return
            }
            UIApplication.shared.isIdleTimerDisabled = true
            do { try await Task.sleep(for: Self.awakeWindow) } catch { return }
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            capturedHintTask?.cancel()
            albumTask?.cancel()
            pendingAlbumSelection.removeAll()
            undoTask?.cancel()
            detectionAnnouncementTask?.cancel()
            controller.stop()
        }
        .onChange(of: autoCapture) { _, enabled in controller.setAutoCaptureEnabled(enabled) }
        .onChange(of: flashMode) { _, mode in controller.flashMode = mode }
        .onChange(of: controller.captureCount) { didCapture() }
        .onChange(of: pages.lastAddedID) { _, id in
            guard let id else { return }
            undoableShotID = id
            undoTask?.cancel()
            undoTask = Task {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                undoableShotID = nil
            }
        }
        .onChange(of: pages.count) { _, count in
            if count == 0 { isPagesSheetPresented = false }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: undoCount)
        .onChange(of: controller.liveDetection != nil) { scheduleDetectionAnnouncement() }
        .onChange(of: controller.interruption) { _, new in
            if let message = new?.message { announce(message, interrupting: true) }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: controller.captureCount)
        .modifier(DiscardScanConfirmation(isPresented: $isCancelDialogPresented, count: pages.count,
                                          resumeTitle: "Keep Scanning", onDiscard: onCancel))
        // An opaque background keeps the live feed from showing through the pages sheet.
        // Finish Scanning only closes the sheet; Done runs from onDismiss, once the sheet is gone,
        // so the screen is never replaced while its sheet is still up.
        .sheet(isPresented: $isPagesSheetPresented, onDismiss: finishAfterPagesSheetIfRequested) {
            CapturedPagesSheet(
                pages: pages,
                initialShotID: selectedShotID,
                canFinish: canFinish,
                onDelete: onDelete,
                onFinish: requestFinishFromPagesSheet
            )
            .presentationDetents([.large])
            .presentationBackground(Color(uiColor: .systemGroupedBackground))
        }
        .sheet(isPresented: $isAlbumPresented, onDismiss: importAlbumSelection) {
            PhotoSelectionView(
                recipe: $albumRecipe,
                selection: $albumSelection,
                onCancel: { isAlbumPresented = false },
                onAdd: {
                    pendingAlbumSelection = albumSelection
                    isAlbumPresented = false
                }
            )
        }
    }

    private var camera: some View {
        GeometryReader { geo in
            if geo.size.width > geo.size.height {
                HStack(spacing: 16) {
                    viewfinder
                    ScrollView {
                        VStack(spacing: 6) {
                            topBar
                            hintRow
                            captureOptions
                            qualityControl(stacked: true)
                            captureSummary
                            bottomBar
                        }
                    }
                    .frame(width: min(geo.size.width * 0.43, 340))
                }
                .padding(.horizontal, 14)
            } else if dynamicTypeSize.isAccessibilitySize {
                ScrollView {
                    VStack(spacing: 8) {
                        topBar
                        viewfinder.frame(height: geo.size.height * 0.40)
                        hintRow
                        captureOptions
                        qualityControl(stacked: true)
                        captureSummary
                        bottomBar
                    }
                    .padding(.horizontal, 16)
                }
            } else {
                VStack(spacing: 5) {
                    topBar
                    viewfinder
                        .overlay(alignment: .top) { captureOptions.padding(.horizontal, 10).padding(.top, 5) }
                        .overlay(alignment: .bottom) {
                            hintRow
                                .padding(.horizontal, 14)
                                .background(.black.opacity(0.78), in: Capsule())
                                .padding(.bottom, 6)
                        }
                    VStack(spacing: 5) {
                        qualityControl(stacked: false)
                        captureSummary
                        bottomBar
                    }.padding(.horizontal, 16)
                }
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: Viewfinder

    private var viewfinder: some View {
        GeometryReader { geo in
            let sensor = controller.orientation.uprightSize(forSensorSize: controller.sensorSize)
            let size = CameraOverlayGeometry.fittedSize(imageSize: sensor, in: geo.size)
            Color.black
                // These overlays receive exactly the same frame. Letterboxing around the card is
                // outside both the AVCaptureVideoPreviewLayer and the live detector's coordinates.
                .overlay { preview.clipped() }
                .overlay { LiveQuadOverlay(detection: controller.liveDetection) }
                .overlay {
                    if controller.interruption?.message != nil {
                        Color.black.opacity(0.6).overlay {
                            Image(systemName: "video.slash.fill").font(.largeTitle).foregroundStyle(.white)
                        }
                    } else if controller.status != .running {
                        ProgressView().controlSize(.large).tint(.white)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Camera viewfinder"))
                .accessibilityValue(viewfinderValue)
                .accessibilityIdentifier("camera.viewfinder")
                .overlay {
                    Color.white.opacity(flashOpacity).allowsHitTesting(false).accessibilityHidden(true)
                }
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    /// The live camera preview; with the DEBUG demo library, the demo still instead.
    @ViewBuilder
    private var preview: some View {
        #if DEBUG
        if let demoFeed = controller.demoFeed {
            if let still = demoFeed.still {
                // Same aspect as the viewfinder (the demo sensor size), filled like the preview layer.
                Image(decorative: still, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Color.black
            }
        } else {
            cameraPreview
        }
        #else
        cameraPreview
        #endif
    }

    private var cameraPreview: some View {
        CameraPreviewView(
            session: controller.session,
            isRunning: controller.status == .running,
            onOrientationChange: { controller.setOrientation($0) },
            isShutterEnabled: canPressShutter,
            captureCountWhenReady: { canPressShutter ? controller.captureCount : nil },
            onHardwareShutter: requestManualPhoto
        )
    }

    private var viewfinderValue: Text {
        if let message = controller.interruption?.message { return Text(message) }
        return Text(controller.liveDetection == nil ? "No document detected" : "Document detected")
    }

    private var hintText: Text? {
        // Already localized (`CameraInterruption.message`).
        if let message = controller.interruption?.message { return Text(message) }
        if showsCapturedHint { return Text("Captured") }
        guard controller.status == .running else { return nil }
        guard let detection = controller.liveDetection else {
            if hasHardwareShutter && !controller.isAutoCaptureEnabled { return Text("对准文稿，按快门或音量键拍摄") }
            return Text("Point the camera at a document")
        }
        if controller.isAutoCaptureEnabled && controller.isAwaitingNextPage { return Text("换下一页，或按快门拍摄") }
        if detection.isTooSmall { return Text("Move closer") }
        if !controller.isAutoCaptureEnabled { return Text("边界已识别，按快门拍摄") }
        return Text("Hold steady…")
    }

    private var hintRow: some View {
        HStack(spacing: 8) {
            if albumTask != nil {
                ProgressView()
                Text("正在加入 \(albumProgress)/\(albumTotal)")
                    .font(.subheadline).monospacedDigit()
                Spacer(minLength: 0)
                Button("停止导入") { albumTask?.cancel() }
                    .frame(minHeight: 44)
            } else {
                if controller.interruption?.message == nil, undoableShot != nil {
                    Button(action: undo) {
                        Label("Undo", systemImage: "arrow.uturn.backward")
                            .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                    }
                    .accessibilityLabel(Text("Undo last photo"))
                    .accessibilityIdentifier("camera.undo")
                } else {
                    if hintText != nil {
                        Circle()
                            .fill(controller.liveDetection == nil || controller.interruption != nil ? Color.secondary : Color.mint)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                    }
                    (hintText ?? Text(verbatim: " "))
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .accessibilityIdentifier("camera.hint")
                }
            }
        }
        .frame(minHeight: 42)
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button(action: cancel) {
                Image(systemName: "xmark").font(.body.weight(.medium))
                    .frame(width: 34, height: 34)
                    .background(Color(uiColor: .secondarySystemBackground), in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(Text("Cancel"))
            .accessibilityIdentifier("camera.cancel")
            Spacer(minLength: 0)
            Text("Scan a Document")
                .font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button { flashMode = flashMode.next } label: {
                Image(systemName: flashMode.systemImage).font(.body.weight(.medium))
                    .frame(width: 34, height: 34)
                    .background(Color(uiColor: .secondarySystemBackground), in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(Text("Flash"))
            .accessibilityValue(Text(flashMode.accessibilityValue))
            .accessibilityIdentifier("camera.flash")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
    }

    private var captureOptions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
        return layout {
            autoCaptureToggle
                .padding(.horizontal, 12)
                .background(.black.opacity(0.73), in: Capsule())
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 4) }
            ScanStyleButton(recipe: $controller.captureRecipe, forCamera: true) { isStylePresented = $0 }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .background(.black.opacity(0.73), in: Capsule())
        }
    }

    private var autoCaptureToggle: some View {
        Button {
            let enabled = !autoCapture
            controller.setAutoCaptureEnabled(enabled)
            autoCapture = enabled
        } label: {
            HStack(spacing: 5) {
                Image(systemName: autoCapture ? "viewfinder.circle.fill" : "timer").foregroundStyle(.mint)
                Text(autoCapture ? "自动拍摄" : "手动拍摄").font(.subheadline.weight(.semibold))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("识别边界后自动拍摄")
        .accessibilityValue(autoCapture ? Text("已开启") : Text("已关闭"))
        .accessibilityAddTraits(.isToggle)
        .accessibilityHint(Text("Takes the photo automatically when the document is held steady."))
        .accessibilityIdentifier("camera.auto")
    }

    private func qualityControl(stacked: Bool) -> some View {
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text(pages.count > 0 ? "下张清晰度" : "扫描清晰度").font(.subheadline.weight(.semibold))
            HStack(spacing: 2) {
                ForEach(ScanQuality.allCases, id: \.self) { quality in
                    let selected = quality == controller.captureRecipe.captureQuality
                    Button { controller.captureRecipe.captureQuality = quality } label: {
                        Text(quality.title)
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.black : Color.primary)
                            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 36)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.mint)
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue("最长边 \(String(quality.maxPixelDimension)) 像素")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityHint("从下一张开始应用，已拍页面保持原清晰度")
                    .accessibilityIdentifier("camera.quality.\(quality.rawValue)")
                }
            }
            .padding(.horizontal, 4)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 11))
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            Button {
                albumRecipe = controller.captureRecipe
                albumSelection.removeAll()
                isAlbumPresented = true
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "photo.on.rectangle").font(.title3)
                    Text("相册").font(.caption)
                }
                .frame(minWidth: 60, minHeight: 58)
            }
            .buttonStyle(.plain)
            .disabled(controller.capturesInFlight > 0 || albumTask != nil)
            .accessibilityIdentifier("camera.photos")
            .frame(maxWidth: .infinity)
            ShutterButton(
                progress: controller.autoCaptureProgress,
                isEnabled: canPressShutter,
                action: requestManualPhoto
            )
            .accessibilityHint(hasHardwareShutter ? Text("也可以按音量键拍摄。") : Text(verbatim: ""))
            Button(action: onDone) {
                HStack(spacing: 3) {
                    Text("调整 \(pages.count + controller.capturesInFlight) 页").lineLimit(1).minimumScaleFactor(0.75)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .frame(minWidth: 44, minHeight: 44)
                .background(Color(red: 0.37, green: 0.33, blue: 0.9), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canFinish)
            .opacity(canFinish ? 1 : 0.45)
            .accessibilityHint("完成本批拍摄并检查扫描页")
            .accessibilityIdentifier("camera.done")
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 7)
    }

    private var captureSummary: some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if let shot = pages.shots.last {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 5) {
                            ForEach(Array(pages.shots.enumerated()), id: \.element.id) { index, item in
                                recentPhoto(item, number: index + 1, latest: item.id == shot.id)
                                    .id(item.id)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: shot.id, initial: true) { _, id in proxy.scrollTo(id, anchor: .trailing) }
                }
                .frame(width: pages.count > 1 ? 93 : 44, height: 50)
                .disabled(albumTask != nil)
                CameraSizeReadout(pages: pages, outlines: outlines, sourceByteCount: shot.sourceByteCount)
            } else {
                Text("原图保留，拍后可调整边界")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
            thumbnail
        }
        .buttonStyle(.plain)
    }

    private func recentPhoto(_ shot: CameraPageQueue.Shot, number: Int, latest: Bool) -> some View {
        Button {
            selectedShotID = shot.id
            isPagesSheetPresented = true
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.13))
                if let image = shot.thumbnail {
                    Image(decorative: image, scale: 1).resizable().scaledToFit().padding(2)
                } else if shot.isStaging {
                    ProgressView()
                } else {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            .frame(width: 44, height: 50)
            .overlay(alignment: .bottomTrailing) {
                Text(verbatim: String(number)).font(.caption2.bold().monospacedDigit())
                    .padding(.horizontal, 4).background(.black.opacity(0.8), in: Capsule()).padding(2)
            }
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(latest ? Color.mint : .clear, lineWidth: 1.5) }
        }
        .accessibilityLabel("查看第 \(number) 页原图")
        .accessibilityIdentifier("camera.recent.\(number)")
    }

    private var thumbnail: some View {
        Button {
            selectedShotID = nil
            isPagesSheetPresented = true
        } label: {
            HStack(spacing: 4) {
                if pages.count > 0 {
                    Text("查看 \(pages.count) 页").monospacedDigit()
                } else {
                    Text("已拍 0 页")
                }
                Image(systemName: "chevron.right").font(.caption2)
            }
            .font(.caption.weight(.medium))
            .frame(minWidth: 60, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(pages.count == 0 || albumTask != nil)
        .accessibilityLabel(Text("Scanned Pages"))
        .accessibilityValue(Text("\(pages.count) pages"))
        .accessibilityHint(Text("Shows the pages taken so far."))
        .accessibilityIdentifier("camera.thumbnail")
    }

    // MARK: Actions

    private var hasHardwareShutter: Bool {
        guard #available(iOS 17.2, *) else { return false }
        #if DEBUG
        if controller.demoFeed != nil { return false }
        #endif
        return true
    }

    private var canPressShutter: Bool { controller.isCaptureAvailable && !isAutoCapturePaused }

    private func requestManualPhoto() {
        guard canPressShutter else { return }
        controller.takePhoto()
    }

    /// Done waits for any photo already requested; an album import keeps its own progress controls.
    private var canFinish: Bool {
        (pages.count > 0 || controller.capturesInFlight > 0) && albumTask == nil
    }

    /// Called after the picker closes. The live camera and ordered selection feed the same
    /// staging queue. Reading one original at a time also keeps cloud-backed Photos responsive.
    private func importAlbumSelection() {
        let items = pendingAlbumSelection
        pendingAlbumSelection.removeAll()
        albumSelection.removeAll()
        guard !items.isEmpty else { return }
        albumTotal = items.count
        albumProgress = 0
        let recipe = albumRecipe
        albumTask = Task { @MainActor in
            var failures = 0
            for (index, item) in items.enumerated() {
                guard !Task.isCancelled else { break }
                albumProgress = index + 1
                do {
                    let data = try await ImportItem.photo(item, ordinal: index + 1).loadData()
                    guard !Task.isCancelled else { break }
                    pages.add(data, processor: services.processor, isCameraPhoto: false, recipe: recipe)
                } catch {
                    if !Task.isCancelled { failures += 1 }
                }
            }
            let cancelled = Task.isCancelled
            albumTask = nil
            if failures > 0 && !cancelled { onAlbumError(failures) }
        }
    }

    private func cancel() {
        if pages.count > 0 { isCancelDialogPresented = true } else { onCancel() }
    }

    /// Finish Scanning in the pages sheet: closes the sheet; `finishAfterPagesSheetIfRequested`
    /// ends shooting once it is gone (auto-capture stays paused until then).
    private func requestFinishFromPagesSheet() {
        finishesAfterPagesSheet = true
        isPagesSheetPresented = false
    }

    /// The pages sheet's `onDismiss`: runs Done if Finish Scanning closed it.
    private func finishAfterPagesSheetIfRequested() {
        guard finishesAfterPagesSheet else { return }
        finishesAfterPagesSheet = false
        if canFinish { onDone() }
    }

    /// Removes the photo just taken. The auto-capture state is left alone: while the sheet is still
    /// in view, `isAwaitingNextPage` keeps it from being shot again automatically, and the user
    /// retakes it with the shutter.
    private func undo() {
        guard let id = undoableShot else { return }
        undoTask?.cancel()
        undoableShotID = nil
        onDelete(id)
        undoCount += 1
    }

    /// Speaks a detection change once it has settled (VoiceOver only).
    private func scheduleDetectionAnnouncement() {
        guard isVoiceOverEnabled else { return }
        detectionAnnouncementTask?.cancel()
        detectionAnnouncementTask = Task {
            try? await Task.sleep(for: Self.detectionAnnouncementDelay)
            guard !Task.isCancelled, controller.status == .running else { return }
            // The settled state at fire time: true → false → true within the delay says nothing.
            let hasDocument = controller.liveDetection != nil
            guard hasDocument != announcedDocument else { return }
            announcedDocument = hasDocument
            if hasDocument {
                announce(String(localized: "Document detected"), interrupting: false)
            } else {
                announce(String(localized: "No document detected"), interrupting: false)
            }
        }
    }

    private func announce(_ text: String, interrupting: Bool) {
        var message = AttributedString(text)
        message.accessibilitySpeechAnnouncementPriority = interrupting ? .high : .default
        AccessibilityNotification.Announcement(message).post()
    }

    private func didCapture() {
        // Auto-capture and shutter taps alike; high priority so a detection change right after
        // can't cut it off.
        if isVoiceOverEnabled { announce(String(localized: "Captured"), interrupting: true) }
        flashOpacity = 0.85
        Task {
            try? await Task.sleep(for: .milliseconds(40))
            withAnimation(.easeOut(duration: 0.3)) { flashOpacity = 0 }
        }
        capturedHintTask?.cancel()
        showsCapturedHint = true
        capturedHintTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            showsCapturedHint = false
        }
    }
}
