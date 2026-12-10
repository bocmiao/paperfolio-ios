import Foundation
import ImageIO
import Observation
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The owner can disable dismissal and sibling actions until the write finishes.
/// Keep this control enabled so the user can still cancel before PhotoKit commits.
struct SaveToPhotosButton: View {
    let urls: [URL]
    @Binding private var isSaving: Bool

    init(urls: [URL], isSaving: Binding<Bool> = .constant(false)) {
        self.urls = urls
        _isSaving = isSaving
    }

    nonisolated static func supports(_ urls: [URL]) -> Bool {
        PhotoExportWriter.supports(urls)
    }

    var body: some View {
        if Self.supports(urls) {
            PhotoSaveControl(urls: urls, isSaving: $isSaving)
                .id(urls)
        }
    }
}

private struct PhotoSaveControl: View {
    let urls: [URL]
    @Binding var isSaving: Bool
    @Environment(\.openURL) private var openURL
    @State private var model = PhotoSaveModel()

    var body: some View {
        HStack(spacing: 0) {
            switch model.phase {
            case .ready:
                Button(action: save) {
                    Label("保存到相册", systemImage: "photo.badge.plus")
                }
                .disabled(isSaving)
                .accessibilityIdentifier("export.saveToPhotos")
            case .preparing:
                Button(action: model.cancel) {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("取消保存")
                    }
                }
                .accessibilityIdentifier("export.saveToPhotos.cancel")
            case .committing:
                ProgressView("正在保存…")
                    .accessibilityIdentifier("export.saveToPhotos.saving")
            case .saved(let count):
                Label("已保存 \(count) 张", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("已保存 \(count) 张"))
                    .accessibilityValue(Text(verbatim: String(count)))
                    .accessibilityIdentifier("export.saveToPhotos.saved")
            }
        }
        .buttonStyle(.bordered)
        .onDisappear { model.cancel() }
        .alert("无法存入相册", isPresented: Binding(
            get: { model.issue != nil }, set: { if !$0 { model.issue = nil } }
        ), presenting: model.issue) { issue in
            if issue == .denied {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .accessibilityIdentifier("export.saveToPhotos.settings")
            }
            if issue == .failed || issue == .denied {
                Button("Try Again", action: save)
                    .accessibilityIdentifier("export.saveToPhotos.retry")
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { issue in
            switch issue {
            case .denied:
                Text("请在系统设置中允许纸序添加照片。纸序只会写入所选图片，不会读取其他照片。")
            case .restricted:
                Text("此设备限制了添加照片。请检查设备的使用限制，或改用其他导出方式。")
            case .unreadable:
                Text("图片已失效或无法读取，请返回重新导出。")
            case .failed:
                Text("请检查设备可用空间和相册权限，然后重试。")
            }
        }
    }

    private func save() {
        guard !isSaving else { return }
        model.start(urls) { isSaving = $0 }
    }
}

enum PhotoSaveIssue: Error, Equatable, Sendable {
    case denied, restricted, unreadable, failed
}

@MainActor @Observable
final class PhotoSaveModel {
    enum Phase: Equatable { case ready, preparing, committing, saved(Int) }

    private(set) var phase: Phase = .ready
    var issue: PhotoSaveIssue?
    @ObservationIgnored private var work: Task<Void, Never>?
    private let writer: PhotoExportWriter

    init(writer: PhotoExportWriter = .system) { self.writer = writer }

    @discardableResult
    func start(_ urls: [URL], busy: @escaping @MainActor (Bool) -> Void = { _ in }) -> Task<Void, Never>? {
        guard phase == .ready, work == nil, PhotoExportWriter.supports(urls) else { return nil }
        phase = .preparing
        issue = nil
        busy(true)
        let task = Task {
            defer {
                work = nil
                busy(false)
            }
            do {
                let count = try await writer.save(urls) {
                    try Task.checkCancellation()
                    self.phase = .committing
                }
                phase = .saved(count)
            } catch {
                phase = .ready
                if !Task.isCancelled && !(error is CancellationError) {
                    issue = (error as? PhotoSaveIssue) ?? .failed
                }
            }
        }
        work = task
        return task
    }

    func cancel() {
        // A submitted PhotoKit transaction cannot be withdrawn. Keep its files and
        // suppress a second submission until Photos reports a definitive result.
        if phase == .preparing { work?.cancel() }
    }
}

struct PhotoExportWriter: Sendable {
    let authorize: @Sendable () async throws -> Void
    let commit: @Sendable ([URL]) async throws -> Void

    static let system = Self(authorize: {
        var access = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if access == .notDetermined {
            access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        switch access {
        case .authorized, .limited: return
        case .restricted: throw PhotoSaveIssue.restricted
        case .denied, .notDetermined: throw PhotoSaveIssue.denied
        @unknown default: throw PhotoSaveIssue.denied
        }
    }, commit: { files in
        try await PHPhotoLibrary.shared().performChanges {
            for file in files {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = file.lastPathComponent
                options.shouldMoveFile = false
                PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file, options: options)
            }
        }
    })

    static func supports(_ urls: [URL]) -> Bool {
        !urls.isEmpty && urls.allSatisfy {
            $0.isFileURL && ["jpg", "jpeg", "png"].contains($0.pathExtension.lowercased())
        }
    }

    #if hasAttribute(concurrent)
    @concurrent
    #endif
    func save(_ urls: [URL], willCommit: @MainActor @Sendable () throws -> Void) async throws -> Int {
        guard Self.supports(urls) else { throw PhotoSaveIssue.unreadable }
        try Task.checkCancellation()
        // Own a separate job until performChanges completes. Closing Quick Look or
        // deleting the original export can then retire its files independently.
        let directory = try ScanProcessor.makeExportDirectory()
        let manager = FileManager.default
        defer { try? manager.removeItem(at: directory) }
        var files: [URL] = []
        var seen = Set<URL>()
        for file in urls where seen.insert(file.standardizedFileURL).inserted {
            try Task.checkCancellation()
            let folder = directory.appendingPathComponent(String(files.count), isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(file.lastPathComponent)
            do {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw PhotoSaveIssue.unreadable
                }
                try manager.copyItem(at: file, to: copy)
            } catch CocoaError.fileWriteOutOfSpace {
                throw PhotoSaveIssue.failed
            } catch {
                throw PhotoSaveIssue.unreadable
            }
            let expected = file.pathExtension.lowercased() == "png" ? UTType.png : UTType.jpeg
            guard let image = CGImageSourceCreateWithURL(copy as CFURL, nil),
                  let type = CGImageSourceGetType(image), type as String == expected.identifier,
                  CGImageSourceGetCount(image) > 0,
                  CGImageSourceCopyPropertiesAtIndex(image, 0, nil) != nil else {
                throw PhotoSaveIssue.unreadable
            }
            files.append(copy)
        }
        try Task.checkCancellation()
        try await authorize()
        try await willCommit()
        try await commit(files)
        return files.count
    }
}
