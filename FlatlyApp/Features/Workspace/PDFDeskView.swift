import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import FlatlyCore

private struct DeskSource: Identifiable {
    let id = UUID()
    var pastedURL: URL
    var document: PDFDocument
    var title: String
    var range = ""
    var rotation = 0
    var password = ""
    var unlockKey = ""
}

struct PDFDeskView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var sources: [DeskSource] = []
    @State private var importing = false
    @State private var busy = false
    @State private var message = ""
    @State private var title = "合并文稿"
    @State private var resultFiles: MeasuredExport?
    @State private var session = UUID()

    private var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("PaperfolioDesk", isDirectory: true)
            .appendingPathComponent(session.uuidString, isDirectory: true)
    }

    var body: some View {
        List {
            Section {
                Button { importing = true } label: { Label("添加 PDF 原件", systemImage: "doc.badge.plus") }
                    .accessibilityIdentifier("pdfdesk.add")
            } footer: { Text("装订原有 PDF 时保留页面上的文字与矢量内容。重新组合的文件需要重新签署数字签名。") }
            if !sources.isEmpty {
                Section("装订顺序") {
                    ForEach($sources) { $source in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(source.title).bold()
                            if source.document.isLocked {
                                SecureField("原文件密码", text: $source.password)
                                Button("解锁原件") {
                                    if source.document.unlock(withPassword: source.password) { source.unlockKey = source.password }
                                    else { message = "密码不正确。" }
                                    source.password = ""
                                }
                            } else {
                                Text("\(source.document.pageCount) 页").font(.caption).foregroundStyle(.secondary)
                                TextField("全部页面，或输入 1–3,5", text: $source.range)
                                Picker("旋转", selection: $source.rotation) {
                                    ForEach([0,90,180,270], id: \.self) { Text("\($0)°").tag($0) }
                                }.pickerStyle(.segmented)
                            }
                        }
                    }.onMove { sources.move(fromOffsets: $0, toOffset: $1) }
                     .onDelete { sources.remove(atOffsets: $0) }
                }
                Section {
                    TextField("文件名称", text: $title)
                    Button(busy ? "正在装订…" : "生成并保存 PDF") { Task { await assemble() } }.disabled(busy)
                        .accessibilityIdentifier("pdfdesk.export")
                }
            }
            if !message.isEmpty { Text(message).font(.footnote) }
        }
        .navigationTitle("PDF 原件装订")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { EditButton() }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            var problems: [String] = []
            for url in urls {
                let scope = url.startAccessingSecurityScopedResource()
                defer { if scope { url.stopAccessingSecurityScopedResource() } }
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let local = directory.appendingPathComponent(UUID().uuidString + ".pdf")
                    try FileManager.default.copyItem(at: url, to: local)
                    guard let document = PDFDocument(url: local) else { throw CocoaError(.fileReadCorruptFile) }
                    sources.append(DeskSource(pastedURL: local, document: document, title: url.lastPathComponent))
                } catch { problems.append(url.lastPathComponent + " · " + error.localizedDescription) }
            }
            message = problems.joined(separator: "\n")
        }
        .modifier(ExportResultPresenter(result: $resultFiles))
        .interactiveDismissDisabled(busy)
    }

    @MainActor private func assemble() async {
        guard !busy else { return }
        if let locked = sources.first(where: { $0.document.isLocked }) {
            message = "请先解锁 \(locked.title)。"
            return
        }
        busy = true
        defer { busy = false }
        let inputs = sources.map { PDFBinding.Source(url: $0.pastedURL, pages: $0.range, rotation: $0.rotation, password: $0.unlockKey) }
        let name = title
        do {
            let outputFolder = try ScanProcessor.makeExportDirectory(for: session)
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try PDFBinding.write(inputs: inputs, title: name, into: outputFolder)
                }.value
                let file = outputFolder.appendingPathComponent(result.url.lastPathComponent)
                try FileManager.default.moveItem(at: result.url, to: file)
                let files = try await MeasuredExport.measure([file])
                try Task.checkCancellation()
                resultFiles = files
                message = "\(result.pages) 页 · " + MeasuredExport.sizeLabel(files.totalBytes)
            } catch {
                try? FileManager.default.removeItem(at: outputFolder)
                throw error
            }
        } catch { message = error.localizedDescription }
    }
}
