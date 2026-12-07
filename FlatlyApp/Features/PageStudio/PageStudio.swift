import SwiftUI
import FlatlyCore

struct PageStudio: View {
    let document: ScanDocument
    @Environment(AppServices.self) private var services
    @Environment(ImageCache.self) private var cache
    @State private var mode: StudioMode = .book
    @State private var pageIndex = 0
    @State private var allPages = false
    @State private var seams: [UUID: Double] = [:]
    @State private var rightFirst = false
    @State private var curvature = BookCurvature.flat
    @State private var wholePages: Set<UUID> = []
    @State private var gutterNotes: [UUID: String] = [:]
    @State private var ink: WorksheetInk = .redAndBlue
    @State private var rotation: Rotation = .quarter
    @State private var erasures: [UUID: [CGRect]] = [:]
    @State private var masks: [UUID: [CGRect]] = [:]
    @State private var maskDigests: [UUID: Data] = [:]
    @State private var before = false
    @State private var preview: StudioPreview?
    @State private var loadedKey: PreviewKey?
    @State private var previewError: String?
    @State private var failure: String?
    @State private var notice: String?
    @State private var copyID: UUID?
    @State private var sharing: ExportedFiles?
    @State private var task: Task<Void, Never>?
    @State private var progress = 0
    @State private var total = 0

    private struct PreviewKey: Hashable {
        let pageID: UUID?
        let generation: Int
        let mode: StudioMode
        let rotation: Rotation
        let ink: WorksheetInk
        let before: Bool
        let seam: Double
        let curvature: BookCurvature
        let whole: Bool
    }

    private var pages: [ScanPage] { document.orderedPages }
    private var page: ScanPage? { pages.indices.contains(pageIndex) ? pages[pageIndex] : pages.first }
    private var operation: StudioOperation {
        .init(mode: mode, ink: ink, rotation: rotation, rightFirst: rightFirst, curvature: curvature)
    }
    private var previewKey: PreviewKey {
        .init(pageID: page?.id, generation: page.map { cache.generation(for: $0.id) } ?? 0,
              mode: mode, rotation: rotation, ink: ink, before: before,
              seam: mode == .book ? (page.flatMap { seams[$0.id] } ?? 0.5) : 0.5,
              curvature: mode == .book ? curvature : .flat,
              whole: mode == .book && (page.map { wholePages.contains($0.id) } ?? false))
    }
    private var busy: Bool { task != nil }
    private var markedPages: Int { pages.filter { !(masks[$0.id] ?? []).isEmpty }.count }

    var body: some View {
        Group {
            if let page {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Picker("页面工具", selection: $mode) {
                            ForEach(StudioMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        pageStrip
                        HStack {
                            Text("第 \(page.index + 1) / \(pages.count) 页").font(.headline)
                            Spacer()
                            Button(before ? "查看处理效果" : "查看处理前") { before.toggle() }
                                .font(.subheadline)
                        }
                        canvas(page)
                        controls(page)
                        if mode != .redact && pages.count > 1 {
                            Picker("处理范围", selection: $allPages) {
                                Text("仅当前页").tag(false)
                                Text("全部 \(pages.count) 页").tag(true)
                            }
                            .pickerStyle(.segmented)
                        }
                        if let notice {
                            Label(notice, systemImage: "checkmark.circle").font(.callout)
                            if let copyID {
                                NavigationLink("打开副本", value: copyID)
                            }
                        }
                    }
                    .padding()
                    .disabled(busy)
                }
                .safeAreaInset(edge: .bottom) { actionBar }
            } else {
                ContentUnavailableView("文档还没有页面", systemImage: "doc")
            }
        }
        .navigationTitle("页面工具")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: mode) { _, _ in before = false; notice = nil }
        .task(id: previewKey) { await loadPreview(previewKey) }
        .onDisappear { task?.cancel() }
        .sheet(item: $sharing) { files in
            // AirDrop may still be reading a successful share after this sheet closes.
            ShareSheet(items: files.urls) { completed in
                if !completed { ScanProcessor.removeTemporaryExport(files.urls) }
                sharing = nil
            }
        }
        .alert("处理未完成", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private var pageStrip: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 8) {
                ForEach(pages, id: \.id) { item in
                    Button {
                        pageIndex = item.index
                        before = false
                    } label: {
                        VStack(spacing: 3) {
                            PageImageView(page: item)
                                .frame(width: 42, height: 48)
                            HStack(spacing: 2) {
                                if mode == .redact && !(masks[item.id] ?? []).isEmpty {
                                    Image(systemName: "checkmark.shield.fill")
                                }
                                Text("\(item.index + 1)")
                            }.font(.caption2)
                        }
                        .padding(4)
                        .overlay(RoundedRectangle(cornerRadius: 6)
                            .stroke(item.id == page?.id ? Color.accentColor : Color.clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("第 \(item.index + 1) 页")
                }
            }.padding(2)
        }
        .scrollIndicators(.hidden)
    }

    private func canvas(_ page: ScanPage) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.10))
            if let preview, loadedKey == previewKey ||
                (mode == .book && loadedKey?.mode == .book && loadedKey?.pageID == page.id && loadedKey?.before == before) {
                StudioCanvas(image: preview.image, mode: mode, seam: seams[page.id] ?? 0.5,
                             showSeam: !wholePages.contains(page.id),
                             regions: regions(for: page.id), before: before) { rect in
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
        }.frame(height: 305)
    }

    @ViewBuilder
    private func controls(_ page: ScanPage) -> some View {
        switch mode {
        case .book:
            Toggle("封面或单页，整页保留", isOn: Binding(
                get: { wholePages.contains(page.id) },
                set: { keep in
                    if keep { wholePages.insert(page.id) } else { wholePages.remove(page.id) }
                }))
            if !wholePages.contains(page.id) {
                HStack {
                    Text("本页书缝位置")
                    Spacer()
                    Text((seams[page.id] ?? 0.5).formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                }
                Slider(value: Binding(get: { seams[page.id] ?? 0.5 }, set: { seams[page.id] = $0 }),
                       in: 0.1...0.9, step: 0.005).accessibilityLabel("书缝位置")
                Button("根据阴影建议书缝") {
                    let id = page.id
                    let originalSeam = seams[id]
                    let generation = cache.generation(for: id)
                    Task {
                        do {
                            let guess = try await StudioPageService(processor: services.processor).suggestGutter(pageID: id)
                            guard self.page?.id == id, self.mode == .book, !busy,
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
                BookCurveControls(curvature: $curvature)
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
            Text("拖框覆盖证件号等内容。只分享已标记页，每页生成一张独立 PNG。")
                .font(.footnote).foregroundStyle(.secondary)
            undoMark(page)
        }
    }

    private func undoMark(_ page: ScanPage) -> some View {
        Button {
            if mode == .redact { _ = masks[page.id]?.popLast() } else { _ = erasures[page.id]?.popLast() }
        } label: { Label("撤销上一个框", systemImage: "arrow.uturn.backward") }
        .disabled(regions(for: page.id).isEmpty)
    }

    @ViewBuilder private var actionBar: some View {
        VStack {
            if busy {
                ProgressView(value: Double(progress), total: Double(max(1, total)))
                HStack {
                    Text(mode == .redact ? "正在制作遮敏图片…" : "正在处理 \(progress) / \(total) 页")
                    Spacer()
                    Button("取消") { task?.cancel() }
                }.font(.footnote)
            } else {
                Button {
                    start()
                } label: {
                    Label(mode == .redact ? "分享遮敏副本（\(markedPages) 页）" : "另存处理副本",
                          systemImage: mode == .redact ? "square.and.arrow.up" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(before || loadedKey != previewKey || (mode == .redact && markedPages == 0))
            }
        }.padding().background(.bar)
    }

    private func regions(for id: UUID) -> [CGRect] { mode == .redact ? masks[id] ?? [] : erasures[id] ?? [] }

    private func input(for page: ScanPage) -> StudioInput {
        StudioInput(id: page.id, pageNumber: page.index + 1, recipe: page.recipe, seam: seams[page.id] ?? 0.5,
                    keepWhole: wholePages.contains(page.id),
                    regions: regions(for: page.id), maskedImageDigest: maskDigests[page.id])
    }

    private func loadPreview(_ key: PreviewKey) async {
        previewError = nil
        guard let page else { return }
        do {
            let source = input(for: page)
            if key.mode == .book && !key.before { try await Task.sleep(for: .milliseconds(100)) }
            let result = try await StudioPageService(processor: services.processor)
                .preview(source, operation: operation, before: before)
            guard !Task.isCancelled, key == previewKey else { return }
            if key.mode == .redact, let old = maskDigests[source.id], old != result.digest {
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
        guard !busy, let page, !before, loadedKey == previewKey else { return }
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
                    let urls = try await helper.writeRedactions(inputs)
                    guard !Task.isCancelled else { ScanProcessor.removeTemporaryExport(urls); return }
                    sharing = ExportedFiles(urls: urls)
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
                let ids = result.pages.map(\.id)
                Task(priority: .utility) { await services.assembler.recognizePendingText(forPageIDs: ids) }
            } catch {
                for page in prepared { await services.processor.discardStagedImport(pageID: page.id) }
                if !Task.isCancelled && !(error is CancellationError) { failure = error.localizedDescription }
            }
        }
    }
}
