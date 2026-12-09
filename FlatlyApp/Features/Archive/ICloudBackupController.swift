import CryptoKit
import FlatlyCore
import Foundation
import Network
import Observation
import UIKit

/// One-way, device-scoped version history. A local publish is not an iCloud acknowledgement.
@MainActor @Observable
final class ICloudBackupController {
    struct Environment: Sendable {
        let identity: @Sendable () -> Data?
        let open: @Sendable () throws -> ICloudSnapshotStore
        var monitorNetwork = false

        static let system = Environment(identity: {
            guard let token = FileManager.default.ubiquityIdentityToken,
                  let bytes = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false)
            else { return nil }
            return Data(SHA256.hash(data: bytes))
        }, open: { try ICloudSnapshotStore.open() }, monitorNetwork: true)
        static let offline = Environment(identity: { nil }, open: { throw CocoaError(.fileReadNoSuchFile) })
    }

    private struct Settings: Codable {
        var deviceID = UUID()
        var enabled: Bool
        var needsApproval: Bool
        var account: Data?
        var wifiOnly = true
        var latest: UUID?
        var digest: Data?
        var confirmed: Date?
        var lastPrune: Date?
    }

    private let store: DocumentStore
    private let assembler: DocumentAssembler
    private let environment: Environment
    private let file: URL?
    private var settings: Settings
    private(set) var busy = false
    private(set) var readingHistory = false
    private(set) var status = ""
    private(set) var canRetry = false
    private(set) var snapshots: [ICloudSnapshotStore.Snapshot] = []
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var delayed: Task<Void, Never>?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var emptyLibraryChecks = 0
    @ObservationIgnored private var connected = true
    @ObservationIgnored private var unmetered = true
    private var lastSeen: Data?
    @ObservationIgnored private var storageError = false
    @ObservationIgnored private var workCancel: (() -> Void)?

    var enabled: Bool { settings.enabled }
    var wifiOnly: Bool { settings.wifiOnly }
    var needsApproval: Bool { settings.needsApproval }
    var lastConfirmed: Date? { settings.confirmed }

    var libraryNotice: String? {
        if needsApproval { return "确认是否将已有资料备份到当前 iCloud 账户" }
        if store.documents.isEmpty && snapshots.contains(where: \.uploaded) { return "发现 iCloud 备份，查看并恢复文稿" }
        // An unavailable account is known before the first frame. Do not insert
        // a banner under a user's finger when the delayed backup task runs.
        if enabled && !store.documents.isEmpty {
            if lastSeen == nil { return environment.monitorNetwork ? idleMessage : nil }
            if canRetry { return status }
        }
        if enabled && environment.monitorNetwork && settings.latest == nil && store.documents.isEmpty {
            return "已开启 iCloud 自动备份 · 查看设置"
        }
        return nil
    }

    init(store: DocumentStore, assembler: DocumentAssembler, stateDirectory: URL?,
         hasCustomFolder: Bool, environment: Environment) {
        self.store = store
        self.assembler = assembler
        self.environment = environment
        let identity = environment.identity()
        self.lastSeen = identity
        let location = stateDirectory?.appendingPathComponent("cloud-history-v1.json")
        self.file = location
        let existing = !store.libraryReadSucceeded || !store.documents.isEmpty || !store.recentlyDeleted.isEmpty
        if let location, FileManager.default.fileExists(atPath: location.path) {
            do {
                settings = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: location))
            } catch {
                // Corrupt/protected preferences must not silently turn a paused backup back on.
                settings = Settings(enabled: false, needsApproval: true, account: identity)
                storageError = true
            }
        } else {
            settings = Settings(enabled: !hasCustomFolder && !existing,
                                needsApproval: !hasCustomFolder && existing, account: identity)
        }
        if !storageError {
            reconcileAccount(identity)
            save()
        }
        status = storageError ? "备份设置无法读取，已暂停。请解锁设备后重新打开应用。" : idleMessage
        if environment.monitorNetwork {
            connected = false
            unmetered = false
            let path = NWPathMonitor()
            self.monitor = path
            path.pathUpdateHandler = { [weak self] value in
                let online = value.status == .satisfied
                let local = value.usesInterfaceType(.wifi) || value.usesInterfaceType(.wiredEthernet)
                Task { @MainActor [weak self] in
                    self?.updateNetwork(online: online, local: local)
                }
            }
            path.start(queue: DispatchQueue(label: "app.paperfolio.backup.network"))
        }
    }

    private var idleMessage: String {
        if needsApproval { return "确认前仅保存在本机，不上传已有资料。" }
        if !enabled { return "自动备份已关闭，仍可恢复已有备份。" }
        if lastSeen == nil { return "iCloud 暂不可用。请检查 Apple 账户和 iCloud 云盘设置。" }
        return store.documents.isEmpty ? "保存第一份文稿后将自动备份。" : "正在等待备份。"
    }

    private func save() {
        guard let file else { return }
        do {
            var directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try directory.setResourceValues(flags)
            try JSONEncoder().encode(settings).write(to: file, options: [.atomic, .completeFileProtection])
            storageError = false
        } catch {
            storageError = true
            status = "无法保存备份设置。本次已暂停，请检查本机空间并解锁重试。"
            canRetry = true
        }
    }

    private func reconcileAccount(_ identity: Data?) {
        if identity != lastSeen {
            snapshots = []
            lastSeen = identity
        }
        guard let identity else { return }
        if let old = settings.account, old != identity {
            // Never move a previously bound slot to a different Apple account.
            settings = Settings(enabled: false, needsApproval: true, account: identity, wifiOnly: wifiOnly)
            snapshots = []
        } else if settings.account == nil {
            if enabled && !store.documents.isEmpty {
                settings.needsApproval = true
                settings.enabled = false
            }
            settings.account = identity
        }
    }

    func identityChanged() {
        generation += 1
        emptyLibraryChecks = 0
        workCancel?()
        delayed?.cancel()
        snapshots = []
        settings.confirmed = nil
        reconcileAccount(environment.identity())
        if !storageError { save() }
        status = idleMessage
        canRetry = enabled && lastSeen == nil
        if enabled { schedule(after: 1) }
    }

    func setEnabled(_ value: Bool) {
        guard !busy || readingHistory else { return }
        if readingHistory {
            generation += 1
            workCancel?()
        }
        let identity = environment.identity()
        if identity != lastSeen {
            identityChanged()
            if value && needsApproval { return }
        }
        if value && needsApproval && identity == nil {
            status = "请先登录 iCloud 并开启 iCloud 云盘，再确认要备份的账户。"
            canRetry = true
            return
        }
        delayed?.cancel()
        pending = false
        settings.enabled = value
        settings.needsApproval = false
        if value { settings.account = identity }
        attempt = 0
        canRetry = false
        status = idleMessage
        save()
        if value { schedule(after: 1) }
    }

    func setWiFiOnly(_ value: Bool) {
        guard (!busy || readingHistory), !storageError else { return }
        settings.wifiOnly = value
        save()
        if enabled { schedule(after: 1) }
    }

    func updateNetwork(online: Bool, local: Bool) {
        let resumed = (!connected && online) || (!unmetered && local)
        connected = online
        unmetered = local
        if resumed && enabled { schedule(after: 2) }
    }

    func schedule(after delay: Int = 5) {
        guard enabled && !needsApproval && !storageError else { return }
        if busy { pending = true; return }
        delayed?.cancel()
        delayed = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.delayed = nil
            await self.run(.automatic)
        }
    }

    private func retryLater() {
        guard enabled && !storageError else { return }
        attempt = min(attempt + 1, 6)
        schedule(after: min(300, 5 << attempt))
    }

    func refresh() async { await run(.discover) }
    func backUpNow() async { await run(.manual) }
    func restore(_ snapshot: ICloudSnapshotStore.Snapshot) async { await run(.restore(snapshot)) }
    func checkForChanges() async { await run(.automatic) }

    private enum Request: Sendable {
        case discover, automatic, manual, restore(ICloudSnapshotStore.Snapshot)
        var writes: Bool {
            switch self { case .automatic, .manual: true; default: false }
        }
    }

    private func background<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        let task = Task.detached(priority: .utility) { try work() }
        workCancel = { task.cancel() }
        defer { workCancel = nil }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    private func run(_ request: Request) async {
        if busy {
            if request.writes { pending = true }
            return
        }
        if request.writes { delayed?.cancel(); delayed = nil }
        let account = environment.identity()
        if lastSeen != account { identityChanged() }
        guard let account else {
            status = idleMessage
            canRetry = enabled
            return
        }
        if request.writes {
            guard !storageError, enabled, !needsApproval, account == settings.account else { return }
            guard store.libraryReadSucceeded else {
                status = "资料库暂时无法读取，已暂停备份。请解锁设备后重试。"
                canRetry = true
                return
            }
            if case .automatic = request, !connected || (wifiOnly && !unmetered) {
                status = connected ? "等待无线局域网，文稿已保存在本机。" : "网络不可用，联网后将自动重试。"
                return
            }
        }
        let ticket = generation
        let provider = environment
        let device = settings.deviceID
        func stillCurrent() -> Bool {
            !Task.isCancelled && generation == ticket && provider.identity() == account
        }
        busy = true
        if case .discover = request { readingHistory = true }
        canRetry = false
        var retry = false
        defer {
            readingHistory = false
            busy = false
            if pending { pending = false; schedule() }
            else if retry { retryLater() }
        }
        do {
            let drive = try await background { try provider.open() }
            guard stillCurrent() else { throw CancellationError() }
            let images = store.imageStore
            if case .restore(let target) = request {
                guard snapshots.contains(where: { $0.id == target.id && $0.deviceID == target.deviceID }),
                      store.libraryReadSucceeded, !store.hasUnsavedChanges else { throw ArchiveError.changed }
                status = "正在下载并校验备份…"
                let existing = Set((store.documents + store.recentlyDeleted).map(\.id))
                guard let protectedPages = await store.pageMaintenanceSnapshot(),
                      stillCurrent(), !store.hasUnsavedChanges else { throw ArchiveError.changed }
                let prepared = try await background {
                    try drive.prepare(target, images: images, existing: existing, protectedPageIDs: protectedPages)
                }
                do {
                    guard stillCurrent(), !store.hasUnsavedChanges else { throw ArchiveError.changed }
                    try store.restoreArchive(prepared.data)
                } catch {
                    ArchiveFiles.rollback(prepared.insertedFolders)
                    throw error
                }
                status = "已恢复 \(prepared.data.documents.count) 份文稿，跳过 \(prepared.skipped) 份已有文稿。"
                pending = enabled && !prepared.data.documents.isEmpty
                return
            }

            let writing = request.writes
            let records = try await background { try drive.discover(allowIncompleteHistory: writing) }
            guard stillCurrent() else { throw CancellationError() }
            snapshots = records
            let current = records.first { $0.deviceID == device && $0.id == settings.latest }
            if let confirmed = records.first(where: { $0.deviceID == device && $0.uploaded }) {
                settings.confirmed = confirmed.createdAt
                if !storageError { save() }
            }
            if !request.writes {
                if !enabled || needsApproval || store.documents.isEmpty { status = idleMessage }
                else if let current {
                    if !current.uploaded {
                        try await background { try drive.checkPendingUpload(current) }
                        guard stillCurrent() else { throw CancellationError() }
                    }
                    status = current.uploaded ? "最近一次备份已上传。" : "已写入本机，等待 iCloud 上传。"
                } else { status = "没有找到本设备的当前备份。" }
                return
            }
            guard !store.documents.isEmpty else {
                // On a new phone the cloud index can lag behind the first launch.
                // Retry a few times, without creating or expiring any records.
                if provider.monitorNetwork && records.isEmpty && emptyLibraryChecks < 3 {
                    emptyLibraryChecks += 1
                    status = "正在查找 iCloud 备份。保存新文稿后会自动备份。"
                    retry = true
                } else {
                    status = records.isEmpty ? idleMessage : "已发现 iCloud 备份，可选择需要恢复的版本。"
                    attempt = 0
                }
                return
            }
            emptyLibraryChecks = 0
            guard !storageError else { return }
            var snapshot = store.archiveSnapshot()
            // Empty documents can be left by a cancelled capture. They cannot block
            // protection of unrelated complete documents in the library.
            snapshot.documents.removeAll { $0.pages.isEmpty }
            guard !snapshot.documents.isEmpty else { status = "还没有可备份的页面，保留云端记录。"; return }
            let input = snapshot
            func stable() -> Bool {
                store.libraryReadSucceeded && !store.hasUnsavedChanges && !snapshot.documents.contains { doc in
                    doc.pages.contains { assembler.isRendering(pageID: $0.id) }
                }
            }
            guard stable() else { throw ArchiveError.changed }
            let digest = try await background { try CloudBackupCoordinator.fingerprint(input) }
            guard stillCurrent() else { throw CancellationError() }
            let latest: ICloudSnapshotStore.Snapshot
            var slot = device
            if let current, case .manual = request {
                do {
                    status = "正在校验已备份的页面…"
                    try await background { try drive.verifyAvailableImages(current) }
                } catch ArchiveError.corrupted {
                    // Keep a damaged remote record untouched. Rebuild from the local library.
                    slot = UUID()
                }
                guard stillCurrent() else { throw CancellationError() }
            }
            if let current, settings.digest == digest, slot == device {
                latest = current
            } else {
                status = "正在备份有变化的页面…"
                let label = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
                let destination = slot
                let staged = try await background {
                    guard provider.identity() == account else { throw CancellationError() }
                    return try drive.stage(input, images: images, deviceID: destination, deviceName: label)
                }
                defer { staged.discard() }
                var currentInput = store.archiveSnapshot()
                currentInput.documents.removeAll { $0.pages.isEmpty }
                guard stillCurrent(), stable(), currentInput == input else { throw ArchiveError.changed }
                latest = try await background {
                    guard provider.identity() == account else { throw CancellationError() }
                    return try staged.publish(ifUnchanged: true)
                }
                guard stillCurrent() else { throw CancellationError() }
                snapshots = [latest] + records.filter { $0.id != latest.id }
                if destination != device {
                    settings.deviceID = destination
                    settings.lastPrune = nil
                    settings.confirmed = nil
                }
                settings.digest = digest
                settings.latest = latest.id
            }
            if latest.uploaded {
                settings.confirmed = latest.createdAt
                status = "已备份 \(latest.documentCount) 份文稿，共 \(latest.pageCount) 页。"
                attempt = 0
            } else {
                status = "已写入本机，等待 iCloud 上传。"
                retry = true
            }
            save()
            if !latest.uploaded && !storageError {
                try await background { try drive.checkPendingUpload(latest) }
                guard stillCurrent() else { throw CancellationError() }
            }
            if latest.uploaded, !storageError, Date().timeIntervalSince(settings.lastPrune ?? .distantPast) > 86400 {
                let cutoff = Date().addingTimeInterval(-30 * 86400)
                let removed = try? await background {
                    guard provider.identity() == account else { throw CancellationError() }
                    return try drive.pruneHistory(deviceID: latest.deviceID, olderThan: cutoff)
                }
                guard stillCurrent() else { return }
                if let removed {
                    settings.lastPrune = .now
                    save()
                    if removed > 0, let fresh = try? await background({ try drive.discover() }), stillCurrent() {
                        snapshots = fresh
                    }
                }
            }
        } catch {
            guard ticket == generation else { return }
            if provider.identity() != account { identityChanged(); return }
            if error is CancellationError || Task.isCancelled { return }
            if case ArchiveError.changed = error {
                status = "资料正在更新，请等页面保存后重试。"
            } else if (error as NSError).domain == NSCocoaErrorDomain &&
                        (error as NSError).code == NSUbiquitousFileNotUploadedDueToQuotaError {
                status = "iCloud 空间不足，文稿仍保存在本机。请清理 iCloud 空间后重试。"
            } else if (error as NSError).domain == NSCocoaErrorDomain &&
                        (error as NSError).code == NSFileWriteOutOfSpaceError {
                status = "本机空间不足。请清理设备空间后重试。"
            } else {
                status = "暂时无法完成操作。请检查 iCloud 云盘和网络。\(error.localizedDescription)"
            }
            canRetry = true
            retry = request.writes
        }
    }
}
