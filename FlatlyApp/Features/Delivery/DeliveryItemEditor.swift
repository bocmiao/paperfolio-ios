import SwiftUI
import FlatlyCore

struct DeliveryItemEditor: View {
    @Binding var draft: DeliveryDraft
    let itemID: UUID
    let pages: [ScanPage]

    private var index: Int? { draft.items.firstIndex { $0.id == itemID } }

    var body: some View {
        Form {
            if let i = index {
                let item = draft.items[i]
                Section("材料要求") {
                    TextField("材料名称", text: $draft.items[i].name)
                    Toggle("必交", isOn: $draft.items[i].required)
                    Picker("版式", selection: $draft.items[i].layout) {
                        ForEach(DeliveryLayout.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
                if item.layout == .identityCard {
                    Section {
                        Text("先把证件裁到四条边。第一张为正面，第二张为背面，排在同一张 A4 上。适用于 85.60 × 53.98 毫米的卡片；打印请选择实际尺寸或 100%。")
                    }
                }
                Section("交付次序") {
                    if item.pages.isEmpty { Text("尚未分配页面").foregroundStyle(.secondary) }
                    ForEach(item.pages, id: \.self) { id in
                        if let page = pages.first(where: { $0.id == id }) {
                            HStack {
                                PageImageView(page: page).frame(width: 38, height: 48)
                                Text("原件第 \(page.index + 1) 页")
                                Spacer()
                                Menu {
                                    Button("上移", systemImage: "arrow.up") { shift(id, -1) }.disabled(item.pages.first == id)
                                    Button("下移", systemImage: "arrow.down") { shift(id, 1) }.disabled(item.pages.last == id)
                                    Button("取消分配", systemImage: "minus.circle", role: .destructive) { draft.assign(id, to: nil) }
                                } label: {
                                    Image(systemName: "ellipsis.circle").padding(7).accessibilityLabel("调整第 \(page.index + 1) 页")
                                }
                            }
                        }
                    }
                    .onMove { offsets, destination in
                        guard let i = index else { return }
                        draft.items[i].pages.move(fromOffsets: offsets, toOffset: destination)
                    }
                }
                Section("可分配页面") {
                    let others = pages.filter { !item.pages.contains($0.id) }
                    if others.isEmpty { Text("全部页面已在本项中").foregroundStyle(.secondary) }
                    ForEach(others, id: \.id) { page in
                        Button {
                            draft.assign(page.id, to: itemID)
                        } label: {
                            HStack {
                                PageImageView(page: page).frame(width: 38, height: 48)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("原件第 \(page.index + 1) 页").foregroundStyle(.primary)
                                    if let previous = draft.items.first(where: { $0.pages.contains(page.id) }) {
                                        Text("从「\(previous.name)」移入").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "plus.circle")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("编排材料")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
    }

    private func shift(_ id: UUID, _ offset: Int) {
        guard let i = index, let position = draft.items[i].pages.firstIndex(of: id),
              draft.items[i].pages.indices.contains(position + offset) else { return }
        draft.items[i].pages.swapAt(position, position + offset)
    }
}
