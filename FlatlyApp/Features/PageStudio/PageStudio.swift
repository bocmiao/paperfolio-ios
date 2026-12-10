import SwiftUI
import FlatlyCore

struct PageStudio: View {
    let document: ScanDocument
    @Environment(AppServices.self) private var services
    @Environment(ImageCache.self) private var cache
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var mode: StudioMode = .book
    @State private var pageIndex = 0
    @State private var allPages = false
    @State private var seams: [UUID: Double] = [:]
    @State private var rightFirst = false
    @State private var curvature = BookCurvature.flat
    @State private var automaticCurve = true
    @State private var bookLayout = StudioBookLayout()
    @State private var gutterNotes: [UUID: String] = [:]
    @State private var ink: WorksheetInk = .redAndBlue
    @State private var rotation: Rotation = .quarter
    @State private var erasures: [UUID: [CGRect]] = [:]
    @State private var masks: [UUID: [CGRect]] = [:]
    @State private var maskDigests: [UUID: Data] = [:]
    @State private var comparison: StudioComparison = .result
    @State private var preview: StudioPreview?
    @State private var loadedKey: PreviewKey?
    @State private var comparisonImages: [PreviewKey: StudioPreview] = [:]
    @State private var previewError: String?
    @State private var failure: String?
    @State private var notice: String?
    @State private var copyID: UUID?
    @AppStorage("exportPNGResolution") private var pngResolution: PNGExportResolution = .original
    @State private var redactionResult: MeasuredExport?
    @State private var expandedPreview = false
    @State private var task: Task<Void, Never>?
    @State private var progress = 0
    @State private var total = 0

    private struct PreviewKey: Hashable {
        let pageID: UUID?
        let generation: Int
        let mode: StudioMode
        let rotation: Rotation
        let ink: WorksheetInk
        let comparison: StudioComparison
        let seam: Double
        let curvature: BookCurvature
        let automaticCurve: Bool
        let whole: Bool
    }

    private var pages: [ScanPage] { document.orderedPages }
    private var page: ScanPage? { pages.indices.contains(pageIndex) ? pages[pageIndex] : pages.first }
    private var operation: StudioOperation {
        .init(mode: mode, ink: ink, rotation: rotation, rightFirst: rightFirst,
              curvature: automaticCurve ? .flat : curvature, automaticCurve: automaticCurve)
    }
    private var previewKey: PreviewKey {
        let whole = mode == .book && (page.map { bookLayout.keepsWhole($0) } ?? false)
        let warping = comparison == .result && mode == .book && !whole && (automaticCurve || curvature != .flat)
        return .init(pageID: page?.id, generation: page.map { cache.generation(for: $0.id) } ?? 0,
              mode: mode, rotation: rotation, ink: ink, comparison: comparison,
              seam: warping ? (page.flatMap { seams[$0.id] } ?? 0.5) : 0.5,
              curvature: mode == .book && !automaticCurve ? curvature : .flat,
              automaticCurve: mode == .book && automaticCurve,
              whole: whole)
    }
    private var busy: Bool { task != nil }
    private var markedPages: Int { pages.filter { !(masks[$0.id] ?? []).isEmpty }.count }

    var body: some View {
        Group {
            if let page {
                GeometryReader { geometry in
                    if geometry.size.height >= 490 && !dynamicTypeSize.isAccessibilitySize {
                        VStack(spacing: 0) {
                            previewPanel(page, height: min(305, geometry.size.height * 0.37))
                            Divider()
                            ScrollView { settingsPanel(page) }
                        }
                    } else {
                        ScrollView {
                            VStack(spacing: 0) {
                                previewPanel(page, height: max(150, min(220, geometry.size.height * 0.50)))
                                settingsPanel(page)
                            }
                        }
                    }
                }
                .disabled(busy)
                .safeAreaInset(edge: .bottom) { actionBar }
            } else {
                ContentUnavailableView("文档还没有页面", systemImage: "doc")
            }
        }
        .navigationTitle("页面处理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if page != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { expandedPreview = true } label: {
                        Label("放大页面", systemImage: "arrow.up.left.and.arrow.down.right")
                    }.disabled(busy).accessibilityIdentifier("studio.expand")
                }
            }
        }
        .onChange(of: mode) { _, _ in comparison = .result; notice = nil; copyID = nil }
        .task(id: previewKey) { await loadPreview(previewKey) }
        .onDisappear { task?.cancel() }
        .sheet(isPresented: $expandedPreview) {
            if let page {
                NavigationStack {
                    VStack(spacing: 12) {
                        canvas(page)
                        comparisonPicker
                        if comparison == .result && (mode == .worksheet || mode == .redact) { undoMark(page) }
                    }
                    .padding()
                    .navigationTitle("第 \(page.index + 1) 页")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { expandedPreview = false } } }
                }.presentationDetents([.large])
            }
        }
        .modifier(ExportResultPresenter(result: $redactionResult))
        .alert("处理未完成", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func previewPanel(_ page: ScanPage, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let tools = Picker("处理工具", selection: $mode) {
                ForEach(StudioMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if dynamicTypeSize.isAccessibilitySize { tools.pickerStyle(.menu) } else { tools.pickerStyle(.segmented) }
            HStack {
                if pages.count > 1 {
                    Menu {
                        ForEach(pages, id: \.id) { item in
                            Button {
                                selectPage(item.index)
                            } label: {
                                if mode == .redact && !(masks[item.id] ?? []).isEmpty {
                                    Label("第 \(item.index + 1) 页，已遮敏", systemImage: "checkmark.shield")
                                } else { Text("第 \(item.index + 1) 页") }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text("第 \(page.index + 1) / \(pages.count) 页").font(.subheadline.weight(.semibold))
                            Image(systemName: "chevron.down").font(.caption2)
                        }.frame(minHeight: 44)
                    }.accessibilityLabel("选择页面，第 \(page.index + 1) 页，共 \(pages.count) 页")
                    Spacer()
                    pageButton("上一页", symbol: "chevron.left", index: page.index - 1)
                    pageButton("下一页", symbol: "chevron.right", index: page.index + 1)
                } else {
                    Text("第 1 页").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            canvas(page).frame(height: height)
            comparisonPicker
        }.padding(.horizontal).padding(.vertical, 8)
    }

    @ViewBuilder private var comparisonPicker: some View {
        let picker = Picker("预览对照", selection: $comparison) {
            ForEach(StudioComparison.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.accessibilityIdentifier("studio.comparison")
        if dynamicTypeSize.isAccessibilitySize { picker.pickerStyle(.menu) } else { picker.pickerStyle(.segmented) }
    }

    private func pageButton(_ title: String, symbol: String, index: Int) -> some View {
        Button { selectPage(index) } label: {
            Image(systemName: symbol).frame(width: 44, height: 44)
        }.accessibilityLabel(Text(verbatim: title)).disabled(!pages.indices.contains(index))
    }

    private func selectPage(_ index: Int) {
        pageIndex = index
        comparison = .result
    }

    private func settingsPanel(_ page: ScanPage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if comparison == .result {
                controls(page)
                if mode != .redact && pages.count > 1 {
                    Picker("处理范围", selection: $allPages) {
                        Text("仅当前页").tag(false)
                        Text("全部 \(pages.count) 页").tag(true)
                    }.pickerStyle(.segmented)
                    .accessibilityIdentifier("studio.scope")
                }
            } else {
                Label(comparison == .original ? "保存的来源图像，可能包含页面周围的背景。" : "进入页面处理时的扫描件，保留之前的裁切和滤镜。",
                      systemImage: "photo").font(.callout).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding()
    }

    private func canvas(_ page: ScanPage) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.10))
            if let preview, loadedKey == previewKey ||
                (mode == .book && comparison == .result && loadedKey?.mode == .book && loadedKey?.pageID == page.id &&
                 loadedKey?.comparison == .result && loadedKey?.generation == previewKey.generation) {
                StudioCanvas(image: preview.image, mode: mode, seam: seams[page.id] ?? 0.5,
                             showSeam: !bookLayout.keepsWhole(page), rightFirst: rightFirst,
                             regions: regions(for: page.id), before: comparison != .result,
                             moveSeam: { seams[page.id] = $0 }) { rect in
                    if mode == .redact, let digest = preview.digest {
                        masks[page.id, default: []].append(rect)
                        maskDigests[page.id] = digest
                    } else if mode == .worksheet {
                        erasures[page.id, default: []].append(rect)
                    }
                }
                .id(page.id)
            } else if let previewError {
                Text(previewError).font(.callout).padding()
            } else {
                ProgressView()
            }
        }
    }

    @ViewBuilder
    private func controls(_ page: ScanPage) -> some View {
        switch mode {
        case .book:
            let whole = bookLayout.keepsWhole(page)
            Picker("本页排版", selection: Binding(
                get: { bookLayout.keepsWhole(page) },
                set: { bookLayout.setWhole($0, for: page) }
            )) {
                Text("保留整页").tag(true)
                Text("左右拆页").tag(false)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("studio.bookLayout")
            if whole {
                Text("本页保留为 1 页。竖版和方形默认保留整页，横版默认左右拆页。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("本页将沿橙线拆成 2 页。拖动橙线可调整书缝位置。")
                    .font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Text("书缝位置")
                    Spacer()
                    Text((seams[page.id] ?? 0.5).formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                }
                Slider(value: Binding(get: { seams[page.id] ?? 0.5 }, set: { seams[page.id] = $0 }),
                       in: 0.1...0.9, step: 0.005).accessibilityLabel("书缝位置")
                    .accessibilityIdentifier("studio.bookSeam")
                Button("按阴影定位书缝") {
                    let id = page.id
                    let originalSeam = seams[id]
                    let generation = cache.generation(for: id)
                    Task {
                        do {
                            let guess = try await StudioPageService(processor: services.processor).suggestGutter(pageID: id)
                            guard self.page?.id == id, self.mode == .book, !busy, !bookLayout.keepsWhole(page),
                                  originalSeam == seams[id], cache.generation(for: id) == generation else { return }
                            if let guess {
                                seams[id] = guess
                                gutterNotes[id] = "已按中央阴影定位，可拖动滑杆微调。"
                            } else {
                                gutterNotes[id] = "未找到单一明显书缝，请手动定位。"
                            }
                        } catch { gutterNotes[id] = "无法读取本页，请手动定位。" }
                    }
                }
                if let note = gutterNotes[page.id] { Text(note).font(.footnote).foregroundStyle(.secondary) }
            }
            Toggle("自动展平书页", isOn: $automaticCurve)
                .accessibilityIdentifier("studio.automaticCurve")
            if automaticCurve {
                Text("仅在检测到字行弯曲时校正。展平不会改变拆页选择。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !whole {
                if !automaticCurve { BookCurveControls(curvature: $curvature) }
                Toggle("从右页开始阅读", isOn: $rightFirst)
            }
        case .rotate:
            Picker("旋转角度", selection: $rotation) {
                Text("左转 90°").tag(Rotation.threeQuarters)
                Text("旋转 180°").tag(Rotation.half)
                Text("右转 90°").tag(Rotation.quarter)
            }.pickerStyle(.segmented)
        case .worksheet:
            Picker("清除笔色", selection: $ink) {
                Text("保留颜色").tag(WorksheetInk.none)
                Text("红笔").tag(WorksheetInk.red)
                Text("蓝笔").tag(WorksheetInk.blue)
                Text("红蓝笔").tag(WorksheetInk.redAndBlue)
            }.pickerStyle(.segmented)
            Text("拖框可擦除指定区域。清除笔色也会影响同色印刷内容。")
                .font(.footnote).foregroundStyle(.secondary)
            undoMark(page)
        case .redact:
            Text("在图上拖框遮住证件号等信息。每张已标记的页面单独导出为 PNG。")
                .font(.footnote).foregroundStyle(.secondary)
            Picker("遮敏副本尺寸", selection: $pngResolution) {
                Text("原尺寸").tag(PNGExportResolution.original)
                Text("均衡").tag(PNGExportResolution.standard)
                Text("小文件").tag(PNGExportResolution.compact)
            }
            .pickerStyle(.segmented)
            undoMark(page)
        }
    }

    private func undoMark(_ page: ScanPage) -> some View {
        Button {
            if mode == .redact { _ = masks[page.id]?.popLast() } else { _ = erasures[page.id]?.popLast() }
        } label: { Label("撤销上一个框", systemImage: "arrow.uturn.backward") }
        .disabled(regions(for: page.id).isEmpty)
    }

    private var saveTitle: LocalizedStringKey {
        if mode == .redact { return "生成遮敏副本（\(markedPages) 页）" }
        if mode == .book, let page {
            let count = bookLayout.outputCount(for: allPages ? pages : [page])
            return "另存副本（\(count) 页）"
        }
        return "另存处理副本"
    }

    @ViewBuilder private var actionBar: some View {
        VStack(spacing: 8) {
            if busy {
                if mode != .redact { ProgressView(value: Double(progress), total: Double(max(1, total))) }
                HStack {
                    if mode == .redact { ProgressView().controlSize(.small) }
                    Text(mode == .redact ? "正在制作遮敏图片…" : "正在处理 \(progress) / \(total) 页")
                    Spacer()
                    Button("取消") { task?.cancel() }
                }.font(.footnote)
            } else if comparison != .result {
                Button("返回处理效果") { comparison = .result }
                    .buttonStyle(.bordered).controlSize(.large)
            } else {
                if let notice {
                    HStack {
                        Image(systemName: "doc.on.doc").accessibilityHidden(true)
                        Text(notice).lineLimit(2)
                        Spacer(minLength: 4)
                        if let copyID {
                            // Studio is pushed as a local destination. Keep the copy on that
                            // stack too, so Back returns to this preview and its settings.
                            NavigationLink {
                                if let copy = services.store.document(id: copyID) {
                                    DocumentDetailView(document: copy)
                                } else {
                                    ContentUnavailableView("Document not found", systemImage: "doc.questionmark",
                                                           description: Text("It may have been deleted."))
                                }
                            } label: {
                                Text("打开副本").fontWeight(.semibold)
                                    .fixedSize().padding(.horizontal, 6)
                                    .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("studio.openCopy")
                        }
                    }.font(.footnote)
                }
                Button {
                    start()
                } label: {
                    Label(saveTitle,
                          systemImage: mode == .redact ? "square.and.arrow.up" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(loadedKey != previewKey || (mode == .redact && markedPages == 0))
                .accessibilityLabel(Text(saveTitle))
                .accessibilityIdentifier("studio.save")
            }
        }.frame(maxWidth: .infinity).padding(.horizontal).padding(.vertical, 8).background(.bar)
    }

    private func regions(for id: UUID) -> [CGRect] { mode == .redact ? masks[id] ?? [] : erasures[id] ?? [] }

    private func input(for page: ScanPage) -> StudioInput {
        StudioInput(id: page.id, pageNumber: page.index + 1, recipe: page.recipe, seam: seams[page.id] ?? 0.5,
                    keepWhole: bookLayout.keepsWhole(page),
                    regions: regions(for: page.id), maskedImageDigest: maskDigests[page.id])
    }

    private func loadPreview(_ key: PreviewKey) async {
        previewError = nil
        guard let page else { return }
        do {
            let source = input(for: page)
            let result: StudioPreview
            if let existing = comparisonImages[key] {
                result = existing
            } else {
                if key.mode == .book && (key.automaticCurve || key.curvature != .flat) && key.comparison == .result {
                    try await Task.sleep(for: .milliseconds(100))
                }
                result = try await StudioPageService(processor: services.processor)
                    .preview(source, operation: operation, comparison: key.comparison)
            }
            guard !Task.isCancelled, key == previewKey else { return }
            // Keep at most one image per comparison for the current page revision. Re-read
            // the underlying bytes when returning to add redactions so their digest is current.
            comparisonImages = comparisonImages.filter {
                $0.key.pageID == key.pageID && $0.key.generation == key.generation && $0.key.comparison != key.comparison
            }
            if key.mode != .redact || key.comparison != .result { comparisonImages[key] = result }
            if key.mode == .redact, key.comparison == .result, let old = maskDigests[source.id], old != result.digest {
                masks[source.id] = nil
                maskDigests[source.id] = nil
                failure = "页面内容已更改，请重新标出遮盖区域。"
            }
            preview = result
            loadedKey = key
        } catch {
            guard !Task.isCancelled, key == previewKey else { return }
            preview = nil
            loadedKey = nil
            previewError = error.localizedDescription
        }
    }

    private func start() {
        guard !busy, let page, comparison == .result, loadedKey == previewKey else { return }
        let sourcePages = mode == .redact ? pages.filter { !(masks[$0.id] ?? []).isEmpty } : (allPages ? pages : [page])
        guard !sourcePages.isEmpty else { return }
        let inputs = sourcePages.map(input(for:))
        let op = operation
        let helper = StudioPageService(processor: services.processor)
        let sourceTitle = document.title
        let sourceID = document.id
        progress = 0
        total = inputs.count
        notice = nil
        copyID = nil
        task = Task { @MainActor in
            defer { task = nil }
            var prepared: [ScanProcessor.PreparedPage] = []
            do {
                if op.mode == .redact {
                    let urls = try await helper.writeRedactions(inputs, documentID: sourceID, resolution: pngResolution)
                    do {
                        let files = try await MeasuredExport.measure(urls)
                        try Task.checkCancellation()
                        redactionResult = files
                    } catch {
                        ScanProcessor.removeTemporaryExport(urls)
                        throw error
                    }
                    return
                }
                for item in inputs {
                    try Task.checkCancellation()
                    prepared += try await helper.prepare(item, operation: op)
                    progress += 1
                }
                try Task.checkCancellation()
                guard let source = services.store.document(id: sourceID) else { throw CancellationError() }
                let copy = services.store.createDocument(title: sourceTitle + " · " + op.mode.rawValue, folder: source.folder)
                let result = services.assembler.append(prepared, to: copy)
                copyID = copy.id
                if services.store.hasUnsavedChanges {
                    notice = "副本等待保存。请在存储提示中重试。"
                } else {
                    notice = "已生成《\(copy.title)》，共 \(result.pages.count) 页"
                }
            } catch {
                for page in prepared { await services.processor.discardStagedImport(pageID: page.id) }
                if !Task.isCancelled && !(error is CancellationError) { failure = error.localizedDescription }
            }
        }
    }
}
