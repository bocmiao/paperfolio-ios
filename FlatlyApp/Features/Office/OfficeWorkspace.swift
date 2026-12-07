import SwiftUI
import FlatlyCore
import UniformTypeIdentifiers

private extension OfficeFormat {
    var contentType: UTType {
        switch self {
        case .csv: .commaSeparatedText
        case .txt: .plainText
        default: UTType(filenameExtension: rawValue) ?? .data
        }
    }
    var details: String {
        switch self {
        case .docx: "按原页插入分页符，文字转为可编辑段落，使用 Word 自身的字体和分页。"
        case .xlsx: "每张扫描页对应一张工作表。单元格按文字位置推断，金额和编号保留识别原文。"
        case .pptx: "每张扫描页对应一张幻灯片，各行文字在原位置生成可编辑文本框。图片、印章和背景不会写入。"
        case .txt: "按扫描顺序导出可复制的 UTF-8 正文。"
        case .csv: "保存经校对的单元格。多页时第一列为原页码；可能被当作公式的内容会以文本导出。"
        }
    }
}

private struct OfficeFile: FileDocument {
    static var readableContentTypes: [UTType] { OfficeFormat.allCases.map(\.contentType) }
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct OfficeWorkspace: View {
    let document: ScanDocument
    @Environment(AppServices.self) private var services
    @State private var format = OfficeFormat.docx
    @State private var exporting = false
    @State private var exportTask: Task<Void, Never>?
    @State private var payload: OfficeFile?
    @State private var saving = false
    @State private var errorText: String?

    var body: some View {
        List {
            Section("输出格式") {
                Picker("文件类型", selection: $format) {
                    ForEach(OfficeFormat.allCases) { Text("\($0.title)（\($0.rawValue.uppercased())）").tag($0) }
                }
                Text(format.details).font(.footnote).foregroundStyle(.secondary)
            }
            Section("校对扫描页") {
                ForEach(document.orderedPages) { page in
                    if let result = page.ocr, result.recognitionFailed != true {
                        if format == .xlsx || format == .csv {
                            NavigationLink("第 \(page.index + 1) 页 · 校对表格") {
                                OfficeTableEditor(page: page, result: result)
                            }
                        } else if !result.lines.isEmpty {
                            NavigationLink("第 \(page.index + 1) 页 · 校对 \(result.lines.count) 行文字") {
                                OCRLineReview(page: page, result: result)
                            }
                        } else {
                            Text("第 \(page.index + 1) 页 · 未找到文字").foregroundStyle(.secondary)
                        }
                    } else {
                        Label("第 \(page.index + 1) 页 · 待识别", systemImage: "text.viewfinder")
                    }
                }
            }
            Button {
                exportTask = Task { await prepare() }
            } label: {
                HStack {
                    if exporting { ProgressView().controlSize(.small) }
                    Label(exporting ? "正在准备文件…" : "保存 \(format.rawValue.uppercased())", systemImage: "square.and.arrow.down")
                }
            }.disabled(document.pages.isEmpty || exporting)
        }
        .navigationTitle("Office 导出")
        .disabled(exporting)
        .fileExporter(isPresented: $saving, document: payload, contentType: format.contentType,
                      defaultFilename: DocumentNaming.fileName(for: document.title, pathExtension: format.rawValue)) { result in
            payload = nil
            if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError { errorText = error.localizedDescription }
        }
        .alert("无法导出", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好") { errorText = nil }
        } message: { Text(errorText ?? "") }
        .onDisappear { exportTask?.cancel() }
    }

    @MainActor private func prepare() async {
        exporting = true
        defer { exporting = false; exportTask = nil }
        let id = document.id
        let ids = document.orderedPages.map(\.id)
        await services.assembler.recognizePendingText(forPageIDs: ids)
        guard !Task.isCancelled else { return }
        guard let current = services.store.document(id: id), current.orderedPages.map(\.id) == ids,
              current.orderedPages.allSatisfy({ $0.ocr != nil && $0.ocr?.recognitionFailed != true && !services.assembler.isRendering(pageID: $0.id) }) else {
            errorText = "有页面尚未完成识别。请检查原图并重试，待所有页面更新后再导出。"
            return
        }
        let pages = current.orderedPages.compactMap { page -> OfficePage? in
            guard let result = page.ocr else { return nil }
            let ratio = page.widthPx > 0 && page.heightPx > 0 ? Double(page.widthPx) / Double(page.heightPx) : 0.707
            return OfficePage(result: result, imageAspectRatio: ratio)
        }
        let tabular = format == .xlsx || format == .csv
        guard pages.contains(where: { page in
            tabular ? page.table.contains { $0.contains { !$0.isEmpty } } : !page.result.readableText.isEmpty
        }) else {
            errorText = "这些页面尚无可导出的内容。可以重新识别，或在表格校对中录入单元格。"
            return
        }
        let chosen = format
        do {
            let data = try await Task.detached(priority: .userInitiated) { try OfficeWriter.data(format: chosen, pages: pages) }.value
            try Task.checkCancellation()
            payload = OfficeFile(data)
            saving = true
        } catch is CancellationError {
            return
        } catch { errorText = error.localizedDescription }
    }
}

private struct OfficeTableEditor: View {
    let page: ScanPage
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var cells: [[String]]
    @State private var baseline: Data?
    @State private var changed = false
    @State private var conflict = false

    init(page: ScanPage, result: OCRResult) {
        self.page = page
        let grid = result.tableOverride ?? OfficeLayout.cells(in: result.lines)
        _cells = State(initialValue: grid.isEmpty ? [[""]] : grid)
        _baseline = State(initialValue: page.ocrData)
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text("依文字位置推断行列。可改写单元格或补行、补列。")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(cells.indices, id: \.self) { row in
                        HStack {
                            Text("\(row + 1)").font(.caption).foregroundStyle(.secondary).frame(width: 32)
                            ForEach(cells[row].indices, id: \.self) { col in
                                TextField("\(OfficeWriter.columnName(col))\(row + 1)", text: $cells[row][col], axis: .vertical)
                                    .textFieldStyle(.roundedBorder).frame(width: 132)
                                    .accessibilityLabel("第 \(row + 1) 行，第 \(col + 1) 列")
                            }
                        }
                    }
                }.padding()
            }
            HStack {
                Button("添一行", systemImage: "plus") {
                    cells.append(Array(repeating: "", count: max(1, cells.map(\.count).max() ?? 1)))
                }
                Spacer()
                Button("添一列", systemImage: "plus") { for row in cells.indices { cells[row].append("") } }
            }.padding()
        }
        .onChange(of: cells) { changed = true }
        .navigationTitle("第 \(page.index + 1) 页表格")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    guard page.ocrData == baseline, var result = page.ocr else { conflict = true; return }
                    result.tableOverride = cells
                    services.store.updateOCR(page, result: result)
                    dismiss()
                }.disabled(!changed)
            }
        }
        .alert("页面已重新识别，请返回后再校对。", isPresented: $conflict) { Button("好") {} }
    }
}
