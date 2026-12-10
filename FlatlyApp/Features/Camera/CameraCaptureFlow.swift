import SwiftUI
import FlatlyCore

/// Stages original photos while shooting and enters the editable batch when Done is tapped.
struct CameraCaptureFlow: View {
    let targetDocument: ScanDocument?
    let onFinished: (ScanDocument?) -> Void

    private enum Phase {
        case capturing
        case reviewing
    }

    @Environment(AppServices.self) private var services
    @State private var draft = CaptureReviewDraft()
    @AppStorage("scanQuality") private var scanQuality: ScanQuality = .standard
    @State private var batchQuality: ScanQuality = .standard
    // Evaluated on every init of this view; CameraController.init is cheap (pipeline is lazy).
    @State private var controller = CameraController()
    @State private var pages = CameraPageQueue()
    @State private var phase: Phase = .capturing
    @State private var alert: CaptureAlert?
    @State private var isFinished = false

    var body: some View {
        ZStack { content }
            .interactiveDismissDisabled()
            .onAppear {
                controller.onError = { error in
                    alert = CaptureAlert(title: String(localized: "Camera Error"), message: error.localizedDescription, result: nil)
                }
            }
            .onDisappear {
                // Dismissed by the presenter while capturing: drop the staged photos.
                guard !isFinished else { return }
                controller.onPhoto = nil
                draft.discard(pages, processor: services.processor)
                finish(nil)
            }
            .alert(
                alert?.title ?? "",
                isPresented: Binding(get: { alert != nil }, set: { if !$0 { dismissAlert() } }),
                presenting: alert
            ) { _ in
                Button("OK") { dismissAlert() }
                    .accessibilityIdentifier("camera.alert.ok")
            } message: { alert in
                Text(alert.message)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .capturing:
            DocumentCameraScreen(
                controller: controller,
                pages: pages,
                isAlertPresented: alert != nil,
                onCancel: {
                    // A photo still in flight would be staged after the discard and orphaned.
                    controller.onPhoto = nil
                    draft.discard(pages, processor: services.processor)
                    finish(nil)
                },
                onDone: {
                    controller.finishAfterCurrentPhoto {
                        guard !isFinished, pages.count > 0 else { return }
                        controller.onPhoto = nil
                        controller.stop()
                        batchQuality = scanQuality
                        phase = .reviewing
                    }
                },
                onDelete: { id in pages.remove(id, processor: services.processor) },
                onAlbumError: { failed in
                    alert = CaptureAlert(title: "相册导入", message: "有 \(failed) 张照片无法读取。已加入的页面仍保留在本批中。", result: nil)
                }
            )
            .onAppear {
                let pages = pages
                let processor = services.processor
                controller.onPhoto = { data in pages.add(data, processor: processor) }
            }
        case .reviewing:
            CaptureBatchReview(pages: pages, draft: draft, quality: batchQuality, targetDocument: targetDocument,
                               returnToCamera: { phase = .capturing }, onCancel: {
                draft.discard(pages, processor: services.processor)
                finish(nil)
            }, onSaved: { document in
                Haptics.success()
                finish(document)
            })
        }
    }

    private func dismissAlert() { alert = nil }

    /// Calls `onFinished` exactly once.
    private func finish(_ document: ScanDocument?) {
        guard !isFinished else { return }
        isFinished = true
        onFinished(document)
    }
}

/// Outside the review view so returning to the camera keeps edits keyed to the same shots.
@MainActor
@Observable
final class CaptureReviewDraft {
    var selection: UUID?
    var outlines: [UUID: Quadrilateral] = [:]
    var error: String?
    private(set) var savingPage: Int?
    private(set) var stopAfterCurrentPage = false
    private var closed = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    @discardableResult
    func save(_ pages: CameraPageQueue, quality: ScanQuality, services: AppServices,
              target: ScanDocument?, onSaved: @escaping (ScanDocument) -> Void) -> Task<Void, Never>? {
        guard !closed, savingPage == nil, pages.count > 0 else { return nil }
        let order = pages.shots.map(\.id)
        let outlines = outlines
        savingPage = 1
        error = nil
        saveTask = Task {
            defer {
                savingPage = nil
                saveTask = nil
                stopAfterCurrentPage = false
            }
            var prepared: [ScanProcessor.PreparedPage] = []
            for (index, shotID) in order.enumerated() {
                guard !Task.isCancelled else { return }
                savingPage = index + 1
                do {
                    guard let page = await pages.page(for: shotID) else { throw CameraError.noPhotoData }
                    try Task.checkCancellation()
                    let quad = outlines[shotID] ?? page.detection.quad
                    prepared.append(try await services.processor.finishImport(pageID: page.id, quad: quad, recipe: quality.scanRecipe))
                } catch {
                    guard !Task.isCancelled else { return }
                    selection = shotID
                    self.error = "第 \(index + 1) 页保存失败。请重试，或移除此页后保存其余页面。\n\(error.localizedDescription)"
                    return
                }
                if stopAfterCurrentPage {
                    for remainingID in order.dropFirst(index + 1) {
                        pages.remove(remainingID, processor: services.processor)
                    }
                    break
                }
            }
            guard !Task.isCancelled, !closed else { return }
            // Publish the requested pages together. A failed batch can safely render again.
            closed = true
            onSaved(services.assembler.append(prepared, to: target).document)
        }
        return saveTask
    }

    func requestStopAfterCurrentPage() {
        guard savingPage != nil, !closed else { return }
        stopAfterCurrentPage = true
    }

    func discard(_ pages: CameraPageQueue, processor: ScanProcessor) {
        guard !closed else { return }
        closed = true
        let work = saveTask
        work?.cancel()
        Task {
            // A full-resolution correction may already be writing a page. Wait before removing it.
            await work?.value
            pages.discardAll(processor: processor)
        }
    }
}

/// Once shooting ends every page, including a reliable detection, is available on the same
/// editable canvas. Only the selected source (or its flattened preview) is decoded for display.
struct CaptureBatchReview: View {
    let pages: CameraPageQueue
    @Bindable var draft: CaptureReviewDraft
    let quality: ScanQuality
    let targetDocument: ScanDocument?
    var returnToCamera: (() -> Void)?
    let onCancel: () -> Void
    let onSaved: (ScanDocument) -> Void

    @Environment(AppServices.self) private var services
    @State private var preview = false
    @State private var deleting = false
    @State private var discarding = false

    private var index: Int {
        pages.shots.firstIndex { $0.id == draft.selection } ?? 0
    }

    var body: some View {
        NavigationStack {
            Group {
                if let number = draft.savingPage {
                    savingProgress(pageNumber: number)
                } else if pages.shots.indices.contains(index) {
                    // GeometryReader can lay out one last frame after discard emptied the queue.
                    let position = index
                    let shotID = pages.shots[position].id
                    GeometryReader { geometry in
                        if geometry.size.width > geometry.size.height && geometry.size.height < 480 {
                            HStack(spacing: 0) {
                                pageCanvas(shotID, position: position)
                                ScrollView { controls(shotID) }.frame(width: min(geometry.size.width * 0.37, 280))
                            }
                        } else {
                            VStack(spacing: 0) {
                                pageCanvas(shotID, position: position)
                                controls(shotID)
                            }
                        }
                    }
                }
            }
            .navigationTitle("调整扫描页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if draft.savingPage == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        if let returnToCamera {
                            Button("继续拍摄", action: returnToCamera)
                                .accessibilityIdentifier("scan.review.back")
                        } else {
                            Button("取消") { discarding = true }
                                .accessibilityIdentifier("scan.review.cancel")
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存 \(pages.count) 页") {
                            if let invalid = pages.shots.firstIndex(where: { draft.outlines[$0.id]?.isValidCrop == false }) {
                                draft.selection = pages.shots[invalid].id
                                preview = false
                                draft.error = "请先调整第 \(invalid + 1) 页的边界，或使用「重置边界」。"
                                return
                            }
                            draft.save(pages, quality: quality, services: services, target: targetDocument, onSaved: onSaved)
                        }
                        .accessibilityIdentifier("scan.review.save")
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled()
        .modifier(DiscardScanConfirmation(isPresented: $discarding, count: pages.count,
                                          resumeTitle: "Keep Editing", onDiscard: onCancel))
        .confirmationDialog("移除当前扫描页？", isPresented: $deleting, titleVisibility: .visible) {
            Button("移除此页", role: .destructive) { removeSelection() }
            Button("取消", role: .cancel) {}
        }
        .alert("无法保存扫描页", isPresented: Binding(get: { draft.error != nil }, set: { if !$0 { draft.error = nil } })) {
            Button("好") { draft.error = nil }
        } message: { Text(draft.error ?? "") }
    }

    private func savingProgress(pageNumber: Int) -> CaptureProgressView {
        let count = pages.count
        let fraction = Double(pageNumber - 1) / Double(max(1, count))
        if draft.stopAfterCurrentPage {
            return CaptureProgressView(title: Text("正在完成第 \(pageNumber) 页，之后停止"), fraction: fraction)
        }
        let title = Text("正在保存第 \(pageNumber) 页，共 \(count) 页")
        if returnToCamera == nil && pageNumber < count {
            return CaptureProgressView(title: title, fraction: fraction, onStop: { draft.requestStopAfterCurrentPage() })
        }
        return CaptureProgressView(title: title, fraction: fraction)
    }

    private func pageCanvas(_ shotID: UUID, position: Int) -> some View {
        CaptureReviewPage(pages: pages, shotID: shotID, index: position, outline: $draft.outlines[shotID],
                          preview: preview, systemScan: returnToCamera == nil, quality: quality)
            .id(shotID)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
    }

    private func controls(_ shotID: UUID) -> some View {
        VStack(spacing: 6) {
            Picker("页面显示", selection: $preview) {
                Text("调整边界").tag(false)
                Text("成品预览").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("scan.review.mode")
            HStack {
                Button {
                    move(by: -1)
                } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .disabled(index == 0)
                    .accessibilityLabel("上一页")
                    .accessibilityIdentifier("scan.review.previous")
                Text("第 \(index + 1) / \(pages.count) 页").font(.subheadline.monospacedDigit())
                    .accessibilityIdentifier("scan.review.position")
                Button {
                    move(by: 1)
                } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .disabled(index + 1 >= pages.count)
                    .accessibilityLabel("下一页")
                    .accessibilityIdentifier("scan.review.next")
                Spacer(minLength: 0)
                Button(role: .destructive) {
                    if pages.count == 1 { discarding = true } else { deleting = true }
                } label: { Image(systemName: "trash").frame(width: 44, height: 44) }
                    .accessibilityLabel("删除当前页")
                    .accessibilityIdentifier("scan.review.delete")
            }
            if pages.count > 1 {
                CapturePageStrip(pages: pages, selection: shotID, identifierPrefix: "scan.review.page") {
                    draft.selection = $0
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color(.systemBackground))
    }

    private func move(by delta: Int) {
        let next = index + delta
        guard pages.shots.indices.contains(next) else { return }
        draft.selection = pages.shots[next].id
    }

    private func removeSelection() {
        let position = index
        guard pages.shots.indices.contains(position), pages.count > 1 else { return }
        let id = pages.shots[position].id
        pages.remove(id, processor: services.processor)
        draft.outlines[id] = nil
        draft.selection = pages.shots[min(position, pages.count - 1)].id
    }
}

/// Wait for the confirmation sheet to leave before closing its full-screen camera parent.
struct DiscardScanConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    let count: Int
    let resumeTitle: LocalizedStringKey
    let onDiscard: () -> Void
    @State private var confirmed = false
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented, onDismiss: {
            guard confirmed else { return }
            confirmed = false
            onDiscard()
        }) {
            VStack(spacing: 14) {
                Text("Discard Scanned Pages?").font(.title3.bold())
                Text("本次拍摄的 \(count) 页和调整记录将被删除。")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button(role: .destructive) {
                    confirmed = true
                    isPresented = false
                } label: {
                    Text("Discard All Pages").frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("scan.discard.confirm")
                Button { isPresented = false } label: {
                    Text(resumeTitle).frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("scan.discard.continue")
            }
            .controlSize(.large)
            .multilineTextAlignment(.center)
            .padding(20)
            .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(292), .large])
            .presentationDragIndicator(.visible)
        }
    }
}

private struct CaptureReviewPage: View {
    let pages: CameraPageQueue
    let shotID: UUID
    let index: Int
    @Binding var outline: Quadrilateral?
    let preview: Bool
    let systemScan: Bool
    let quality: ScanQuality

    @Environment(AppServices.self) private var services
    @State private var page: CameraPageQueue.Page?
    @State private var source: CGImage?
    @State private var problem: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if let page, let source {
                let quad = outline ?? page.detection.quad
                if preview && quad.isValidCrop {
                    CaptureProofImage(source: source, focalLength35mm: page.focalLength35mm,
                                      quad: quad, number: index + 1, quality: quality)
                        .id(quad)
                } else {
                    VStack(spacing: 0) {
                        CornerAdjustCanvas(image: source, quad: Binding(get: { outline ?? page.detection.quad },
                                                                        set: { outline = $0 }))
                        Text(instruction(for: page, quad: quad))
                            .font(.footnote).foregroundStyle(quad.isValidCrop ? Color.secondary : .red)
                            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 18) {
                            Button("重置边界") { outline = nil }
                                .disabled(quad == page.detection.quad)
                                .accessibilityIdentifier("scan.review.reset")
                            Button("保留整张") { outline = .fullFrame }
                                .disabled(quad == .fullFrame)
                                .accessibilityIdentifier("scan.review.fullFrame")
                        }
                        .font(.subheadline).frame(minHeight: 44)
                    }
                }
            } else if let problem {
                ContentUnavailableView {
                    Label("无法读取此页", systemImage: "photo.badge.exclamationmark")
                } description: { Text(problem) } actions: {
                    Button("重新载入") { retry += 1 }
                }
            } else {
                ProgressView("正在载入第 \(index + 1) 页")
            }
        }
        .task(id: retry) {
            problem = nil
            do {
                guard let current = await pages.page(for: shotID) else { throw CameraError.noPhotoData }
                try Task.checkCancellation()
                let source = try await services.processor.loadImage(pageID: current.id, kind: .source,
                                                                   maxDimension: ScanProcessor.reviewMaxDimension)
                try Task.checkCancellation()
                page = current
                self.source = source
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private func instruction(for page: CameraPageQueue.Page, quad: Quadrilateral) -> String {
        if !quad.isValidCrop { return String(localized: "边界交叉或过窄，请调整裁边点或重置边界。") }
        if quad.hasExtraPoints { return String(localized: "将裁边点拖到折痕与纸边相交的位置，再查看成品预览。") }
        if systemScan { return "拖动角点可微调系统扫描保留的页面范围。" }
        if page.detection.source == .fullFrame { return "未检测到纸张边缘，请把角点拖到纸张四角。" }
        return "拖动角点或边线，调整纸张范围。"
    }
}

private struct CaptureProofImage: View {
    let source: CGImage
    let focalLength35mm: Double?
    let quad: Quadrilateral
    let number: Int
    let quality: ScanQuality

    @Environment(AppServices.self) private var services
    @State private var image: CGImage?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if let image {
                ZoomableScanImage(image: image, label: "第 \(number) 页成品预览")
                    .accessibilityIdentifier("scan.review.proof")
            } else if let error {
                ContentUnavailableView {
                    Label("无法生成预览", systemImage: "photo")
                } description: { Text(error) } actions: {
                    Button("重试") { retry += 1 }
                }
            } else {
                ProgressView("正在预览裁边")
            }
        }
        .task(id: retry) {
            error = nil
            do {
                let result = try await services.processor.previewScan(source: source, focalLength35mm: focalLength35mm,
                                                                      quad: quad, quality: quality)
                try Task.checkCancellation()
                image = result
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
