import Foundation
import UIKit
import XCTest
@testable import Paperfolio

final class SaveToPhotosTests: XCTestCase {
    /// Exercise the real staging and cancellation logic without prompting for
    /// permission or writing any test assets into the user's photo library.
    @MainActor private final class Probe {
        var authorizations = 0
        var authorizationIssue: PhotoSaveIssue?
        var failCommit = false
        var onAuthorization: () throws -> Void = {}
        var onCommit: () throws -> Void = {}
        var submissions: [[URL]] = []
        var contents: [[Data]] = []

        func makeModel() -> PhotoSaveModel {
            PhotoSaveModel(writer: PhotoExportWriter(
                authorize: { try await self.authorize() },
                commit: { try await self.commit($0) }
            ))
        }

        private func authorize() throws {
            authorizations += 1
            try onAuthorization()
            if let authorizationIssue { throw authorizationIssue }
        }

        private func commit(_ urls: [URL]) throws {
            submissions.append(urls)
            try onCommit()
            try Task.checkCancellation()
            contents.append(try urls.map { try Data(contentsOf: $0) })
            if failCommit { throw CocoaError(.fileWriteOutOfSpace) }
        }
    }

    @MainActor private struct Images {
        let directory: URL
        let urls: [URL]
        let bytes: [Data]

        init() throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 12))
            let jpeg = renderer.jpegData(withCompressionQuality: 0.8) { context in
                UIColor.orange.setFill()
                context.fill(CGRect(x: 1, y: 1, width: 14, height: 8))
            }
            let png = renderer.pngData { context in
                UIColor.blue.setFill()
                context.fill(CGRect(x: 2, y: 2, width: 14, height: 7))
            }
            directory = root
            bytes = [jpeg, png, jpeg]
            urls = [root.appendingPathComponent("one/原图.jpg"), root.appendingPathComponent("two/图表.PNG"),
                    root.appendingPathComponent("two/原图.jpg")]
            for (url, data) in zip(urls, bytes) {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
            }
        }

        func cleanup() { try? FileManager.default.removeItem(at: directory) }
    }

    func testAppRequestsOnlyPhotoAdditions() throws {
        let info = Bundle.main
        let text = try XCTUnwrap(info.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") as? String)
        XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertNil(info.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription"))
    }

    func testOnlyLocalImageBatchesOfferTheAction() throws {
        let jpg = URL(fileURLWithPath: "/tmp/a.JPEG")
        let png = URL(fileURLWithPath: "/tmp/b.png")
        XCTAssertTrue(SaveToPhotosButton.supports([jpg, png]))
        XCTAssertFalse(SaveToPhotosButton.supports([]))
        XCTAssertFalse(SaveToPhotosButton.supports([jpg, URL(fileURLWithPath: "/tmp/other.pdf")]))
        XCTAssertFalse(SaveToPhotosButton.supports([try XCTUnwrap(URL(string: "https://example.invalid/page.jpg"))]))
    }

    @MainActor func testOneTransactionPreservesFilesAndOrderEvenAfterPreviewCleanup() async throws {
        let images = try Images()
        defer { images.cleanup() }
        let probe = Probe()
        let model = probe.makeModel()
        probe.onAuthorization = { try FileManager.default.removeItem(at: images.directory) }
        probe.onCommit = { [weak model] in
            XCTAssertEqual(model?.phase, .committing)
            model?.cancel() // Submission cannot be undone by dismissing the preview.
        }
        var busy: [Bool] = []
        let task = try XCTUnwrap(model.start(images.urls + [images.urls[0]]) { busy.append($0) })
        XCTAssertEqual(model.phase, .preparing)
        XCTAssertNil(model.start(images.urls))
        await task.value
        XCTAssertNil(model.issue)
        XCTAssertEqual(busy, [true, false])
        XCTAssertEqual(model.phase, .saved(3))
        XCTAssertEqual(probe.authorizations, 1)
        XCTAssertEqual(probe.contents, [images.bytes])
        XCTAssertEqual(probe.submissions.count, 1)
        let submitted = try XCTUnwrap(probe.submissions.first)
        XCTAssertEqual(submitted.map(\.lastPathComponent), images.urls.map(\.lastPathComponent))
        XCTAssertEqual(Set(submitted).count, 3)
        XCTAssertTrue(submitted.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertNil(model.start(images.urls), "A successful batch must not be submitted a second time.")
    }

    @MainActor func testDeniedRestrictedAndFailedWritesCanBeRetriedOnlyOnExplicitAction() async throws {
        let images = try Images()
        defer { images.cleanup() }
        let probe = Probe()
        let model = probe.makeModel()
        XCTAssertEqual(probe.authorizations, 0)
        for issue in [PhotoSaveIssue.denied, .restricted] {
            probe.authorizationIssue = issue
            let task = try XCTUnwrap(model.start(images.urls))
            await task.value
            XCTAssertEqual(model.issue, issue)
            XCTAssertEqual(model.phase, .ready)
            XCTAssertTrue(probe.submissions.isEmpty)
        }
        probe.authorizationIssue = nil
        probe.failCommit = true
        let failure = try XCTUnwrap(model.start(images.urls))
        await failure.value
        XCTAssertEqual(model.issue, .failed)
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(probe.submissions.count, 1)
        XCTAssertTrue(probe.submissions[0].allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        probe.failCommit = false
        let retry = try XCTUnwrap(model.start(images.urls))
        await retry.value
        XCTAssertEqual(probe.submissions.count, 2)
        XCTAssertEqual(model.phase, .saved(3))
        XCTAssertNil(model.issue)
        XCTAssertEqual(try images.urls.map { try Data(contentsOf: $0) }, images.bytes)
    }

    @MainActor func testCancelBeforeCommitNeverSavesAndLeavesTheActionAvailable() async throws {
        let images = try Images()
        defer { images.cleanup() }
        let probe = Probe()
        let model = probe.makeModel()
        let beforeStart = try XCTUnwrap(model.start(images.urls))
        model.cancel()
        await beforeStart.value
        XCTAssertEqual(probe.authorizations, 0)
        probe.onAuthorization = { [weak model] in model?.cancel() }
        let duringPrompt = try XCTUnwrap(model.start(images.urls))
        await duringPrompt.value
        XCTAssertEqual(probe.authorizations, 1)
        XCTAssertTrue(probe.submissions.isEmpty)
        XCTAssertNil(model.issue)
        XCTAssertEqual(model.phase, .ready)
        probe.onAuthorization = {}
        let retry = try XCTUnwrap(model.start(images.urls))
        await retry.value
        XCTAssertEqual(model.phase, .saved(3))
    }

    @MainActor func testInvalidOrMissingPageRejectsTheEntireBatchBeforePermission() async throws {
        let images = try Images()
        defer { images.cleanup() }
        let probe = Probe()
        let model = probe.makeModel()
        let badPage = images.urls[1]
        for payload in [images.bytes[0], Data("broken".utf8), nil] {
            if let payload { try payload.write(to: badPage) }
            else { try FileManager.default.removeItem(at: badPage) }
            let attempt = try XCTUnwrap(model.start(images.urls))
            await attempt.value
            XCTAssertEqual(model.phase, .ready)
            XCTAssertEqual(model.issue, .unreadable)
            XCTAssertEqual(probe.authorizations, 0)
            XCTAssertTrue(probe.submissions.isEmpty)
        }
    }
}
