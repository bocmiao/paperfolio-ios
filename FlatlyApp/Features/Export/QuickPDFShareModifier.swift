import SwiftUI
import FlatlyCore

/// The library shortcut offers a quality choice for the batch, then builds each PDF once and
/// presents the measured files together. A failure aborts the batch.
/// Apply with `.quickPDFShare(documentID: $id)` or `.quickPDFShare(documentIDs: $ids)`.
struct QuickPDFShareModifier: ViewModifier {
    @Binding var documentIDs: [UUID]

    @Environment(AppServices.self) private var services
    @AppStorage("exportPageSize") private var pageSize: PageSizeOption = .regionDefault
    @AppStorage("exportCompression") private var compression: CompressionLevel = .low

    @State private var exportTask: Task<Void, Never>?
    @State private var exportLabel: LocalizedStringKey = "Exporting…"
    @State private var result: MeasuredExport?
    @State private var pendingIDs: [UUID] = []
    @State private var chooseCompression = false
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        content
            .progressOverlay(exportTask != nil, label: exportLabel, onCancel: cancelExport)
            .modifier(ExportResultPresenter(result: $result))
            .confirmationDialog("PDF 压缩质量", isPresented: $chooseCompression, titleVisibility: .visible) {
                ForEach(CompressionLevel.allCases, id: \.self) { level in
                    Button(level.displayName) {
                        compression = level
                        start(documentIDs: pendingIDs, compression: level)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("上次使用：\(compression.displayName)") }
            .alert(
                Text("Export Failed"),
                isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
            ) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .onChange(of: documentIDs) { _, ids in
                guard !ids.isEmpty else { return }
                documentIDs = []
                pendingIDs = ids
                chooseCompression = true
            }
            // Leaving the screen (e.g. the back button, which the overlay doesn't cover) abandons
            // the export: nobody is left to see its share sheet.
            .onDisappear { cancelExport() }
    }

    private func start(documentIDs ids: [UUID], compression: CompressionLevel) {
        let services = services
        guard exportTask == nil, ids.contains(where: { services.store.document(id: $0)?.pages.isEmpty == false }) else { return }
        let pageSize = pageSize
        exportLabel = "Exporting…"
        exportTask = Task {
            var urls: [URL] = []
            do {
                for (i, id) in ids.enumerated() {
                    let progress: LocalizedStringKey = ids.count > 1 ? "Exporting \(i + 1) of \(ids.count)…" : "Exporting…"
                    exportLabel = progress
                    let prepared = try await ExportService.prepareRequest(
                        documentID: id, format: .pdf, pageSize: pageSize, compression: compression,
                        services: services
                    )
                    // Gone or empty meanwhile: skip it.
                    guard let request = prepared else { continue }
                    exportLabel = progress
                    urls += try await ExportService.export(request, services: services)
                }
                let measured = urls.isEmpty ? nil : try await MeasuredExport.measure(urls)
                try Task.checkCancellation()
                exportTask = nil
                result = measured
            } catch {
                ScanProcessor.removeTemporaryExport(urls)
                // A cancelled export was already cleared by `cancelExport`.
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                exportTask = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cancelExport() {
        exportTask?.cancel()
        exportTask = nil
    }
}

extension View {
    /// Builds and shares a document's PDF whenever `documentID` is set (see `QuickPDFShareModifier`).
    func quickPDFShare(documentID: Binding<UUID?>) -> some View {
        quickPDFShare(documentIDs: Binding(
            get: { documentID.wrappedValue.map { [$0] } ?? [] },
            set: { documentID.wrappedValue = $0.first }
        ))
    }

    /// Builds the PDFs of `documentIDs` and shares them in one share sheet whenever it is set.
    func quickPDFShare(documentIDs: Binding<[UUID]>) -> some View {
        modifier(QuickPDFShareModifier(documentIDs: documentIDs))
    }
}
