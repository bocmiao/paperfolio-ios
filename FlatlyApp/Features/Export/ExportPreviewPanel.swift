import SwiftUI
import QuickLook

/// The displayed files are the exact files handed to the share sheet or Files.
struct ExportPreviewPanel: View {
    let files: ExportedFiles
    let share: () -> Void
    let save: () -> Void
    let close: () -> Void
    @State private var sizeLabel = "正在读取大小…"

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(files.urls.count) 个文件 · \(sizeLabel)")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .padding(.horizontal).padding(.vertical, 8)
                ExportQuickLook(urls: files.urls).frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack {
                    Button(action: save) { Label("存储到文件", systemImage: "folder") }
                        .buttonStyle(.bordered)
                    Spacer()
                    Button(action: share) { Label("分享", systemImage: "square.and.arrow.up") }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.large).padding()
            }
            .navigationTitle("导出成品").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭", action: close) } }
            .task(id: files.id) {
                let urls = files.urls
                let total = await Task.detached(priority: .utility) { () -> Int64? in
                    var size: Int64 = 0
                    for url in urls {
                        guard let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
                        size += Int64(bytes)
                    }
                    return size
                }.value
                sizeLabel = total.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "大小未知"
            }
        }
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
