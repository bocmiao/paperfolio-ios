import SwiftUI
import FlatlyCore

struct LongImageDesk: View {
    let document: ScanDocument
    @Environment(AppServices.self) private var services
    @State private var range = ""
    @State private var width = 1080
    @State private var estimate: Estimate?
    @State private var problem = ""
    @State private var notice = ""
    @State private var completed = 0
    @State private var task: Task<Void, Never>?
    @State private var token: UUID?
    @State private var handoff: Handoff?

    private enum Destination { case files, share }
    private struct Handoff: Identifiable {
        let id = UUID()
        let url: URL
        let destination: Destination
    }
    private struct Options: Equatable {
        let ids: [UUID]
        let versions: [Int]
        let rendering: Set<UUID>
        let modified: Date
        let range: String
        let width: Int
    }
    private struct Estimate {
        let options: Options
        let sources: [LongImageExporter.Source]
        let layout: LongImageExporter.Layout
    }
    private var options: Options {
        let ids = document.orderedPages.map(\.id)
        return Options(ids: ids, versions: ids.map { services.assembler.imageVersion(pageID: $0) },
                       rendering: Set(ids.filter { services.assembler.isRendering(pageID: $0) }),
                       modified: document.modifiedAt, range: range, width: width)
    }
    private var current: Estimate? { estimate?.options == options ? estimate : nil }

    var body: some View {
        Form {
            Section {
                TextField("全部页面", text: $range)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("输出页码和顺序")
                    .accessibilityIdentifier("longImage.pages")
                Picker("图片宽度", selection: $width) {
                    ForEach([720, 1080, 1440], id: \.self) { value in Text("\(String(value)) px").tag(value) }
                }
                .accessibilityIdentifier("longImage.width")
            } header: { Text("输出设置") } footer: {
                Text("留空按文稿顺序拼接全部页面。输入 3,1–2 可先放第 3 页，再放第 1、2 页。")
            }
            .disabled(task != nil)
            Section("生成尺寸") {
                if let current {
                    LabeledContent("长图", value: "\(current.layout.width) × \(current.layout.height) 像素")
                    LabeledContent("格式", value: "JPG")
                    Text("自上而下：" + current.sources.map { String($0.number) }.joined(separator: "、"))
                        .font(.footnote).foregroundStyle(.secondary)
                    if task != nil {
                        ProgressView(value: Double(completed), total: Double(current.sources.count))
                        Text("已拼接 \(completed)/\(current.sources.count) 页").font(.subheadline)
                        Button("取消生成") { cancel() }.accessibilityIdentifier("longImage.cancel")
                    } else {
                        Button { generate(.files) } label: { Label("保存到文件", systemImage: "folder") }
                            .accessibilityIdentifier("longImage.save")
                        Button { generate(.share) } label: { Label("分享长图", systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("longImage.share")
                    }
                } else if !problem.isEmpty {
                    Text(verbatim: problem).foregroundStyle(.secondary)
                } else {
                    ProgressView("正在读取页面尺寸")
                }
            }
            if !notice.isEmpty { Text(verbatim: notice).accessibilityIdentifier("longImage.notice") }
        }
        .navigationTitle("导出长图")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: options) {
            let input = options
            estimate = nil
            problem = ""
            notice = ""
            do {
                try await Task.sleep(for: .milliseconds(120))
                guard !input.ids.isEmpty else { throw LongImageExporter.ExportError.noPages }
                let selected = try PDFPageSelection.parse(input.range, pages: input.ids.count)
                guard selected.allSatisfy({ !input.rendering.contains(input.ids[$0]) }) else {
                    throw FlatlyCoreError.processingFailed("选中的页面正在更新，完成后会重新计算长图尺寸。")
                }
                let store = services.store.imageStore
                let sources = selected.map { index in
                    LongImageExporter.Source(number: index + 1, url: store.url(for: input.ids[index], kind: .processed))
                }
                let layout = try await LongImageExporter.measure(sources, width: input.width)
                try Task.checkCancellation()
                estimate = Estimate(options: input, sources: sources, layout: layout)
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
        .sheet(item: $handoff) { item in
            switch item.destination {
            case .files:
                DocumentExportPicker(urls: [item.url]) { saved in
                    handoff = nil
                    if saved { notice = "已保存 " + item.url.lastPathComponent }
                }
                .onDisappear { ScanProcessor.removeTemporaryExport([item.url]) }
            case .share:
                ShareSheet(items: [item.url]) { shared in
                    // A successful AirDrop may continue reading after the sheet closes. The app
                    // retires its per-document export directory on deletion and on next launch.
                    if !shared { ScanProcessor.removeTemporaryExport([item.url]) }
                    handoff = nil
                }
            }
        }
        .onChange(of: options) { if task != nil { cancel() } }
        .onDisappear { cancel() }
    }

    private func generate(_ destination: Destination) {
        guard task == nil, let current else { return }
        let documentID = document.id
        let name = DocumentNaming.fileName(for: document.title, suffix: " - 长图", pathExtension: "jpg")
        let job = UUID()
        token = job
        completed = 0
        notice = ""
        task = Task { @MainActor in
            var output: URL?
            defer {
                if token == job { task = nil; token = nil }
            }
            do {
                try Task.checkCancellation()
                let directory = try ScanProcessor.makeExportDirectory(for: documentID)
                let url = directory.appendingPathComponent(name)
                output = url
                _ = try await LongImageExporter.write(current.sources, width: current.options.width, to: url) { count in
                    await MainActor.run { if token == job { completed = count } }
                }
                try Task.checkCancellation()
                guard token == job, current.options == options else { throw CancellationError() }
                handoff = Handoff(url: url, destination: destination)
            } catch {
                if let output { ScanProcessor.removeTemporaryExport([output]) }
                if token == job && !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    private func cancel() {
        token = nil
        if task != nil { notice = "已取消生成。" }
        task?.cancel()
        task = nil
    }
}
