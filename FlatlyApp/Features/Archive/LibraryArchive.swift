import CryptoKit
import Foundation
import SwiftData
import FlatlyCore

struct LibraryArchive: Codable, Sendable, Equatable {
    struct FolderEntry: Codable, Sendable, Equatable {
        var id: UUID
        var name: String
    }
    struct PageEntry: Codable, Sendable, Equatable {
        var id: UUID
        var created: Date
        var recipe: Data
        var text: Data?
        var quad: Data?
        var width: Int
        var height: Int
        var hasSource: Bool
        var digests: [String: String] = [:]
    }
    struct DocumentEntry: Codable, Sendable, Equatable {
        var id: UUID
        var title: String
        var created: Date
        var modified: Date
        var folder: UUID?
        var tags: [String]? = nil
        var favorite: Bool? = nil
        var pages: [PageEntry]
    }
    var format = 1
    var folders: [FolderEntry]
    var documents: [DocumentEntry]
    var deliverySettings: [String: Data]
    // Absent in manual archives and archives made before automatic folder backups.
    var automaticOwner: UUID? = nil

    static func includesSetting(_ key: String, for documentIDs: Set<UUID>) -> Bool {
        if key == "paperfolio.delivery.templates" { return true }
        for prefix in ["paperfolio.delivery.draft.", "paperfolio.fields."] where key.hasPrefix(prefix) {
            return UUID(uuidString: String(key.dropFirst(prefix.count))).map(documentIDs.contains) ?? false
        }
        return false
    }
}

enum ArchiveError: LocalizedError {
    case format, duplicate, corrupted, occupied, notFolder, changed, unmanaged, backupAsParent
    var errorDescription: String? {
        switch self {
        case .format: "无法读取这个备份版本。"
        case .duplicate: "备份中有重复的文档、页面或文件夹编号。"
        case .corrupted: "备份文件不完整或校验失败。"
        case .occupied: "资料库中已有同编号的页面，恢复已取消。"
        case .notFolder: "请选择包含 manifest.json 的纸序备份文件夹。"
        case .changed: "资料在备份期间发生变化。请等页面处理完成后重新备份。"
        case .unmanaged: "目标中有其他文件或不属于本机的备份。请另选文件夹，原有内容会保留。"
        case .backupAsParent: "你选中的是一份纸序备份。保存时请返回上一级选择文件夹，恢复时才选择备份本身。"
        }
    }
}

extension DocumentStore {
    @MainActor func archiveSnapshot() -> LibraryArchive {
        let ids = Set(documents.map(\.id))
        let saved = UserDefaults.standard.dictionaryRepresentation().compactMap { key, value -> (String, Data)? in
            guard LibraryArchive.includesSetting(key, for: ids), let data = value as? Data else { return nil }
            return (key, data)
        }
        let active = documents.map { doc in
            LibraryArchive.DocumentEntry(id: doc.id, title: doc.title, created: doc.createdAt,
                modified: doc.modifiedAt, folder: doc.folder?.id, tags: doc.tags.isEmpty ? nil : doc.tags, favorite: doc.favoriteFlag,
                pages: doc.orderedPages.map { page in
                    LibraryArchive.PageEntry(id: page.id, created: page.createdAt, recipe: page.recipeData,
                        text: page.ocrData, quad: page.detectedQuadData, width: page.widthPx,
                        height: page.heightPx, hasSource: page.hasSource)
                })
        }
        return LibraryArchive(folders: folders.map { .init(id: $0.id, name: $0.name) },
            documents: active, deliverySettings: Dictionary(uniqueKeysWithValues: saved))
    }

    /// All model objects are inserted together. A failed save leaves existing documents untouched.
    @MainActor func restoreArchive(_ archive: LibraryArchive) throws {
        let writer = ModelContext(archiveContainer)
        writer.autosaveEnabled = false
        var folderMap = Dictionary(uniqueKeysWithValues: try writer.fetch(FetchDescriptor<Folder>()).map { ($0.id, $0) })
        for entry in archive.folders where folderMap[entry.id] == nil {
            let folder = Folder(id: entry.id, name: entry.name)
            writer.insert(folder)
            folderMap[entry.id] = folder
        }
        let existing = Set(try writer.fetch(FetchDescriptor<ScanDocument>()).map(\.id))
        let pageIDs = Set(try writer.fetch(FetchDescriptor<ScanPage>()).map(\.id))
        for entry in archive.documents {
            guard !existing.contains(entry.id), entry.pages.allSatisfy({ !pageIDs.contains($0.id) }) else { throw ArchiveError.occupied }
            let doc = ScanDocument(id: entry.id, title: entry.title, createdAt: entry.created, folder: entry.folder.flatMap { folderMap[$0] })
            writer.insert(doc)
            doc.modifiedAt = entry.modified
            doc.tags = entry.tags ?? []
            doc.favoriteFlag = entry.favorite
            for (index, item) in entry.pages.enumerated() {
                let page = ScanPage(id: item.id, index: index, createdAt: item.created, hasSource: item.hasSource,
                    widthPx: item.width, heightPx: item.height)
                page.recipeData = item.recipe
                page.ocrData = item.text
                page.ocrText = page.ocr?.text ?? ""
                page.detectedQuadData = item.quad
                writer.insert(page)
                page.document = doc
            }
            doc.ocrText = entry.pages.compactMap { item in
                item.text.flatMap { try? JSONDecoder().decode(OCRResult.self, from: $0).text }
            }.joined(separator: "\n")
        }
        try writer.save()
        let restoredIDs = Set(archive.documents.map(\.id))
        for (key, value) in archive.deliverySettings where LibraryArchive.includesSetting(key, for: restoredIDs) && UserDefaults.standard.object(forKey: key) == nil {
            UserDefaults.standard.set(value, forKey: key)
        }
        refresh()
    }
}

enum ArchiveFiles {
    struct Staged: Sendable {
        let temporary: URL
        let destination: URL

        func publish(ifUnchanged matches: Bool = true) throws -> URL {
            guard matches else { throw ArchiveError.changed }
            try FileManager.default.moveItem(at: temporary, to: destination)
            return destination
        }

        func discard() { try? FileManager.default.removeItem(at: temporary) }
    }

    struct Prepared: Sendable {
        var data: LibraryArchive
        // Rollback owns complete new directories and individual added files in resumed
        // directories. It must never contain a directory that was already on disk.
        var insertedFolders: [URL]
        var skipped: Int
    }
    static func save(_ input: LibraryArchive, images: PageImageStore, in parent: URL) throws -> URL {
        let staged = try stage(input, images: images, in: parent)
        defer { staged.discard() }
        return try staged.publish()
    }

    static func stage(_ input: LibraryArchive, images: PageImageStore, in parent: URL) throws -> Staged {
        try CloudArchiveFiles.validateParent(parent)
        return try stageInVerifiedDirectory(input, images: images, in: parent)
    }

    fileprivate static func stageInVerifiedDirectory(_ input: LibraryArchive, images: PageImageStore,
                                                      in parent: URL) throws -> Staged {
        try Task.checkCancellation()
        let fm = FileManager.default
        var data = input
        let stamp = UUID().uuidString
        let staging = parent.appendingPathComponent(".paperfolio-\(stamp)", isDirectory: true)
        let destination = parent.appendingPathComponent("纸序备份-\(Int(Date.now.timeIntervalSince1970))-\(stamp.prefix(6))", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        var complete = false
        defer { if !complete { try? fm.removeItem(at: staging) } }
        for docIndex in data.documents.indices {
            for pageIndex in data.documents[docIndex].pages.indices {
                let page = data.documents[docIndex].pages[pageIndex]
                let target = staging.appendingPathComponent(page.id.uuidString, isDirectory: true)
                try fm.createDirectory(at: target, withIntermediateDirectories: false)
                for kind in PageImageStore.Kind.allCases where kind != .source || page.hasSource {
                    try Task.checkCancellation()
                    let source = images.url(for: page.id, kind: kind)
                    _ = try regularFile(source)
                    let file = target.appendingPathComponent(kind.rawValue + ".jpg")
                    try fm.copyItem(at: source, to: file)
                    data.documents[docIndex].pages[pageIndex].digests[kind.rawValue] = try digest(file)
                }
            }
        }
        try Task.checkCancellation()
        try JSONEncoder().encode(data).write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
        complete = true
        return Staged(temporary: staging, destination: destination)
    }

    static func prepare(from folder: URL, images: PageImageStore, existing: Set<UUID>,
                        coordinated: Bool = false) throws -> Prepared {
        try Task.checkCancellation()
        let fm = FileManager.default
        let manifest = folder.appendingPathComponent("manifest.json")
        let data = try CloudArchiveFiles.read(manifest, coordinated: coordinated) { file in
            guard fm.fileExists(atPath: file.path) else { throw ArchiveError.notFolder }
            _ = try regularFile(file)
            return try JSONDecoder().decode(LibraryArchive.self, from: Data(contentsOf: file))
        }
        return try prepare(data, images: images, existing: existing) { page, kind, _, copied in
            let source = folder.appendingPathComponent(page.id.uuidString, isDirectory: true)
            let container = try source.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard container.isSymbolicLink != true, container.isDirectory == true else { throw ArchiveError.corrupted }
            let file = source.appendingPathComponent(kind.rawValue + ".jpg")
            try CloudArchiveFiles.read(file, coordinated: coordinated) { readable in
                _ = try regularFile(readable)
                try fm.copyItem(at: readable, to: copied)
            }
        }
    }

    /// An interrupted restore may have published verified page files before the database
    /// transaction committed. Only a caller with a successful live database read may reuse them.
    private static func verifiedFiles(in directory: URL, page: LibraryArchive.PageEntry,
                                      kinds: [PageImageStore.Kind]) throws -> Set<String> {
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw ArchiveError.occupied }
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        guard names.isSubset(of: Set(kinds.map { $0.rawValue + ".jpg" })) else { throw ArchiveError.occupied }
        for kind in kinds where names.contains(kind.rawValue + ".jpg") {
            let url = directory.appendingPathComponent(kind.rawValue + ".jpg")
            _ = try regularFile(url)
            guard let expected = page.digests[kind.rawValue], try digest(url) == expected else {
                throw ArchiveError.occupied
            }
        }
        return names
    }

    static func prepare(_ input: LibraryArchive, images: PageImageStore, existing: Set<UUID>,
                        protectedPageIDs: Set<UUID>? = nil,
                        copy: (LibraryArchive.PageEntry, PageImageStore.Kind, String, URL) throws -> Void) throws -> Prepared {
        let fm = FileManager.default
        var data = input
        guard data.format == 1 else { throw ArchiveError.format }
        let everyPage = data.documents.flatMap(\.pages).map(\.id)
        guard Set(data.folders.map(\.id)).count == data.folders.count,
              Set(data.documents.map(\.id)).count == data.documents.count,
              Set(everyPage).count == everyPage.count else { throw ArchiveError.duplicate }
        try fm.createDirectory(at: images.rootDirectory, withIntermediateDirectories: true)
        let skipped = data.documents.filter { existing.contains($0.id) }.count
        data.documents.removeAll { existing.contains($0.id) }
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        var created: [URL] = []
        do {
            for doc in data.documents {
                for page in doc.pages {
                    try Task.checkCancellation()
                    let target = images.url(for: page.id, kind: .original).deletingLastPathComponent()
                    let resuming = fm.fileExists(atPath: target.path)
                    guard protectedPageIDs?.contains(page.id) != true, !resuming || protectedPageIDs != nil else {
                        throw ArchiveError.occupied
                    }
                    let kinds = PageImageStore.Kind.allCases.filter { $0 != .source || page.hasSource }
                    let present = resuming ? try verifiedFiles(in: target, page: page, kinds: kinds) : []
                    let missing = kinds.filter { !present.contains($0.rawValue + ".jpg") }
                    guard !missing.isEmpty else { continue }
                    // Never expose a partially downloaded image at the permanent page URL.
                    let staged = scratch.appendingPathComponent(page.id.uuidString, isDirectory: true)
                    try fm.createDirectory(at: staged, withIntermediateDirectories: false)
                    for kind in missing {
                        try Task.checkCancellation()
                        guard let expected = page.digests[kind.rawValue] else { throw ArchiveError.corrupted }
                        let copied = staged.appendingPathComponent(kind.rawValue + ".jpg")
                        try copy(page, kind, expected, copied)
                        _ = try regularFile(copied)
                        guard try digest(copied) == expected else { throw ArchiveError.corrupted }
                    }
                    try Task.checkCancellation()
                    if resuming {
                        guard try verifiedFiles(in: target, page: page, kinds: kinds) == present else {
                            throw ArchiveError.changed
                        }
                        for kind in missing {
                            let url = images.url(for: page.id, kind: kind)
                            try fm.moveItem(at: staged.appendingPathComponent(url.lastPathComponent), to: url)
                            created.append(url)
                        }
                    } else {
                        try fm.moveItem(at: staged, to: target)
                        created.append(target)
                    }
                }
            }
            try Task.checkCancellation()
            return Prepared(data: data, insertedFolders: created, skipped: skipped)
        } catch {
            rollback(created)
            throw error
        }
    }

    static func rollback(_ newlyCreated: [URL]) {
        for url in newlyCreated { try? FileManager.default.removeItem(at: url) }
    }

    static func regularFile(_ url: URL) throws -> URLResourceValues {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true, values.isRegularFile == true else { throw ArchiveError.corrupted }
        return values
    }

    static func digest(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 512 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// File-provider access only. The caller keeps a security scope on the chosen directory and runs
/// this work off the main actor. A successful publish confirms a local write, not cloud upload.
enum CloudArchiveFiles {
    static func destination(in parent: URL, deviceID: UUID) -> URL {
        parent.appendingPathComponent("纸序自动备份-\(deviceID.uuidString)", isDirectory: true)
    }

    /// A restore source is never a destination for another snapshot. Inspect the manifest too,
    /// because users can rename a backup in Files. An unrelated manifest is not sufficient.
    static func validateParent(_ folder: URL) throws {
        try read(folder, coordinated: true) { parent in
            let entries = try FileManager.default.contentsOfDirectory(atPath: parent.path)
            let name = parent.lastPathComponent
            if name.hasPrefix("纸序自动备份-"), UUID(uuidString: String(name.dropFirst("纸序自动备份-".count))) != nil {
                throw ArchiveError.backupAsParent
            }
            guard entries.contains("manifest.json") || entries.contains(".manifest.json.icloud") else { return }
            if name.hasPrefix("纸序备份-") { throw ArchiveError.backupAsParent }
            try read(parent.appendingPathComponent("manifest.json"), coordinated: true) { manifest in
                _ = try ArchiveFiles.regularFile(manifest)
                let data = try Data(contentsOf: manifest)
                do {
                    _ = try JSONDecoder().decode(LibraryArchive.self, from: data)
                    throw ArchiveError.backupAsParent
                } catch is DecodingError {
                    // Another app's manifest may legitimately live in the chosen directory.
                }
            }
        }
    }

    /// Listing an accessible parent distinguishes a missing slot from an unavailable provider.
    /// Never use fileExists to decide whether a failed read permits creation of a new snapshot.
    /// This is a structural check. Reading all image bytes and verifying hashes belongs to restore.
    static func hasCompleteLayout(in parent: URL, deviceID: UUID) throws -> Bool {
        try read(parent, coordinated: true) { directory in
            let target = destination(in: directory, deviceID: deviceID)
            let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            guard entries.contains(target.lastPathComponent) else { return false }
            try read(target, coordinated: true) { folder in
                try checkOwnership(of: folder, deviceID: deviceID, coordinateManifest: true)
            }
            return true
        }
    }

    struct Staged: Sendable {
        fileprivate let work: ArchiveFiles.Staged
        fileprivate let scratch: URL
        fileprivate let deviceID: UUID
        let destination: URL

        /// Only a complete, still-current snapshot enters the provider. Never remove the previous
        /// folder first, even if the provider rejects replacement or runs out of free space.
        func publish(ifUnchanged matches: Bool = true) throws -> URL {
            guard matches else { throw ArchiveError.changed }
            try Task.checkCancellation()
            var error: NSError?
            var result: Result<URL, Error> = .failure(ArchiveError.changed)
            NSFileCoordinator().coordinate(writingItemAt: destination, options: .forReplacing, error: &error) { target in
                result = Result {
                    try Task.checkCancellation()
                    let fm = FileManager.default
                    if fm.fileExists(atPath: target.path) {
                        try CloudArchiveFiles.checkOwnership(of: target, deviceID: deviceID)
                        try Task.checkCancellation()
                        _ = try fm.replaceItemAt(target, withItemAt: work.temporary,
                                                 backupItemName: nil, options: .usingNewMetadataOnly)
                    } else {
                        try fm.moveItem(at: work.temporary, to: target)
                    }
                    return target
                }
            }
            if let error { throw error }
            return try result.get()
        }

        /// Scratch is a unique replacement directory, never a user-selected folder.
        func discard() { try? FileManager.default.removeItem(at: scratch) }
    }

    static func stage(_ input: LibraryArchive, images: PageImageStore, in parent: URL,
                      deviceID: UUID) throws -> Staged {
        try Task.checkCancellation()
        try validateParent(parent)
        let scratch = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: parent, create: true)
        do {
            var archive = input
            archive.automaticOwner = deviceID
            let work = try ArchiveFiles.stageInVerifiedDirectory(archive, images: images, in: scratch)
            return Staged(work: work, scratch: scratch, deviceID: deviceID,
                          destination: destination(in: parent, deviceID: deviceID))
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            throw error
        }
    }

    /// Checking the name alone is unsafe. An existing folder can contain a manual archive,
    /// another device's snapshot or extra user files. Never replace those or follow symlinks.
    private static func checkOwnership(of folder: URL, deviceID: UUID, coordinateManifest: Bool = false) throws {
        let fm = FileManager.default
        func requireDirectory(_ url: URL) throws {
            let v = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard v.isDirectory == true, v.isSymbolicLink != true else { throw ArchiveError.unmanaged }
        }
        try requireDirectory(folder)
        let contents = Set(try fm.contentsOfDirectory(atPath: folder.path))
        guard contents.contains("manifest.json") || contents.contains(".manifest.json.icloud") else {
            throw ArchiveError.corrupted
        }
        let manifest = folder.appendingPathComponent("manifest.json")
        let archive = try read(manifest, coordinated: coordinateManifest) { file in
            _ = try ArchiveFiles.regularFile(file)
            let data = try Data(contentsOf: file)
            do { return try JSONDecoder().decode(LibraryArchive.self, from: data) }
            catch is DecodingError { throw ArchiveError.corrupted }
        }
        guard archive.format == 1, archive.automaticOwner == deviceID else { throw ArchiveError.unmanaged }
        let pages = archive.documents.flatMap(\.pages)
        let names = Set(pages.map { $0.id.uuidString }).union(["manifest.json"])
        guard names.count == pages.count + 1,
              Set(archive.documents.map(\.id)).count == archive.documents.count,
              Set(archive.folders.map(\.id)).count == archive.folders.count else { throw ArchiveError.corrupted }
        let actual = Set(try fm.contentsOfDirectory(atPath: folder.path))
        guard actual.isSubset(of: names) else { throw ArchiveError.unmanaged }
        guard actual == names else { throw ArchiveError.corrupted }
        for page in pages {
            try Task.checkCancellation()
            let directory = folder.appendingPathComponent(page.id.uuidString, isDirectory: true)
            try requireDirectory(directory)
            let expected = PageImageStore.Kind.allCases.filter { $0 != .source || page.hasSource }
            let files = Set(expected.map { $0.rawValue + ".jpg" })
            let stored = Set(try fm.contentsOfDirectory(atPath: directory.path))
            guard stored.isSubset(of: files) else { throw ArchiveError.unmanaged }
            guard stored == files else { throw ArchiveError.corrupted }
            for kind in expected {
                guard let hash = page.digests[kind.rawValue], hash.utf8.count == 64,
                      hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
                else { throw ArchiveError.corrupted }
                _ = try ArchiveFiles.regularFile(directory.appendingPathComponent(kind.rawValue + ".jpg"))
            }
        }
    }

    /// Coordinate every required file, not just the top directory. A provider may have materialized
    /// the directory listing while individual pages are still downloadable placeholders.
    static func prepare(from folder: URL, images: PageImageStore, existing: Set<UUID>) throws -> ArchiveFiles.Prepared {
        try read(folder, coordinated: true) { root in
            try ArchiveFiles.prepare(from: root, images: images, existing: existing, coordinated: true)
        }
    }

    static func read<T>(_ url: URL, coordinated: Bool, _ body: (URL) throws -> T) throws -> T {
        try Task.checkCancellation()
        guard coordinated else { return try body(url) }
        var error: NSError?
        var result: Result<T, Error> = .failure(ArchiveError.corrupted)
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { readable in
            result = Result {
                try Task.checkCancellation()
                return try body(readable)
            }
        }
        if let error { throw error }
        return try result.get()
    }
}
