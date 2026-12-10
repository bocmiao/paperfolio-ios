import SwiftUI
import FlatlyCore

/// Picking is transactional. Only Done applies the newly chosen order.
struct CollagePagePicker: View {
    @Environment(DocumentStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var current: UUID
    @State private var pending: [CollagePageRef]
    private let isCard: Bool
    private let apply: ([CollagePageRef]) -> Void

    init(document: ScanDocument, draft: CollageDraft, apply: @escaping ([CollagePageRef]) -> Void) {
        _current = State(initialValue: document.id)
        _pending = State(initialValue: draft.visible)
        self.isCard = draft.mode == .idCard
        self.apply = apply
    }

    private var limit: Int { isCard ? 2 : CollageExporter.maxPages }
    private var valid: Bool { (isCard ? pending.count == 2 : !pending.isEmpty) && pending.allSatisfy { ref in
        store.document(id: ref.documentID)?.pages.contains(where: { $0.id == ref.id }) == true
    } }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Picker("选择文稿", selection: $current) {
                    ForEach(store.documents, id: \.id) { doc in
                        Text(verbatim: doc.title).tag(doc.id)
                    }
                }
                .pickerStyle(.menu).lineLimit(1)
                .accessibilityIdentifier("collage.sourceDocument")
                if pending.count >= limit {
                    Text("已选满。要换页，请先点上方缩略图移除已选页。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                HStack {
                    Text(isCard ? String(localized: "依次选择正面和反面") : String(localized: "按点选顺序排列"))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(pending.count)/\(limit)").monospacedDigit()
                    Button("清空") { pending = [] }
                        .disabled(pending.isEmpty)
                        .accessibilityIdentifier("collage.clearPages")
                }
                if !pending.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(pending.enumerated()), id: \.element.id) { index, ref in
                                Button {
                                    pending.removeAll { $0.id == ref.id }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(isCard ? (index == 0 ? String(localized: "正面") : String(localized: "反面")) : "\(index + 1)")
                                            .font(.caption.weight(.semibold))
                                        if let page = store.document(id: ref.documentID)?.pages.first(where: { $0.id == ref.id }) {
                                            PageImageView(page: page).frame(width: 36, height: 44)
                                        }
                                        Image(systemName: "xmark.circle.fill").font(.caption)
                                    }
                                    .padding(.horizontal, 7).padding(.vertical, 4)
                                    .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                                }
                                .accessibilityLabel(Text("移除第 \(index + 1) 张"))
                            }
                        }
                    }
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 172), spacing: 12)], spacing: 14) {
                        ForEach(store.document(id: current)?.orderedPages ?? [], id: \.id) { page in
                            choice(page)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(.horizontal)
            .background(Color.scanCanvas)
            .navigationTitle("选择页面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { apply(pending); dismiss() }.disabled(!valid)
                        .accessibilityIdentifier("collage.applyPages")
                }
            }
        }
    }

    private func choice(_ page: ScanPage) -> some View {
        let index = pending.firstIndex(where: { $0.id == page.id })
        return Button {
            if let index { pending.remove(at: index) }
            else if pending.count < limit { pending.append(CollagePageRef(documentID: current, id: page.id)) }
        } label: {
            VStack(spacing: 5) {
                Color(uiColor: .secondarySystemGroupedBackground)
                    .aspectRatio(0.78, contentMode: .fit)
                    .overlay { PageImageView(page: page).padding(6) }
                    .clipShape(RoundedRectangle(cornerRadius: 11))
                    .overlay { RoundedRectangle(cornerRadius: 11).stroke(index == nil ? Color.clear : .accentColor, lineWidth: 2) }
                    .overlay(alignment: .topTrailing) {
                        if let index {
                            Text("\(index + 1)").font(.caption.bold()).onAccentForeground()
                                .frame(width: 26, height: 26).background(Color.accentColor, in: Circle()).padding(5)
                        }
                    }
                Text("第 \(page.index + 1) 页").font(.caption)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("collage.pick.\(page.index + 1)")
        .accessibilityAddTraits(index != nil ? .isSelected : [])
        .disabled(index == nil && pending.count >= limit)
    }
}
