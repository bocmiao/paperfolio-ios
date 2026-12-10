import SwiftUI
import FlatlyCore

/// The settings screen owns persistent defaults. Selections here belong to this sheet only.
struct ExportSheet: View {
    let document: ScanDocument
    let quickDocumentIDs: [UUID]?

    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    @State private var format: ExportFormat
    @State private var pageSize: PageSizeOption
    @State private var compression: CompressionLevel
    @State private var pngResolution: PNGExportResolution
    @State private var pdfPassword: String?
    @State private var searchablePDF = false
    @State private var pageRange = ""
    @State private var limitMB = 0
    @State private var customMB = ""
    @State private var staging = ExportStaging()
    @FocusState private var editing: Bool

    init(document: ScanDocument, initialFormat: ExportFormat? = nil, quickDocumentIDs: [UUID]? = nil) {
        self.document = document
        self.quickDocumentIDs = quickDocumentIDs
        let defaults = UserDefaults.standard
        let preferred = defaults.string(forKey: "exportFormat").flatMap(ExportFormat.init(rawValue:))
        _format = State(initialValue: quickDocumentIDs == nil ? (initialFormat ?? preferred ?? .pdf) : .pdf)
        _pageSize = State(initialValue: defaults.string(forKey: "exportPageSize")
            .flatMap(PageSizeOption.init(rawValue:)) ?? .regionDefault)
        _compression = State(initialValue: defaults.string(forKey: "exportCompression")
            .flatMap(CompressionLevel.init(rawValue:)) ?? .medium)
        _pngResolution = State(initialValue: defaults.string(forKey: "exportPNGResolution")
            .flatMap(PNGExportResolution.init(rawValue:)) ?? .original)
    }

    private var limit: Int64? {
        if limitMB == -1 { return ExportSizeEstimate.limitBytes(customMB) }
        return limitMB == 0 ? nil : Int64(limitMB) * 1_000_000
    }

    private var invalidLimit: Bool { limitMB == -1 && limit == nil }

    private var currentPlan: ExportPlan? {
        guard !invalidLimit,
              let sources = ExportPlan.sources(ids: quickDocumentIDs ?? [document.id],
                                               range: pageRange, services: services) else { return nil }
        return ExportPlan(sources: sources, range: pageRange, format: format, pageSize: pageSize,
                          tier: format == .png ? ExportTier(pngResolution) : ExportTier(compression),
                          limit: limit, searchable: format == .pdf && searchablePDF,
                          password: format == .pdf ? pdfPassword : nil)
    }

    var body: some View {
        @Bindable var staging = staging
        let pageCount = document.pages.count
        let plan = currentPlan
        NavigationStack {
            Form {
                Section {
                    if let ids = quickDocumentIDs, ids.count > 1 {
                        Label("批量分享 · \(ids.count) 份 PDF", systemImage: "doc.on.doc.fill")
                            .font(.headline).foregroundStyle(Color.accentColor)
                    } else {
                        ExportDocumentHeader(document: document)
                            .listRowBackground(Color.accentColor.opacity(0.075))
                    }
                }

                if quickDocumentIDs == nil {
                    Section {
                        HStack(spacing: 8) {
                            ForEach(ExportFormat.allCases) { option in formatRow(option) }
                        }
                        Text(format.selectionHint).font(.footnote).foregroundStyle(.secondary)
                    }
                }

                compressionOptions(plan)
                sizeLimitOptions

                if format != .pdf, pageCount > 0 {
                    Section {
                        NavigationLink {
                            CollageDesk(document: document, initialMode: .idCard, pageRange: pageRange,
                                        initialFormat: format == .png ? .png : .jpeg)
                        } label: {
                            Label("证件正反面拼成一张", systemImage: "person.text.rectangle")
                        }
                        .accessibilityIdentifier("export.idCard")
                        NavigationLink {
                            CollageDesk(document: document, initialMode: pageCount > 2 ? .grid : .vertical,
                                        pageRange: pageRange, initialFormat: format == .png ? .png : .jpeg)
                        } label: {
                            Label("手动拼图", systemImage: "square.grid.2x2")
                        }
                        .accessibilityIdentifier("export.collage")
                    } footer: {
                        Text("逐页导出或拼成一张后，均可在成品页保存到相册。拼图使用独立的输出设置。")
                    }
                    .disabled(!validRange(count: pageCount) || staging.exporting)
                }

                if pageCount > 1, quickDocumentIDs == nil {
                    Section("导出页码") {
                        TextField("全部页面", text: $pageRange)
                            .focused($editing)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .accessibilityLabel("导出页码")
                            .accessibilityIdentifier("export.pageRange")
                        Text(rangeDescription(count: pageCount)).font(.footnote)
                            .foregroundStyle(validRange(count: pageCount) ? Color.secondary : Color.red)
                    }
                }

                if format == .pdf, quickDocumentIDs == nil {
                    Section {
                        Toggle(isOn: $searchablePDF) {
                            Label("可搜索 PDF", systemImage: "text.magnifyingglass")
                        }
                        .accessibilityHint("开启后提取尚无文字层的页面，并在副本中加入可选取、可搜索的文字。")
                        .accessibilityIdentifier("export.searchablePDF")
                    } header: {
                        Text("PDF Options").font(.headline).foregroundStyle(.primary).textCase(nil)
                    } footer: {
                        if searchablePDF {
                            Text("点导出时才提取缺少的文字，届时将核对成品大小。")
                        }
                        if pdfPassword != nil { Text("The exported PDF will ask for this password.") }
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .scrollContentBackground(.hidden)
            .background(Color.scanCanvas)
            .safeAreaInset(edge: .bottom) { exportBar(plan) }
            .navigationTitle(Text("Export Document"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "chevron.backward") }
                        .accessibilityLabel("Back")
                        .accessibilityIdentifier("export.doneButton")
                }
                if format == .pdf {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink {
                            advancedOptions
                        } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("Export Settings")
                        .accessibilityIdentifier("export.advancedOptions")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { editing = false }
                }
            }
            .onChange(of: format) { _, _ in searchablePDF = false }
            .onChange(of: plan, initial: true) { _, new in staging.update(new, services: services) }
            .progressOverlay(staging.exporting, label: staging.recognizing ? "Recognizing text…" : "Exporting…",
                             onCancel: { staging.cancel() })
            .modifier(ExportResultPresenter(result: $staging.result, outputNote: resultSummary))
            .alert("仍超出目标大小", isPresented: $staging.confirmOverLimit) {
                Button("返回调整", role: .cancel) {}
                Button("仍然预览") {
                    if let currentPlan { staging.present(currentPlan, services: services, overrideLimit: true) }
                }
            } message: {
                if let files = staging.staged, let limit {
                    Text("已尝试可用档位，最小成品为 \(files.totalBytes.formatted()) 字节，超过 \(limit.formatted()) 字节。可减少页数、提高限额或改用其他格式。")
                }
            }
            .alert(
                Text("Export Failed"),
                isPresented: Binding(get: { staging.errorMessage != nil }, set: { if !$0 { staging.errorMessage = nil } })
            ) {
                Button("OK", role: .cancel) { staging.errorMessage = nil }
            } message: {
                Text(staging.errorMessage ?? "")
            }
        }
        .onDisappear { staging.cancel() }
    }

    private func validRange(count: Int) -> Bool {
        count > 0 && (pageRange.isEmpty || (try? PDFPageSelection.parse(pageRange, pages: count)) != nil)
    }

    private func rangeDescription(count: Int) -> String {
        guard !pageRange.isEmpty else { return "留空导出全部，也可输入 3,1-2 按指定顺序导出。" }
        guard let selected = try? PDFPageSelection.parse(pageRange, pages: count) else {
            return "请填写 1 至 \(count) 之间的页码，例如 1,3-5。"
        }
        return "按输入顺序导出 \(selected.count) 页。"
    }

    private func compressionOptions(_ plan: ExportPlan?) -> some View {
        Section {
            VStack(spacing: 9) {
                if format == .png {
                    Picker("PNG 尺寸", selection: $pngResolution) {
                        Text("原尺寸").tag(PNGExportResolution.original)
                        Text("均衡").tag(PNGExportResolution.standard)
                        Text("小文件").tag(PNGExportResolution.compact)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("export.pngResolution")
                } else {
                    Picker("压缩质量", selection: $compression) {
                        ForEach(CompressionLevel.allCases, id: \.self) { level in
                            Text(level.displayName).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("export.compressionPicker")
                }
                HStack(spacing: 2) {
                    ForEach(ExportTier.allCases, id: \.self) { tier in
                        let measured = staging.plan == plan ? staging.measurements[tier] : nil
                        let bytes = plan?.estimate(tier, using: staging.plan == plan ? staging.measurements : [:])
                        let value = bytes.map { (measured == nil ? "约 " : "") + MeasuredExport.sizeLabel($0) } ?? "—"
                        Text(value)
                            .font(.caption.weight(.medium)).monospacedDigit()
                            .foregroundStyle(tier == plan?.tier ? Color.accentColor : Color.secondary)
                            .lineLimit(1).minimumScaleFactor(0.72)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("\(name(tier))，\(value)")
                            .accessibilityIdentifier("export.estimate.\(tier.rawValue)")
                    }
                }
            }
            if let plan {
                let tier = staging.plan == plan ? (staging.actualTier ?? plan.tier) : plan.tier
                LabeledContent(format == .pdf ? "页面与图像" : "输出尺寸") {
                    Text(dimensions(plan, tier: tier)).multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("export.outputDimensions")
                }
                .font(.subheadline)
            }
        } header: {
            Text(format == .png ? "PNG 尺寸" : "分享清晰度")
                .font(.headline).foregroundStyle(.primary).textCase(nil)
        } footer: {
            if format == .png {
                Text("PNG 保持无损编码，缩小像素尺寸可减少体积。")
            } else {
                Text("仅调整导出副本，保留扫描原件。")
            }
        }
    }

    private var sizeLimitOptions: some View {
        Section {
            Picker("总大小上限", selection: $limitMB) {
                Text("不限").tag(0)
                ForEach([1, 2, 5, 10], id: \.self) { number in
                    Text("\(number) MB").tag(number)
                }
                Text("自定义").tag(-1)
            }
            .accessibilityIdentifier("export.limit")
            if limitMB == -1 {
                HStack {
                    TextField("例如 1.5", text: $customMB).keyboardType(.decimalPad)
                        .focused($editing)
                        .accessibilityLabel("自定义上限")
                        .accessibilityIdentifier("export.limit.custom")
                    Text("MB").foregroundStyle(.secondary)
                }
            }
        } footer: {
            if invalidLimit {
                Text("请输入有效的正数，最多 6 位小数。").foregroundStyle(.red)
            } else if limit != nil {
                Text("按所有文件合计，超出时自动尝试更小档位。仍超出会提醒你。1 MB = 1,000,000 字节。")
            }
        }
    }

    private func name(_ tier: ExportTier) -> String {
        if format == .png {
            switch tier {
            case .full: return "原尺寸"
            case .balanced: return "均衡"
            case .compact: return "小文件"
            }
        }
        return tier.compression.displayName
    }

    private func dimensions(_ plan: ExportPlan, tier: ExportTier) -> String {
        let prefix = plan.format == .pdf ? plan.pageSize.displayName + " · " : ""
        var sizes: Set<String> = []
        var longest = 0
        for page in plan.pages {
            let size = ExportSizeEstimate.dimensions(width: page.width, height: page.height,
                                                      format: plan.format, compression: tier.compression,
                                                      pngResolution: tier.png)
            guard size.width > 0, size.height > 0 else { return prefix + "按页面尺寸" }
            longest = max(longest, max(size.width, size.height))
            sizes.insert("\(size.width) × \(size.height)")
        }
        if sizes.count == 1, let size = sizes.first { return prefix + size + " px" }
        return prefix + "最长边至多 \(longest) px"
    }

    private var resultSummary: String? {
        guard let plan = staging.plan, let tier = staging.actualTier, let result = staging.result else { return nil }
        let quality = (plan.tier == tier ? "" : "自动调整为") + name(tier)
        if let limit = plan.limit, result.totalBytes > limit { return quality + " · 已超出上限" }
        return quality
    }

    private func exportBar(_ plan: ExportPlan?) -> some View {
        VStack(spacing: 8) {
            if let plan {
                let isCurrent = staging.plan == plan
                let chosen = isCurrent ? staging.actualTier ?? plan.tier : plan.tier
                let measured = isCurrent ? staging.staged?.totalBytes : nil
                let estimated = plan.estimate(plan.tier, using: isCurrent ? staging.measurements : [:])
                let over = isCurrent && staging.exceedsLimit
                HStack(alignment: .firstTextBaseline) {
                    Text("\(plan.pages.count) 页 · \(plan.fileCount) 个文件")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    if let bytes = measured ?? estimated {
                        Text((measured == nil ? "预计 " : "实测 ") + MeasuredExport.sizeLabel(bytes))
                            .font(.headline).monospacedDigit()
                            .foregroundStyle(over ? Color.orange : Color.primary)
                            .accessibilityIdentifier("export.liveSize")
                    } else {
                        Text("待测量").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if over {
                    Text("已尝试可用档位，仍超出上限 · \(name(chosen))").foregroundStyle(.orange).font(.footnote)
                        .accessibilityIdentifier("export.limit.exceeded")
                } else if measured != nil, chosen != plan.tier {
                    Text("已自动调整为「\(name(chosen))」，符合上限。").font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("export.limit.adapted")
                } else if plan.searchable {
                    Text("导出时添加文字层并核对大小").font(.footnote).foregroundStyle(.secondary)
                } else if isCurrent && staging.previewFailed {
                    Text("暂时无法测量，点导出重试。").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text(invalidLimit ? "请先填写有效的大小上限" : "请核对文稿与页码").font(.footnote).foregroundStyle(.secondary)
            }
            Button {
                editing = false
                if let currentPlan { staging.submit(currentPlan, services: services) }
            } label: {
                Label("Export \(format.displayName)", systemImage: "square.and.arrow.up")
                    .font(.headline)
                    .onAccentForeground()
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 14))
            .controlSize(.large)
            .disabled(plan == nil || staging.exporting || plan?.pages.contains(where: \.rendering) == true)
            .accessibilityIdentifier("export.actionButton")
            .accessibilityHint(format == .pdf ? Text("生成后可查看文件大小、预览、分享或存储到文件。") : Text("预览后可保存到相册、分享或存储到文件。"))
        }
        .padding(.horizontal).padding(.vertical, 10)
        .background(.regularMaterial)
    }

    private func formatRow(_ option: ExportFormat) -> some View {
        let selected = format == option
        return Button {
            format = option
        } label: {
            VStack(spacing: 5) {
                Image(systemName: option.symbol).font(.title3)
                Text(option.displayName).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(selected ? Color.accentColor.opacity(0.11) : Color.secondary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(option.selectionTitle))
        .accessibilityHint(Text(option.selectionHint))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("export.format.\(option.rawValue)")
    }

    private var advancedOptions: some View {
        Form {
            Section {
                if format == .pdf {
                    Picker("Page Size", selection: $pageSize) {
                        ForEach(PageSizeOption.allCases, id: \.self) { size in
                            Text(size.displayName).tag(size)
                        }
                    }
                    .accessibilityIdentifier("export.pageSizePicker")
                }
            }
            if format == .pdf {
                Section {
                    NavigationLink {
                        PDFPasswordView(password: $pdfPassword)
                    } label: {
                        LabeledContent("Password") {
                            pdfPassword == nil ? Text("Off") : Text("On")
                        }
                    }
                    .accessibilityIdentifier("export.passwordRow")
                }
            }
        }
        .navigationTitle(Text("Export Settings"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension ExportFormat {
    var selectionTitle: LocalizedStringKey {
        switch self {
        case .pdf: "PDF Document"
        case .jpg: "JPG Images"
        case .png: "PNG Images"
        }
    }

    var selectionHint: LocalizedStringKey {
        switch self {
        case .pdf: "Keep pages together for reading or printing."
        case .jpg: "Smaller images for sending, one per page."
        case .png: "每页生成一张 PNG，可保留原尺寸或缩小像素尺寸。"
        }
    }

    var symbol: String {
        switch self {
        case .pdf: "doc.richtext"
        case .jpg: "photo"
        case .png: "photo.on.rectangle"
        }
    }
}
