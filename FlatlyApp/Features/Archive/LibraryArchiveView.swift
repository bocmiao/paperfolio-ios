import SwiftUI
import UniformTypeIdentifiers

struct LibraryArchiveView: View {
    @Environment(DocumentStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var restoring = false
    @State private var working = false
    @State private var status = ""

    var body: some View {
        List {
            Section {
                LabeledContent("在库文档", value: "\(store.documents.count)")
                LabeledContent("文件夹", value: "\(store.folders.count)")
            }
            Section("备份到文件夹") {
                Button { select(restore: false) } label: { Label("创建完整备份", systemImage: "externaldrive.badge.plus") }
                Text("保存原图、编辑结果、识别文字和材料清单。可选择本机、iCloud 云盘或系统「文件」中已连接的位置。每次生成独立的备份文件夹。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("从备份恢复") {
                Button { select(restore: true) } label: { Label("选择纸序备份文件夹", systemImage: "arrow.counterclockwise") }
                Text("只导入资料库中缺少的文档。恢复前会逐文件校验。备份包含原始资料，请保存在你信任的位置。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if working { ProgressView(restoring ? "正在校验并恢复…" : "正在写入备份…") }
            if !status.isEmpty { Text(status).accessibilityIdentifier("archive.status") }
        }
        .disabled(working)
        .interactiveDismissDisabled(working)
        .navigationTitle("备份与恢复")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(working) } }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            Task { await run(folder) }
        }
    }

    private func select(restore: Bool) {
        restoring = restore
        choosing = true
        status = ""
    }

    @MainActor private func run(_ folder: URL) async {
        guard !working else { return }
        working = true
        let access = folder.startAccessingSecurityScopedResource()
        defer {
            if access { folder.stopAccessingSecurityScopedResource() }
            working = false
        }
        do {
            let images = store.imageStore
            if restoring {
                let existing = Set((store.documents + store.recentlyDeleted).map(\.id))
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try ArchiveFiles.prepare(from: folder, images: images, existing: existing)
                }.value
                do { try store.restoreArchive(prepared.data) }
                catch { ArchiveFiles.rollback(prepared.insertedFolders); throw error }
                status = "已恢复 \(prepared.data.documents.count) 份文档，跳过 \(prepared.skipped) 份已有文档。"
            } else {
                let snapshot = store.archiveSnapshot()
                func stable() -> Bool {
                    !store.hasUnsavedChanges && !snapshot.documents.contains { doc in
                        doc.pages.contains { services.assembler.isRendering(pageID: $0.id) }
                    }
                }
                guard stable() else { throw ArchiveError.changed }
                let staged = try await Task.detached(priority: .userInitiated) {
                    try ArchiveFiles.stage(snapshot, images: images, in: folder)
                }.value
                defer { staged.discard() }
                let result = try staged.publish(ifUnchanged: stable() && store.archiveSnapshot() == snapshot)
                status = "已备份 \(snapshot.documents.count) 份文档至 \(result.lastPathComponent)。"
            }
        } catch { status = error.localizedDescription }
    }
}
