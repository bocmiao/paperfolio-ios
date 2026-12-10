import SwiftUI
import FlatlyCore

extension CollageExporter.Mode {
    var label: String {
        switch self {
        case .idCard: String(localized: "证件")
        case .vertical: String(localized: "竖拼")
        case .horizontal: String(localized: "横拼")
        case .grid: String(localized: "网格")
        case .freeform: String(localized: "自由")
        }
    }
    var symbol: String {
        switch self {
        case .idCard: "person.text.rectangle"
        case .vertical: "rectangle.split.1x2"
        case .horizontal: "rectangle.split.2x1"
        case .grid: "square.grid.2x2"
        case .freeform: "square.on.square"
        }
    }
}

extension CollageExporter.Format {
    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
}

/// A collage is an export, never a destructive change to the scans or their order.
struct CollageDesk: View {
    typealias Mode = CollageExporter.Mode
    typealias Format = CollageExporter.Format
    let document: ScanDocument
    @Environment(AppServices.self) private var services
    @Environment(DocumentStore.self) private var store
    @State private var draft: CollageDraft
    @State private var format: Format
    @State private var quality: CompressionLevel = .low
    @State private var measured: CollageInput?
    @State private var sizes = [CGSize]()
    @State private var issue: String?
    @State private var showPicker = false
    @State private var pickAfterAdding = false
    @State private var source: AddSource?
    @State private var beforeAdding = Set<UUID>()
    @State private var zoom: Proof?
    @State private var result: MeasuredExport?
    @State private var job: Task<Void, Never>?
    @State private var error: String?
    @State private var initialOverflow: Bool
    @State private var tuning = false

    private enum AddSource: Int, Identifiable {
        case camera, library
        var id: Int { rawValue }
    }
    private struct Proof: Identifiable {
        let id = UUID()
        let input: CollageInput
        let layout: CollageExporter.Layout
    }

    static func suggestedMode(for pages: [ScanPage]) -> Mode {
        if pages.count == 2, pages.allSatisfy({ page in
            let long = max(page.widthPx, page.heightPx), short = min(page.widthPx, page.heightPx)
            return short > 0 && (1.47...1.71).contains(Double(long) / Double(short))
        }) { return .idCard }
        return pages.count > 2 ? .grid : .vertical
    }

    init(document: ScanDocument, initialMode: Mode, pageRange: String = "", initialFormat: Format = .jpeg) {
        self.document = document
        let pages = document.orderedPages
        let chosen = (try? PDFPageSelection.parse(pageRange, pages: pages.count)) ?? []
        let refs = chosen.prefix(CollageExporter.maxPages).map {
            CollagePageRef(documentID: document.id, id: pages[$0].id)
        }
        _draft = State(initialValue: CollageDraft(mode: initialMode, pages: refs))
        _initialOverflow = State(initialValue: chosen.count > CollageExporter.maxPages)
        _format = State(initialValue: initialFormat)
    }

    private func resolve(_ ref: CollagePageRef) -> ScanPage? {
        store.document(id: ref.documentID)?.pages.first(where: { $0.id == ref.id })
    }

    private var input: CollageInput {
        let items = draft.visible.compactMap { ref -> CollageInput.Item? in
            guard resolve(ref) != nil else { return nil }
            return .init(ref: ref, url: services.store.imageStore.url(for: ref.id, kind: .processed),
                         version: services.assembler.imageVersion(pageID: ref.id),
                         rendering: services.assembler.isRendering(pageID: ref.id))
        }
        return CollageInput(items: items)
    }

    private var currentLayout: CollageExporter.Layout? {
        guard let measured, measured == input, measured.items.map(\.ref) == draft.visible,
              !sizes.isEmpty, sizes.count == draft.visible.count else { return nil }
        return try? CollageExporter.layout(sizes: sizes, options: draft.options(for: sizes))
    }

    var body: some View {
        VStack(spacing: 0) {
            modeBar
            ScrollView {
                VStack(spacing: 14) {
                    composition
                    selectionBar
                    settings
                }
                .padding(.horizontal, 16).padding(.bottom, 20)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            outputBar
        }
        .background(Color.scanCanvas)
        .navigationTitle("拼图")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("预览") {
                    if let layout = currentLayout { zoom = Proof(input: input, layout: layout) }
                }
                .disabled(currentLayout == nil || job != nil)
                .accessibilityIdentifier("collage.preview")
            }
        }
        .disabled(job != nil)
        .progressOverlay(job != nil, label: "正在生成拼图…", onCancel: cancel)
        .task(id: input) { await measure(input) }
        .sheet(isPresented: $showPicker) {
            CollagePagePicker(document: document, draft: draft) { refs in
                draft.replace(refs)
                initialOverflow = false
            }
        }
        .fullScreenCover(item: $source, onDismiss: {
            if pickAfterAdding {
                pickAfterAdding = false
                showPicker = true
            }
        }) { method in
            switch method {
            case .camera: ScanCaptureSheet(targetDocument: document, onFinished: added)
            case .library: ImportFlowView(source: .photos, targetDocument: document, onFinished: added)
            }
        }
        .fullScreenCover(item: $zoom) { proof in
            CollageFullPreview(input: proof.input, layout: proof.layout)
        }
        .modifier(ExportResultPresenter(result: $result))
        .alert("未能生成拼图", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
        .onDisappear { cancel() }
    }

    private var modeBar: some View {
        HStack(spacing: 4) {
            ForEach(Mode.allCases, id: \.self) { mode in
                let selected = draft.mode == mode
                Button {
                    draft.switchMode(mode)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: mode.symbol).font(.system(size: 18, weight: .medium)).frame(height: 22)
                        Text(mode.label).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .padding(.vertical, 8).frame(maxWidth: .infinity)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .background(selected ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("collage.mode." + mode.rawValue)
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private var composition: some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 18).fill(Color(uiColor: .systemGray5))
                if let layout = currentLayout {
                    CollageCanvas(pages: draft.visible.compactMap { resolve($0) }, sizes: sizes, layout: layout, draft: $draft)
                        .padding(14)
                } else if draft.mode == .idCard && draft.visible.count < 2 {
                    VStack(spacing: 12) {
                        Label("还需要证件的另一面", systemImage: "person.text.rectangle").font(.headline)
                        Button("选择已有页面") { showPicker = true }
                    }
                } else if let issue {
                    ContentUnavailableView("暂时无法拼图", systemImage: "exclamationmark.triangle",
                        description: Text(issue))
                } else if measured == input {
                    Text("请减少页数或调整布局后重试。")
                } else {
                    ProgressView("正在读取扫描页")
                }
            }
            .frame(height: draft.mode == .idCard || draft.mode == .freeform || draft.mode == .grid ? 335 : 290)
            .accessibilityIdentifier("collage.stage")
            if draft.mode == .idCard {
                Text("正面在上，反面在下。按卡片比例裁好两面，导出 A4 PDF 后以 100% 打印。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if draft.mode == .freeform {
                Text("拖动图片调整位置，双指缩放。排列靠后的图片显示在上层。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if draft.mode == .idCard && draft.order.count > 2 {
                Text("当前只拼前两页，可点「选页」更换。").font(.footnote).foregroundStyle(.secondary)
            } else if initialOverflow {
                Text("一次最多拼 16 页，当前已选前 16 页。").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var selectionBar: some View {
        VStack(spacing: 8) {
            HStack {
                Group {
                    if draft.mode == .idCard { Text("证件正反面") }
                    else { Text("已选 \(draft.visible.count) 页") }
                }
                    .font(.headline)
                Spacer()
                Button("选页") { showPicker = true }
                    .accessibilityIdentifier("collage.choose")
                addMenu
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(draft.visible.enumerated()), id: \.element.id) { index, ref in
                        if let page = resolve(ref) {
                            Button { draft.focused = ref.id } label: {
                                HStack(spacing: 5) {
                                    PageImageView(page: page).frame(width: 42, height: 48)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(draft.mode == .idCard ? (index == 0 ? String(localized: "正面") : String(localized: "反面")) : "\(index + 1)")
                                            .font(.caption.weight(.semibold))
                                        Text("第 \(page.index + 1) 页").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(6)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                                .overlay { RoundedRectangle(cornerRadius: 10).stroke(
                                    ref.id == draft.activeID ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: 1.5) }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("collage.page.\(index)")
                            .accessibilityAddTraits(ref.id == draft.activeID ? .isSelected : [])
                        }
                    }
                }.padding(2)
            }
            HStack(spacing: 9) {
                tool("旋转", "rotate.right", "rotate") { draft.rotate() }
                if draft.visible.count == 2 {
                    tool("互换", "arrow.left.arrow.right", "swap") { draft.move(draft.focusIndex == 0 ? 1 : -1) }
                } else {
                    tool("前移", "arrow.left", "earlier") { draft.move(-1) }.disabled(draft.focusIndex == 0)
                    tool("后移", "arrow.right", "later") { draft.move(1) }.disabled(draft.focusIndex + 1 >= draft.visible.count)
                }
                if draft.mode == .freeform {
                    tool("复位", "arrow.counterclockwise", "reset") { draft.resetPositions() }
                }
            }
            .disabled(draft.visible.isEmpty)
        }
    }

    private var addMenu: some View {
        Menu {
            Button("补拍到本文稿", systemImage: "camera") { beginAdding(.camera) }
            Button("从相册添加到本文稿", systemImage: "photo.on.rectangle") { beginAdding(.library) }
        } label: {
            Label("添加", systemImage: "plus.circle")
        }
        .accessibilityIdentifier("collage.add")
    }

    private func tool(_ title: LocalizedStringKey, _ symbol: String, _ key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 38)
        }
        .buttonStyle(.bordered).accessibilityIdentifier("collage." + key)
    }

    private var settings: some View {
        DisclosureGroup(isExpanded: $tuning) {
            VStack(spacing: 14) {
                if draft.mode == .grid || draft.mode == .freeform {
                    Stepper("每行 \(draft.columns) 张", value: $draft.columns, in: 1...4)
                        .accessibilityIdentifier("collage.columns")
                }
                if draft.mode != .idCard {
                    slider("白边", $draft.margin)
                    slider("间距", $draft.spacing)
                } else {
                    slider("间距", $draft.cardSpacing)
                }
                if draft.mode == .freeform, let id = draft.activeID, currentLayout != nil,
                   let placement = draft.placement(for: id, sizes: sizes) {
                    let scale = Binding<CGFloat>(
                        get: { placement.transform.scale },
                        set: { draft.commitPlacement(for: id, sizes: sizes, absoluteScale: $0) })
                    HStack {
                        Text("缩放")
                        Slider(value: scale, in: 0.25...placement.maximumScale)
                            .accessibilityIdentifier("collage.scale")
                        Text("\(Int((placement.transform.scale * 100).rounded()))%")
                            .monospacedDigit().frame(minWidth: 50, alignment: .trailing)
                    }
                }
                Picker("输出质量", selection: $quality) {
                    ForEach(CompressionLevel.allCases, id: \.self) { level in Text(level.displayName).tag(level) }
                }
                .pickerStyle(.segmented).accessibilityIdentifier("collage.quality")
            }
            .padding(.top, 14)
        } label: {
            Label("排版与画质", systemImage: "slider.horizontal.3").font(.subheadline.weight(.medium))
        }
        .padding().background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("collage.settings")
    }

    private func slider(_ name: LocalizedStringKey, _ value: Binding<CGFloat>) -> some View {
        HStack {
            Text(name)
            Slider(value: value, in: 0...30, step: 1)
            Text("\(Int(value.wrappedValue)) mm").font(.caption.monospacedDigit()).frame(minWidth: 50)
        }
    }

    private var outputBar: some View {
        HStack(spacing: 12) {
            Picker("导出格式", selection: $format) {
                ForEach(Format.allCases, id: \.self) { value in Text(value.fileExtension.uppercased()).tag(value) }
            }
            .pickerStyle(.segmented).accessibilityIdentifier("collage.format")
            Button(action: generate) {
                Label("生成拼图", systemImage: "square.and.arrow.up").font(.subheadline.bold())
                    .onAccentForeground().frame(minHeight: 28)
            }
            .buttonStyle(.borderedProminent)
            .disabled(currentLayout == nil || job != nil)
            .accessibilityIdentifier("collage.generate")
        }
        .padding(.horizontal, 16).padding(.vertical, 10).background(.bar)
    }

    private func measure(_ snapshot: CollageInput) async {
        measured = nil
        issue = nil
        guard snapshot.items.count == draft.visible.count else {
            issue = String(localized: "所选页面已移除，请重新选页。")
            return
        }
        do {
            let values = try await snapshot.sizes()
            try Task.checkCancellation()
            guard input == snapshot else { return }
            sizes = values
            measured = snapshot
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }

    private func beginAdding(_ source: AddSource) {
        beforeAdding = Set(document.pages.map(\.id))
        self.source = source
    }

    private func added(_ updated: ScanDocument?) {
        source = nil
        guard let updated else { return }
        let new = updated.orderedPages.filter { !beforeAdding.contains($0.id) }.map {
            CollagePageRef(documentID: updated.id, id: $0.id)
        }
        guard !new.isEmpty else { return }
        let selection = draft.visible + new
        if selection.count > draft.limit {
            pickAfterAdding = true
        } else {
            draft.replace(selection)
            draft.focused = new.first?.id
        }
    }

    private func generate() {
        guard let layout = currentLayout, job == nil else { return }
        let source = input, settings = draft, output = format, compression = quality
        let name = DocumentNaming.fileName(for: document.title, suffix: settings.mode == .idCard ? " - 证件正反面" : " - 拼图",
                                            pathExtension: output.fileExtension)
        let documentID = document.id
        job = Task { @MainActor in
            var file: URL?
            defer { if !Task.isCancelled { job = nil } }
            do {
                let directory = try ScanProcessor.makeExportDirectory(for: documentID)
                let url = directory.appendingPathComponent(name)
                file = url
                let completed = try await source.generate(layout, url: url, format: output, compression: compression)
                try Task.checkCancellation()
                guard source == input, settings == draft else {
                    throw FlatlyCoreError.processingFailed("拼图页已发生变化，请重新生成。")
                }
                result = completed
            } catch {
                if let file { ScanProcessor.removeTemporaryExport([file]) }
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func cancel() {
        job?.cancel()
        job = nil
    }
}
