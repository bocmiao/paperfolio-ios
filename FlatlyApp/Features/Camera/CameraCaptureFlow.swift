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
                outlines: draft.outlines,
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
                controller.onPhoto = { data, recipe in pages.add(data, processor: processor, recipe: recipe) }
            }
        case .reviewing:
            CaptureBatchReview(pages: pages, draft: draft, quality: controller.captureRecipe.captureQuality ?? .standard, targetDocument: targetDocument,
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
        let recipes = Dictionary(uniqueKeysWithValues: pages.shots.map { ($0.id, $0.recipe) })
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
                    let recipe = recipes[shotID] ?? quality.scanRecipe
                    prepared.append(try await services.processor.finishImport(pageID: page.id, quad: quad, recipe: recipe))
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

/// Every shot keeps its own crop, colour treatment and resolution when moving between
/// the camera, review and export. Publication remains a single operation on the batch.
struct CaptureBatchReview: View {
    let pages: CameraPageQueue
    @Bindable var draft: CaptureReviewDraft
    let quality: ScanQuality
    let targetDocument: ScanDocument?
    var returnToCamera: (() -> Void)?
    let onCancel: () -> Void
    let onSaved: (ScanDocument) -> Void

    private enum Mode: Hashable { case edges, style, proof }

    @Environment(AppServices.self) private var services
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var mode = Mode.edges
    @State private var deleting = false
    @State private var discarding = false
    @State private var exporting = false
    @State private var savedDocument: ScanDocument?
    @State private var naming = false
    @State private var styleName = ""
    @State private var notice: String?
    @State private var presets = ScanPreferences.presets
    @State private var confirmAll = false
    @State private var adjusting = false

    private var index: Int {
        pages.shots.firstIndex { $0.id == draft.selection } ?? 0
    }

    private var currentID: UUID? {
        pages.shots.indices.contains(index) ? pages.shots[index].id : nil
    }

    var body: some View {
        NavigationStack {
            Group {
                if savedDocument != nil {
                    ProgressView("扫描页已保存")
                } else if let number = draft.savingPage {
                    savingProgress(pageNumber: number)
                } else if let id = currentID {
                    review(id, position: index)
                }
            }
            .navigationTitle(mode == .edges ? "调整扫描页" : mode == .style ? "风格与调色" : "成品预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if draft.savingPage == nil && savedDocument == nil {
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
                        Button("保存 \(pages.count) 页") { commit(export: false) }
                            .accessibilityIdentifier("scan.review.save")
                    }
                }
            }
        }
        .interactiveDismissDisabled()
        .modifier(DiscardScanConfirmation(isPresented: $discarding, count: pages.count,
                                          resumeTitle: "Keep Editing", onDiscard: onCancel))
        .confirmationDialog("移除当前扫描页？", isPresented: $deleting, titleVisibility: .visible) {
            Button("移除此页", role: .destructive) { removeSelection() }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("将本页风格应用到全部 \(pages.count) 页？", isPresented: $confirmAll, titleVisibility: .visible) {
            Button("应用到全部") { applyToAll() }
            Button("取消", role: .cancel) {}
        } message: { Text("替换滤镜和调色，保留每页的边界与清晰度。") }
        .alert("无法保存扫描页", isPresented: Binding(get: { draft.error != nil }, set: { if !$0 { draft.error = nil } })) {
            Button("好") { draft.error = nil }
        } message: { Text(draft.error ?? "") }
        .alert("保存当前风格", isPresented: $naming) {
            TextField("风格名称（最多 32 个字）", text: $styleName)
                .accessibilityIdentifier("scan.review.styleName")
            Button("取消", role: .cancel) {}
            Button("保存") { saveStyle() }
                .disabled(!(1...32).contains(styleName.trimmingCharacters(in: .whitespacesAndNewlines).count))
        } message: { Text("保存本页的滤镜及调色，同名风格将被更新。") }
        .alert("扫描偏好", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("好") { notice = nil }
        } message: { Text(notice ?? "") }
        .sheet(isPresented: $exporting, onDismiss: {
            guard let document = savedDocument else { return }
            onSaved(document)
        }) {
            if let savedDocument { ExportSheet(document: savedDocument) }
        }
    }

    private func commit(export: Bool) {
        guard savedDocument == nil else { return }
        if let invalid = pages.shots.firstIndex(where: { draft.outlines[$0.id]?.isValidCrop == false }) {
            draft.selection = pages.shots[invalid].id
            mode = .edges
            draft.error = "请先调整第 \(invalid + 1) 页的边界，或使用「重置边界」。"
            return
        }
        draft.save(pages, quality: quality, services: services, target: targetDocument) { document in
            if export {
                savedDocument = document
                exporting = true
            } else {
                onSaved(document)
            }
        }
    }

    private func review(_ id: UUID, position: Int) -> some View {
        GeometryReader { geometry in
            if geometry.size.width > geometry.size.height && geometry.size.height < 480 {
                HStack(spacing: 0) {
                    pageCanvas(id, position: position)
                    ScrollView { modePicker; controls(id) }
                        .frame(width: min(310, max(232, geometry.size.width * 0.4)))
                }
            } else {
                VStack(spacing: 0) {
                    modePicker
                    pageCanvas(id, position: position)
                    if typeSize.isAccessibilitySize || geometry.size.height < 575 {
                        ScrollView { controls(id) }.frame(height: geometry.size.height * 0.42)
                    } else {
                        controls(id)
                    }
                }
            }
        }
    }

    private var modePicker: some View {
        Picker("页面显示", selection: $mode) {
            Text("调整边界").tag(Mode.edges)
            Text("风格").tag(Mode.style)
            Text("成品预览").tag(Mode.proof)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .accessibilityIdentifier("scan.review.mode")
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
                          preview: mode != .edges, allowsComparison: mode == .style,
                          systemScan: returnToCamera == nil, recipe: pages.recipe(for: shotID))
            .id(shotID)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.secondarySystemGroupedBackground))
    }

    private func controls(_ shotID: UUID) -> some View {
        let recipe = pages.recipe(for: shotID)
        return VStack(spacing: 4) {
            HStack(spacing: 1) {
                Button { move(by: -1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .disabled(index == 0)
                    .accessibilityLabel("上一页")
                    .accessibilityIdentifier("scan.review.previous")
                Text("\(index + 1) / \(pages.count)").font(.subheadline.monospacedDigit())
                    .accessibilityLabel("第 \(index + 1) 页，共 \(pages.count) 页")
                    .accessibilityIdentifier("scan.review.position")
                Button { move(by: 1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .disabled(index + 1 >= pages.count)
                    .accessibilityLabel("下一页")
                    .accessibilityIdentifier("scan.review.next")
                Spacer(minLength: 0)
                qualityMenu(shotID, recipe)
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
            if mode == .style {
                styleTools(shotID, recipe)
            } else if mode == .proof {
                outputActions
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(.systemBackground))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func qualityMenu(_ id: UUID, _ recipe: PageRenderRecipe) -> some View {
        Menu {
            Picker("本页清晰度", selection: Binding(
                get: { recipe.captureQuality ?? quality },
                set: { value in
                    var changed = pages.recipe(for: id)
                    changed.captureQuality = value
                    pages.setRecipe(changed, for: id)
                }
            )) {
                ForEach(ScanQuality.allCases, id: \.self) { option in
                    Text("\(option.title) · \(String(option.maxPixelDimension)) px").tag(option)
                }
            }
            if pages.count > 1 {
                Button("将此清晰度应用到全部") {
                    for shot in pages.shots {
                        var other = pages.recipe(for: shot.id)
                        other.captureQuality = recipe.captureQuality ?? quality
                        pages.setRecipe(other, for: shot.id)
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text((recipe.captureQuality ?? quality).title).font(.subheadline.weight(.medium))
                Image(systemName: "chevron.down").font(.caption2)
            }.frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("本页清晰度")
        .accessibilityValue((recipe.captureQuality ?? quality).title)
        .accessibilityIdentifier("scan.review.quality")
    }

    @ViewBuilder
    private func styleTools(_ id: UUID, _ recipe: PageRenderRecipe) -> some View {
        if adjusting {
            CaptureToneTools(recipe: recipe) { pages.setRecipe($0, for: id) }
        } else {
            CaptureStyleStrip(thumb: pages.shots.first(where: { $0.id == id })?.thumbnail,
                              shotID: id, recipe: recipe) { filter in
                var next = pages.recipe(for: id)
                next.filter = filter
                next.adjustments = .none
                pages.setRecipe(next, for: id)
            }
        }
        HStack(spacing: 8) {
            styleMenu(id, recipe)
            Spacer(minLength: 0)
            Button { adjusting.toggle() } label: {
                Label(adjusting ? "滤镜" : "调色", systemImage: adjusting ? "camera.filters" : "slider.horizontal.3")
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("scan.review.adjust")
        }
        .font(.subheadline.weight(.medium))
    }

    private func styleMenu(_ id: UUID, _ recipe: PageRenderRecipe) -> some View {
        Menu {
            if !presets.isEmpty {
                Section("我的风格") {
                    ForEach(presets) { preset in
                        Button(preset.name) {
                            var next = pages.recipe(for: id)
                            next.filter = preset.filter
                            next.adjustments = preset.adjustments
                            pages.setRecipe(next, for: id)
                        }
                    }
                }
            }
            if pages.count > 1 {
                Button("将本页风格应用到全部") { confirmAll = true }
                    .accessibilityIdentifier("scan.review.applyAll")
            }
            Button("保存当前风格") {
                styleName = ""
                naming = true
            }
            .accessibilityIdentifier("scan.review.saveStyle")
            Menu("设为扫描默认") {
                Button("仅风格") { setDefault(recipe, style: true, quality: false) }
                Button("仅清晰度") { setDefault(recipe, style: false, quality: true) }
                Button("风格和清晰度") { setDefault(recipe, style: true, quality: true) }
            }
            .accessibilityIdentifier("scan.review.setDefault")
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "camera.filters")
                Text(ScanPreferences.name(for: recipe)).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .frame(minHeight: 44)
        }
        .accessibilityHint("选择或保存风格，也可设为扫描默认")
        .accessibilityIdentifier("scan.review.styleMenu")
    }

    private func setDefault(_ recipe: PageRenderRecipe, style: Bool, quality: Bool) {
        ScanPreferences.setDefault(recipe, style: style, quality: quality)
        notice = style && quality ? "已设为默认风格和清晰度。" : style ? "已设为默认风格，清晰度不变。" : "已设为默认清晰度，风格不变。"
    }

    private func saveStyle() {
        guard let id = currentID else { return }
        if ScanPreferences.savePreset(name: styleName, recipe: pages.recipe(for: id)) {
            presets = ScanPreferences.presets
            notice = "已保存，可在「我的风格」中使用。"
        } else {
            notice = "无法保存风格，请检查名称后重试。"
        }
    }

    private func applyToAll() {
        guard let id = currentID else { return }
        let style = pages.recipe(for: id)
        for shot in pages.shots {
            var recipe = pages.recipe(for: shot.id)
            recipe.filter = style.filter
            recipe.adjustments = style.adjustments
            pages.setRecipe(recipe, for: shot.id)
        }
    }

    private var outputActions: some View {
        let estimate = pages.estimatedBytes(outlines: draft.outlines)
        let size = ByteCountFormatter.string(fromByteCount: estimate, countStyle: .file)
        return VStack(spacing: 6) {
            HStack {
                Text(ScanPreferences.outputLabel)
                Spacer()
                Text(estimate > 0 ? "本批预计 \(size)" : "正在估算大小")
                    .fontWeight(.medium).monospacedDigit()
                    .accessibilityIdentifier("scan.review.estimate")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            Button { commit(export: true) } label: {
                Label(targetDocument == nil ? "保存并导出" : "保存并导出整份文稿", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .accessibilityIdentifier("scan.review.export")
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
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
    let allowsComparison: Bool
    let systemScan: Bool
    let recipe: PageRenderRecipe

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
                                      quad: quad, number: index + 1, recipe: recipe, allowsComparison: allowsComparison)
                        .id(CaptureProofGeometry(quad: quad, quality: recipe.captureQuality ?? .standard))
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

private struct CaptureProofGeometry: Hashable {
    let quad: Quadrilateral
    let quality: ScanQuality
}

private struct CaptureProofImage: View {
    let source: CGImage
    let focalLength35mm: Double?
    let quad: Quadrilateral
    let number: Int
    let recipe: PageRenderRecipe
    let allowsComparison: Bool

    @Environment(AppServices.self) private var services
    @State private var original: CGImage?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if let original {
                StyledScanProof(original: original, number: number, recipe: recipe, allowsComparison: allowsComparison)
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
                                                                      quad: quad, quality: recipe.captureQuality ?? .standard)
                try Task.checkCancellation()
                original = result
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct StyledScanProof: View {
    let original: CGImage
    let number: Int
    let recipe: PageRenderRecipe
    let allowsComparison: Bool

    @Environment(AppServices.self) private var services
    @State private var styled: CGImage?
    @State private var rendered: PageRenderRecipe?
    @State private var comparing = false
    @State private var failure: String?
    @State private var retry = 0

    private struct Key: Hashable {
        let recipe: PageRenderRecipe
        let retry: Int
    }

    private var isPlain: Bool { recipe.filter == .original && recipe.adjustments == .none }

    var body: some View {
        Group {
            if isPlain {
                proof(original)
            } else if rendered == recipe, let styled, !allowsComparison {
                proof(styled)
            } else if rendered == recipe, let styled {
                ZStack(alignment: .bottomLeading) {
                    if comparing {
                        ScanStyleComparison(original: original, styled: styled)
                    } else {
                        proof(styled)
                    }
                    Button { comparing.toggle() } label: {
                        Label(comparing ? "退出对比" : "滑动对比", systemImage: "rectangle.split.2x1")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .background(.regularMaterial, in: Capsule())
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .accessibilityIdentifier("scan.review.compare")
                }
            } else if let failure {
                ContentUnavailableView {
                    Label("风格预览失败", systemImage: "exclamationmark.triangle")
                } description: { Text(failure) } actions: {
                    Button("重试") { retry += 1 }
                }
            } else {
                ProgressView("正在应用风格")
            }
        }
        .onChange(of: allowsComparison) { _, enabled in
            if !enabled { comparing = false }
        }
        .task(id: Key(recipe: recipe, retry: retry)) {
            failure = nil
            guard !isPlain else {
                comparing = false
                styled = nil
                rendered = nil
                return
            }
            do {
                let image = try await services.processor.previewScanStyle(original, recipe: recipe)
                try Task.checkCancellation()
                styled = image
                rendered = recipe
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func proof(_ image: CGImage) -> some View {
        ZoomableScanImage(image: image, label: "第 \(number) 页成品预览")
            .accessibilityIdentifier("scan.review.proof")
    }
}

private struct ScanStyleComparison: View {
    let original: CGImage
    let styled: CGImage
    @State private var fraction: CGFloat = 0.5

    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width
            let h = geometry.size.height
            let x = w * fraction
            ZStack(alignment: .leading) {
                Image(decorative: styled, scale: 1).resizable().scaledToFit()
                    .frame(width: w, height: h)
                Image(decorative: original, scale: 1).resizable().scaledToFit()
                    .frame(width: w, height: h)
                    .mask(alignment: .leading) { Rectangle().frame(width: x) }
                Rectangle().fill(.white).frame(width: 2, height: h)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .position(x: x, y: h / 2)
                Image(systemName: "arrow.left.and.right").font(.footnote.weight(.bold))
                    .frame(width: 35, height: 35).background(.regularMaterial, in: Circle())
                    .position(x: x, y: h / 2)
                VStack {
                    HStack {
                        Text("原彩")
                        Spacer()
                        Text("处理后")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.black.opacity(0.62), in: Capsule())
                    Spacer()
                }
                .padding(8)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                fraction = min(0.97, max(0.03, value.location.x / max(1, w)))
            })
        }
        .aspectRatio(CGFloat(original.width) / CGFloat(max(1, original.height)), contentMode: .fit)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("scan.review.comparison")
        .accessibilityLabel("左侧为原彩，右侧为处理后")
        .accessibilityValue("原彩占 \(Int(fraction * 100))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: fraction = min(0.97, fraction + 0.1)
            case .decrement: fraction = max(0.03, fraction - 0.1)
            @unknown default: break
            }
        }
    }
}

/// Derive all small tiles from one staged thumbnail. The selected full-page proof
/// above uses the edited boundary and is never generated from a thumbnail.
private struct CaptureStyleStrip: View {
    let thumb: CGImage?
    let shotID: UUID
    let recipe: PageRenderRecipe
    let select: (ScanFilter) -> Void

    @Environment(AppServices.self) private var services
    @State private var samples: [ScanFilter: CGImage] = [:]

    private struct SourceKey: Hashable {
        let id: UUID
        let ready: Bool
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(ScanFilter.allCases, id: \.self) { filter in
                        tile(filter).id(filter)
                    }
                }
                .padding(.horizontal, 3).padding(.vertical, 4)
            }
            .frame(height: 87)
            .onChange(of: recipe.filter, initial: true) { _, filter in proxy.scrollTo(filter) }
        }
        .task(id: SourceKey(id: shotID, ready: thumb != nil)) {
            samples = [:]
            guard let thumb, let base = try? await services.processor.prepareFilterPreview(thumb, rotation: .none)
            else { return }
            for choice in ScanFilter.allCases {
                guard !Task.isCancelled else { return }
                let result = try? await services.processor.filterThumbnail(base, recipe: PageRenderRecipe(filter: choice))
                guard !Task.isCancelled else { return }
                if let result { samples[choice] = result }
            }
        }
    }

    private func tile(_ filter: ScanFilter) -> some View {
        let active = recipe.filter == filter
        return Button { select(filter) } label: {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color(.secondarySystemGroupedBackground))
                    if let sample = samples[filter] {
                        Image(decorative: sample, scale: 1).resizable().scaledToFit()
                    } else {
                        Image(systemName: "camera.filters").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 68, height: 51)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(active ? Color.accentColor : .clear, lineWidth: 2)
                }
                Text(filter.displayName).font(.caption.weight(.medium)).lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(active ? Color.accentColor : Color.primary)
            }
            .frame(width: 72)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(filter.displayName)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("scan.review.filter.\(filter.rawValue)")
    }
}

private struct CaptureToneTools: View {
    let recipe: PageRenderRecipe
    let update: (PageRenderRecipe) -> Void

    private enum Parameter: String, CaseIterable {
        case brightness = "增亮", shadows = "去阴影", contrast = "对比度", sharpness = "锐化"

        var path: WritableKeyPath<PageAdjustments, AdjustmentStrength> {
            switch self {
            case .brightness: \.brightness
            case .shadows: \.shadows
            case .contrast: \.contrast
            case .sharpness: \.sharpness
            }
        }
    }
    @State private var selected = Parameter.brightness

    var body: some View {
        VStack(spacing: 6) {
            Picker("调色项目", selection: $selected) {
                ForEach(Parameter.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("scan.review.parameter")
            Picker("调整强度", selection: Binding(
                get: { recipe.adjustments[keyPath: selected.path] },
                set: { strength in
                    var next = recipe
                    next.adjustments[keyPath: selected.path] = strength
                    update(next)
                }
            )) {
                Text("关").tag(AdjustmentStrength.off)
                Text("轻").tag(AdjustmentStrength.light)
                Text("标准").tag(AdjustmentStrength.standard)
                Text("强").tag(AdjustmentStrength.strong)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("scan.review.strength")
        }
        .frame(minHeight: 87)
    }
}
