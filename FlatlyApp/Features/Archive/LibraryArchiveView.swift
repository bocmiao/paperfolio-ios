import SwiftUI
import UniformTypeIdentifiers
import CryptoKit
import FlatlyCore
import Observation

/// The private iCloud container and optional Files folder have separate settings.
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
    let automatic: ICloudBackupController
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
        let prior = file.flatMap { try? Data(contentsOf: $0) }
        info = prior.flatMap { try? JSONDecoder().decode(BindingInfo.self, from: $0) }
        automatic = ICloudBackupController(store: store, assembler: assembler,
            stateDirectory: file?.deletingLastPathComponent(),
            hasCustomFolder: prior != nil, environment: persistent ? .system : .offline)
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
        automatic.schedule()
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
    @State private var confirmEnable = false
    @State private var pendingRestore: RestoreSource?
    @State private var showFolders = false
    @State private var showHistory = false

    private enum RestoreSource {
        case snapshot(ICloudSnapshotStore.Snapshot)
        case folder(URL)
    }

    private var automatic: ICloudBackupController { services.cloudBackup.automatic }
    private var occupied: Bool { working || services.cloudBackup.busy || automatic.busy }
    private var changingPreferencesBlocked: Bool {
        working || services.cloudBackup.busy || (automatic.busy && !automatic.readingHistory)
    }

    var body: some View {
        List {
            automaticSection
            historySection
            manualSection
            folderSection
        }
        .interactiveDismissDisabled(working)
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
                    .disabled(working)
                    .accessibilityIdentifier("archive.done")
            }
        }
        .task { await automatic.refresh() }
        .alert("允许备份现有资料？", isPresented: $confirmEnable) {
            Button("确认并开启") { automatic.setEnabled(true) }
                .accessibilityIdentifier("archive.iCloud.approve")
            Button("仅保存在本机") { automatic.setEnabled(false) }
                .accessibilityIdentifier("archive.iCloud.declineAlert")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("原图、编辑结果、已有文字和材料清单会上传到此设备当前登录的 iCloud 账户。请先确认账户正确。")
        }
        .alert("恢复这份备份？", isPresented: Binding(
            get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }
        ), presenting: pendingRestore) { source in
            Button("确认恢复") {
                Task {
                    switch source {
                    case .snapshot(let snapshot): await automatic.restore(snapshot)
                    case .folder(let folder): await run(folder)
                    }
                }
            }
            .accessibilityIdentifier("archive.restore.confirm")
            Button("Cancel", role: .cancel) {}
        } message: { source in
            switch source {
            case .snapshot(let snapshot):
                Text("\(snapshot.deviceName) · \(formatted(snapshot.createdAt)) · \(snapshot.documentCount) 份文档。只恢复缺少的文档，已有和最近删除的文档不会被覆盖。")
            case .folder(let folder):
                Text("从「\(folder.lastPathComponent)」恢复缺少的文档，已有和最近删除的文档不会被覆盖。")
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let folder):
                if connecting {
                    Task { await services.cloudBackup.connect(folder) }
                } else if restoring {
                    pendingRestore = .folder(folder)
                } else {
                    Task { await run(folder) }
                }
            case .failure(let error):
                guard (error as? CocoaError)?.code != .userCancelled else { return }
                status = error.localizedDescription
            }
        }
    }

    private var automaticSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { automatic.enabled && !automatic.needsApproval },
                set: { enabled in
                    if enabled && automatic.needsApproval { confirmEnable = true }
                    else { automatic.setEnabled(enabled) }
                }
            )) {
                Label("iCloud 自动备份", systemImage: "icloud")
            }
            .disabled(changingPreferencesBlocked)
            .accessibilityIdentifier("archive.iCloud")
            if automatic.needsApproval {
                Text("开启前请确认当前 iCloud 账户。确认前不会上传现有资料。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("仅保存在本机") { automatic.setEnabled(false) }
                    .disabled(changingPreferencesBlocked)
                    .accessibilityIdentifier("archive.iCloud.decline")
            }
            HStack(spacing: 10) {
                if automatic.busy { ProgressView().controlSize(.small) }
                Text(automatic.status)
                    .font(.subheadline)
                    .foregroundStyle(automatic.canRetry ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("archive.iCloud.status")
            }
            LabeledContent("本机上次成功备份") {
                if let date = automatic.lastConfirmed {
                    Text(verbatim: formatted(date))
                } else {
                    Text("尚未确认")
                }
            }
            .accessibilityIdentifier("archive.iCloud.lastConfirmed")
            LabeledContent("最近一份已上传备份的大小") {
                if let latest = automatic.snapshots.first(where: { $0.uploaded }) {
                    Text(verbatim: size(latest.byteCount))
                } else {
                    Text("尚未确认")
                }
            }
            .accessibilityIdentifier("archive.iCloud.size")
            if automatic.enabled && !automatic.needsApproval {
                Toggle("仅在无线局域网下发起", isOn: Binding(
                    get: { automatic.wifiOnly }, set: { automatic.setWiFiOnly($0) }
                ))
                .disabled(changingPreferencesBlocked)
                .accessibilityIdentifier("archive.iCloud.wifiOnly")
                Button {
                    Task { await automatic.backUpNow() }
                } label: {
                    Label(automatic.canRetry ? "重试备份" : "立即备份", systemImage: "icloud.and.arrow.up")
                }
                .disabled(occupied || (store.documents.isEmpty && !automatic.canRetry))
                .accessibilityIdentifier("archive.iCloud.backup")
            }
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                Text("资料有变化时自动备份到你的 iCloud。关闭不会删除已有备份，也不影响下方的自选文件夹备份。")
                if automatic.enabled && !automatic.needsApproval {
                    Text("无线局域网限制仅适用于应用发起自动写入。手动备份不受限制，实际网络传输由 iCloud 调度。")
                }
            }
        }
    }

    private var historySection: some View {
        let records = automatic.snapshots
        return Section {
            if records.isEmpty {
                Text("尚未发现备份")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("archive.iCloud.empty")
            } else {
                ForEach(records.prefix(showHistory ? records.count : 3)) { item in
                    historyRow(item)
                }
                if records.count > 3 {
                    Button(showHistory ? "收起历史备份" : "查看全部备份") { showHistory.toggle() }
                        .accessibilityIdentifier("archive.iCloud.showHistory")
                }
            }
        } header: {
            HStack {
                Text("iCloud 备份记录")
                Spacer()
                Button("刷新") { Task { await automatic.refresh() } }
                    .disabled(occupied)
                    .accessibilityIdentifier("archive.iCloud.refresh")
            }
            .textCase(nil)
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if !records.isEmpty {
                    Text("轻点一份备份查看恢复确认。不同备份可能共享文件，单份大小之和不等于 iCloud 实际占用。")
                }
                Text("有较新完整备份后，清理本机超过 30 天的旧版本。")
            }
        }
    }

    private func historyRow(_ item: ICloudSnapshotStore.Snapshot) -> some View {
        Button { pendingRestore = .snapshot(item) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: formatted(item.createdAt))
                        .font(.headline)
                    Text(verbatim: item.deviceName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("\(item.documentCount) 份文档 · \(item.pageCount) 页 · \(size(item.byteCount))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Label(item.uploaded ? "已上传" : "等待 iCloud 确认",
                          systemImage: item.uploaded ? "checkmark.icloud" : "clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.counterclockwise")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(occupied)
        .accessibilityHint("校验并恢复缺少的文档")
        .accessibilityIdentifier("archive.iCloud.snapshot.\(item.id.uuidString)")
    }

    private var manualSection: some View {
        Section {
            Button { select(restore: false) } label: {
                Label("创建完整备份", systemImage: "externaldrive.badge.plus")
            }
            .accessibilityIdentifier("archive.manual.create")
            Button { select(restore: true) } label: {
                Label("选择纸序备份文件夹", systemImage: "arrow.counterclockwise")
            }
            .accessibilityIdentifier("archive.manual.restore")
            if working { ProgressView(restoring ? "正在校验并恢复…" : "正在写入备份…") }
            if !status.isEmpty { Text(status).accessibilityIdentifier("archive.status") }
        } header: {
            Text("手动另存与恢复")
        } footer: {
            Text("每次另存一份独立备份，含原始资料。请选择可信位置。恢复前会逐文件校验。")
        }
        .disabled(occupied)
    }

    private var folderSection: some View {
        let cloud = services.cloudBackup
        return Section {
            Button {
                showFolders.toggle()
            } label: {
                HStack {
                    Label("自选文件夹备份", systemImage: "folder")
                    Spacer()
                    if let info = cloud.info {
                        Text(info.enabled ? "已开启" : "已暂停")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: showFolders ? "chevron.up" : "chevron.down")
                        .font(.caption)
                }
            }
            .accessibilityIdentifier("archive.advanced")
            if showFolders {
                if let info = cloud.info {
                    Toggle("自动写入文件夹", isOn: Binding(get: { cloud.info?.enabled == true },
                                                      set: { cloud.setEnabled($0) }))
                        .accessibilityIdentifier("archive.auto")
                    LabeledContent("备份文件夹", value: info.folderName)
                    if let date = info.lastWrite {
                        LabeledContent("上次写入", value: formatted(date))
                    }
                    Button { Task { await cloud.write(force: true) } } label: {
                        Label("立即写入文件夹", systemImage: "externaldrive")
                    }
                    Button("更换备份文件夹") { select(restore: false, connect: true) }
                    if cloud.canRebuild {
                        Button("保留原文件，另建自动备份") { Task { await cloud.rebuild() } }
                            .accessibilityIdentifier("archive.rebuild")
                    }
                } else {
                    Button { select(restore: false, connect: true) } label: {
                        Label("选择备份文件夹", systemImage: "folder.badge.plus")
                    }
                    .accessibilityIdentifier("archive.connectCloud")
                }
            }
            if cloud.busy { ProgressView("正在写入备份…") }
            if !cloud.message.isEmpty {
                Text(cloud.message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("archive.folder.status")
            }
        } header: {
            Text("Advanced")
        } footer: {
            Text("可另外写入「文件」中的指定目录。此处的写入时间只代表保存到该目录，云盘同步进度请在「文件」中查看。")
        }
        .disabled(occupied)
    }

    private func formatted(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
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
                status = String(localized: "已恢复 \(prepared.data.documents.count) 份文档，跳过 \(prepared.skipped) 份已有文档。")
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
                status = String(localized: "已备份 \(snapshot.documents.count) 份文档至 \(result.lastPathComponent)。")
            }
        } catch { status = error.localizedDescription }
    }
}
