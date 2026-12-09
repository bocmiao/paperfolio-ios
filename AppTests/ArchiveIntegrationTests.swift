import XCTest
import FlatlyCore
@testable import Paperfolio

final class ArchiveIntegrationTests: XCTestCase {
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
