import SwiftUI
import PDFKit
import FlatlyCore

struct TransferWorkspace: View {
    let document: ScanDocument
    @Environment(AppServices.self) private var services
    @State private var address = ""
    @State private var account = ""
    @State private var password = ""
    @State private var name: String
    @State private var files: [WebDAVFile] = []
    @State private var hasListing = false
    @State private var status = ""
    @State private var error: String?
    @State private var lastOperation: Operation?
    @State private var task: Task<Void, Never>?
    @State private var localResult: MeasuredExport?
    @AppStorage("transferPDFCompression") private var compression: CompressionLevel = .medium
    @State private var saveFiles: ExportedFiles?
    @State private var stagedFile: URL?

    private enum Operation { case localCopy, upload, list, download(WebDAVFile) }

    init(document: ScanDocument) {
        self.document = document
        _name = State(initialValue: DocumentNaming.fileName(for: document.title, pathExtension: "pdf", fallback: "文档"))
    }

    var body: some View {
        Form {
            Section {
                Picker("PDF 压缩质量", selection: $compression) {
                    ForEach(CompressionLevel.allCases, id: \.self) { level in
                        Text(level.displayName).tag(level)
                    }
                }
                Button("存到文件或 iCloud Drive", systemImage: "folder") { run(.localCopy) }
            } footer: {
                Text("由系统选择保存位置，可选本机、iCloud Drive 或已连接的文件提供商。")
            }
            .disabled(task != nil)

            Section {
                NavigationLink { PaperlessDesk(document: document) } label: {
                    Label("投递到 Paperless-ngx", systemImage: "tray.and.arrow.up")
                }
            }

            Section {
                TextField("HTTPS 目录地址", text: $address)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                TextField("用户名（可选）", text: $account).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("密码或应用专用密码", text: $password)
            } header: {
                Text("自有 WebDAV 目录")
            } footer: {
                Text("凭据仅保留在本次页面。支持 HTTPS Basic 认证或无需认证的目录。请填写最终目录地址。")
            }
            .disabled(task != nil)

            Section {
                TextField("服务器文件名.pdf", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("上传当前文档 PDF", systemImage: "arrow.up.doc") { run(.upload) }
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("提交副本")
            } footer: {
                Text("提交前先检查同名文件，上传要求服务器确认创建新文件。修改 PDF 后再次提交请使用新名称。")
            }
            .disabled(task != nil)

            Section {
                Button("读取目录中的 PDF", systemImage: "arrow.clockwise") { run(.list) }
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if hasListing && files.isEmpty { Text("目录中没有可下载的 PDF").foregroundStyle(.secondary) }
                ForEach(files) { file in
                    Button { run(.download(file)) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(file.name).foregroundStyle(.primary)
                                if let bytes = file.bytes { Text("\(bytes.formatted()) 字节").font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Image(systemName: "arrow.down.to.line")
                        }
                    }
                    .accessibilityHint("下载后选择系统文件保存位置")
                }
            } header: { Text("服务器目录") }
            .disabled(task != nil)

            if task != nil || !status.isEmpty || error != nil {
                Section("传输状态") {
                    if task != nil {
                        HStack { ProgressView(); Text(status) }
                        Button("取消操作", role: .cancel) { task?.cancel() }
                    } else if let error {
                        Text(error).foregroundStyle(.red)
                        if let lastOperation { Button("重试") { run(lastOperation) } }
                    } else {
                        Text(status).textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle("文件目的地")
        .onChange(of: address) { _, _ in
            // Credentials typed for one destination never follow edits to another destination.
            account = ""; password = ""; files = []; hasListing = false
            error = nil; status = ""; lastOperation = nil
        }
        .onDisappear { task?.cancel() }
        .modifier(ExportResultPresenter(result: $localResult))
        .sheet(item: $saveFiles, onDismiss: cleanupStaged) { result in
            DocumentExportPicker(urls: result.urls) { saved in
                status = saved ? "已保存到所选文件位置。" : "已取消保存。"
                saveFiles = nil
            }
        }
    }

    private func cleanupStaged() {
        guard let url = stagedFile else { return }
        if url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == Self.downloads.standardizedFileURL {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        } else { ScanProcessor.removeTemporaryExport([url]) }
        stagedFile = nil
    }

    private static var downloads: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("PaperfolioDAVDownloads", isDirectory: true)
    }

    private func currentPDF() async throws -> URL {
        guard let request = try await ExportService.prepareRequest(documentID: document.id, format: .pdf, pageSize: .a4,
                                                                  compression: compression, services: services) else {
            throw WebDAVError.invalid("没有可导出的页面。")
        }
        guard let result = try await ExportService.export(request, services: services).first else {
            throw WebDAVError.invalid("生成 PDF 失败。")
        }
        return result
    }

    private func run(_ operation: Operation) {
        guard task == nil else { return }
        lastOperation = operation
        error = nil
        task = Task { @MainActor in
            defer { task = nil }
            do {
                if case .localCopy = operation {
                    status = "正在生成 PDF…"
                    let url = try await currentPDF()
                    do {
                        let file = try await MeasuredExport.measure([url])
                        try Task.checkCancellation()
                        localResult = file
                        status = "已生成 PDF · \(MeasuredExport.sizeLabel(file.totalBytes))"
                    } catch {
                        ScanProcessor.removeTemporaryExport([url])
                        throw error
                    }
                    return
                }
                let directory = try WebDAVDirectory(address)
                let dav = try WebDAVClient(directory: directory, username: account, password: password)
                switch operation {
                case .localCopy: break
                case .list:
                    status = "正在读取目录…"
                    files = try await dav.list()
                    hasListing = true
                    status = "HTTP 207 · 目录中有 \(files.count) 个 PDF。"
                case .upload:
                    let remote = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    _ = try directory.fileURL(remote)
                    status = "正在生成 PDF…"
                    let file = try await currentPDF()
                    defer { ScanProcessor.removeTemporaryExport([file]) }
                    try Task.checkCancellation()
                    status = "正在检查名称并上传到 \(directory.url.host ?? "")…"
                    let receipt = try await dav.upload(pdf: file, named: remote)
                    var message = "HTTP \(receipt.status) · 服务器已创建 \(receipt.name)"
                    if let tag = receipt.etag { message += "\nETag  \(tag)" }
                    status = message
                    files = []; hasListing = false
                case let .download(entry):
                    status = "正在下载 \(entry.name)…"
                    let url = try await dav.download(entry, into: Self.downloads)
                    guard let pdf = PDFDocument(url: url), pdf.isLocked || pdf.pageCount > 0 else {
                        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                        throw WebDAVError.invalid("服务器响应无法作为 PDF 打开。")
                    }
                    stagedFile = url
                    status = "HTTP 200 · 已下载，请选择保存位置。"
                    saveFiles = ExportedFiles(urls: [url])
                }
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    status = "已取消。如上传请求已发出，请刷新目录确认服务器状态。"
                } else {
                    self.error = error.localizedDescription
                }
            }
        }
    }
}
