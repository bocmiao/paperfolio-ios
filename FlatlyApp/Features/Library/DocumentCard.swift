import SwiftUI
import FlatlyCore

/// A library row always opens the document workspace. The separate resume card opens its first page.
struct DocumentCard: View {
    let document: ScanDocument
    let date: Date
    var folderName: String?
    var selectionState: Bool?
    var selectionNumber: Int?
    var onToggleSelection: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if let selected = selectionState {
                Button(action: onToggleSelection) { row }
                    .accessibilityAddTraits(selected ? .isSelected : [])
            } else {
                NavigationLink(value: document.id) { row }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: document.title))
        .accessibilityValue(accessibilityValue)
        .accessibilityIdentifier("library.documentCard")
    }

    private var row: some View {
        HStack(alignment: .center, spacing: 13) {
            LibraryThumbnail(document: document)
                .padding(6)
                .frame(width: 47, height: 54)
                .background(Color.accentColor.opacity(0.075), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: document.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(verbatim: LibraryDocumentCaption(date: date, pages: document.pages.count).text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let folderName {
                    Label { Text(verbatim: folderName) } icon: { Image(systemName: "folder") }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let selected = selectionState {
                Image(systemName: selected ? Self.selectedSymbol(selectionNumber) : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private var accessibilityValue: Text {
        let relativeDate = date.formatted(.relative(presentation: .named))
        var parts = [String(localized: "\(relativeDate), \(document.pages.count) pages")]
        if let folderName { parts.append(String(localized: "in folder \(folderName)")) }
        if let selectionNumber { parts.append(String(localized: "number \(selectionNumber) in the selection")) }
        return Text(verbatim: parts.joined(separator: ", "))
    }

    static func selectedSymbol(_ number: Int?) -> String {
        if let number, (1...50).contains(number) { return "\(number).circle.fill" }
        return "checkmark.circle.fill"
    }
}

struct LibraryResumeCard: View {
    let document: ScanDocument
    let open: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 9) {
                    Label {
                        if document.pages.isEmpty { Text("Document Details") } else { Text("Continue Editing") }
                    } icon: {
                        Image(systemName: document.pages.isEmpty ? "doc" : "clock.arrow.circlepath")
                    }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.tint)
                    Text(verbatim: document.title)
                        .font(.title2.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    Text(verbatim: LibraryDocumentCaption(date: document.modifiedAt, pages: document.pages.count).text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

                if !dynamicTypeSize.isAccessibilitySize {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(uiColor: .secondarySystemGroupedBackground))
                            .rotationEffect(.degrees(-9))
                            .offset(x: -4, y: 2)
                        LibraryThumbnail(document: document)
                            .padding(4)
                            .background(.white, in: RoundedRectangle(cornerRadius: 3))
                            .shadow(color: .black.opacity(0.15), radius: 3, y: 2)
                            .rotationEffect(.degrees(5))
                    }
                    .frame(width: 66, height: 88)
                    .padding(.horizontal, 5)
                    .accessibilityHidden(true)
                }
                Image(systemName: "arrow.up.right")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            .padding(19)
            .frame(maxWidth: .infinity, minHeight: 135, alignment: .leading)
            .background(Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.09),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: document.title))
        .accessibilityValue(Text(verbatim: LibraryDocumentCaption(date: document.modifiedAt, pages: document.pages.count).text))
        .accessibilityHint(document.pages.isEmpty ? Text("Opens the document details") : Text("Continues editing the first page"))
        .accessibilityIdentifier("library.recentCard")
    }
}

private struct LibraryThumbnail: View {
    let document: ScanDocument

    var body: some View {
        if let page = document.pages.min(by: { $0.index < $1.index }) {
            PageImageView(page: page)
        } else {
            Image(systemName: "doc.text")
                .font(.title2)
                .foregroundStyle(.tint)
        }
    }
}

private struct LibraryDocumentCaption {
    let date: Date
    let pages: Int

    var text: String {
        let dateText = date.formatted(.relative(presentation: .named))
        let pageCount = String(localized: "\(pages) pages")
        return "\(dateText) · \(pageCount)"
    }
}
