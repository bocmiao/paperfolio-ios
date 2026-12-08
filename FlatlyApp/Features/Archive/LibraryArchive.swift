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

    static func includesSetting(_ key: String, for documentIDs: Set<UUID>) -> Bool {
        if key == "paperfolio.delivery.templates" { return true }
        for prefix in ["paperfolio.delivery.draft.", "paperfolio.fields."] where key.hasPrefix(prefix) {
            return UUID(uuidString: String(key.dropFirst(prefix.count))).map(documentIDs.contains) ?? false
        }
        return false
    }
}

enum ArchiveError: LocalizedError {
    case format, duplicate, corrupted, occupied, notFolder, changed
    var errorDescription: String? {
        switch self {
        case .format: "无法读取这个备份版本。"
        case .duplicate: "备份中有重复的文档、页面或文件夹编号。"
        case .corrupted: "备份文件不完整或校验失败。"
        case .occupied: "资料库中已有同编号的页面，恢复已取消。"
        case .notFolder: "请选择包含 manifest.json 的纸序备份文件夹。"
        case .changed: "资料在备份期间发生变化。请等页面处理完成后重新备份。"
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
        var insertedFolders: [URL]
        var skipped: Int
    }
    static func save(_ input: LibraryArchive, images: PageImageStore, in parent: URL) throws -> URL {
        let staged = try stage(input, images: images, in: parent)
        defer { staged.discard() }
        return try staged.publish()
    }

    static func stage(_ input: LibraryArchive, images: PageImageStore, in parent: URL) throws -> Staged {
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
                    let source = images.url(for: page.id, kind: kind)
                    let file = target.appendingPathComponent(kind.rawValue + ".jpg")
                    try fm.copyItem(at: source, to: file)
                    data.documents[docIndex].pages[pageIndex].digests[kind.rawValue] = try digest(file)
                }
            }
        }
        try JSONEncoder().encode(data).write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
        complete = true
        return Staged(temporary: staging, destination: destination)
    }

    static func prepare(from folder: URL, images: PageImageStore, existing: Set<UUID>) throws -> Prepared {
        let fm = FileManager.default
        let manifest = folder.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: manifest.path) else { throw ArchiveError.notFolder }
        _ = try regularFile(manifest)
        var data = try JSONDecoder().decode(LibraryArchive.self, from: Data(contentsOf: manifest))
        guard data.format == 1 else { throw ArchiveError.format }
        let everyPage = data.documents.flatMap(\.pages).map(\.id)
        guard Set(data.folders.map(\.id)).count == data.folders.count,
              Set(data.documents.map(\.id)).count == data.documents.count,
              Set(everyPage).count == everyPage.count else { throw ArchiveError.duplicate }
        try fm.createDirectory(at: images.rootDirectory, withIntermediateDirectories: true)
        let skipped = data.documents.filter { existing.contains($0.id) }.count
        data.documents.removeAll { existing.contains($0.id) }
        var created: [URL] = []
        do {
            for doc in data.documents {
                for page in doc.pages {
                    let source = folder.appendingPathComponent(page.id.uuidString, isDirectory: true)
                    let container = try source.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                    guard container.isSymbolicLink != true, container.isDirectory == true else { throw ArchiveError.corrupted }
                    let target = images.url(for: page.id, kind: .original).deletingLastPathComponent()
                    guard !fm.fileExists(atPath: target.path) else { throw ArchiveError.occupied }
                    try fm.createDirectory(at: target, withIntermediateDirectories: false)
                    created.append(target)
                    for kind in PageImageStore.Kind.allCases where kind != .source || page.hasSource {
                        let file = source.appendingPathComponent(kind.rawValue + ".jpg")
                        guard let expected = page.digests[kind.rawValue] else { throw ArchiveError.corrupted }
                        _ = try regularFile(file)
                        let copied = images.url(for: page.id, kind: kind)
                        try fm.copyItem(at: file, to: copied)
                        guard try digest(copied) == expected else { throw ArchiveError.corrupted }
                    }
                }
            }
            return Prepared(data: data, insertedFolders: created, skipped: skipped)
        } catch {
            rollback(created)
            throw error
        }
    }

    static func rollback(_ newlyCreated: [URL]) {
        for url in newlyCreated { try? FileManager.default.removeItem(at: url) }
    }

    private static func regularFile(_ url: URL) throws -> URLResourceValues {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true, values.isRegularFile == true else { throw ArchiveError.corrupted }
        return values
    }

    private static func digest(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 512 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
