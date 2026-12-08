import SwiftUI
import FlatlyCore

struct DocumentTagEditor: View {
    let document: ScanDocument
    @Environment(DocumentStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft: [String]
    @State private var input = ""

    init(document: ScanDocument) {
        self.document = document
        _draft = State(initialValue: document.tags)
    }

    var body: some View {
        List {
            Section("文稿标签") {
                ForEach(draft, id: \.self) { tag in
                    Button { draft.removeAll { $0 == tag } } label: {
                        HStack { Text(tag).foregroundStyle(.primary); Spacer(); Image(systemName: "minus.circle") }
                    }
                    .accessibilityLabel("移除标签 \(tag)")
                }
                HStack {
                    TextField("输入标签，可用逗号分隔", text: $input).onSubmit { addInput() }
                    Button("添加", action: addInput).disabled(DocumentTags.parse(input).isEmpty)
                }
            }
            let active = Set(draft.map(DocumentTags.key))
            let suggestions = store.libraryTags.filter { !active.contains(DocumentTags.key($0)) }
            if !suggestions.isEmpty {
                Section("资料库已有标签") {
                    ForEach(suggestions, id: \.self) { tag in
                        Button { draft.append(tag) } label: { Label(tag, systemImage: "plus") }
                    }
                }
            }
        }
        .navigationTitle("编辑标签")
        .toolbar { ToolbarItem(placement: .confirmationAction) {
            Button("保存") { store.setTags(draft + DocumentTags.parse(input), on: document); dismiss() }
        } }
    }

    private func addInput() {
        draft = DocumentTags.unique(draft + DocumentTags.parse(input))
        input = ""
    }
}
