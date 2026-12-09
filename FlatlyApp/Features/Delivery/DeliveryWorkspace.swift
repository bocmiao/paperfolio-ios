import SwiftUI
import PDFKit
import UIKit
import FlatlyCore

private enum DeliveryChange {
    case removeItems(Set<UUID>, Int)
    case apply(DeliveryTemplate, Int)
    case deleteTemplate(DeliveryTemplate)
    case skipPages(Int)

    var question: String {
        switch self {
        case let .removeItems(_, count): "移除清单材料？其中 \(count) 张来源页将取消分配。"
        case let .apply(template, count): "应用「\(template.name)」后，\(count) 张来源页将取消分配。"
        case let .deleteTemplate(template): "删除模板「\(template.name)」？"
        case let .skipPages(count): "有 \(count) 张来源页未分配，本次交付将跳过这些页。"
        }
    }
}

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
    @State private var pendingChange: DeliveryChange?
    @State private var activityFeedback: String?

    init(document: ScanDocument) {
        self.document = document
        let ids = document.orderedPages.map(\.id)
        var saved = DeliveryPersistence.draft(documentID: document.id) ??
            DeliveryDraft(items: [DeliveryItem(name: "正文", pages: ids)])
        saved.reconcile(with: Set(ids))
        _draft = State(initialValue: saved)
        _templates = State(initialValue: DeliveryPersistence.templates())
    }

    private struct SourceState: Equatable {
        let title: String
        let pages: [UUID]
        let versions: [Int]
    }

    private var sourceState: SourceState {
        let ids = document.orderedPages.map(\.id)
        return SourceState(title: document.title, pages: ids, versions: ids.map { services.assembler.imageVersion(pageID: $0) })
    }

    private var pageIDs: Set<UUID> { Set(document.pages.map(\.id)) }
    private var unassigned: Int { pageIDs.subtracting(draft.items.flatMap(\.pages)).count }
    private var validation: String? {
        do { _ = try draft.plan(available: pageIDs); return nil }
        catch { return error.localizedDescription }
    }

    var body: some View {
        ScrollViewReader { reader in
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
                .onDelete { offsets in
                    let items = offsets.map { draft.items[$0] }
                    pendingChange = .removeItems(Set(items.map(\.id)), items.flatMap(\.pages).count)
                }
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
                        Button(template.name) {
                            let updated = template.applying(to: draft)
                            let lost = Set(draft.items.flatMap(\.pages)).subtracting(updated.items.flatMap(\.pages)).count
                            if lost > 0 { pendingChange = .apply(template, lost) }
                            else { draft = updated }
                        }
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
                                pendingChange = .deleteTemplate(template)
                            }
                        }
                    }
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("文件命名规则").font(.caption).foregroundStyle(.secondary)
                    TextField("输入文件名", text: $draft.namingRule).accessibilityLabel("文件命名规则")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("用途水印").font(.caption).foregroundStyle(.secondary)
                    TextField("可选", text: $draft.watermark).accessibilityLabel("用途水印")
                }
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
                        .accessibilityLabel("体积上限，单位 MB")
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
                    Text(output.url.lastPathComponent).font(.headline).textSelection(.enabled)
                        .id("delivery-result")
                    Text("\(output.pageCount) 页 · \(ByteCountFormatter.string(fromByteCount: output.bytes, countStyle: .decimal))")
                        .accessibilityValue("\(output.bytes) 字节")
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
                    if let activityFeedback { Text(activityFeedback).foregroundStyle(.secondary) }
                }
            }
            if let failure { Section { Text(failure).foregroundStyle(.red) } }
        }
        .disabled(working != nil)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: output?.url) { _, url in
            if url != nil { withAnimation { reader.scrollTo("delivery-result", anchor: .center) } }
        }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                if working != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(status)
                        Spacer()
                        Button("取消") { working?.cancel() }.frame(minHeight: 44)
                    }
                } else if let output {
                    let over = draft.byteLimit.map { output.bytes > $0 } ?? false
                    Button { share = true } label: {
                        Label(over ? "超出上限，调整后重新生成" : "分享或存储到文件", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 38)
                    }.buttonStyle(.borderedProminent).disabled(over)
                        .accessibilityIdentifier("delivery.share")
                } else {
                    if let reason = validation { Text(reason).font(.footnote).foregroundStyle(.secondary) }
                    Button {
                        if unassigned > 0 { pendingChange = .skipPages(unassigned) }
                        else { generate() }
                    } label: {
                        Label("生成并检查 PDF", systemImage: "doc.badge.gearshape")
                            .frame(maxWidth: .infinity, minHeight: 38)
                    }.buttonStyle(.borderedProminent)
                        .disabled(validation != nil)
                        .accessibilityIdentifier("delivery.generate")
                }
            }.padding(.horizontal).padding(.vertical, 8).background(.bar)
        }
        .navigationTitle("材料交付")
        .toolbar {
            if working == nil { EditButton() }
        }
        .onChange(of: draft) { _, new in
            DeliveryPersistence.save(new, documentID: document.id)
            services.cloudBackup.schedule()
            output = nil
            failure = nil
            activityFeedback = nil
        }
        .onChange(of: sourceState) { _, _ in
            draft.reconcile(with: pageIDs)
            output = nil
        }
        .onDisappear { working?.cancel() }
        .confirmationDialog(pendingChange?.question ?? "", isPresented: Binding(get: { pendingChange != nil }, set: { if !$0 { pendingChange = nil } }),
                            titleVisibility: .visible, presenting: pendingChange) { change in
            switch change {
            case let .removeItems(ids, _):
                Button("移除清单材料", role: .destructive) { draft.items.removeAll { ids.contains($0.id) } }
            case let .apply(template, _):
                Button("使用模板", role: .destructive) { draft = template.applying(to: draft) }
            case let .deleteTemplate(template):
                Button("删除模板", role: .destructive) {
                    templates = DeliveryPersistence.templates().filter { $0.id != template.id }
                    DeliveryPersistence.saveTemplates(templates)
                    services.cloudBackup.schedule()
                }
            case .skipPages:
                Button("只生成已分配的页面") { generate() }
            }
            Button("取消", role: .cancel) {}
        }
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
                services.cloudBackup.schedule()
            }.disabled(newTemplateName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { Text("保存材料名称、次序、版式及输出设置。下次使用时重新分配页面。") }
        .sheet(isPresented: $preview) {
            if let output {
                NavigationStack {
                    DeliveryPreview(url: output.url).navigationTitle("交付预览").navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("完成") { preview = false } }
                }
            }
        }
        .sheet(isPresented: $share) {
            if let output {
                ShareSheet(items: [output.url]) { completed in
                    if completed {
                        activityFeedback = "已完成所选操作。"
                        UIAccessibility.post(notification: .announcement, argument: activityFeedback)
                    }
                }
            }
        }
    }

    private func generate() {
        guard working == nil else { return }
        let settings = draft
        let id = document.id
        output = nil
        failure = nil
        activityFeedback = nil
        status = "检查材料页面…"
        working = Task { @MainActor in
            defer { working = nil }
            do {
                let plan = try settings.plan(available: pageIDs)
                let selected = Set(plan.sheets.flatMap(\.pages))
                try Task.checkCancellation()
                guard let current = services.store.document(id: id), current.deletedAt == nil else {
                    throw DeliveryError.invalid("这份文档已移除。")
                }
                var images: [UUID: URL] = [:]
                for page in current.orderedPages where selected.contains(page.id) {
                    guard !services.assembler.isRendering(pageID: page.id) else {
                        throw DeliveryError.invalid("第 \(page.index + 1) 页正在更新，请完成后重试。")
                    }
                    images[page.id] = services.store.imageStore.url(for: page.id, kind: .processed)
                }
                guard Set(images.keys) == selected else { throw DeliveryError.invalid("所选页面发生变化，请检查清单后重试。") }
                let title = current.title
                let original = sourceState
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("PaperfolioDelivery", isDirectory: true)
                status = "排版并核对文件大小…"
                let worker = Task.detached(priority: .userInitiated) { [images] in
                    try DeliveryPDF.write(draft: settings, documentTitle: title, images: images, directory: root)
                }
                let built = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                try Task.checkCancellation()
                guard let latest = services.store.document(id: id), latest.deletedAt == nil, sourceState == original,
                      !selected.contains(where: { services.assembler.isRendering(pageID: $0) }) else {
                    throw DeliveryError.invalid("原文档在生成期间发生变化，请重新生成。")
                }
                output = built
                UIAccessibility.post(notification: .announcement, argument: "已生成 \(built.pageCount) 页交付文件")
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
