import SwiftUI
import UniformTypeIdentifiers
import CryptoKit
import FlatlyCore
import Observation

/// iCloud Backup is controlled by iOS. This additional portable snapshot uses
/// a Files folder grant, so it works without an app-specific iCloud container.
@MainActor @Observable
final class CloudBackupCoordinator {
    struct BindingInfo: Codable {
        let deviceID: UUID
        var bookmark: Data
        var folderName: String
        var enabled = true
        var lastWrite: Date?
        var lastDigest: Data?
    }

    private let store: DocumentStore
    private let assembler: DocumentAssembler
    private let location: URL?
    private(set) var info: BindingInfo?
    private(set) var busy = false
    private(set) var message = ""
    private(set) var canRebuild = false
    @ObservationIgnored private var delayed: Task<Void, Never>?
    @ObservationIgnored private var pending = false

    init(store: DocumentStore, assembler: DocumentAssembler, persistent: Bool) {
        self.store = store
        self.assembler = assembler
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let file = persistent ? base?.appendingPathComponent("PaperfolioDevice/backup.json") : nil
        location = file
        if let file, let bytes = try? Data(contentsOf: file) {
            info = try? JSONDecoder().decode(BindingInfo.self, from: bytes)
        }
    }

    /// Keep this installation's grant and output slot out of other devices'
    /// restored libraries. The source scans themselves remain eligible.
    private func persist(_ value: BindingInfo) throws {
        if let location {
            var parent = location.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try parent.setResourceValues(attributes)
            try JSONEncoder().encode(value).write(to: location, options: [.atomic, .completeFileProtection])
        }
        info = value
    }

    func connect(_ folder: URL) async {
        guard !busy else { return }
        if store.documents.isEmpty && info != nil {
            message = "资料库为空。添加文档后再更换位置，原有备份设置已保留。"
            return
        }
        if delayed != nil { pending = true }
        delayed?.cancel()
        busy = true
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        do {
            let bookmark = try await Task.detached(priority: .userInitiated) {
                try CloudArchiveFiles.validateParent(folder)
                return try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            }.value
            let sameFolder = info.flatMap { try? Self.resolve($0.bookmark).0 }?.standardizedFileURL == folder.standardizedFileURL
            let slot = sameFolder ? (info?.deviceID ?? UUID()) : UUID()
            let candidate = BindingInfo(deviceID: slot, bookmark: bookmark, folderName: folder.lastPathComponent)
            if store.documents.isEmpty {
                try persist(candidate)
                message = "已选择备份位置。加入文档后会自动备份。"
                busy = false
                return
            }
            busy = false
            await write(force: true, candidate: candidate)
        } catch {
            busy = false
            message = "未更改备份位置。\(error.localizedDescription)"
            if pending { pending = false; schedule() }
        }
    }

    func rebuild() async {
        guard canRebuild, let previous = info else { return }
        var candidate = BindingInfo(deviceID: UUID(), bookmark: previous.bookmark, folderName: previous.folderName)
        candidate.enabled = previous.enabled
        await write(force: true, candidate: candidate)
    }

    func setEnabled(_ enabled: Bool) {
        guard !busy, var value = info else { return }
        delayed?.cancel()
        value.enabled = enabled
        do {
            try persist(value)
            message = enabled ? "" : "已暂停。已有备份仍保存在所选文件夹中。"
            if enabled { schedule() }
        } catch { message = "未能保存自动备份设置。" }
    }

    func schedule() {
        guard info?.enabled == true else { return }
        if busy { pending = true; return }
        delayed?.cancel()
        delayed = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.delayed = nil
            await self.write(force: false)
        }
    }

    nonisolated private static func resolve(_ bookmark: Data) throws -> (URL, Bool) {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
        return (url, stale)
    }

    nonisolated static func fingerprint(_ snapshot: LibraryArchive) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Data(SHA256.hash(data: try encoder.encode(snapshot)))
    }

    // Keep the last working bookmark until the replacement is actually on disk.
    func write(force: Bool, candidate: BindingInfo? = nil) async {
        guard !busy, var state = candidate ?? info, force || state.enabled else { return }
        delayed?.cancel()
        guard !store.documents.isEmpty else {
            message = "资料库为空，保留上次备份。"
            return
        }
        busy = true
        message = ""
        defer {
            busy = false
            if pending { pending = false; schedule() }
        }
        let snapshot = store.archiveSnapshot()
        let images = store.imageStore
        func stable() -> Bool {
            !store.hasUnsavedChanges && !snapshot.documents.contains { document in
                document.pages.contains { assembler.isRendering(pageID: $0.id) }
            }
        }
        guard stable() else {
            pending = !store.hasUnsavedChanges
            message = candidate == nil ? "正在保存资料，稍后再备份。" : "资料仍在保存，未更改备份位置。请稍后重试。"
            return
        }
        do {
            let granted = state.bookmark
            let (parent, stale) = try await Task.detached(priority: .utility) {
                try Self.resolve(granted)
            }.value
            let access = parent.startAccessingSecurityScopedResource()
            defer { if access { parent.stopAccessingSecurityScopedResource() } }
            if stale {
                state.bookmark = try parent.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                if candidate == nil { try persist(state) }
            }
            let id = state.deviceID
            let previous = state.lastDigest
            let digest = try await Task.detached(priority: .utility) {
                try Self.fingerprint(snapshot)
            }.value
            if !force && previous == digest {
                let complete = try await Task.detached(priority: .utility) {
                    try CloudArchiveFiles.hasCompleteLayout(in: parent, deviceID: id)
                }.value
                if complete { canRebuild = false; return }
            }
            let prepare = Task.detached(priority: .utility) {
                try CloudArchiveFiles.stage(snapshot, images: images, in: parent, deviceID: id)
            }
            let staged = try await withTaskCancellationHandler(operation: {
                try await prepare.value
            }, onCancel: { prepare.cancel() })
            let matches = !Task.isCancelled && stable() && store.archiveSnapshot() == snapshot
            let publication = Task.detached(priority: .utility) {
                defer { staged.discard() }
                return try staged.publish(ifUnchanged: matches)
            }
            _ = try await withTaskCancellationHandler(operation: {
                try await publication.value
            }, onCancel: { publication.cancel() })
            state.lastWrite = Date()
            state.lastDigest = digest
            state.folderName = parent.lastPathComponent
            try persist(state)
            canRebuild = false
            message = "已将 \(snapshot.documents.count) 份文档写入所选文件夹。云端上传进度请在「文件」中查看。"
        } catch ArchiveError.changed {
            pending = true
            message = candidate == nil ? "资料有更新，将在编辑结束后重试。" : "资料已变化，未更改备份位置。请稍后重试。"
        } catch {
            if info?.deviceID == state.deviceID, let issue = error as? ArchiveError {
                switch issue {
                case .corrupted, .unmanaged:
                    canRebuild = true
                    message = issue.localizedDescription + " 可以在同一位置另建备份，原文件会保留。"
                    return
                default: break
                }
            }
            let detail = candidate == nil ? "未能完成备份。请检查云盘空间和授权。" : "未更改备份位置。"
            message = detail + error.localizedDescription
        }
    }
}

struct LibraryArchiveView: View {
    @Environment(DocumentStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var restoring = false
    @State private var connecting = false
    @State private var working = false
    @State private var status = ""

    var body: some View {
        let cloud = services.cloudBackup
        List {
            Section {
                LabeledContent("在库文档", value: "\(store.documents.count)")
                LabeledContent("文件夹", value: "\(store.folders.count)")
            }
            Section {
                if let info = cloud.info {
                    Toggle("自动备份", isOn: Binding(get: { cloud.info?.enabled == true },
                                                      set: { cloud.setEnabled($0) }))
                        .accessibilityIdentifier("archive.auto")
                    LabeledContent("备份文件夹", value: info.folderName)
                    if let date = info.lastWrite {
                        LabeledContent("上次写入") { Text(date, format: .dateTime.month().day().hour().minute()) }
                    }
                    Button { Task { await cloud.write(force: true) } } label: {
                        Label("立即备份", systemImage: "icloud.and.arrow.up")
                    }
                    Button("更换备份文件夹") { select(restore: false, connect: true) }
                    if cloud.canRebuild {
                        Button("保留原文件，另建自动备份") { Task { await cloud.rebuild() } }
                            .accessibilityIdentifier("archive.rebuild")
                    }
                } else {
                    Button { select(restore: false, connect: true) } label: {
                        Label("选择 iCloud 云盘文件夹", systemImage: "icloud.and.arrow.up")
                    }.accessibilityIdentifier("archive.connectCloud")
                }
                if cloud.busy { ProgressView("正在写入备份…") }
                if !cloud.message.isEmpty { Text(cloud.message).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                Text("iCloud 云盘 · 自动备份")
            } footer: {
                Text("首次请在「浏览」中选择 iCloud 云盘内的私人文件夹。授权后默认开启，资料变更后在使用 App 时更新一份备份。若选了其他位置，备份会写入该位置。")
            }
            Section("手动另存") {
                Button { select(restore: false) } label: { Label("创建完整备份", systemImage: "externaldrive.badge.plus") }
                Text("每次单独保存原图、编辑结果、已有文字和材料清单，不影响自动备份。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("从备份恢复") {
                Button { select(restore: true) } label: { Label("选择纸序备份文件夹", systemImage: "arrow.counterclockwise") }
                Text("只导入资料库中缺少的文档。恢复前会逐文件校验。备份包含原始资料，请保存在你信任的位置。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if working { ProgressView(restoring ? "正在校验并恢复…" : "正在写入备份…") }
            if !status.isEmpty { Text(status).accessibilityIdentifier("archive.status") }
            Section("iPhone 整机备份") {
                Text("扫描资料默认可随设备备份。请在「设置」→ 你的姓名 → iCloud → iCloud 云备份中确认是否开启。整机备份由 iOS 管理。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .disabled(working || cloud.busy)
        .interactiveDismissDisabled(working)
        .navigationTitle("备份与恢复")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(working) } }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            if connecting {
                Task { await cloud.connect(folder) }
            } else {
                Task { await run(folder) }
            }
        }
    }

    private func select(restore: Bool, connect: Bool = false) {
        connecting = connect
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
                    try CloudArchiveFiles.prepare(from: folder, images: images, existing: existing)
                }.value
                do { try store.restoreArchive(prepared.data) }
                catch { ArchiveFiles.rollback(prepared.insertedFolders); throw error }
                services.cloudBackup.schedule()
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
