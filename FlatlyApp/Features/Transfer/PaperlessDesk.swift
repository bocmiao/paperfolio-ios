import SwiftUI
import Security
import FlatlyCore

struct PaperlessDesk: View {
    let document: ScanDocument
    @Environment(AppServices.self) private var services
    @AppStorage("paperless.lastServer") private var lastServer = ""
    @State private var address = ""
    @State private var token = ""
    @State private var receipt: UUID?
    @State private var status = ""
    @State private var work: Task<Void, Never>?
    @State private var confirmAgain = false
    @State private var initialized = false

    var body: some View {
        Form {
            Section {
                TextField("https://主机/安装路径/", text: Binding(
                    get: { address }, set: { value in
                        address = value
                        // Forget the previous destination's credential in the same input event.
                        loadServer()
                    }))
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel("Paperless 服务器地址").accessibilityIdentifier("paperless.address")
                SecureField("API 令牌", text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("paperless.token")
                Button("忘记本机令牌") {
                    do {
                        let server = try PaperlessServer(address)
                        try PaperlessTokenStore.remove(server)
                        token = ""
                        status = "此服务器的本机令牌已移除。"
                    } catch { status = error.localizedDescription }
                }
                .disabled(token.isEmpty)
            } header: { Text("自建服务") } footer: {
                Text("投递时把令牌存入本机钥匙串，仅用于这个服务地址。")
            }
            .disabled(work != nil)
            Section {
                LabeledContent("文稿", value: document.title)
                LabeledContent("页数", value: "\(document.pages.count)")
                Button {
                    if receipt == nil { run(upload: true) } else { confirmAgain = true }
                } label: {
                    Label(receipt == nil ? "投递图片 PDF" : "再次投递当前版本", systemImage: "paperplane")
                }
                .disabled(work != nil || token.isEmpty || document.pages.isEmpty)
                .accessibilityIdentifier("paperless.submit")
                .confirmationDialog("再次向此服务器投递整份文稿？", isPresented: $confirmAgain, titleVisibility: .visible) {
                    Button("再次投递") { run(upload: true) }
                    Button("取消", role: .cancel) {}
                } message: { Text("服务器将收到另一份 PDF，并按自身的重复文稿规则处理。") }
            } footer: {
                Text("发送普通图片 PDF。服务器依其设置执行文字识别和归档。")
            }
            if receipt != nil || !status.isEmpty || work != nil {
                Section("投递记录") {
                    if !status.isEmpty { Text(status).accessibilityIdentifier("paperless.status") }
                    if let receipt {
                        LabeledContent("任务编号") {
                            Text(receipt.uuidString.lowercased()).font(.footnote.monospaced()).textSelection(.enabled)
                        }
                        Button("查询入库状态") { run(upload: false) }
                            .disabled(work != nil || token.isEmpty)
                            .accessibilityIdentifier("paperless.refresh")
                    }
                    if work != nil {
                        HStack { ProgressView(); Spacer(); Button("停止等待") { work?.cancel() } }
                    }
                }
            }
        }
        .navigationTitle("投递到 Paperless")
        .onAppear {
            guard !initialized else { return }
            initialized = true
            address = lastServer
            loadServer()
        }
        .onDisappear { work?.cancel() }
    }

    private func receiptKey(_ server: PaperlessServer) -> String {
        "paperless.receipt.\(document.id.uuidString).\(server.base.absoluteString)"
    }

    private func loadServer() {
        token = ""
        status = ""
        receipt = nil
        guard let server = try? PaperlessServer(address) else { return }
        receipt = UserDefaults.standard.string(forKey: receiptKey(server)).flatMap(UUID.init(uuidString:))
        if receipt != nil { status = "已保存上次投递的任务编号，可查询服务器状态。" }
        do { token = try PaperlessTokenStore.read(server) ?? "" }
        catch { status = error.localizedDescription }
    }

    private func run(upload: Bool) {
        guard work == nil else { return }
        let server: PaperlessServer
        let client: PaperlessClient
        do {
            server = try PaperlessServer(address)
            client = try PaperlessClient(server: server, token: token)
            try PaperlessTokenStore.save(token, for: server)
            lastServer = server.base.absoluteString
        } catch { status = error.localizedDescription; return }
        work = Task { @MainActor in
            defer { work = nil }
            var sentRequest = false
            var acceptedID = upload ? nil : receipt
            do {
                if upload {
                    status = "正在生成图片 PDF…"
                    guard let request = try await ExportService.prepareRequest(documentID: document.id, format: .pdf,
                        pageSize: .regionDefault, compression: .low, textMode: .imageOnly, services: services),
                          let pdf = try await ExportService.export(request, services: services).first else {
                        status = "这份文稿没有可投递的页面。"
                        return
                    }
                    defer { ScanProcessor.removeTemporaryExport([pdf]) }
                    try Task.checkCancellation()
                    status = "正在上传至 \(server.base.host ?? "")…"
                    sentRequest = true
                    let id = try await client.submit(pdf: pdf, title: request.title)
                    acceptedID = id
                    receipt = id
                    UserDefaults.standard.set(id.uuidString, forKey: receiptKey(server))
                    status = "服务器已接受投递，正在排队。"
                }
                guard let id = acceptedID else { return }
                for attempt in 0..<(upload ? 4 : 1) {
                    if attempt > 0 { try await Task.sleep(for: .seconds(2)) }
                    try Task.checkCancellation()
                    let state = try await client.taskState(id: id)
                    try Task.checkCancellation()
                    if display(state) { return }
                }
            } catch {
                let stopped = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
                if acceptedID != nil {
                    status = stopped ? "已停止查询。服务器已接受投递，可稍后查询入库状态。"
                        : "服务器已接受投递，暂无法确认入库。\n\(error.localizedDescription)"
                } else if sentRequest {
                    status = stopped ? "已停止等待，服务器是否收到尚未确认。再次投递前请核对服务器。"
                        : "\(error.localizedDescription)\n未取得有效任务编号；再次投递前请核对服务器。"
                } else {
                    status = stopped ? "已停止生成 PDF。" : error.localizedDescription
                }
            }
        }
    }

    /// Returns true when more polling will not clarify a pending task.
    private func display(_ state: PaperlessTaskState) -> Bool {
        switch state {
        case .waiting: status = "服务器已接受，等待处理。"; return false
        case .processing: status = "服务器正在处理，尚未确认入库。"; return false
        case .notFound: status = "已取得任务编号，此账号暂未查到任务；可稍后查询。"; return false
        case .archived(let id): status = "已入库，服务器文稿编号 \(id)。"
        case .duplicate(let id): status = "服务器识别为重复文稿，已有编号 \(id)。"
        case .completedWithoutDocumentID: status = "服务器任务已完成，未返回可确认的文稿编号。"
        case .failed: status = "服务器处理失败，请在 Paperless 任务记录中查看原因。"
        case .revoked: status = "服务器已撤销这项任务。"
        case .unknown: status = "任务状态暂无法识别，请在服务器任务记录中核对。"
        }
        return true
    }
}

private enum PaperlessTokenStore {
    static func read(_ server: PaperlessServer) throws -> String? {
        var query = key(server)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var object: CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary, &object)
        if result == errSecItemNotFound { return nil }
        try check(result)
        return (object as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func save(_ token: String, for server: PaperlessServer) throws {
        let query = key(server)
        let attributes: [String: Any] = [kSecValueData as String: Data(token.utf8),
                                         kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if update == errSecItemNotFound {
            let insert = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
            if insert == errSecDuplicateItem {
                try check(SecItemUpdate(query as CFDictionary, attributes as CFDictionary))
            } else { try check(insert) }
        } else { try check(update) }
    }

    static func remove(_ server: PaperlessServer) throws {
        let result = SecItemDelete(key(server) as CFDictionary)
        if result != errSecItemNotFound { try check(result) }
    }

    private static func key(_ server: PaperlessServer) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Paperfolio") + ".paperless-api",
         kSecAttrAccount as String: server.base.absoluteString]
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "无法访问此服务器的本机钥匙串（\(status)）。"])
        }
    }
}
