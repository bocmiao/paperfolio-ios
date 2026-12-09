import SwiftUI
import UIKit
import UniformTypeIdentifiers
import CoreTransferable
import FlatlyCore

/// Makes an offline QR code from exactly the text the user enters.
struct QRCodeMakerWorkspace: View {
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var job: String?
    @State private var result: QRImageFile?
    @State private var preview: UIImage?
    @State private var saving = false
    @State private var feedback: String?
    @FocusState private var editing: Bool

    var body: some View {
        Form {
            Section("文本或网址") {
                TextField("输入文字或粘贴网址", text: $input, axis: .vertical)
                    .lineLimit(2...8)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($editing)
                    .accessibilityLabel("文本或网址")
                    .accessibilityIdentifier("qrMaker.input")
                Button {
                    editing = false
                    feedback = nil
                    job = input
                } label: {
                    HStack {
                        if job != nil { ProgressView() }
                        Text(job == nil ? "生成二维码" : "正在生成…")
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .onAccentForeground()
                }
                .buttonStyle(.borderedProminent)
                .disabled(job != nil || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("qrMaker.generate")
            }
            if let result, let preview {
                Section("二维码") {
                    Image(uiImage: preview)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 280)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("生成的二维码")
                        .accessibilityIdentifier("qrMaker.preview")
                    Text("PNG · \(result.data.count.formatted()) 字节")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button {
                        feedback = nil
                        saving = true
                    } label: {
                        Label("保存 PNG 到文件", systemImage: "folder")
                    }
                    .accessibilityIdentifier("qrMaker.save")
                    ShareLink(item: result, preview: SharePreview("二维码", image: Image(uiImage: preview))) {
                        Label("分享 PNG", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("qrMaker.share")
                }
            }
            if let feedback {
                Section { Text(feedback).font(.callout).accessibilityIdentifier("qrMaker.feedback") }
            }
        }
        .navigationTitle("制作二维码")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }.accessibilityIdentifier("qrMaker.close")
            }
        }
        .onChange(of: input) {
            job = nil
            result = nil
            preview = nil
            feedback = nil
        }
        .task(id: job) {
            guard let text = job else { return }
            do {
                let png = try await Task.detached(priority: .userInitiated) {
                    try QRCodeRaster.encode(text).pngData()
                }.value
                try Task.checkCancellation()
                guard job == text, input == text else { return }
                guard let image = UIImage(data: png) else { throw QRCodeMakerError.imageEncoding }
                preview = image
                result = QRImageFile(data: png)
                job = nil
            } catch {
                guard !Task.isCancelled, job == text else { return }
                feedback = error.localizedDescription
                job = nil
            }
        }
        .fileExporter(isPresented: $saving, document: result, contentType: .png, defaultFilename: "二维码") { outcome in
            switch outcome {
            case .success(let url):
                feedback = "已保存 \(url.lastPathComponent)"
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { feedback = error.localizedDescription }
            }
        }
    }
}

private struct QRImageFile: FileDocument, Transferable {
    let data: Data
    static var readableContentTypes: [UTType] { [.png] }
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { (file: QRImageFile) in file.data }
            .suggestedFileName("二维码.png")
    }
}
