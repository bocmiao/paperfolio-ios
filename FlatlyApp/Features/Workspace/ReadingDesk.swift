import AVFoundation
import SwiftUI
import Translation
import FlatlyCore

struct ReadingDesk: View {
    let document: ScanDocument
    @State private var fields = ReceiptFields()
    @State private var page = 0
    @State private var speaking = AVSpeechSynthesizer()
    @State private var translating = false
    @State private var notice = ""
    @State private var export: URL?
    @State private var showSave = false

    private var key: String { "paperfolio.fields." + document.id.uuidString }
    private var text: String { document.orderedPages.indices.contains(page) ? document.orderedPages[page].ocrText : "" }

    var body: some View {
        Form {
            Section {
                TextField("日期", text: $fields.date)
                TextField("商户", text: $fields.merchant)
                TextField("票据号码", text: $fields.reference)
                TextField("总金额", text: $fields.total)
                Button("从本文档重新提取候选值") { fields = .suggest(from: document.ocrText) }
                Button("保存核对结果") {
                    if let data = try? JSONEncoder().encode(fields) {
                        UserDefaults.standard.set(data, forKey: key)
                        notice = "字段已保存。"
                    }
                }
                Button("导出票据 CSV") {
                    do {
                        let folder = FileManager.default.temporaryDirectory
                            .appendingPathComponent("PaperfolioExtras").appendingPathComponent(UUID().uuidString)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        let url = folder.appendingPathComponent("票据.csv")
                        try fields.csv.write(to: url, atomically: true, encoding: .utf8)
                        export = url
                        showSave = true
                    } catch { notice = error.localizedDescription }
                }
            } header: { Text("票据字段") } footer: {
                Text("请对照原件核对。仅提取明确标有总额、票号等字样的候选值，金额沿用原票币种。")
            }
            Section("原文阅读") {
                Picker("页面", selection: $page) {
                    ForEach(Array(document.orderedPages.indices), id: \.self) { n in Text("第 \(n + 1) 页").tag(n) }
                }
                Text(text.isEmpty ? "本页暂无识别文字。" : text).textSelection(.enabled)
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
            fields = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(ReceiptFields.self, from: $0) }
                ?? .suggest(from: document.ocrText)
        }
        .onDisappear { speaking.stopSpeaking(at: .immediate) }
        .sheet(isPresented: $showSave) {
            if let export { DocumentExportPicker(urls: [export]) { saved in
                showSave = false
                if saved { notice = "票据 CSV 已保存。" }
            } }
        }
    }
}
