import SwiftUI

struct LibraryStartPanel: View {
    let photos: () -> Void
    let files: () -> Void
    let bindPDF: () -> Void
    let backup: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 9) {
                Image(systemName: "doc.viewfinder")
                    .font(.title)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("No Documents Yet")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Scan a page or import photos and files.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 20))

            VStack(spacing: 0) {
                row("Import from Photos", "photo.on.rectangle", action: photos)
                    .accessibilityIdentifier("library.empty.importPhotos")
                Divider().padding(.leading, 56)
                row("Import from Files", "doc.badge.plus", action: files)
                    .accessibilityIdentifier("library.empty.importFiles")
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))

            VStack(alignment: .leading, spacing: 8) {
                Text("Document Tools").font(.headline).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    row("Assemble Original PDFs", "doc.on.doc", action: bindPDF)
                        .accessibilityIdentifier("library.empty.pdfDesk")
                    Divider().padding(.leading, 56)
                    row("Backup and Restore", "externaldrive", action: backup)
                        .accessibilityIdentifier("library.empty.backup")
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(.tint).frame(width: 28).accessibilityHidden(true)
                Text(title).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 15).padding(.vertical, 13).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
