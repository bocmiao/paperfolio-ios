import SwiftUI

/// Edit-mode list of pages: drag handles to reorder, swipe or tap the minus button to delete.
struct PageReorderList: View {
    let pages: [ScanPage]
    let onMove: (IndexSet, Int) -> Void
    let onDelete: ([ScanPage]) -> Void

    @ScaledMetric(relativeTo: .body) private var thumbnailHeight: CGFloat = 72
    @State private var previewPage: ScanPage?
    @State private var previewScale: CGFloat = 1

    var body: some View {
        List {
            ForEach(Array(pages.enumerated()), id: \.element.id) { offset, page in
                Button {
                    previewScale = 1
                    previewPage = page
                } label: {
                    HStack(spacing: 16) {
                        PageImageView(page: page)
                            .frame(width: thumbnailHeight * 0.75, height: thumbnailHeight)
                            .accessibilityHidden(true)
                        Text("Page \(offset + 1)")
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityHint("查看此页大图")
                .accessibilityIdentifier("document.pageRow.\(offset + 1)")
            }
            .onMove(perform: onMove)
            .onDelete { offsets in
                onDelete(offsets.map { pages[$0] })
            }
        }
        .environment(\.editMode, .constant(.active))
        .accessibilityIdentifier("document.pageList")
        .sheet(item: $previewPage) { page in
            NavigationStack {
                ZoomablePageView(page: page, scale: $previewScale)
                    .navigationTitle(Text("Page \(page.index + 1)"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { previewPage = nil }
                                .accessibilityIdentifier("document.dismissReorderPreview")
                        }
                    }
            }
        }
    }
}
