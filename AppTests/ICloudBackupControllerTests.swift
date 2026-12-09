import FlatlyCore
import Foundation
import XCTest
@testable import Paperfolio

private final class TestCloudAccount: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data? = Data([1])
    func get() -> Data? { lock.withLock { value } }
    func set(_ data: Data?) { lock.withLock { value = data } }
}

final class ICloudBackupControllerTests: XCTestCase {
    @MainActor private struct Fixture {
        let app: AppServices
        let root: URL
        let account = TestCloudAccount()
        var cloud: URL { root.appendingPathComponent("private", isDirectory: true) }
        var local: URL { root.appendingPathComponent("local", isDirectory: true) }

        init() throws {
            app = try AppServices.makeEphemeral()
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func make(_ confirmed: Bool = true, custom: Bool = false) -> ICloudBackupController {
            let drive = ICloudSnapshotStore(root: cloud, assumeUploadedForTesting: confirmed)
            let account = self.account
            return ICloudBackupController(store: app.store, assembler: app.assembler, stateDirectory: local,
                hasCustomFolder: custom, environment: .init(identity: { account.get() }, open: { drive }))
        }

        func add() throws -> ScanDocument {
            let doc = app.store.createDocument(title: "新文档")
            let page = ScanPage(index: 0, hasSource: true, widthPx: 48, heightPx: 32)
            for kind in PageImageStore.Kind.allCases {
                try app.store.imageStore.write(Data(kind.rawValue.utf8), for: page.id, kind: kind)
            }
            _ = app.store.addPage(to: doc, page: page)
            return doc
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: app.store.imageStore.rootDirectory)
        }
    }

    @MainActor func testNoFolderNeededAndOnlyNewRevisionsArePublished() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let auto = f.make()
        XCTAssertTrue(auto.enabled)
        XCTAssertTrue(auto.wifiOnly)
        await auto.checkForChanges()
        XCTAssertTrue(auto.snapshots.isEmpty)
        let doc = try f.add()
        await auto.checkForChanges()
        XCTAssertEqual(auto.snapshots.count, 1, auto.status)
        XCTAssertNotNil(auto.lastConfirmed)
        let first = try XCTUnwrap(auto.snapshots.first)
        await auto.checkForChanges()
        XCTAssertEqual(auto.snapshots.map(\.id), [first.id])
        f.app.store.rename(doc, to: "修改标题")
        await auto.checkForChanges()
        XCTAssertEqual(auto.snapshots.count, 2)
        XCTAssertEqual(auto.snapshots.first?.byteCount, first.byteCount)
        auto.setEnabled(false)
        let relaunched = f.make()
        XCTAssertFalse(relaunched.enabled)
        await relaunched.refresh()
        XCTAssertEqual(relaunched.snapshots.count, 2)
        f.app.store.rename(doc, to: "暂停期间")
        await relaunched.checkForChanges()
        XCTAssertEqual(relaunched.snapshots.count, 2)
    }

    @MainActor func testUpgradeKeepsExistingFolderAndNeverSilentlyUploadsLocalLibrary() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        _ = try f.add()
        let auto = f.make()
        XCTAssertFalse(auto.enabled)
        XCTAssertTrue(auto.needsApproval)
        await auto.checkForChanges()
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.cloud.path))
        auto.setEnabled(true)
        await auto.backUpNow()
        XCTAssertEqual(auto.snapshots.count, 1, auto.status)
        let separate = try Fixture()
        defer { separate.cleanup() }
        _ = try separate.add()
        let custom = separate.make(custom: true)
        XCTAssertFalse(custom.enabled)
        await custom.checkForChanges()
        XCTAssertFalse(FileManager.default.fileExists(atPath: separate.cloud.path))
    }

    @MainActor func testAccountSwitchRequiresApprovalAndOldRecordCannotBeRestored() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let auto = f.make()
        _ = try f.add()
        await auto.backUpNow()
        let old = try XCTUnwrap(auto.snapshots.first)
        f.account.set(nil)
        auto.identityChanged()
        XCTAssertTrue(auto.snapshots.isEmpty)
        XCTAssertNil(auto.lastConfirmed)
        f.account.set(Data([2]))
        auto.identityChanged()
        XCTAssertTrue(auto.needsApproval)
        XCTAssertFalse(auto.enabled)
        await auto.backUpNow()
        XCTAssertTrue(auto.snapshots.isEmpty)
        await auto.restore(old)
        XCTAssertTrue(auto.snapshots.isEmpty)
        XCTAssertTrue(auto.canRetry)
        let relaunch = f.make()
        XCTAssertTrue(relaunch.needsApproval)
        XCTAssertFalse(relaunch.enabled)
        relaunch.setEnabled(false)
        XCTAssertFalse(f.make().needsApproval)
    }

    @MainActor func testNetworkDeferralAndLocalWriteDoNotClaimCloudSuccess() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let auto = f.make(false)
        _ = try f.add()
        auto.updateNetwork(online: false, local: false)
        await auto.checkForChanges()
        XCTAssertTrue(auto.snapshots.isEmpty)
        auto.updateNetwork(online: true, local: false)
        await auto.checkForChanges()
        XCTAssertTrue(auto.snapshots.isEmpty)
        auto.setWiFiOnly(false)
        await auto.checkForChanges()
        XCTAssertNil(auto.lastConfirmed)
        XCTAssertEqual(auto.snapshots.count, 1, auto.status)
        XCTAssertFalse(try XCTUnwrap(auto.snapshots.first).uploaded)
        await auto.checkForChanges()
        XCTAssertEqual(auto.snapshots.count, 1)
        auto.setEnabled(false)
        let next = f.make()
        XCTAssertFalse(next.wifiOnly)
        await next.refresh()
        XCTAssertNotNil(next.lastConfirmed)
    }

    @MainActor func testDamagedPreferencesFailClosedAndRecoveryRequiresChoice() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        try FileManager.default.createDirectory(at: f.local, withIntermediateDirectories: true)
        let file = f.local.appendingPathComponent("cloud-history-v1.json")
        let damaged = Data("broken".utf8)
        try damaged.write(to: file)
        let auto = f.make()
        XCTAssertTrue(auto.needsApproval)
        XCTAssertFalse(auto.enabled)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        auto.setEnabled(false)
        XCTAssertFalse(f.make().enabled)
    }

    @MainActor func testQuotaAndLocalDiskErrorsDoNotClaimSuccess() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        for (code, text) in [(NSUbiquitousFileNotUploadedDueToQuotaError, "iCloud 空间不足"),
                             (NSFileWriteOutOfSpaceError, "本机空间不足")] {
            let controller = ICloudBackupController(store: f.app.store, assembler: f.app.assembler,
                stateDirectory: nil, hasCustomFolder: false,
                environment: .init(identity: { Data([1]) }, open: {
                    throw NSError(domain: NSCocoaErrorDomain, code: code)
                }))
            await controller.backUpNow()
            XCTAssertTrue(controller.status.contains(text), controller.status)
            XCTAssertTrue(controller.canRetry)
            XCTAssertNil(controller.lastConfirmed)
            controller.setEnabled(false)
        }
    }

    @MainActor func testManualBackupRebuildsCorruptImagesWithoutOverwritingHistory() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let auto = f.make()
        _ = try f.add()
        await auto.backUpNow()
        let old = try XCTUnwrap(auto.snapshots.first)
        let slot = f.cloud.appendingPathComponent(old.deviceID.uuidString)
        let items = try FileManager.default.contentsOfDirectory(at: slot, includingPropertiesForKeys: nil)
        let blob = try XCTUnwrap(items.first { $0.pathExtension == "pfblob" })
        let damaged = Data("damaged".utf8)
        try damaged.write(to: blob)
        await auto.backUpNow()
        let repaired = try XCTUnwrap(auto.snapshots.first)
        XCTAssertTrue(repaired.uploaded, auto.status)
        XCTAssertNotEqual(repaired.deviceID, old.deviceID)
        XCTAssertEqual(try Data(contentsOf: blob), damaged)
        let drive = ICloudSnapshotStore(root: f.cloud)
        XCTAssertNoThrow(try drive.verifyAvailableImages(repaired))
        XCTAssertThrowsError(try drive.verifyAvailableImages(old))
        let next = f.make()
        await next.checkForChanges()
        XCTAssertEqual(next.snapshots.count, 2)
    }

    @MainActor func testShippedLicenseTextsAreReadable() throws {
        func notice(_ name: String) throws -> String {
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "txt"))
            return try String(contentsOf: url, encoding: .utf8)
        }
        let terms = try notice("AGPL-3.0")
        XCTAssertTrue(terms.contains("GNU AFFERO GENERAL PUBLIC LICENSE"))
        XCTAssertTrue(terms.contains("Remote Network Interaction"))
        XCTAssertTrue(try notice("ThirdPartyNotices").contains("Bartosz Piech"))
        XCTAssertTrue(PDFComponentNotices.text.contains("pdf-lib 1.17.1"))
        XCTAssertTrue(PDFComponentNotices.text.contains("Apache License"))
    }

    @MainActor func testUnavailableAccountDoesNotMoveTheLibraryWhenDelayedCheckRuns() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let controller = ICloudBackupController(store: f.app.store, assembler: f.app.assembler,
            stateDirectory: nil, hasCustomFolder: false, environment: .offline)
        _ = try f.add()
        let noticeAtFirstDisplay = controller.libraryNotice
        await controller.checkForChanges()
        XCTAssertEqual(controller.libraryNotice, noticeAtFirstDisplay)
        XCTAssertTrue(controller.canRetry)
        XCTAssertNil(controller.lastConfirmed)
    }
}
