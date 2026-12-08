import SwiftUI
import FlatlyCore

/// First row of the export sheet: the document's first page, title and page count, so the user
/// sees what is being exported.
struct ExportDocumentHeader: View {
    let document: ScanDocument

    @ScaledMetric(relativeTo: .headline) private var thumbnailWidth: CGFloat = 56

    var body: some View {
        let quality = captureQualityLabel
        HStack(spacing: 14) {
            thumbnail
            VStack(alignment: .leading, spacing: 6) {
                Text(document.title)
                    .font(.headline)
                    .lineLimit(2)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        pageCount
                        if let quality {
                            Text("·").accessibilityHidden(true)
                            Text(quality)
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        pageCount
                        if let quality { Text(quality) }
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("export.header")
    }

    private var pageCount: Text { Text("\(document.pages.count) pages") }

    private var captureQualityLabel: LocalizedStringKey? {
        guard let first = document.pages.first?.recipe.captureQuality else { return nil }
        guard document.pages.dropFirst().allSatisfy({ $0.recipe.captureQuality == first }) else { return nil }
        switch first {
        case .compact: return "Compact scan quality"
        case .standard: return "Standard scan quality"
        case .detailed: return "High scan quality"
        }
    }

    private var thumbnail: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Color.clear
            .frame(width: thumbnailWidth, height: thumbnailWidth * 4 / 3)
            .overlay {
                if let first = document.orderedPages.first {
                    PageImageView(page: first)
                        .padding(3)
                } else {
                    Image(systemName: "doc")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                }
            }
            .background(Color(uiColor: .secondarySystemBackground))
            .clipShape(shape)
            .overlay(shape.strokeBorder(.separator, lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}
