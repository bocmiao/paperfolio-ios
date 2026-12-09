import SwiftUI
import UIKit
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
    static var readableContentTypes: [UTType] { OfficeFormat.allCases.map(\.contentType) + [.zip] }
    let data: Data
    let name: String
    let type: UTType
    init(_ data: Data, name: String, type: UTType) {
        self.data = data
        self.name = name
        self.type = type
    }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        name = configuration.file.preferredFilename ?? "文稿"
        type = configuration.contentType
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct OfficeWorkspace: View {
    let document: ScanDocument
    @Environment(AppServices.self) private var services
    @State private var format = OfficeFormat.docx
    @State private var compressPackage = true
    @State private var zipText = false
    @State private var exportTask: Task<Void, Never>?
    @State private var payload: OfficeFile?
    @State private var saving = false
    @State private var savedName: String?
    @State private var errorText: String?

    private var needsText: Bool { document.pages.contains { $0.ocr == nil || $0.ocr?.recognitionFailed == true } }

    private var tabular: Bool { format == .xlsx || format == .csv }

    var body: some View {
        List {
            Section {
                Picker("文件类型", selection: $format) {
                    ForEach(OfficeFormat.allCases) { option in
                        Text("\(option.title) · \(option.rawValue.uppercased())").tag(option)
                    }
                }.pickerStyle(.navigationLink)
            } header: { Text("输出格式") } footer: { Text(format.details) }
            Section {
                if format == .txt || format == .csv {
                    Toggle("封装为 ZIP 压缩包", isOn: $zipText)
                        .accessibilityIdentifier("office.zipText")
                } else {
                    Toggle("无损压缩文件", isOn: $compressPackage)
                        .accessibilityIdentifier("office.compressPackage")
                }
            }
            if needsText {
                Section {
                    NavigationLink { OCRTextView(document: document) } label: {
                        Label("前往提取文字", systemImage: "text.viewfinder")
                    }.accessibilityIdentifier("office.extractText")
                } footer: { Text("Office 文件需要文字。提取后返回此处校对并保存。") }
            }
            Section {
                ForEach(document.orderedPages) { page in
                    if let result = page.ocr, result.recognitionFailed != true {
                        if tabular {
                            NavigationLink { OfficeTableEditor(page: page, result: result) } label: {
                                reviewRow(page: page, symbol: "tablecells", detail: result.tableOverride == nil ? "校对表格" : "已校对表格")
                            }.accessibilityIdentifier("office.review.\(page.index + 1)")
                        } else if !result.lines.isEmpty {
                            NavigationLink { OCRLineReview(page: page, result: result) } label: {
                                reviewRow(page: page, symbol: "text.viewfinder",
                                          detail: "\(result.lines.count) 行文字" + (result.manuallyReviewed == true ? " · 已校对" : " · 校对文字"))
                            }.accessibilityIdentifier("office.review.\(page.index + 1)")
                        } else {
                            reviewRow(page: page, symbol: "doc", detail: "未找到文字")
                        }
                    } else {
                        reviewRow(page: page, symbol: "text.viewfinder",
                                  detail: page.ocr?.recognitionFailed == true ? "提取失败，可手动重试" : "尚未提取文字")
                    }
                }
            } header: { Text("校对扫描页 · \(document.pages.count) 页") }
        }
        .disabled(exportTask != nil || saving)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                if let savedName {
                    Label("已保存 \(savedName)", systemImage: "checkmark.circle.fill")
                        .font(.footnote).accessibilityIdentifier("office.savedResult")
                }
                if exportTask != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在准备文件…")
                        Spacer()
                        Button("取消") { exportTask?.cancel() }.frame(minHeight: 44)
                    }
                } else if let payload {
                    Text(payload.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text("\(MeasuredExport.sizeLabel(Int64(payload.data.count))) · \(payload.data.count.formatted()) 字节")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("office.resultSize")
                    Button { saving = true } label: {
                        Label("Save to Files", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity, minHeight: 38)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("office.confirmSave")
                } else {
                    Button {
                        savedName = nil
                        exportTask = Task { await prepare() }
                    } label: {
                        Label("生成文件并查看大小", systemImage: "doc.badge.gearshape")
                            .frame(maxWidth: .infinity, minHeight: 38)
                    }.buttonStyle(.borderedProminent)
                        .disabled(document.pages.isEmpty || needsText || saving)
                        .accessibilityIdentifier("office.saveFile")
                }
            }.padding(.horizontal).padding(.vertical, 8).background(.bar)
        }
        .navigationTitle("Office 导出")
        .onChange(of: format) { invalidateResult() }
        .onChange(of: zipText) { invalidateResult() }
        .onChange(of: compressPackage) { invalidateResult() }
        .onChange(of: document.modifiedAt) { invalidateResult() }
        .fileExporter(isPresented: $saving, document: payload, contentType: payload?.type ?? format.contentType,
                      defaultFilename: payload?.name) { result in
            let size = payload.map { MeasuredExport.sizeLabel(Int64($0.data.count)) }
            payload = nil
            switch result {
            case let .success(url):
                savedName = [url.lastPathComponent, size].compactMap { $0 }.joined(separator: " · ")
                UIAccessibility.post(notification: .announcement, argument: "已保存 \(url.lastPathComponent)")
            case let .failure(error):
                if (error as NSError).code != NSUserCancelledError { errorText = error.localizedDescription }
            }
        }
        .alert("无法导出", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好") { errorText = nil }
        } message: { Text(errorText ?? "") }
        .onDisappear { exportTask?.cancel() }
    }

    private func invalidateResult() {
        guard !saving else { return }
        payload = nil
        savedName = nil
    }

    private func reviewRow(page: ScanPage, symbol: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.tint).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("第 \(page.index + 1) 页")
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }.frame(minHeight: 44).accessibilityElement(children: .combine)
    }

    @MainActor private func prepare() async {
        defer { exportTask = nil }
        let id = document.id
        let ids = document.orderedPages.map(\.id)
        guard !Task.isCancelled else { return }
        guard let current = services.store.document(id: id), current.deletedAt == nil, current.orderedPages.map(\.id) == ids,
              current.orderedPages.allSatisfy({ $0.ocr != nil && $0.ocr?.recognitionFailed != true && !services.assembler.isRendering(pageID: $0.id) }) else {
            errorText = "请先提取所有页面的文字，或等待正在编辑的页面保存。"
            return
        }
        let modified = current.modifiedAt
        let pages = current.orderedPages.compactMap { page -> OfficePage? in
            guard let result = page.ocr else { return nil }
            let ratio = page.widthPx > 0 && page.heightPx > 0 ? Double(page.widthPx) / Double(page.heightPx) : 210.0 / 297.0
            return OfficePage(result: result, imageAspectRatio: ratio)
        }
        guard pages.contains(where: { page in
            tabular ? page.table.contains { $0.contains { !$0.isEmpty } } : !page.result.readableText.isEmpty
        }) else {
            errorText = tabular ? "表格中没有内容。请先打开一页填入单元格。" : "这些页面没有可导出的文字。请先检查原图或重新识别。"
            return
        }
        let chosen = format
        let compress = compressPackage
        let wrap = (chosen == .txt || chosen == .csv) && zipText
        let rawName = DocumentNaming.fileName(for: current.title, pathExtension: chosen.rawValue)
        let fileName = wrap ? DocumentNaming.fileName(for: current.title, suffix: "." + chosen.rawValue, pathExtension: "zip") : rawName
        do {
            let worker = Task.detached(priority: .userInitiated) {
                let bytes = try OfficeWriter.data(format: chosen, pages: pages, compressPackage: compress)
                try Task.checkCancellation()
                return wrap ? try OfficeArchive.wrapping(bytes, fileName: rawName) : bytes
            }
            let data = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            try Task.checkCancellation()
            guard let latest = services.store.document(id: id), latest.deletedAt == nil, latest.modifiedAt == modified,
                  latest.orderedPages.map(\.id) == ids, !ids.contains(where: { services.assembler.isRendering(pageID: $0) }) else {
                errorText = "文档刚刚更新，请重新生成文件。"
                return
            }
            payload = OfficeFile(data, name: fileName, type: wrap ? .zip : chosen.contentType)
        } catch is CancellationError {
            return
        } catch { errorText = error.localizedDescription }
    }
}

private struct OfficeTableEditor: View {
    let page: ScanPage
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var columnWidth: CGFloat = 120
    @State private var original: OCRResult
    @State private var initialCells: [[String]]
    @State private var cells: [[String]]
    @State private var conflict = false

    init(page: ScanPage, result: OCRResult) {
        self.page = page
        let grid = OfficeLayout.editableCells(result.tableOverride ?? OfficeLayout.cells(in: result.lines))
        _original = State(initialValue: result)
        _initialCells = State(initialValue: grid)
        _cells = State(initialValue: grid)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("按原图位置推断行列。左右滑动查看其余列。")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("行").frame(width: 34)
                        ForEach(0..<(cells.first?.count ?? 0), id: \.self) { col in
                            Text(OfficeWriter.columnName(col)).frame(width: columnWidth)
                        }
                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary).accessibilityHidden(true)
                    ForEach(cells.indices, id: \.self) { row in
                        HStack {
                            Text("\(row + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 34)
                            ForEach(cells[row].indices, id: \.self) { col in
                                let address = "\(OfficeWriter.columnName(col))\(row + 1)"
                                TextField(address, text: $cells[row][col], axis: .vertical)
                                    .textFieldStyle(.roundedBorder).frame(width: columnWidth)
                                    .frame(minHeight: 44)
                                    .accessibilityLabel("单元格 \(address)，第 \(row + 1) 行，第 \(col + 1) 列")
                                    .accessibilityIdentifier("review.cell.\(address)")
                            }
                        }
                    }
                }.padding(.horizontal)
            }.scrollDismissesKeyboard(.interactively)
            HStack {
                Button("添加行", systemImage: "plus") {
                    cells.append(Array(repeating: "", count: cells.first?.count ?? 1))
                }
                Spacer()
                Button("添加列", systemImage: "plus") { for row in cells.indices { cells[row].append("") } }
            }.buttonStyle(.bordered).padding(.horizontal).padding(.bottom, 5)
        }
        .navigationTitle("第 \(page.index + 1) 页表格")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(ReviewExitControls(changed: cells != initialCells, save: save))
        .alert("无法保存本页表格", isPresented: $conflict) { Button("好") {} } message: {
            Text("页面已更新或移除。可先拷贝修改后的内容，再返回检查最新原稿。")
        }
    }

    private func save() {
        guard let current = services.store.page(id: page.id), current.document?.deletedAt == nil,
              !services.assembler.isRendering(pageID: current.id),
              let update = OCRReviewEdits.applyingTable(cells, original: original, current: current.ocr) else {
            conflict = true
            return
        }
        services.store.updateOCR(current, result: update)
        UIAccessibility.post(notification: .announcement, argument: "已保存第 \(current.index + 1) 页表格")
        dismiss()
    }
}
