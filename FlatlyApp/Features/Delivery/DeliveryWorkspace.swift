import SwiftUI
import PDFKit
import FlatlyCore

struct DeliveryWorkspace: View {
    let document: ScanDocument
    @Environment(AppServices.self) private var services
    @State private var draft: DeliveryDraft
    @State private var templates: [DeliveryTemplate]
    @State private var newTemplateName = ""
    @State private var saveTemplatePrompt = false
    @State private var output: DeliveryOutput?
    @State private var working: Task<Void, Never>?
    @State private var status = ""
    @State private var failure: String?
    @State private var preview = false
    @State private var share = false

    init(document: ScanDocument) {
        self.document = document
        let ids = document.orderedPages.map(\.id)
        var saved = DeliveryPersistence.draft(documentID: document.id) ??
            DeliveryDraft(items: [DeliveryItem(name: "正文", pages: ids)])
        saved.reconcile(with: Set(ids))
        _draft = State(initialValue: saved)
        _templates = State(initialValue: DeliveryPersistence.templates())
    }

    private var pageIDs: Set<UUID> { Set(document.pages.map(\.id)) }
    private var unassigned: Int { pageIDs.subtracting(draft.items.flatMap(\.pages)).count }
    private var validation: String? {
        do { _ = try draft.plan(available: pageIDs); return nil }
        catch { return error.localizedDescription }
    }

    var body: some View {
        Form {
            Section {
                ForEach(draft.items) { item in
                    NavigationLink {
                        DeliveryItemEditor(draft: $draft, itemID: item.id, pages: document.orderedPages)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name.isEmpty ? "未命名材料" : item.name)
                                Text(item.layout.label).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if item.required && item.pages.isEmpty {
                                Text("缺项").foregroundStyle(.red)
                            } else {
                                Text("\(item.pages.count) 张").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onDelete { draft.items.remove(atOffsets: $0) }
                .onMove { draft.items.move(fromOffsets: $0, toOffset: $1) }
                Button("添加材料", systemImage: "plus") {
                    var name = "材料 \(draft.items.count + 1)"
                    while draft.items.contains(where: { $0.name == name }) { name += "（新）" }
                    draft.items.append(DeliveryItem(name: name))
                }
            } header: {
                Text("交付清单")
            } footer: {
                if unassigned > 0 { Text("有 \(unassigned) 张原件页尚未分配，本次 PDF 将跳过这些页。") }
            }
            Section("复用清单") {
                Menu("选择模板", systemImage: "list.bullet.rectangle") {
                    ForEach(templates) { template in
                        Button(template.name) { draft = template.applying(to: draft) }
                    }
                    if templates.isEmpty { Text("还没有模板") }
                }
                .disabled(templates.isEmpty)
                Button("将当前清单存为模板", systemImage: "square.and.arrow.down") {
                    newTemplateName = ""; saveTemplatePrompt = true
                }
                if !templates.isEmpty {
                    Menu("删除模板", systemImage: "trash") {
                        ForEach(templates) { template in
                            Button(template.name, role: .destructive) {
                                templates.removeAll { $0.id == template.id }
                                DeliveryPersistence.saveTemplates(templates)
                            }
                        }
                    }
                }
            }
            Section {
                TextField("文件命名规则", text: $draft.namingRule)
                TextField("用途水印（可选）", text: $draft.watermark)
                Picker("画质", selection: $draft.quality) {
                    Text("高清").tag(CompressionLevel.low)
                    Text("均衡").tag(CompressionLevel.medium)
                    Text("小体积").tag(CompressionLevel.high)
                }
                HStack {
                    Text("体积上限（MB）")
                    Spacer()
                    TextField("不限", value: $draft.limitMB, format: .number)
                        .multilineTextAlignment(.trailing).keyboardType(.numberPad).frame(maxWidth: 85)
                }
            } header: {
                Text("输出设置")
            } footer: {
                Text("文件名可使用 {文档}、{日期}、{页数}。体积按 1 MB = 1,000,000 字节计算，填 0 表示不限。")
            }
            if let reason = validation {
                Section { Label(reason, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            }
            if let output {
                let over = draft.byteLimit.map { output.bytes > $0 } ?? false
                Section("生成结果") {
                    Text(output.url.lastPathComponent).font(.headline)
                    Text("\(output.pageCount) 页 · \(output.bytes.formatted()) 字节")
                    if let limit = draft.byteLimit {
                        Text(over ? "超出上限 \((output.bytes - limit).formatted()) 字节" : "低于或等于上限，余量 \((limit - output.bytes).formatted()) 字节")
                            .foregroundStyle(over ? Color.red : Color.secondary)
                    }
                    Button("预览目录与页面", systemImage: "doc.text.magnifyingglass") { preview = true }
                    if over && draft.quality != .high {
                        Button("降低画质后重新生成", systemImage: "arrow.down.right.and.arrow.up.left") {
                            draft.quality = draft.quality == .low ? .medium : .high
                            generate()
                        }
                    }
                    Button("分享或存储到文件", systemImage: "square.and.arrow.up") { share = true }
                        .disabled(over)
                }
            }
            if let failure { Section { Text(failure).foregroundStyle(.red) } }
            Section {
                if working != nil {
                    HStack { ProgressView(); Text(status) }
                } else {
                    Button("生成并检查 PDF", systemImage: "doc.badge.gearshape") { generate() }
                        .disabled(validation != nil)
                }
            }
        }
        .disabled(working != nil)
        .navigationTitle("材料交付")
        .toolbar {
            if working != nil { Button("取消生成") { working?.cancel() } }
            else { EditButton() }
        }
        .onChange(of: draft) { _, new in
            DeliveryPersistence.save(new, documentID: document.id)
            output = nil
            failure = nil
        }
        .onChange(of: document.modifiedAt) { _, _ in
            draft.reconcile(with: pageIDs)
            output = nil
        }
        .onDisappear { working?.cancel() }
        .alert("存为清单模板", isPresented: $saveTemplatePrompt) {
            TextField("模板名称", text: $newTemplateName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let name = newTemplateName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                templates = DeliveryPersistence.templates()
                let unique = DocumentNaming.uniqueTitle(name, existing: Set(templates.map(\.name)))
                templates.append(DeliveryTemplate(name: unique, draft: draft))
                DeliveryPersistence.saveTemplates(templates)
            }
        } message: { Text("保存材料名称、次序、版式及输出设置。下次使用时重新分配页面。") }
        .sheet(isPresented: $preview) {
            if let output {
                NavigationStack {
                    DeliveryPreview(url: output.url).navigationTitle("交付预览").navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("完成") { preview = false } }
                }
            }
        }
        .sheet(isPresented: $share) { if let output { ShareSheet(items: [output.url]) } }
    }

    private func generate() {
        guard working == nil else { return }
        let settings = draft
        let id = document.id
        output = nil
        failure = nil
        status = "检查材料文字…"
        working = Task { @MainActor in
            defer { working = nil }
            do {
                let plan = try settings.plan(available: pageIDs)
                let selected = Set(plan.sheets.flatMap(\.pages))
                let pending = document.orderedPages.filter { selected.contains($0.id) && ($0.ocr == nil || $0.ocr?.recognitionFailed == true) }.map(\.id)
                await services.assembler.recognizePendingText(forPageIDs: pending)
                try Task.checkCancellation()
                guard let current = services.store.document(id: id), current.deletedAt == nil else {
                    throw DeliveryError.invalid("这份文档已移除。")
                }
                var images: [UUID: URL] = [:]
                var ocr: [UUID: OCRResult] = [:]
                for page in current.orderedPages where selected.contains(page.id) {
                    images[page.id] = services.store.imageStore.url(for: page.id, kind: .processed)
                    if let value = page.ocr, value.recognitionFailed != true { ocr[page.id] = value }
                    else { throw DeliveryError.invalid("第 \(page.index + 1) 页文字识别未能完成，请重试。") }
                }
                let title = current.title
                let modified = current.modifiedAt
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("PaperfolioDelivery", isDirectory: true)
                status = "排版并核对文件大小…"
                let worker = Task.detached(priority: .userInitiated) { [images, ocr] in
                    try DeliveryPDF.write(draft: settings, documentTitle: title, images: images, ocr: ocr, directory: root)
                }
                let built = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                try Task.checkCancellation()
                guard let latest = services.store.document(id: id), latest.deletedAt == nil, latest.modifiedAt == modified else {
                    throw DeliveryError.invalid("原文档在生成期间发生变化，请重新生成。")
                }
                output = built
            } catch is CancellationError {
                status = ""
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

private struct DeliveryPreview: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {}
}
