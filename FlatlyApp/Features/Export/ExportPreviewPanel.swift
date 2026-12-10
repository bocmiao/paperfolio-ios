import SwiftUI
import QuickLook

/// The displayed files are the exact files handed to the share sheet or Files.
struct ExportPreviewPanel: View {
    let files: MeasuredExport
    let share: () -> Void
    let save: () -> Void
    let close: () -> Void
    @State private var selectedFile: URL?
    @State private var savingPhotos = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("成品大小").font(.subheadline).foregroundStyle(.secondary)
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
                    ExportQuickLook(urls: [file.url])
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            }
        }
        .interactiveDismissDisabled(savingPhotos)
    }
}

/// Closing the preview releases its files unless another presenter needs them.
/// Completed shares can still be reading the files when the activity sheet closes.
struct ExportResultPresenter: ViewModifier {
    @Binding var result: MeasuredExport?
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
                                   save: { leavePreview(for: .files) }, close: { result = nil })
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
