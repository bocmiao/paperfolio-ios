import SwiftUI
import FlatlyCore

/// Export options for a document: a header (first page, title, page count), format, page size
/// and compression, with a measured preview before Share or Save to Files.
/// Files are produced in the background by `ExportService` (via `ScanProcessor`) into a temporary
/// folder. Compression settings can be changed here and in the library's PDF shortcut.
/// An optional password (this sheet only, never stored) encrypts the PDF.
struct ExportSheet: View {
    let document: ScanDocument

    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    @AppStorage("exportFormat") private var format: ExportFormat = .pdf
    @AppStorage("exportPageSize") private var pageSize: PageSizeOption = .regionDefault
    @AppStorage("exportCompression") private var compression: CompressionLevel = .low
    @AppStorage("exportPNGResolution") private var pngResolution: PNGExportResolution = .original
    /// Plain view state, deliberately not `@AppStorage`/`@SceneStorage`: the password applies to
    /// this sheet's exports only and is gone when the sheet closes.
    @State private var pdfPassword: String?
    @State private var searchablePDF = false
    @State private var pageRange = ""
    @State private var result: MeasuredExport?
    @State private var exportTask: Task<Void, Never>?
    @State private var exportLabel: LocalizedStringKey = "Exporting…"
    @State private var errorMessage: String?

    var body: some View {
        let pageCount = document.pages.count
        NavigationStack {
            Form {
                Section {
                    ExportDocumentHeader(document: document)
                        .listRowBackground(Color.accentColor.opacity(0.09))
                }

                Section {
                    ForEach(ExportFormat.allCases) { option in
                        formatRow(option)
                    }
                } header: {
                    Text("File Format").font(.headline).foregroundStyle(.primary).textCase(nil)
                }

                compressionOptions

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
                        Text("逐页导出或拼成一张后，均可在成品页保存到相册。")
                    }
                    .disabled(!validRange(count: pageCount) || exportTask != nil)
                }

                if pageCount > 1 {
                    Section("导出页码") {
                        TextField("全部页面", text: $pageRange)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .accessibilityLabel("导出页码")
                            .accessibilityIdentifier("export.pageRange")
                        Text(rangeDescription(count: pageCount)).font(.footnote)
                            .foregroundStyle(validRange(count: pageCount) ? Color.secondary : Color.red)
                    }
                }

                if format == .pdf {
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
                            Text("优先使用已提取的文字，缺少文字层的页面将在导出时提取。")
                        }
                        if pdfPassword != nil { Text("The exported PDF will ask for this password.") }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.scanCanvas)
            .safeAreaInset(edge: .bottom) {
                Button(action: generate) {
                    Label("Export \(format.displayName)", systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .onAccentForeground()
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .controlSize(.large)
                .disabled(!validRange(count: pageCount) || exportTask != nil)
                .accessibilityIdentifier("export.actionButton")
                .accessibilityHint(format == .pdf ? Text("生成后可查看文件大小、预览、分享或存储到文件。") : Text("预览后可保存到相册、分享或存储到文件。"))
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(Color.scanCanvas)
            }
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
            }
            .onChange(of: format) { _, _ in searchablePDF = false }

            .progressOverlay(exportTask != nil, label: exportLabel, onCancel: cancelExport)
            .modifier(ExportResultPresenter(result: $result))
            .alert(
                Text("Export Failed"),
                isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
            ) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onDisappear { cancelExport() }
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

    private var compressionOptions: some View {
        Section {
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
        } header: {
            Text(format == .png ? "PNG 尺寸" : "压缩质量")
                .font(.headline).foregroundStyle(.primary).textCase(nil)
        } footer: {
            if format == .png {
                if let limit = pngResolution.maxPixelDimension {
                    Text("最长边限制为 \(limit.formatted(.number.grouping(.never))) 像素，再以 PNG 无损编码。")
                } else {
                    Text("保留处理后的全部像素，以 PNG 无损编码。")
                }
            } else {
                switch compression {
                case .low: Text("保留处理后的分辨率，适合放大阅读和打印。")
                case .medium: Text("适度压缩图像，兼顾文稿清晰度和文件大小。")
                case .high: Text("最长边限制为 1600 像素，适合通过聊天或邮件发送。")
                }
            }
        }
    }

    private func formatRow(_ option: ExportFormat) -> some View {
        let selected = format == option
        return Button {
            format = option
        } label: {
            HStack(spacing: 14) {
                Image(systemName: option.symbol)
                    .font(.title3)
                    .foregroundStyle(option.iconColor)
                    .frame(width: 34, height: 40)
                    .background(option.iconColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 3) {
                    Text(option.selectionTitle).font(.body.weight(.semibold)).foregroundStyle(.primary)
                    Text(option.selectionHint).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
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


    // MARK: Export

    private func generate() {
        guard exportTask == nil else { return }
        let documentID = document.id
        let format = format, pageSize = pageSize, compression = compression
        let pngResolution = pngResolution
        let password = format == .pdf ? pdfPassword : nil
        let range = pageRange
        let textMode: PDFTextLayerMode = searchablePDF && format == .pdf ? .searchable : .imageOnly
        let services = services
        exportLabel = "Exporting…"

        exportTask = Task {
            var urls: [URL] = []
            do {
                let prepared = try await ExportService.prepareRequest(
                    documentID: documentID, format: format, pageSize: pageSize, compression: compression,
                    pngResolution: pngResolution, password: password, textMode: textMode, pageRange: range,
                    services: services, onRecognizing: { exportLabel = "Recognizing text…" }
                )
                guard !Task.isCancelled else { return }
                guard let request = prepared else {
                    exportTask = nil
                    return
                }
                exportLabel = "Exporting…"
                urls = try await ExportService.export(request, services: services)
                let measured = try await MeasuredExport.measure(urls)
                try Task.checkCancellation()
                exportTask = nil
                result = measured
            } catch {
                ScanProcessor.removeTemporaryExport(urls)
                // A cancelled export was already cleared by `cancelExport`.
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                exportTask = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cancelExport() {
        exportTask?.cancel()
        exportTask = nil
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

    var iconColor: Color {
        switch self {
        case .pdf: .red
        case .jpg: .orange
        case .png: .blue
        }
    }
}
