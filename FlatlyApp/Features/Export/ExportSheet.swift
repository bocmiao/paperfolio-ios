import SwiftUI
import FlatlyCore

/// Export options for a document: a header (first page, title, page count), format, page size
/// and compression, with one bottom action offering Share or Save to Files.
/// Files are produced in the background by `ExportService` (via `ScanProcessor`) into a temporary
/// folder. The chosen settings are remembered and reused by the one-tap "Share PDF".
/// An optional password (this sheet only, never stored) encrypts the PDF.
struct ExportSheet: View {
    let document: ScanDocument

    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    @AppStorage("exportFormat") private var format: ExportFormat = .pdf
    @AppStorage("exportPageSize") private var pageSize: PageSizeOption = .regionDefault
    @AppStorage("exportCompression") private var compression: CompressionLevel = .low
    /// Plain view state, deliberately not `@AppStorage`/`@SceneStorage`: the password applies to
    /// this sheet's exports only and is gone when the sheet closes.
    @State private var pdfPassword: String?
    @State private var searchablePDF = false
    @State private var pageRange = ""
    @State private var previewFiles: ExportedFiles?
    @State private var previewOwner: ExportedFiles?
    @State private var previewHandoff: Destination?

    @State private var exportTask: Task<Void, Never>?
    @State private var exportLabel: LocalizedStringKey = "Exporting…"
    @State private var shareFiles: ExportedFiles?
    @State private var saveFiles: ExportedFiles?
    @State private var errorMessage: String?
    @State private var savedMessageVisible = false

    @State private var chooseDestination = false

    private enum Destination { case share, files, preview }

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
                Section {
                    Button { export(to: .preview) } label: {
                        Label("预览成品与大小", systemImage: "doc.viewfinder")
                    }
                    .disabled(exportTask != nil || !validRange(count: pageCount))
                    .accessibilityIdentifier("export.preview")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.scanCanvas)
            .safeAreaInset(edge: .bottom) {
                Button { chooseDestination = true } label: {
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
                .confirmationDialog(
                    Text("Export \(format.displayName)"), isPresented: $chooseDestination, titleVisibility: .visible
                ) {
                    Button("Save to Files") { export(to: .files) }
                        .accessibilityIdentifier("export.saveButton")
                    Button("Share") { export(to: .share) }
                        .accessibilityIdentifier("export.shareButton")
                    Button("Cancel", role: .cancel) {}
                } message: { Text(document.title) }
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
                if format != .png {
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
            // Shared files stay until the document is deleted or the next launch:
            // AirDrop (which can continue after the sheet closes) and Copy may still read them.
            .sheet(item: $previewFiles, onDismiss: finishPreview) { files in
                ExportPreviewPanel(files: files, share: { leavePreview(for: .share) },
                                   save: { leavePreview(for: .files) }, close: { previewFiles = nil })
            }
            .sheet(item: $shareFiles) { files in
                ShareSheet(items: files.urls) { completed in
                    if !completed { ScanProcessor.removeTemporaryExport(files.urls) }
                    shareFiles = nil
                }
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
            }
            .sheet(item: $saveFiles) { files in
                DocumentExportPicker(urls: files.urls) { saved in
                    saveFiles = nil
                    if saved { savedMessageVisible = true }
                }
                .ignoresSafeArea()
                .onDisappear {
                    // The picker copies (asCopy) and the copy is complete when it reports back, so
                    // the temp files can go whether the user saved, cancelled or swiped away.
                    let urls = files.urls
                    Task.detached(priority: .utility) { ScanProcessor.removeTemporaryExport(urls) }
                }
            }
            .alert(Text("Saved to Files"), isPresented: $savedMessageVisible) {
                Button("OK", role: .cancel) {}
            }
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

    private func leavePreview(for destination: Destination) {
        previewHandoff = destination
        previewFiles = nil
    }

    private func finishPreview() {
        guard let files = previewOwner else { return }
        previewOwner = nil
        switch previewHandoff {
        case .share: shareFiles = files
        case .files: saveFiles = files
        default: Task.detached(priority: .utility) { ScanProcessor.removeTemporaryExport(files.urls) }
        }
        previewHandoff = nil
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
                Picker("Quality", selection: $compression) {
                    ForEach(CompressionLevel.allCases, id: \.self) { level in
                        Text(level.displayName).tag(level)
                    }
                }
                .accessibilityIdentifier("export.compressionPicker")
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

    private func export(to destination: Destination) {
        guard exportTask == nil else { return }
        let documentID = document.id
        let format = format, pageSize = pageSize, compression = compression
        let password = format == .pdf ? pdfPassword : nil
        let range = pageRange
        let textMode: PDFTextLayerMode = searchablePDF && format == .pdf ? .searchable : .imageOnly
        let services = services
        exportLabel = "Exporting…"

        exportTask = Task {
            do {
                let prepared = try await ExportService.prepareRequest(
                    documentID: documentID, format: format, pageSize: pageSize, compression: compression,
                    password: password, textMode: textMode, pageRange: range, services: services, onRecognizing: { exportLabel = "Recognizing text…" }
                )
                guard !Task.isCancelled else { return }
                guard let request = prepared else {
                    exportTask = nil
                    return
                }
                exportLabel = "Exporting…"
                let urls = try await ExportService.export(request, services: services)
                guard !Task.isCancelled else {
                    ScanProcessor.removeTemporaryExport(urls)
                    return
                }
                exportTask = nil
                switch destination {
                case .preview:
                    let files = ExportedFiles(urls: urls)
                    previewOwner = files
                    previewFiles = files
                case .share: shareFiles = ExportedFiles(urls: urls)
                case .files: saveFiles = ExportedFiles(urls: urls)
                }
            } catch {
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
        case .png: "Keep the edited pixels, one image per page."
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
