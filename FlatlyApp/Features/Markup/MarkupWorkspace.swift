import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import FlatlyCore

private enum MarkupTool: String, CaseIterable {
    case browse = "浏览", note = "文字", marker = "荧光", ink = "手写"
    var hint: String {
        switch self {
        case .browse: "可缩放或长按选择原文，再标亮选中的文字。"
        case .note: "点选空白处添加文字，点选已有文字批注可修改。"
        case .marker: "拖动覆盖要标亮的区域。"
        case .ink: "直接用手指或 Apple Pencil 书写、签名。"
        }
    }
}

private struct MarkupDraft: Identifiable {
    let id = UUID()
    let page: PDFPage
    let position: CGPoint
    let annotation: PDFAnnotation?
}

@MainActor private final class MarkupSession: ObservableObject {
    @Published var pdf: PDFDocument?
    @Published var tool: MarkupTool = .browse
    @Published var draft: MarkupDraft?
    @Published var message: String?
    @Published var pageIndex = 0
    @Published var dirty = false
    @Published private(set) var undoCount = 0
    weak var view: PDFView?
    private var reversals: [() -> Void] = []

    private func change(undo: @escaping () -> Void) {
        reversals.append(undo)
        undoCount = reversals.count
        dirty = true
        view?.setNeedsDisplay()
    }
    func undo() {
        reversals.popLast()?()
        undoCount = reversals.count
        dirty = true
        view?.setNeedsDisplay()
    }

    func complete(on page: PDFPage, points: [CGPoint]) {
        guard let first = points.first, let last = points.last else { return }
        switch tool {
        case .browse: break
        case .note:
            let existing = page.annotations.reversed().first {
                $0.type == PDFAnnotationSubtype.freeText.rawValue && $0.bounds.contains(first)
            }
            draft = MarkupDraft(page: page, position: first, annotation: existing)
        case .marker:
            let box = CGRect(x: min(first.x, last.x), y: min(first.y, last.y), width: abs(last.x - first.x), height: abs(last.y - first.y))
            if let mark = PDFMarkup.highlight(on: page, rect: box) {
                change { page.removeAnnotation(mark) }
            }
        case .ink:
            if let mark = PDFMarkup.ink(on: page, points: points) {
                change { page.removeAnnotation(mark) }
            }
        }
    }

    func putText(_ text: String, in draft: MarkupDraft) {
        let page = draft.page
        if let mark = draft.annotation {
            let oldText = mark.contents, oldBounds = mark.bounds
            page.removeAnnotation(mark)
            PDFMarkup.editNote(mark, on: page, text: text)
            page.addAnnotation(mark)
            change {
                page.removeAnnotation(mark)
                mark.contents = oldText
                mark.bounds = oldBounds
                page.addAnnotation(mark)
            }
        } else if let mark = PDFMarkup.note(on: page, at: draft.position, text: text) {
            change { page.removeAnnotation(mark) }
        }
    }

    func markSelection() {
        guard let selected = view?.currentSelection else {
            message = "请先长按 PDF 中的文字并调整选区。"; return
        }
        var added: [(PDFPage, PDFAnnotation)] = []
        for line in selected.selectionsByLine() {
            for page in line.pages {
                if let mark = PDFMarkup.highlight(on: page, rect: line.bounds(for: page)) { added.append((page, mark)) }
            }
        }
        guard !added.isEmpty else { message = "选区内没有可标亮的文字。"; return }
        view?.clearSelection()
        change { for (page, mark) in added { page.removeAnnotation(mark) } }
    }

    func step(_ offset: Int) {
        guard let pdf, let page = pdf.page(at: pageIndex + offset) else { return }
        view?.go(to: page)
    }
}

private struct MarkupPDFFile: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    let bytes: Data
    init(_ data: Data) { bytes = data }
    init(configuration: ReadConfiguration) throws { bytes = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: bytes) }
}

struct MarkupWorkspace: View {
    let document: ScanDocument
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = MarkupSession()
    @State private var attempt = 0
    @State private var searchable = false
    @State private var loadError: String?
    @State private var payload: MarkupPDFFile?
    @State private var saving = false
    @State private var status: String?
    @State private var discardPrompt = false

    var body: some View {
        VStack(spacing: 8) {
            if let pdf = session.pdf {
                Picker("批注工具", selection: $session.tool) {
                    ForEach(MarkupTool.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).padding(.horizontal)
                HStack {
                    Text(session.tool == .browse && !searchable
                         ? "可缩放浏览。批注前可选择生成可搜索 PDF，再按文字选区标亮。"
                         : session.tool.hint).font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    if session.tool == .browse {
                        if searchable {
                            Button("标亮选区") { session.markSelection() }.font(.footnote.bold())
                        } else if session.undoCount == 0 && !session.dirty {
                            Button("生成可搜索 PDF") { changeMode(searchable: true) }.font(.footnote.bold())
                        }
                    }
                }.padding(.horizontal)
                MarkupSurface(pdf: pdf, session: session)
                HStack {
                    Button { session.step(-1) } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("上一页").disabled(session.pageIndex == 0)
                    Text("\(session.pageIndex + 1) / \(pdf.pageCount)").monospacedDigit()
                    Button { session.step(1) } label: { Image(systemName: "chevron.right") }
                        .accessibilityLabel("下一页").disabled(session.pageIndex + 1 >= pdf.pageCount)
                    Spacer()
                    Button("撤销", systemImage: "arrow.uturn.backward") { session.undo() }
                        .disabled(session.undoCount == 0)
                }.padding(.horizontal)
                if session.dirty {
                    Text("批注尚未另存，离开后将丢弃这份草稿。").font(.caption).foregroundStyle(.secondary)
                } else if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            } else if let loadError {
                ContentUnavailableView {
                    Label("无法打开扫描件", systemImage: "doc.questionmark")
                } description: { Text(loadError) } actions: {
                    Button("重试") { attempt += 1 }
                    if searchable { Button("打开图片 PDF") { changeMode(searchable: false) } }
                }
            } else {
                Spacer(); ProgressView(searchable ? "正在准备可搜索 PDF…" : "正在准备扫描图片…"); Spacer()
            }
        }
        .navigationTitle("PDF 批注")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(session.dirty)
        .toolbar {
            if session.dirty {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回", systemImage: "chevron.left") { discardPrompt = true }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("另存副本") {
                    guard let data = session.pdf?.dataRepresentation() else { session.message = "无法生成 PDF 副本。"; return }
                    payload = MarkupPDFFile(data)
                    saving = true
                }.disabled(session.pdf == nil)
            }
        }
        .task(id: attempt) { await load() }
        .confirmationDialog("离开会丢弃未另存的批注。", isPresented: $discardPrompt, titleVisibility: .visible) {
            Button("丢弃并返回", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        }
        .sheet(item: $session.draft) { draft in
            MarkupNoteEditor(draft: draft) { session.putText($0, in: draft) }
        }
        .alert("PDF 批注", isPresented: Binding(get: { session.message != nil }, set: { if !$0 { session.message = nil } })) {
            Button("好") { session.message = nil }
        } message: { Text(session.message ?? "") }
        .fileExporter(isPresented: $saving, document: payload, contentType: .pdf,
                      defaultFilename: DocumentNaming.fileName(for: document.title, suffix: "-批注", pathExtension: "pdf")) { result in
            payload = nil
            switch result {
            case .success: session.dirty = false; status = "已另存带批注的 PDF。"
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { session.message = error.localizedDescription }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .PDFViewPageChanged)) { notification in
            guard let pdfView = notification.object as? PDFView, pdfView === session.view,
                  let current = pdfView.currentPage, let pdf = session.pdf else { return }
            session.pageIndex = pdf.index(for: current)
        }
    }

    private func changeMode(searchable: Bool) {
        self.searchable = searchable
        session.pdf = nil
        session.pageIndex = 0
        status = nil
        attempt += 1
    }

    @MainActor private func load() async {
        guard session.pdf == nil else { return }
        loadError = nil
        do {
            guard let request = try await ExportService.prepareRequest(documentID: document.id, format: .pdf,
                pageSize: .fitToContent, compression: .low, textMode: searchable ? .searchable : .imageOnly, services: services) else {
                loadError = "扫描文档中没有可用页面。"; return
            }
            let files = try await ExportService.export(request, services: services)
            defer { ScanProcessor.removeTemporaryExport(files) }
            guard let url = files.first else { loadError = "未生成 PDF。"; return }
            let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
            try Task.checkCancellation()
            guard let pdf = PDFDocument(data: data) else { loadError = "PDF 无法读取。"; return }
            session.pdf = pdf
        } catch is CancellationError {
            return
        } catch { loadError = error.localizedDescription }
    }
}

private struct MarkupNoteEditor: View {
    let draft: MarkupDraft
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(draft: MarkupDraft, save: @escaping (String) -> Void) {
        self.draft = draft
        self.save = save
        _text = State(initialValue: draft.annotation?.contents ?? "")
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $text).padding().accessibilityLabel("批注内容")
                .navigationTitle(draft.annotation == nil ? "添加文字批注" : "修改文字批注")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { save(text); dismiss() }
                            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }.presentationDetents([.medium, .large])
    }
}

private struct MarkupSurface: UIViewRepresentable {
    let pdf: PDFDocument
    let session: MarkupSession

    func makeUIView(context: Context) -> MarkupHost {
        let host = MarkupHost(frame: .zero)
        host.viewer.displayMode = .singlePage
        host.viewer.displayBox = .cropBox
        host.viewer.autoScales = true
        host.viewer.document = pdf
        host.overlay.session = session
        session.view = host.viewer
        return host
    }

    func updateUIView(_ host: MarkupHost, context: Context) {
        if host.viewer.document !== pdf { host.viewer.document = pdf; host.viewer.autoScales = true }
        host.overlay.isUserInteractionEnabled = session.tool != .browse
        host.overlay.mode = session.tool
    }
}

private final class MarkupHost: UIView {
    let viewer = PDFView()
    let overlay = MarkupOverlay()
    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(viewer)
        addSubview(overlay)
        overlay.viewer = viewer
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        viewer.frame = bounds
        overlay.frame = bounds
    }
}

private final class MarkupOverlay: UIView {
    weak var viewer: PDFView?
    weak var session: MarkupSession?
    var mode: MarkupTool = .browse {
        didSet { if mode != oldValue { stop() } }
    }
    private weak var page: PDFPage?
    private var stroke: [CGPoint] = []

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, let viewer else { return }
        let point = touch.location(in: self)
        page = viewer.page(for: convert(point, to: viewer), nearest: false)
        guard page != nil else { return }
        stroke = [point]; setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard page != nil, let touch = touches.first else { return }
        if mode == .ink, let samples = event?.coalescedTouches(for: touch) {
            stroke.append(contentsOf: samples.map { $0.location(in: self) })
        } else { stroke.append(touch.location(in: self)) }
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        defer { stop() }
        guard let page, let viewer, let touch = touches.first else { return }
        stroke.append(touch.location(in: self))
        let projected = stroke.map { viewer.convert(convert($0, to: viewer), to: page) }
        session?.complete(on: page, points: projected)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { stop() }
    private func stop() { page = nil; stroke.removeAll(keepingCapacity: true); setNeedsDisplay() }

    override func draw(_ rect: CGRect) {
        guard let first = stroke.first, let last = stroke.last, let cg = UIGraphicsGetCurrentContext() else { return }
        switch mode {
        case .ink:
            cg.setStrokeColor(UIColor.systemIndigo.cgColor); cg.setLineWidth(2); cg.setLineCap(.round)
            cg.move(to: first)
            for p in stroke.dropFirst() { cg.addLine(to: p) }
            cg.strokePath()
        case .marker:
            cg.setFillColor(UIColor.systemYellow.withAlphaComponent(0.4).cgColor)
            cg.fill(CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                           width: abs(last.x - first.x), height: abs(last.y - first.y)))
        default: break
        }
    }
}
