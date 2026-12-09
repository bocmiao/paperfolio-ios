import XCTest
import FlatlyCore
@testable import Paperfolio

final class ICloudSnapshotStoreTests: XCTestCase {
    private let fm = FileManager.default
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let phone = UUID()
    private var cloud: URL { base.appendingPathComponent("test-container", isDirectory: true) }
    private var images: PageImageStore { PageImageStore(rootDirectory: base.appendingPathComponent("scans")) }
    private var restored: PageImageStore { PageImageStore(rootDirectory: base.appendingPathComponent("restored")) }
    private var drive: ICloudSnapshotStore { ICloudSnapshotStore(root: cloud) }
    private var confirmed: ICloudSnapshotStore { ICloudSnapshotStore(root: cloud, assumeUploadedForTesting: true) }

    private func library(count: Int = 1) throws -> LibraryArchive {
        var archive = LibraryArchive(folders: [], documents: [], deliverySettings: [:])
        for i in 0..<count {
            let page = LibraryArchive.PageEntry(id: UUID(), created: .now, recipe: Data(), text: nil, quad: nil,
                                                width: 80, height: 80, hasSource: true)
            for kind in PageImageStore.Kind.allCases {
                try images.write(Data("scan".utf8), for: page.id, kind: kind)
            }
            archive.documents.append(.init(id: UUID(), title: "扫描 \(i)", created: .now,
                                           modified: .now, folder: nil, pages: [page]))
        }
        return archive
    }

    private func save(_ archive: LibraryArchive, id: UUID? = nil) throws -> ICloudSnapshotStore.Snapshot {
        let staged = try drive.stage(archive, images: images, deviceID: id ?? phone, deviceName: "测试设备")
        defer { staged.discard() }
        return try staged.publish()
    }

    private func files(_ ext: String, id: UUID? = nil) throws -> [URL] {
        let directory = cloud.appendingPathComponent((id ?? phone).uuidString)
        return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == ext }
    }

    func testReusesBlobsAndRestoresOnlyMissingDocuments() throws {
        defer { try? fm.removeItem(at: base) }
        let archive = try library(count: 2)
        let original = try save(archive)
        XCTAssertFalse(original.uploaded)
        XCTAssertEqual(original.byteCount, 4)
        XCTAssertEqual(try files("pfblob").count, 1)
        let first = archive.documents[0], second = archive.documents[1]
        let page = second.pages[0].id
        let edit = Data("new scan".utf8)
        try images.write(edit, for: page, kind: .processed)
        let stage = try drive.stage(archive, images: images, deviceID: phone, deviceName: "手机")
        defer { stage.discard() }
        XCTAssertEqual(stage.addedObjectCount, 1)
        let latest = try stage.publish()
        XCTAssertEqual(latest.byteCount, 12)
        XCTAssertEqual(try files("pfblob").count, 2)
        XCTAssertEqual(try drive.discover().map(\.id), [latest.id, original.id])
        let prepared = try drive.prepare(latest, images: restored, existing: [first.id])
        XCTAssertEqual(prepared.data.documents.map(\.id), [second.id])
        XCTAssertEqual(prepared.skipped, 1)
        XCTAssertFalse(fm.fileExists(atPath: restored.url(for: first.pages[0].id, kind: .source).path))
        XCTAssertEqual(try restored.read(for: page, kind: .processed), edit)
        ArchiveFiles.rollback(prepared.insertedFolders)
        _ = try drive.prepare(original, images: restored, existing: [])
        XCTAssertEqual(try restored.read(for: page, kind: .processed), Data("scan".utf8))
    }

    func testInterruptedRestoreCanReuseVerifiedPagesWithoutOwningThemOnRollback() throws {
        defer { try? fm.removeItem(at: base) }
        let archive = try library(count: 2)
        let snapshot = try save(archive)
        let first = archive.documents[0].pages[0].id
        let second = archive.documents[1].pages[0].id
        // Simulate termination between preparing files and committing SwiftData on a new phone.
        _ = try drive.prepare(snapshot, images: restored, existing: [], protectedPageIDs: [])
        XCTAssertThrowsError(try drive.prepare(snapshot, images: restored, existing: []))
        let retry = try drive.prepare(snapshot, images: restored, existing: [], protectedPageIDs: [])
        XCTAssertEqual(retry.data.documents.count, 2)
        XCTAssertTrue(retry.insertedFolders.isEmpty)
        ArchiveFiles.rollback(retry.insertedFolders)
        let missing = restored.url(for: second, kind: .thumb)
        try fm.removeItem(at: missing)
        let partial = try drive.prepare(snapshot, images: restored, existing: [], protectedPageIDs: [])
        XCTAssertEqual(partial.insertedFolders.map(\.path), [missing.path])
        XCTAssertEqual(try restored.read(for: second, kind: .thumb), Data("scan".utf8))
        ArchiveFiles.rollback(partial.insertedFolders)
        XCTAssertFalse(fm.fileExists(atPath: missing.path))
        XCTAssertEqual(try restored.read(for: first, kind: .thumb), Data("scan".utf8))
        XCTAssertEqual(try restored.read(for: second, kind: .source), Data("scan".utf8))
    }

    func testRetryRejectsDatabasePagesUnrecognizedContentsAndMismatchedBytes() throws {
        defer { try? fm.removeItem(at: base) }
        let archive = try library()
        let snapshot = try save(archive)
        let id = archive.documents[0].pages[0].id
        try restored.write(Data("scan".utf8), for: id, kind: .source)
        XCTAssertThrowsError(try drive.prepare(snapshot, images: restored, existing: [], protectedPageIDs: [id]))
        let folder = restored.url(for: id, kind: .source).deletingLastPathComponent()
        let unrelated = folder.appendingPathComponent(".unrelated")
        try Data("keep".utf8).write(to: unrelated)
        XCTAssertThrowsError(try drive.prepare(snapshot, images: restored, existing: [], protectedPageIDs: []))
        XCTAssertEqual(try Data(contentsOf: unrelated), Data("keep".utf8))
        try fm.removeItem(at: unrelated)
        try restored.write(Data("diff".utf8), for: id, kind: .source)
        XCTAssertThrowsError(try drive.prepare(snapshot, images: restored, existing: [], protectedPageIDs: []))
        XCTAssertEqual(try restored.read(for: id, kind: .source), Data("diff".utf8))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), ["source.jpg"])
    }

    func testFailedLaterPageRemovesOnlyNewFilesFromResumedDirectory() throws {
        defer { try? fm.removeItem(at: base) }
        let archive = try library(count: 2)
        let snapshot = try save(archive)
        let first = archive.documents[0].pages[0].id
        let second = archive.documents[1].pages[0].id
        try restored.write(Data("scan".utf8), for: first, kind: .source)
        try restored.write(Data("keep".utf8), for: second, kind: .source)
        XCTAssertThrowsError(try drive.prepare(snapshot, images: restored, existing: [], protectedPageIDs: []))
        XCTAssertEqual(try restored.read(for: first, kind: .source), Data("scan".utf8))
        XCTAssertEqual(try restored.read(for: second, kind: .source), Data("keep".utf8))
        XCTAssertFalse(fm.fileExists(atPath: restored.url(for: first, kind: .thumb).path))
    }

    func testEmptyChangedAndIncompleteWritesPreserveEarlierSnapshot() throws {
        defer { try? fm.removeItem(at: base) }
        let archive = try library()
        let previous = try save(archive)
        XCTAssertThrowsError(try save(LibraryArchive(folders: [], documents: [], deliverySettings: [:])))
        let page = archive.documents[0].pages[0].id
        try images.write(Data("changes".utf8), for: page, kind: .processed)
        let staged = try drive.stage(archive, images: images, deviceID: phone, deviceName: "手机")
        XCTAssertThrowsError(try staged.publish(ifUnchanged: false))
        staged.discard()
        XCTAssertThrowsError(try staged.publish())
        try fm.removeItem(at: images.url(for: page, kind: .thumb))
        XCTAssertThrowsError(try save(archive))
        XCTAssertEqual(try drive.discover(), [previous])
        XCTAssertEqual(try files("pfblob").count, 1)
    }

    func testCorruptionRollsBackAllImagesAndDoesNotHideHealthyHistory() throws {
        defer { try? fm.removeItem(at: base) }
        let archive = try library(count: 2)
        let good = try save(archive)
        let blob = try XCTUnwrap(files("pfblob").first)
        try images.write(Data("edit".utf8), for: archive.documents[1].pages[0].id, kind: .thumb)
        let newer = try save(archive)
        let other = try XCTUnwrap(files("pfblob").first { $0 != blob })
        try Data("oops".utf8).write(to: other)
        XCTAssertThrowsError(try drive.prepare(newer, images: restored, existing: []))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: restored.rootDirectory.path).count, 0)
        XCTAssertEqual(try confirmed.pruneHistory(deviceID: phone, olderThan: .distantFuture), 0)
        try fm.removeItem(at: other)
        XCTAssertEqual(try drive.discover(), [good])
        let metadata = try XCTUnwrap(files("pfsnapshot").first { url in
            (try? Data(contentsOf: url))?.range(of: Data(newer.id.uuidString.utf8)) != nil
        })
        try Data("corrupt manifest".utf8).write(to: metadata)
        XCTAssertEqual(try drive.discover(), [good])
        XCTAssertThrowsError(try confirmed.pruneHistory(deviceID: phone, olderThan: .distantFuture))
        XCTAssertEqual(try files("pfsnapshot").count, 2)
    }

    func testBrokenHistoryCanBeRebuiltWithoutDeletingIt() throws {
        defer { try? fm.removeItem(at: base) }
        let archive = try library()
        _ = try save(archive)
        let damaged = try XCTUnwrap(files("pfsnapshot").first)
        try Data("incomplete".utf8).write(to: damaged)
        XCTAssertThrowsError(try drive.discover())
        XCTAssertTrue(try drive.discover(allowIncompleteHistory: true).isEmpty)
        let replacement = try save(archive)
        XCTAssertEqual(try drive.discover(), [replacement])
        XCTAssertThrowsError(try confirmed.pruneHistory(deviceID: phone, olderThan: .distantFuture))
        XCTAssertEqual(try Data(contentsOf: damaged), Data("incomplete".utf8))
    }

    func testCleanupRequiresNewerConfirmedSnapshotAndProtectsOtherDevicesAndFiles() throws {
        defer { try? fm.removeItem(at: base) }
        let pad = UUID()
        let archive = try library()
        let first = try save(archive)
        let tablet = try save(archive, id: pad)
        XCTAssertEqual(try confirmed.pruneHistory(deviceID: phone, olderThan: .distantFuture), 0)
        let page = archive.documents[0].pages[0].id
        try images.write(Data("temporary".utf8), for: page, kind: .processed)
        _ = try save(archive)
        try images.write(Data("final".utf8), for: page, kind: .processed)
        let latest = try save(archive)
        let foreign = cloud.appendingPathComponent(phone.uuidString).appendingPathComponent("unrelated.pfblob")
        try Data("留存".utf8).write(to: foreign)
        XCTAssertEqual(try drive.pruneHistory(deviceID: phone, olderThan: .distantFuture), 0)
        XCTAssertEqual(try confirmed.pruneHistory(deviceID: phone, olderThan: first.createdAt), 0)
        XCTAssertEqual(try confirmed.pruneHistory(deviceID: phone, olderThan: .distantFuture), 2)
        XCTAssertEqual(try confirmed.discover().map(\.id), [latest.id, tablet.id])
        XCTAssertEqual(try files("pfblob").count, 3)
        XCTAssertEqual(try Data(contentsOf: foreign), Data("留存".utf8))
        let prepared = try drive.prepare(tablet, images: restored, existing: [])
        XCTAssertEqual(prepared.data.documents.count, 1)
        XCTAssertEqual(try restored.read(for: page, kind: .processed), Data("scan".utf8))
        ArchiveFiles.rollback(prepared.insertedFolders)
        _ = try drive.prepare(latest, images: restored, existing: [])
        XCTAssertEqual(try restored.read(for: page, kind: .processed), Data("final".utf8))
    }
}
