import AVFoundation
import CoreTransferable
import SwiftUI
import Translation
import UIKit
import UniformTypeIdentifiers
import FlatlyCore

struct ReadingDesk: View {
    let document: ScanDocument
    @Environment(AppServices.self) private var services
    @State private var fields = ReceiptFields()
    @State private var loadedFields = false
    @State private var page = 0
    @State private var speaking = AVSpeechSynthesizer()
    @State private var translating = false
    @State private var notice = ""
    @State private var resultFiles: MeasuredExport?
    @State private var exporting = false

    private var key: String { "paperfolio.fields." + document.id.uuidString }
    private var text: String { document.orderedPages.indices.contains(page) ? document.orderedPages[page].ocrText : "" }

    var body: some View {
        Form {
            Section {
                NavigationLink { BarcodeDesk(document: document) } label: {
                    Label("识别二维码与条形码", systemImage: "barcode.viewfinder")
                }
                .accessibilityIdentifier("reading.barcodes")
            }
            if document.pages.contains(where: { $0.ocr == nil || $0.ocr?.recognitionFailed == true }) {
                Section {
                    NavigationLink { OCRTextView(document: document) } label: {
                        Label("前往提取文字", systemImage: "text.viewfinder")
                    }
                } footer: { Text("提取后可朗读、翻译并识别票据字段。也可以直接手填字段。") }
            }
            Section {
                TextField("日期", text: $fields.date)
                TextField("商户", text: $fields.merchant)
                TextField("票据号码", text: $fields.reference)
                TextField("总金额", text: $fields.total)
                Button("从已提取文字填写候选值") { fields = .suggest(from: document.ocrText) }
                    .disabled(document.ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("保存核对结果") {
                    if let data = try? JSONEncoder().encode(fields) {
                        UserDefaults.standard.set(data, forKey: key)
                        services.cloudBackup.schedule()
                        notice = "字段已保存。"
                    }
                }
                Button("导出票据 CSV") {
                    guard !exporting else { return }
                    exporting = true
                    Task { await exportReceipt() }
                }
                .disabled(exporting)
            } header: { Text("票据字段") } footer: {
                Text("请对照原件核对。仅提取明确标有总额、票号等字样的候选值，金额沿用原票币种。")
            }
            Section("原文阅读") {
                Picker("页面", selection: $page) {
                    ForEach(Array(document.orderedPages.indices), id: \.self) { n in Text("第 \(n + 1) 页").tag(n) }
                }
                Text(text.isEmpty ? "此页暂无可阅读文字。" : text).textSelection(.enabled)
                Button("朗读本页") {
                    speaking.stopSpeaking(at: .immediate)
                    let utterance = AVSpeechUtterance(string: text)
                    let hasHan = text.unicodeScalars.contains { (0x3400...0x9fff).contains(Int($0.value)) }
                    utterance.voice = AVSpeechSynthesisVoice(language: hasHan ? "zh-CN" : "en-US")
                    speaking.speak(utterance)
                }.disabled(text.isEmpty)
                Button("停止朗读") { speaking.stopSpeaking(at: .immediate) }
                if #available(iOS 17.4, *) {
                    Button("翻译本页") { translating = true }.disabled(text.isEmpty)
                        .translationPresentation(isPresented: $translating, text: text)
                }
            }
            if !notice.isEmpty { Text(notice) }
        }
        .navigationTitle("票据与阅读")
        .onAppear {
            guard !loadedFields else { return }
            loadedFields = true
            fields = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(ReceiptFields.self, from: $0) }
                ?? .suggest(from: document.ocrText)
        }
        .onDisappear { speaking.stopSpeaking(at: .immediate) }
        .modifier(ExportResultPresenter(result: $resultFiles))
    }

    @MainActor private func exportReceipt() async {
        defer { exporting = false }
        do {
            let folder = try ScanProcessor.makeExportDirectory(for: document.id)
            let url = folder.appendingPathComponent("票据.csv")
            do {
                try fields.csv.write(to: url, atomically: true, encoding: .utf8)
                resultFiles = try await MeasuredExport.measure([url])
            } catch {
                ScanProcessor.removeTemporaryExport([url])
                throw error
            }
        } catch { notice = error.localizedDescription }
    }
}

struct BarcodeDesk: View {
    let document: ScanDocument
    @Environment(AppServices.self) private var services

    @State private var selectedPage = 0
    @State private var allPages = false
    @State private var results: [BarcodePageResult] = []
    @State private var targets: [BarcodePage] = []
    @State private var phase: Phase = .idle
    @State private var runID: UUID?
    @State private var task: Task<Void, Never>?
    @State private var copied: String?

    private enum Phase { case idle, running, stopped, finished }
    private var pageIDs: [UUID] { document.orderedPages.map(\.id) }
    private var codeCount: Int { results.reduce(0) { $0 + $1.codes.count } }
    private var failedCount: Int { results.filter { $0.errorMessage != nil }.count }

    var body: some View {
        List {
            if pageIDs.isEmpty {
                ContentUnavailableView("文稿中暂无页面", systemImage: "doc")
            } else {
                Section {
                    if pageIDs.count > 1 {
                        Picker("识别范围", selection: $allPages) {
                            Text("单页").tag(false)
                            Text("整份文稿").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .disabled(phase == .running)
                        .accessibilityIdentifier("barcode.scope")
                        if !allPages {
                            Picker("选择页面", selection: $selectedPage) {
                                ForEach(pageIDs.indices, id: \.self) { index in
                                    Text("第 \(index + 1) 页").tag(index)
                                }
                            }
                            .disabled(phase == .running)
                            .accessibilityIdentifier("barcode.page")
                        }
                    }
                    if phase == .running {
                        ProgressView(value: Double(results.count), total: Double(targets.count))
                        if results.count < targets.count {
                            Text("正在识别第 \(targets[results.count].number) 页（\(results.count + 1)/\(targets.count)）")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Button("停止识别") { stop() }.accessibilityIdentifier("barcode.stop")
                    } else {
                        Button(action: start) {
                            Label(allPages ? "识别全部页面" : "识别本页", systemImage: "barcode.viewfinder")
                        }
                        .accessibilityIdentifier("barcode.start")
                    }
                } footer: {
                    Text("在设备上读取已保存的扫描图像。链接和其他码内容以原文显示。")
                }
                if phase != .idle {
                    Section {
                        Text(summary).accessibilityIdentifier("barcode.summary")
                    }
                    ForEach(results) { result in
                        if !result.codes.isEmpty || result.errorMessage != nil {
                            Section("第 \(result.page.number) 页") {
                                if let error = result.errorMessage {
                                    Label("本页识别失败", systemImage: "exclamationmark.circle")
                                    Text(verbatim: error).font(.footnote).foregroundStyle(.secondary)
                                }
                                ForEach(result.codes) { code in
                                    codeRow(code)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("二维码与条形码")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: allPages) { reset() }
        .onChange(of: selectedPage) { reset() }
        .onChange(of: pageIDs) { _, ids in
            selectedPage = min(selectedPage, max(0, ids.count - 1))
            reset()
        }
        .onDisappear { stop() }
    }

    private var summary: String {
        let status = phase == .stopped ? "已停止，" : ""
        let failure = failedCount > 0 ? "，\(failedCount) 页失败" : ""
        if phase == .finished, codeCount == 0, failedCount == 0 {
            return "已识别 \(results.count) 页，未发现二维码或条形码。"
        }
        return "\(status)已检查 \(results.count)/\(targets.count) 页，找到 \(codeCount) 个码\(failure)。"
    }

    private func codeRow(_ code: PageBarcode) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: code.typeName).font(.headline)
            payload(text: code.text, bytes: code.bytes, key: code.id.uuidString)
            if code.supplementalText != nil || code.supplementalBytes != nil {
                Text("附加码").font(.subheadline.weight(.semibold))
                payload(text: code.supplementalText, bytes: code.supplementalBytes, key: code.id.uuidString + ".supplement")
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func payload(text: String?, bytes: Data?, key: String) -> some View {
        if let text {
            if text.isEmpty {
                Text("空字符串").foregroundStyle(.secondary)
            } else {
                Text(verbatim: text).textSelection(.enabled)
            }
            HStack(spacing: 18) {
                Button {
                    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
                    didCopy(key)
                } label: {
                    Label(copied == key ? "已复制" : "复制", systemImage: "doc.on.doc")
                }
                ShareLink(item: text) { Label("分享", systemImage: "square.and.arrow.up") }
            }
            .buttonStyle(.borderless)
        }
        if let bytes {
            DisclosureGroup("原始数据（\(bytes.count) 字节）") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Base64 表示").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: bytes.base64EncodedString()).font(.footnote.monospaced()).textSelection(.enabled)
                    HStack(spacing: 18) {
                        Button {
                            UIPasteboard.general.setItems([[UTType.data.identifier: bytes]], options: [.localOnly: true])
                            didCopy(key + ".bytes")
                        } label: {
                            Label(copied == key + ".bytes" ? "已复制" : "复制数据", systemImage: "doc.on.doc")
                        }
                        ShareLink(item: BarcodeBytes(data: bytes), preview: SharePreview("条码原始数据")) {
                            Label("分享数据", systemImage: "square.and.arrow.up")
                        }
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        if text == nil && bytes == nil {
            Text("检测到码型，未解出内容。").foregroundStyle(.secondary)
        }
    }

    private func didCopy(_ key: String) {
        copied = key
        Haptics.success()
        UIAccessibility.post(notification: .announcement, argument: "已复制")
    }

    private func start() {
        guard task == nil else { return }
        let pages = pageIDs.enumerated().map { BarcodePage(id: $0.element, number: $0.offset + 1) }
        guard pages.indices.contains(selectedPage) else { return }
        let batch = allPages ? pages : [pages[selectedPage]]
        let token = UUID()
        targets = batch
        results = []
        copied = nil
        runID = token
        phase = .running
        let processor = services.processor
        task = Task { @MainActor in
            do {
                try await PageBarcodeReader.scan(batch) { id in
                    // Only decode the rendered page that the user sees, one at a time.
                    let image = try await processor.loadImage(pageID: id, kind: .processed, maxDimension: 4032)
                    try Task.checkCancellation()
                    return try await PageBarcodeReader.detect(in: image)
                } completed: { result in
                    await MainActor.run {
                        guard runID == token else { return }
                        results.append(result)
                    }
                }
                guard runID == token else { return }
                phase = .finished
            } catch {
                guard runID == token else { return }
                phase = .stopped
            }
            task = nil
            runID = nil
        }
    }

    private func stop() {
        runID = nil
        task?.cancel()
        task = nil
        if phase == .running { phase = .stopped }
    }

    private func reset() {
        stop()
        results = []
        targets = []
        copied = nil
        phase = .idle
    }
}

private struct BarcodeBytes: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .data) { (value: BarcodeBytes) in value.data }
            .suggestedFileName("条码原始数据.bin")
    }
}
