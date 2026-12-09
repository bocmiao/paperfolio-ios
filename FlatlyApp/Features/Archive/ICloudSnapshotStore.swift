import Foundation
import FlatlyCore

/// Synchronous file work. Call from a background task, including open() and discover().
/// Each installation owns a directory. Commit records are immutable and published last.
struct ICloudSnapshotStore: Sendable {
    struct Snapshot: Identifiable, Hashable, Sendable {
        let id: UUID
        let deviceID: UUID
        let deviceName: String
        let createdAt: Date
        let documentCount: Int
        let pageCount: Int
        let byteCount: Int64
        let uploaded: Bool
        fileprivate let checksum: String
    }

    enum Failure: LocalizedError {
        case unavailable, empty, conflict
        var errorDescription: String? {
            switch self {
            case .unavailable: "无法连接纸序的 iCloud 空间。请检查 iCloud 账户和 iCloud 云盘设置。"
            case .empty: "资料库暂无可备份的文档，已有备份会保留。"
            case .conflict: "iCloud 文件存在冲突，已保留原有备份。请稍后重试。"
            }
        }
    }

    fileprivate struct Record: Codable, Sendable {
        let id: UUID
        let deviceID: UUID
        let deviceName: String
        let createdAt: Date
        let archive: LibraryArchive
        let sizes: [String: Int64]

        func summary(checksum: String, uploaded: Bool) throws -> Snapshot {
            guard archive.format == 1, archive.automaticOwner == deviceID else { throw ArchiveError.format }
            let pages = archive.documents.flatMap(\.pages)
            guard !pages.isEmpty, !archive.documents.contains(where: { $0.pages.isEmpty }) else { throw Failure.empty }
            guard Set(archive.documents.map(\.id)).count == archive.documents.count,
                  Set(archive.folders.map(\.id)).count == archive.folders.count,
                  Set(pages.map(\.id)).count == pages.count else { throw ArchiveError.duplicate }
            var required = Set<String>()
            for page in pages {
                let kinds = PageImageStore.Kind.allCases.filter { $0 != .source || page.hasSource }
                guard Set(kinds.map(\.rawValue)) == Set(page.digests.keys) else { throw ArchiveError.corrupted }
                required.formUnion(page.digests.values)
            }
            guard required == Set(sizes.keys) else { throw ArchiveError.corrupted }
            var bytes: Int64 = 0
            for (hash, size) in sizes {
                guard ICloudSnapshotStore.validHash(hash), size > 0, bytes <= Int64.max - size else {
                    throw ArchiveError.corrupted
                }
                bytes += size
            }
            return Snapshot(id: id, deviceID: deviceID, deviceName: deviceName, createdAt: createdAt,
                            documentCount: archive.documents.count, pageCount: pages.count,
                            byteCount: bytes, uploaded: uploaded, checksum: checksum)
        }
    }

    struct Staged: Sendable {
        fileprivate let store: ICloudSnapshotStore
        fileprivate let scratch: URL
        fileprivate let record: Record
        fileprivate let checksum: String
        let addedObjectCount: Int

        func discard() { try? FileManager.default.removeItem(at: scratch) }

        func publish(ifUnchanged: Bool = true) throws -> Snapshot {
            guard ifUnchanged else { throw ArchiveError.changed }
            return try store.publish(self)
        }
    }

    private let root: URL
    // FileManager exposes an opaque, immutable identity. Compare it as an object (never by
    // its description), without repeatedly archiving it for every downloaded page.
    private final class Account: @unchecked Sendable {
        let token: NSObjectProtocol
        init(_ token: NSObjectProtocol) { self.token = token }
    }
    private let account: Account?
    private let assumeUploadedForTesting: Bool
    private var cloud: Bool { account != nil }

    init(root: URL, assumeUploadedForTesting: Bool = false) {
        self.root = root.standardizedFileURL
        self.account = nil
        self.assumeUploadedForTesting = assumeUploadedForTesting
    }

    private init(root: URL, account: Account) {
        self.root = root.standardizedFileURL
        self.account = account
        self.assumeUploadedForTesting = false
    }

    static func open(containerIdentifier: String? = nil) throws -> Self {
        guard let token = FileManager.default.ubiquityIdentityToken,
              let container = FileManager.default.url(forUbiquityContainerIdentifier: containerIdentifier) else {
            throw Failure.unavailable
        }
        let store = Self(root: container.appendingPathComponent("PaperfolioSnapshots-v1", isDirectory: true),
                         account: Account(token))
        try store.ensureRoot()
        return store
    }

    private func checkAccount() throws {
        try Task.checkCancellation()
        if let account {
            guard let token = FileManager.default.ubiquityIdentityToken, account.token.isEqual(token) else {
                throw Failure.unavailable
            }
        }
    }

    private func ensureRoot() throws {
        try checkAccount()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Self.validateDirectory(root)
    }

    private static func validateDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw ArchiveError.corrupted }
    }

    private func slot(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private static func validHash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func byteCount(_ url: URL) throws -> Int64 {
        _ = try ArchiveFiles.regularFile(url)
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
            throw ArchiveError.corrupted
        }
        return Int64(size)
    }

    private static func entries(_ directory: URL) throws -> Set<String> {
        try validateDirectory(directory)
        return Set(try FileManager.default.contentsOfDirectory(atPath: directory.path).map { name in
            // Older iCloud versions may present an evicted item as .<name>.icloud.
            if name.hasPrefix("."), name.hasSuffix(".icloud") { return String(name.dropFirst().dropLast(7)) }
            return name
        })
    }

    func stage(_ input: LibraryArchive, images: PageImageStore, deviceID: UUID, deviceName: String) throws -> Staged {
        guard !input.documents.isEmpty else { throw Failure.empty }
        try ensureRoot()
        let fm = FileManager.default
        let directory = slot(deviceID)
        let existing = try fm.fileExists(atPath: directory.path) ? Self.entries(directory) : []
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        var ready = false
        defer { if !ready { try? fm.removeItem(at: scratch) } }
        var archive = input
        archive.automaticOwner = deviceID
        var sizes: [String: Int64] = [:]
        var added = 0
        for i in archive.documents.indices {
            for j in archive.documents[i].pages.indices {
                var page = archive.documents[i].pages[j]
                page.digests = [:]
                for kind in PageImageStore.Kind.allCases where kind != .source || page.hasSource {
                    try Task.checkCancellation()
                    let file = images.url(for: page.id, kind: kind)
                    let size = try Self.byteCount(file)
                    let hash = try ArchiveFiles.digest(file)
                    page.digests[kind.rawValue] = hash
                    if sizes.updateValue(size, forKey: hash) == nil, !existing.contains(hash + ".pfblob") {
                        let copy = scratch.appendingPathComponent(hash + ".pfblob")
                        try fm.copyItem(at: file, to: copy)
                        guard try Self.byteCount(copy) == size, try ArchiveFiles.digest(copy) == hash else {
                            throw ArchiveError.changed
                        }
                        added += 1
                    }
                }
                archive.documents[i].pages[j] = page
            }
        }
        let record = Record(id: UUID(), deviceID: deviceID, deviceName: String(deviceName.prefix(128)),
                            createdAt: Date(), archive: archive, sizes: sizes)
        let metadata = scratch.appendingPathComponent("record")
        try JSONEncoder().encode(record).write(to: metadata, options: .atomic)
        let checksum = try ArchiveFiles.digest(metadata)
        _ = try record.summary(checksum: checksum, uploaded: false)
        ready = true
        return Staged(store: self, scratch: scratch, record: record, checksum: checksum, addedObjectCount: added)
    }

    private func write<T>(in directory: URL, _ body: (URL) throws -> T) throws -> T {
        try checkAccount()
        var error: NSError?
        var result: Result<T, Error> = .failure(ArchiveError.corrupted)
        NSFileCoordinator().coordinate(writingItemAt: directory, options: [], error: &error) { target in
            result = Result {
                try checkAccount()
                try Self.validateDirectory(target)
                return try body(target)
            }
        }
        if let error { throw error }
        return try result.get()
    }

    private func publish(_ staged: Staged) throws -> Snapshot {
        try ensureRoot()
        let fm = FileManager.default
        let record = staged.record
        let directory = slot(record.deviceID)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let metadata = staged.scratch.appendingPathComponent("record")
        guard try ArchiveFiles.digest(metadata) == staged.checksum else { throw ArchiveError.changed }
        return try write(in: directory) { folder in
            let files = try Self.entries(folder)
            let manifest = folder.appendingPathComponent(staged.checksum + ".pfsnapshot")
            guard !files.contains(manifest.lastPathComponent) else { throw ArchiveError.occupied }
            var inserted: [URL] = []
            do {
                for (hash, size) in record.sizes {
                    try Task.checkCancellation()
                    let url = folder.appendingPathComponent(hash + ".pfblob")
                    if !files.contains(url.lastPathComponent) {
                        let file = staged.scratch.appendingPathComponent(url.lastPathComponent)
                        try fm.moveItem(at: file, to: url)
                        inserted.append(url)
                    }
                    if try !isEvicted(url) {
                        guard try Self.byteCount(url) == size, try ArchiveFiles.digest(url) == hash else {
                            throw ArchiveError.corrupted
                        }
                    }
                }
                try checkAccount()
                // A move of a small verified commit record is the sole visibility point.
                try fm.moveItem(at: metadata, to: manifest)
            } catch {
                for url in inserted { try? fm.removeItem(at: url) }
                throw error
            }
            let uploaded = (try? confirmed(record.sizes, manifest: manifest, check: self.uploaded)) ?? false
            return try record.summary(checksum: staged.checksum, uploaded: uploaded)
        }
    }

    private func isEvicted(_ file: URL) throws -> Bool {
        guard cloud else { return false }
        let values = try file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey,
                                                       .ubiquitousItemHasUnresolvedConflictsKey])
        guard values.ubiquitousItemHasUnresolvedConflicts != true else { throw Failure.conflict }
        return values.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    private func read<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        try checkAccount()
        if try isEvicted(url) { try FileManager.default.startDownloadingUbiquitousItem(at: url) }
        return try CloudArchiveFiles.read(url, coordinated: true) { file in
            try checkAccount()
            _ = try ArchiveFiles.regularFile(file)
            return try body(file)
        }
    }

    private func uploaded(_ url: URL) throws -> Bool {
        guard cloud else { return assumeUploadedForTesting }
        let values = try url.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey,
                                                       .ubiquitousItemHasUnresolvedConflictsKey])
        return values.ubiquitousItemIsUploaded == true && values.ubiquitousItemUploadingError == nil &&
            values.ubiquitousItemHasUnresolvedConflicts == false
    }

    // Validate locally available bytes on explicit backup. Do not force the user
    // to download evicted iCloud photos just to back up a new scan.
    func verifyAvailableImages(_ snapshot: Snapshot) throws {
        let directory = slot(snapshot.deviceID)
        let manifest = directory.appendingPathComponent(snapshot.checksum + ".pfsnapshot")
        let record = try load(manifest, deviceID: snapshot.deviceID)
        for (hash, size) in record.sizes {
            try checkAccount()
            let blob = directory.appendingPathComponent(hash + ".pfblob")
            if try isEvicted(blob) { continue }
            try read(blob) { file in
                guard try Self.byteCount(file) == size, try ArchiveFiles.digest(file) == hash else {
                    throw ArchiveError.corrupted
                }
            }
        }
    }

    // A record with an upload error is still a valid local commit. Report the
    // problem separately so a retry never republishes the same revision.
    func checkPendingUpload(_ snapshot: Snapshot) throws {
        guard cloud, !snapshot.uploaded else { return }
        try checkAccount()
        let directory = slot(snapshot.deviceID)
        let manifest = directory.appendingPathComponent(snapshot.checksum + ".pfsnapshot")
        func check(_ url: URL) throws {
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: [.ubiquitousItemUploadingErrorKey,
                                                           .ubiquitousItemHasUnresolvedConflictsKey])
            if let error = values.ubiquitousItemUploadingError { throw error }
            if values.ubiquitousItemHasUnresolvedConflicts == true { throw Failure.conflict }
        }
        try check(manifest)
        let record = try load(manifest, deviceID: snapshot.deviceID)
        for hash in record.sizes.keys {
            try check(directory.appendingPathComponent(hash + ".pfblob"))
        }
        try checkAccount()
    }

    private func confirmed(_ sizes: [String: Int64], manifest: URL, check: (URL) throws -> Bool) throws -> Bool {
        guard try check(manifest) else { return false }
        let folder = manifest.deletingLastPathComponent()
        for hash in sizes.keys {
            try Task.checkCancellation()
            guard try check(folder.appendingPathComponent(hash + ".pfblob")) else { return false }
        }
        return true
    }

    private func load(_ manifest: URL, deviceID: UUID) throws -> Record {
        let hash = manifest.deletingPathExtension().lastPathComponent
        guard Self.validHash(hash), manifest.pathExtension == "pfsnapshot" else { throw ArchiveError.format }
        return try read(manifest) { file in
            guard try ArchiveFiles.digest(file) == hash else { throw ArchiveError.corrupted }
            let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: file))
            guard record.deviceID == deviceID else { throw ArchiveError.unmanaged }
            _ = try record.summary(checksum: hash, uploaded: false)
            return record
        }
    }

    func discover(allowIncompleteHistory: Bool = false) throws -> [Snapshot] {
        try ensureRoot()
        let indexed = cloud ? try SnapshotIndex().gather(in: root) : []
        var devices = Set(try Self.entries(root).compactMap { UUID(uuidString: $0) })
        devices.formUnion(indexed.compactMap { UUID(uuidString: $0.deletingLastPathComponent().lastPathComponent) })
        var result: [Snapshot] = []
        var issue: Error?
        var statusByFile: [URL: Bool] = [:]
        func uploadStatus(_ url: URL) throws -> Bool {
            if let known = statusByFile[url] { return known }
            let value = try uploaded(url)
            statusByFile[url] = value
            return value
        }
        for deviceID in devices {
            let directory = slot(deviceID)
            do {
                var files = try Self.entries(directory)
                for url in indexed where url.deletingLastPathComponent().path == directory.path {
                    files.insert(url.lastPathComponent)
                }
                for name in files where name.hasSuffix(".pfsnapshot") {
                    do {
                        try Task.checkCancellation()
                        let file = directory.appendingPathComponent(name)
                        let record = try load(file, deviceID: deviceID)
                        guard record.sizes.keys.allSatisfy({ files.contains($0 + ".pfblob") }) else {
                            throw ArchiveError.corrupted
                        }
                        let uploaded = try confirmed(record.sizes, manifest: file, check: uploadStatus)
                        result.append(try record.summary(checksum: file.deletingPathExtension().lastPathComponent,
                                                         uploaded: uploaded))
                    } catch is CancellationError { throw CancellationError() }
                    catch is ArchiveError where allowIncompleteHistory { continue }
                    catch is DecodingError where allowIncompleteHistory { continue }
                    catch { issue = error } // An incomplete new version must not hide a good older one.
                }
            } catch is CancellationError { throw CancellationError() }
            catch { issue = error }
        }
        try checkAccount()
        if result.isEmpty, let issue { throw issue }
        return result.sorted { $0.createdAt > $1.createdAt }
    }

    func prepare(_ snapshot: Snapshot, images: PageImageStore, existing: Set<UUID>,
                 protectedPageIDs: Set<UUID>? = nil) throws -> ArchiveFiles.Prepared {
        try ensureRoot()
        let directory = slot(snapshot.deviceID)
        try Self.validateDirectory(directory)
        guard Self.validHash(snapshot.checksum) else { throw ArchiveError.format }
        let file = directory.appendingPathComponent(snapshot.checksum + ".pfsnapshot")
        let record = try load(file, deviceID: snapshot.deviceID)
        guard record.id == snapshot.id else { throw ArchiveError.changed }
        return try ArchiveFiles.prepare(record.archive, images: images, existing: existing,
                                        protectedPageIDs: protectedPageIDs) { _, _, hash, copied in
            try read(directory.appendingPathComponent(hash + ".pfblob")) { source in
                guard try Self.byteCount(source) == record.sizes[hash] else { throw ArchiveError.corrupted }
                try FileManager.default.copyItem(at: source, to: copied)
            }
        }
    }

    /// Only expired, confirmed records from this installation can retire. Never scan for
    /// "orphan" blobs: unknown records and files may belong to a newer version of the app.
    @discardableResult
    func pruneHistory(deviceID: UUID, olderThan cutoff: Date) throws -> Int {
        try ensureRoot()
        let directory = slot(deviceID)
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return 0 }
        let files = try Self.entries(directory)
        let names = files.filter { $0.hasSuffix(".pfsnapshot") }
        guard names.count > 1 else { return 0 }
        var records: [(name: String, date: Date, sizes: [String: Int64], uploaded: Bool)] = []
        for name in names {
            let file = directory.appendingPathComponent(name)
            let record = try load(file, deviceID: deviceID)
            guard record.sizes.keys.allSatisfy({ files.contains($0 + ".pfblob") }) else { return 0 }
            records.append((name, record.createdAt, record.sizes, try confirmed(record.sizes, manifest: file, check: uploaded)))
        }
        guard let newest = records.filter(\.uploaded).max(by: { $0.date < $1.date }) else {
            return 0
        }
        let expired = records.filter { $0.uploaded && $0.date < min(cutoff, newest.date) }
        guard !expired.isEmpty else { return 0 }
        let expiredNames = Set(expired.map(\.name))
        let retained = records.filter { !expiredNames.contains($0.name) }
        let released = Set(expired.flatMap { $0.sizes.keys })
            .subtracting(retained.flatMap { $0.sizes.keys })
        return try write(in: directory) { folder in
            guard try Self.entries(folder) == files else { throw ArchiveError.changed }
            // Never remove historical data on the strength of metadata alone. An evicted or
            // conflicted latest copy can be checked on a later pass after it is available.
            let latest = folder.appendingPathComponent(newest.name)
            guard try confirmed(newest.sizes, manifest: latest, check: uploaded), try !isEvicted(latest),
                  try ArchiveFiles.digest(latest) == latest.deletingPathExtension().lastPathComponent else { return 0 }
            for (hash, size) in newest.sizes {
                let url = folder.appendingPathComponent(hash + ".pfblob")
                guard try !isEvicted(url), try Self.byteCount(url) == size,
                      try ArchiveFiles.digest(url) == hash else { return 0 }
            }
            var removals: [URL] = []
            for item in expired {
                let url = folder.appendingPathComponent(item.name)
                guard try confirmed(item.sizes, manifest: url, check: uploaded), try !isEvicted(url) else { return 0 }
                _ = try ArchiveFiles.regularFile(url)
                guard try ArchiveFiles.digest(url) == url.deletingPathExtension().lastPathComponent else { return 0 }
                removals.append(url)
            }
            for hash in released {
                let url = folder.appendingPathComponent(hash + ".pfblob")
                guard try !isEvicted(url) else { return 0 }
                _ = try ArchiveFiles.regularFile(url)
                guard try ArchiveFiles.digest(url) == hash else { return 0 }
                removals.append(url)
            }
            try checkAccount()
            for url in removals {
                try Task.checkCancellation()
                try fm.removeItem(at: url)
            }
            return expired.count
        }
    }
}

/// Metadata queries need a live run loop. Run the short query on the main queue while
/// the caller is on a worker thread. Directory enumeration is also used for new local files.
private final class SnapshotIndex: @unchecked Sendable {
    private let finished = DispatchSemaphore(value: 0)
    private let query = NSMetadataQuery()
    private var observer: NSObjectProtocol?
    private var results: [URL] = []

    func gather(in root: URL) throws -> [URL] {
        guard !Thread.isMainThread else { return [] }
        DispatchQueue.main.async { [self] in
            query.searchScopes = [NSMetadataQueryUbiquitousDataScope]
            query.predicate = NSPredicate(format: "%K ENDSWITH %@ OR %K ENDSWITH %@",
                                          NSMetadataItemFSNameKey, ".pfsnapshot", NSMetadataItemFSNameKey, ".pfblob")
            observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering,
                                                                object: query, queue: .main) { [weak self] _ in
                self?.finish(in: root)
            }
            if !query.start() { finished.signal() }
        }
        defer {
            DispatchQueue.main.async { [self] in
                if let observer { NotificationCenter.default.removeObserver(observer) }
                observer = nil
                query.stop()
            }
        }
        let deadline = DispatchTime.now() + .seconds(5)
        while finished.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
            try Task.checkCancellation()
            if DispatchTime.now() >= deadline { return [] }
        }
        return results
    }

    private func finish(in root: URL) {
        query.disableUpdates()
        results = (0..<query.resultCount).compactMap { index in
            guard let item = query.result(at: index) as? NSMetadataItem,
                  let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == root.path else {
                return nil
            }
            return url.standardizedFileURL
        }
        query.stop()
        finished.signal()
    }
}
