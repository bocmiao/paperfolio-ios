import SwiftUI
import FlatlyCore

/// Use the same staging, total-size limit and review flow for one or many PDFs.
struct QuickPDFShareModifier: ViewModifier {
    @Binding var documentIDs: [UUID]
    @Environment(AppServices.self) private var services
    @State private var selection: Selection?

    private struct Selection: Identifiable {
        let id = UUID()
        let document: ScanDocument
        let ids: [UUID]
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: $selection) { chosen in
                ExportSheet(document: chosen.document, initialFormat: .pdf, quickDocumentIDs: chosen.ids)
            }
            .onChange(of: documentIDs) { _, ids in
                guard !ids.isEmpty else { return }
                documentIDs = []
                let available = ids.compactMap { services.store.document(id: $0) }.filter { !$0.pages.isEmpty }
                guard let first = available.first else { return }
                selection = Selection(document: first, ids: available.map(\.id))
            }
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
