import SwiftUI
import QuickLook
import FlatlyCore
import PDFKit

/// The displayed files are the exact files handed to the share sheet or Files.
struct ExportPreviewPanel: View {
    let files: MeasuredExport
    let share: () -> Void
    let save: () -> Void
    let close: () -> Void
    var outputNote: String? = nil
    @State private var selectedFile: URL?
    @State private var inspectedFile: MeasuredExport.File?
    @State private var savingPhotos = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(outputNote.map { "成品大小 · " + $0 } ?? "成品大小")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("export.resultQuality")
                    Text(MeasuredExport.sizeLabel(files.totalBytes))
                        .font(.title.bold()).monospacedDigit()
                        .accessibilityIdentifier("export.resultSize")
                    Text("\(files.files.count) 个文件 · \(files.totalBytes.formatted()) 字节")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("export.resultBytes")
                }
                .padding(.horizontal).padding(.vertical, 10)
                Divider()
                if files.files.count == 1, let file = files.files.first {
                    Text(file.url.lastPathComponent).font(.caption).lineLimit(2)
                        .foregroundStyle(.secondary).padding(.horizontal).padding(.top, 8)
                    if SaveToPhotosButton.supports(files.urls) {
                        ExportImagePage(file: file, number: 1, selected: true)
                            .quickLookPreview($selectedFile)
                    } else if file.url.pathExtension.lowercased() == "pdf" {
                        ExportPDFProof(url: file.url)
                    } else {
                        ExportQuickLook(urls: [file.url])
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if SaveToPhotosButton.supports(files.urls) {
                    List(files.files.indices, id: \.self) { index in
                        let file = files.files[index]
                        ExportImageRow(file: file, number: index + 1) { inspectedFile = file }
                    }
                    .listStyle(.plain)
                    .disabled(savingPhotos)
                    .fullScreenCover(item: $inspectedFile) { file in
                        ExportImageReview(files: files.files, startingAt: file.url)
                    }
                } else {
                    List(files.files) { file in
                        Button { selectedFile = file.url } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(file.url.lastPathComponent).lineLimit(2).foregroundStyle(.primary)
                                    Text("\(MeasuredExport.sizeLabel(file.bytes)) · \(file.bytes.formatted()) 字节")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .quickLookPreview($selectedFile, in: files.urls)
                }
                Divider()
                VStack(spacing: 8) {
                    if SaveToPhotosButton.supports(files.urls) {
                        SaveToPhotosButton(urls: files.urls, isSaving: $savingPhotos)
                            .id(files.id)
                            .frame(maxWidth: .infinity)
                    }
                    HStack {
                        Button(action: save) { Label("Save to Files", systemImage: "folder") }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("export.saveButton")
                        Spacer()
                        Button(action: share) { Label("Share", systemImage: "square.and.arrow.up") }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("export.shareButton")
                    }
                    .disabled(savingPhotos)
                }
                .controlSize(.large).padding(.horizontal).padding(.vertical, 10)
            }
            .navigationTitle("导出成品").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回", action: close).accessibilityIdentifier("export.reviewBack")
                        .disabled(savingPhotos)
                }
                if files.files.count == 1, SaveToPhotosButton.supports(files.urls) {
                    ToolbarItem(placement: .primaryAction) {
                        Button { selectedFile = files.files.first?.url } label: {
                            Label("放大页面", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                        .disabled(savingPhotos)
                        .accessibilityIdentifier("export.preview.quickLook")
                    }
                }
            }
        }
        .interactiveDismissDisabled(savingPhotos)
    }
}

/// Report the page count in the finished PDF, including range and collage exports.
/// Keep the system viewer (and its password prompt) for locked files.
private struct ExportPDFProof: View {
    let url: URL
    @State private var pdf: PDFDocument?
    @State private var useSystemPreview = false

    var body: some View {
        VStack(spacing: 6) {
            if let pdf {
                Text("\(pdf.pageCount) pages")
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityIdentifier("export.pdf.pageCount")
                PagedPreview(document: pdf)
            } else if useSystemPreview {
                ExportQuickLook(urls: [url])
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            if let document = PDFDocument(url: url), !document.isLocked, document.pageCount > 0 {
                pdf = document
            } else {
                useSystemPreview = true
            }
        }
    }

    private struct PagedPreview: UIViewRepresentable {
        let document: PDFDocument
        func makeUIView(context: Context) -> PDFView {
            let viewer = PDFView()
            viewer.displayMode = .singlePageContinuous
            viewer.document = document
            viewer.autoScales = true
            return viewer
        }
        func updateUIView(_ viewer: PDFView, context: Context) {
            if viewer.document !== document { viewer.document = document }
        }
    }
}

/// The source is always the finished file, including any export-time resizing or compression.
private struct ExportImageSample: Sendable {
    let image: CGImage
    let dimensions: String

    #if hasAttribute(concurrent)
    @concurrent
    #endif
    static func load(_ url: URL, limit: Int) async throws -> Self {
        try Task.checkCancellation()
        let size = try ExportImageFile.size(url)
        let image = try ImageCodec().decode(contentsOf: url, maxDimension: limit)
        try Task.checkCancellation()
        return Self(image: image, dimensions: "\(Int(size.width)) × \(Int(size.height)) px")
    }
}

private struct ExportImageRow: View {
    let file: MeasuredExport.File
    let number: Int
    let inspect: () -> Void
    @State private var sample: ExportImageSample?
    @State private var failed = false

    var body: some View {
        Button(action: inspect) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(Color(uiColor: .systemGroupedBackground))
                    if let sample {
                        Image(decorative: sample.image, scale: 1).resizable().scaledToFit().padding(3)
                            .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                    } else if failed {
                        Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: 72, height: 86)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: file.url.lastPathComponent)
                        .font(.subheadline.weight(.medium)).lineLimit(2).truncationMode(.middle)
                    Text("\(MeasuredExport.sizeLabel(file.bytes)) · \(file.bytes.formatted()) 字节")
                        .font(.footnote).foregroundStyle(.secondary)
                    if failed {
                        Text("Image unavailable").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(verbatim: sample?.dimensions ?? " ").font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(Text(verbatim: sample?.dimensions ?? ""))
        .accessibilityIdentifier("export.file.\(number)")
        .onDisappear { sample = nil }
        .task(id: file.url) {
            sample = nil
            failed = false
            do {
                let decoded = try await ExportImageSample.load(file.url, limit: 260)
                if !Task.isCancelled { sample = decoded }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

/// Keep only the current large preview resident. The original file remains available in Quick Look.
private struct ExportImageReview: View {
    let files: [MeasuredExport.File]
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Int
    @State private var quickLook: URL?

    init(files: [MeasuredExport.File], startingAt url: URL) {
        self.files = files
        _selection = State(initialValue: files.firstIndex { $0.url == url } ?? 0)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TabView(selection: $selection) {
                    ForEach(files.indices, id: \.self) { index in
                        ExportImagePage(file: files[index], number: index + 1, selected: selection == index)
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                Divider()
                HStack {
                    Button { if selection > 0 { selection -= 1 } } label: {
                        Image(systemName: "chevron.backward").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Previous page")
                    .accessibilityIdentifier("export.preview.previous")
                    .disabled(selection == 0)
                    Text(verbatim: files[selection].url.lastPathComponent)
                        .font(.footnote).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("export.preview.filename")
                    Button { if selection + 1 < files.count { selection += 1 } } label: {
                        Image(systemName: "chevron.forward").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Next page")
                    .accessibilityIdentifier("export.preview.next")
                    .disabled(selection == files.count - 1)
                }
                .padding(.horizontal).padding(.vertical, 6)
            }
            .navigationTitle(Text("Page \(selection + 1) of \(files.count)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") { dismiss() }.accessibilityIdentifier("export.preview.close")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { quickLook = files[selection].url } label: {
                        Label("放大页面", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .accessibilityIdentifier("export.preview.quickLook")
                }
            }
            .quickLookPreview($quickLook, in: files.map(\.url))
        }
    }
}

private struct ExportImagePage: View {
    let file: MeasuredExport.File
    let number: Int
    let selected: Bool
    @State private var sample: ExportImageSample?
    @State private var failed = false

    var body: some View {
        VStack(spacing: 0) {
            if selected, let sample {
                ZoomableScanImage(image: sample.image, label: String(localized: "Page \(number)"))
                    .accessibilityIdentifier("export.preview.image.\(number)")
                Text(verbatim: "\(sample.dimensions)  ·  \(MeasuredExport.sizeLabel(file.bytes))")
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                    .accessibilityIdentifier("export.preview.metadata.\(number)")
            } else if failed {
                ContentUnavailableView("Image unavailable", systemImage: "photo.badge.exclamationmark")
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        .onDisappear { sample = nil }
        .task(id: selected) {
            sample = nil
            failed = false
            guard selected else { return }
            do {
                let decoded = try await ExportImageSample.load(file.url, limit: 3000)
                if !Task.isCancelled { sample = decoded }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

/// Closing the preview releases its files unless another presenter needs them.
/// Completed shares can still be reading the files when the activity sheet closes.
struct ExportResultPresenter: ViewModifier {
    @Binding var result: MeasuredExport?
    var outputNote: String? = nil
    @State private var owner: MeasuredExport?
    @State private var handoff: Destination?
    @State private var shareFiles: MeasuredExport?
    @State private var saveFiles: MeasuredExport?
    @State private var savedTotal: Int64?
    @State private var savedMessage: String?

    private enum Destination { case share, files }

    func body(content: Content) -> some View {
        content
            .sheet(item: $result, onDismiss: finishPreview) { files in
                ExportPreviewPanel(files: files, share: { leavePreview(for: .share) },
                                   save: { leavePreview(for: .files) }, close: { result = nil },
                                   outputNote: outputNote)
                    .onAppear { owner = files }
            }
            .sheet(item: $shareFiles) { files in
                ShareSheet(items: files.urls) { completed in
                    if !completed { ScanProcessor.removeTemporaryExport(files.urls) }
                    shareFiles = nil
                }
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
            }
            .sheet(item: $saveFiles, onDismiss: finishSave) { files in
                DocumentExportPicker(urls: files.urls) { saved in
                    if saved { savedTotal = files.totalBytes }
                    saveFiles = nil
                }
                .ignoresSafeArea()
                .onDisappear { discard(files) }
            }
            .alert("Saved to Files", isPresented: Binding(
                get: { savedMessage != nil }, set: { if !$0 { savedMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(savedMessage ?? "") }
    }

    private func leavePreview(for destination: Destination) {
        handoff = destination
        result = nil
    }

    private func finishPreview() {
        guard let files = owner else { return }
        owner = nil
        switch handoff {
        case .share: shareFiles = files
        case .files: saveFiles = files
        case nil: discard(files)
        }
        handoff = nil
    }

    private func finishSave() {
        if let bytes = savedTotal {
            savedMessage = "已保存 \(MeasuredExport.sizeLabel(bytes))（\(bytes.formatted()) 字节）。"
        }
        savedTotal = nil
    }

    private func discard(_ files: MeasuredExport) {
        Task.detached(priority: .utility) { ScanProcessor.removeTemporaryExport(files.urls) }
    }
}

private struct ExportQuickLook: UIViewControllerRepresentable {
    let urls: [URL]

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let urls: [URL]
        init(urls: [URL]) { self.urls = urls }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { urls.count }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            urls[index] as NSURL
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(urls: urls) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
}
