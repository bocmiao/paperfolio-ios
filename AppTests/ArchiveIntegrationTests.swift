import XCTest
import FlatlyCore
@testable import Paperfolio

final class ArchiveIntegrationTests: XCTestCase {
    @MainActor func testFailedSwitchKeepsOriginalBackupAndDamagedSlotCanBeRebuilt() async throws {
        let fm = FileManager.default
        let app = try AppServices.makeEphemeral()
        let store = app.store, backup = app.cloudBackup
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let first = root.appendingPathComponent("A", isDirectory: true)
        let second = root.appendingPathComponent("B", isDirectory: true)
        try fm.createDirectory(at: first, withIntermediateDirectories: true)
        try fm.createDirectory(at: second, withIntermediateDirectories: true)
        defer {
            backup.setEnabled(false)
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: store.imageStore.rootDirectory)
        }
        let document = store.createDocument(title: "待备份", folder: nil)
        let page = ScanPage(index: 0, hasSource: true, widthPx: 120, heightPx: 80)
        for kind in PageImageStore.Kind.allCases {
            try store.imageStore.write(Data(kind.rawValue.utf8), for: page.id, kind: kind)
        }
        _ = store.addPage(to: document, page: page)
        await backup.connect(first)
        let original = try XCTUnwrap(backup.info)
        XCTAssertTrue(original.enabled)
        XCTAssertNotNil(original.lastWrite)
        let saved = CloudArchiveFiles.destination(in: first, deviceID: original.deviceID)
        let manifest = saved.appendingPathComponent("manifest.json")
        let before = try Data(contentsOf: manifest)

        // Simulate a source page which disappeared while preparing the replacement.
        try fm.removeItem(at: store.imageStore.url(for: page.id, kind: .source))
        await backup.connect(second)
        XCTAssertEqual(backup.info?.bookmark, original.bookmark)
        XCTAssertEqual(backup.info?.lastWrite, original.lastWrite)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: second.path).isEmpty)
        try store.imageStore.write(Data("source".utf8), for: page.id, kind: .source)

        // Same snapshot digest, but Files has lost an image. Do not silently skip it.
        try fm.removeItem(at: saved.appendingPathComponent(page.id.uuidString).appendingPathComponent("processed.jpg"))
        await backup.write(force: false)
        XCTAssertTrue(backup.canRebuild)
        await backup.rebuild()
        let replacement = try XCTUnwrap(backup.info)
        XCTAssertNotEqual(replacement.deviceID, original.deviceID)
        XCTAssertTrue(try CloudArchiveFiles.hasCompleteLayout(in: first, deviceID: replacement.deviceID))
        XCTAssertEqual(try Data(contentsOf: manifest), before)
        XCTAssertFalse(backup.canRebuild)
    }

    func testCloudFingerprintIsStableAndChangesWithEdits() throws {
        let plain = LibraryArchive(folders: [], documents: [], deliverySettings: ["a": Data([1]), "b": Data([2])])
        var reordered = LibraryArchive(folders: [], documents: [], deliverySettings: ["b": Data([2]), "a": Data([1])])
        let original = try CloudBackupCoordinator.fingerprint(plain)
        XCTAssertEqual(original, try CloudBackupCoordinator.fingerprint(reordered))
        reordered.folders = [.init(id: UUID(), name: "新目录")]
        XCTAssertNotEqual(original, try CloudBackupCoordinator.fingerprint(reordered))
    }

    func testAutomaticArchiveOnlyReplacesItsOwnSnapshotAndRestoresImages() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let parent = root.appendingPathComponent("files", isDirectory: true)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let images = PageImageStore(rootDirectory: root.appendingPathComponent("source"))
        let target = PageImageStore(rootDirectory: root.appendingPathComponent("target"))
        let device = UUID(), other = UUID(), page = UUID(), doc = UUID()
        let item = LibraryArchive.PageEntry(id: page, created: .now, recipe: Data(), text: nil,
                                             quad: nil, width: 48, height: 32, hasSource: true)
        let record = LibraryArchive.DocumentEntry(id: doc, title: "样本", created: .now,
                                                  modified: .now, folder: nil, pages: [item])
        var snapshot = LibraryArchive(folders: [], documents: [record], deliverySettings: [:])
        for kind in PageImageStore.Kind.allCases {
            try images.write(Data(kind.rawValue.utf8), for: page, kind: kind)
        }
        func publish(_ id: UUID, current: Bool = true) throws -> URL {
            let stage = try CloudArchiveFiles.stage(snapshot, images: images, in: parent, deviceID: id)
            defer { stage.discard() }
            return try stage.publish(ifUnchanged: current)
        }
        let manual = try ArchiveFiles.save(snapshot, images: images, in: parent)
        XCTAssertFalse(try CloudArchiveFiles.hasCompleteLayout(in: parent, deviceID: device))
        let second = try publish(other)
        let first = try publish(device)
        XCTAssertTrue(try CloudArchiveFiles.hasCompleteLayout(in: parent, deviceID: device))
        XCTAssertTrue(try CloudArchiveFiles.hasCompleteLayout(in: parent, deviceID: other))
        let manifest = first.appendingPathComponent("manifest.json")
        let before = try Data(contentsOf: manifest)
        let untouched = try Data(contentsOf: second.appendingPathComponent("manifest.json"))
        snapshot.documents[0].title = "更新后"
        XCTAssertThrowsError(try publish(device, current: false))
        XCTAssertEqual(try Data(contentsOf: manifest), before)
        let fresh = Data("updated".utf8)
        try images.write(fresh, for: page, kind: .processed)
        let updated = try publish(device)
        XCTAssertEqual(first.lastPathComponent, updated.lastPathComponent)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: parent.path).count, 3)
        XCTAssertEqual(try Data(contentsOf: second.appendingPathComponent("manifest.json")), untouched)
        XCTAssertTrue(fm.fileExists(atPath: manual.appendingPathComponent("manifest.json").path))
        let restore = try CloudArchiveFiles.prepare(from: updated, images: target, existing: [])
        XCTAssertEqual(restore.data.documents.first?.title, "更新后")
        XCTAssertEqual(try target.read(for: page, kind: .processed), fresh)
        let repeated = try CloudArchiveFiles.prepare(from: updated, images: target, existing: [doc])
        XCTAssertEqual(repeated.skipped, 1)
        XCTAssertTrue(repeated.insertedFolders.isEmpty)
        let personal = updated.appendingPathComponent(page.uuidString).appendingPathComponent("私人笔记.txt")
        try fresh.write(to: personal)
        XCTAssertThrowsError(try CloudArchiveFiles.hasCompleteLayout(in: parent, deviceID: device))
        XCTAssertThrowsError(try publish(device))
        XCTAssertEqual(try Data(contentsOf: personal), fresh)
        let secondImage = second.appendingPathComponent(page.uuidString).appendingPathComponent("thumb.jpg")
        try fm.removeItem(at: secondImage)
        XCTAssertThrowsError(try CloudArchiveFiles.hasCompleteLayout(in: parent, deviceID: other)) { error in
            guard case ArchiveError.corrupted = error else { return XCTFail("Expected missing page asset: \(error)") }
        }
        XCTAssertThrowsError(try publish(other))
        XCTAssertEqual(try Data(contentsOf: second.appendingPathComponent("manifest.json")), untouched)
        try fm.removeItem(at: images.url(for: page, kind: .source))
        XCTAssertThrowsError(try publish(device))
        XCTAssertEqual(try Data(contentsOf: personal), fresh)
    }

    func testArchiveDestinationsRejectRenamedSnapshotsAndNeverNestAnotherBackup() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let images = PageImageStore(rootDirectory: root), device = UUID()
        let snapshot = LibraryArchive(folders: [], documents: [], deliverySettings: [:])
        // An unrelated application's manifest is not a paperfolio backup.
        try Data("{}".utf8).write(to: root.appendingPathComponent("manifest.json"))
        try CloudArchiveFiles.validateParent(root)
        let manual = try ArchiveFiles.save(snapshot, images: images, in: root)
        let renamed = root.appendingPathComponent("上月归档", isDirectory: true)
        try fm.moveItem(at: manual, to: renamed)
        let staged = try CloudArchiveFiles.stage(snapshot, images: images, in: root, deviceID: device)
        defer { staged.discard() }
        let automatic = try staged.publish()
        for backup in [renamed, automatic] {
            XCTAssertThrowsError(try CloudArchiveFiles.validateParent(backup)) { error in
                guard case ArchiveError.backupAsParent = error else { return XCTFail("Expected backup folder: \(error)") }
            }
            XCTAssertThrowsError(try ArchiveFiles.stage(snapshot, images: images, in: backup))
            XCTAssertThrowsError(try CloudArchiveFiles.stage(snapshot, images: images, in: backup, deviceID: UUID()))
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: backup.path), ["manifest.json"])
        }
        let different = UUID()
        let foreign = CloudArchiveFiles.destination(in: root, deviceID: different)
        try fm.copyItem(at: automatic, to: foreign)
        XCTAssertThrowsError(try CloudArchiveFiles.hasCompleteLayout(in: root, deviceID: different)) { error in
            guard case ArchiveError.unmanaged = error else { return XCTFail("Expected a foreign archive: \(error)") }
        }
        let file = foreign.appendingPathComponent("manifest.json")
        let invalid = Data("{".utf8)
        try invalid.write(to: file)
        XCTAssertThrowsError(try CloudArchiveFiles.hasCompleteLayout(in: root, deviceID: different))
        XCTAssertEqual(try Data(contentsOf: file), invalid)
        XCTAssertThrowsError(try CloudArchiveFiles.hasCompleteLayout(in: file, deviceID: different))
        XCTAssertTrue(try CloudArchiveFiles.hasCompleteLayout(in: root, deviceID: device))
    }

    @MainActor func testAutomaticArchiveRefusesManualFolderAtReservedNameAndCancelledPublication() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let device = UUID(), images = PageImageStore(rootDirectory: root)
        let snapshot = LibraryArchive(folders: [], documents: [], deliverySettings: [:])
        let stage = try CloudArchiveFiles.stage(snapshot, images: images, in: root, deviceID: device)
        defer { stage.discard() }
        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try stage.publish()
        }
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled archive was published")
        } catch is CancellationError {}
        XCTAssertFalse(fm.fileExists(atPath: stage.destination.path))
        let manual = try ArchiveFiles.save(snapshot, images: images, in: root)
        try fm.moveItem(at: manual, to: stage.destination)
        let manifest = stage.destination.appendingPathComponent("manifest.json")
        let bytes = try Data(contentsOf: manifest)
        XCTAssertThrowsError(try stage.publish())
        XCTAssertEqual(try Data(contentsOf: manifest), bytes)
    }

    func testOfficePackagesUseDeflateWhenRequestedOnIOS() throws {
        let line = OCRLine(text: String(repeating: "校对样张 ", count: 40), boundingBox: CGRect(x: 0, y: 0, width: 1, height: 0.1), confidence: 1)
        let pages = [OfficePage(result: OCRResult(lines: [line]), imageAspectRatio: 0.7)]
        for format in [OfficeFormat.docx, .xlsx, .pptx] {
            let stored = try OfficeWriter.data(format: format, pages: pages, compressPackage: false)
            let compact = try OfficeWriter.data(format: format, pages: pages, compressPackage: true)
            XCTAssertEqual(Array(stored[8..<10]), [0, 0])
            XCTAssertEqual(Array(compact[8..<10]), [8, 0], "The first XML part must use standard ZIP DEFLATE.")
            XCTAssertLessThan(compact.count, stored.count)
        }
    }

    @MainActor func testChangedSnapshotStaysUnpublishedAndDeletedDocumentFieldsAreExcluded() throws {
        let activeID = UUID()
        XCTAssertTrue(LibraryArchive.includesSetting("paperfolio.fields." + activeID.uuidString, for: [activeID]))
        XCTAssertTrue(LibraryArchive.includesSetting("paperfolio.delivery.templates", for: []))
        XCTAssertFalse(LibraryArchive.includesSetting("paperfolio.delivery.draft." + UUID().uuidString, for: [activeID]))
        XCTAssertFalse(LibraryArchive.includesSetting("paperfolio.fields." + UUID().uuidString, for: [activeID]))
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let snapshot = LibraryArchive(folders: [], documents: [], deliverySettings: [:])
        var changed = snapshot
        changed.folders = [.init(id: UUID(), name: "新目录")]
        let stage = try ArchiveFiles.stage(snapshot, images: PageImageStore(rootDirectory: root), in: root)
        XCTAssertThrowsError(try stage.publish(ifUnchanged: snapshot == changed))
        XCTAssertFalse(fm.fileExists(atPath: stage.destination.path))
        stage.discard()
        XCTAssertFalse(fm.fileExists(atPath: stage.temporary.path))
    }

    @MainActor func testPortableArchiveRestoresTextAndImagesAndRejectsCorruption() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }
        let source = try AppServices.makeEphemeral().store
        let target = try AppServices.makeEphemeral().store
        defer {
            try? fm.removeItem(at: source.imageStore.rootDirectory)
            try? fm.removeItem(at: target.imageStore.rootDirectory)
        }
        try fm.createDirectory(at: target.imageStore.rootDirectory, withIntermediateDirectories: true)
        let folder = source.createFolder(name: "合同")
        let doc = source.createDocument(title: "测试材料", folder: folder)
        let page = ScanPage(index: 0, hasSource: true, widthPx: 100, heightPx: 100)
        for kind in PageImageStore.Kind.allCases {
            try source.imageStore.write(Data(("image-" + kind.rawValue).utf8), for: page.id, kind: kind)
        }
        _ = source.addPage(to: doc, page: page)
        source.updateOCR(page, result: OCRResult(lines: [.init(text: "交件编号 P018", boundingBox: .zero, confidence: 1)]))
        source.toggleFavorite(doc)
        source.setTags(["合同", "ＡBC", "abc"], on: doc)
        let output = try ArchiveFiles.save(source.archiveSnapshot(), images: source.imageStore, in: sandbox)
        let restored = try ArchiveFiles.prepare(from: output, images: target.imageStore, existing: [])
        try target.restoreArchive(restored.data)
        let retrieved = try XCTUnwrap(target.document(id: doc.id))
        XCTAssertEqual(retrieved.orderedPages.first?.ocrText, "交件编号 P018")
        XCTAssertEqual(retrieved.folder?.name, "合同")
        XCTAssertTrue(retrieved.isFavorite)
        XCTAssertEqual(retrieved.tags, ["合同", "ＡBC"])
        XCTAssertEqual(retrieved.ocrText, "交件编号 P018")
        XCTAssertEqual(try target.imageStore.read(for: page.id, kind: .source), Data("image-source".utf8))
        let repeated = try ArchiveFiles.prepare(from: output, images: target.imageStore, existing: [doc.id])
        XCTAssertEqual(repeated.skipped, 1)
        XCTAssertTrue(repeated.data.documents.isEmpty)
        let altered = output.appendingPathComponent(page.id.uuidString).appendingPathComponent("processed.jpg")
        try Data("modified".utf8).write(to: altered)
        let other = PageImageStore(rootDirectory: sandbox.appendingPathComponent("corrupt-test"))
        try fm.createDirectory(at: other.rootDirectory, withIntermediateDirectories: true)
        XCTAssertThrowsError(try ArchiveFiles.prepare(from: output, images: other, existing: []))
        XCTAssertTrue(try other.allPageIDs().isEmpty)
    }
}
