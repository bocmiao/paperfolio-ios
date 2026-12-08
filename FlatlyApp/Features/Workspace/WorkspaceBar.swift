import SwiftUI

enum DocumentWorkspace: String, CaseIterable, Hashable {
    case studio, office, delivery

    var title: String {
        switch self {
        case .studio: "页面处理"
        case .office: "文字与表格"
        case .delivery: "整理交件"
        }
    }

    var symbol: String {
        switch self {
        case .studio: "slider.horizontal.3"
        case .office: "tablecells"
        case .delivery: "doc.on.clipboard"
        }
    }
}

struct WorkspaceBar: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let open: (DocumentWorkspace) -> Void

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            stackedButtons
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons(stacked: false) }
                    .fixedSize(horizontal: true, vertical: false)
                stackedButtons
            }
        }
    }

    private var stackedButtons: some View {
        VStack(alignment: .leading, spacing: 6) { buttons(stacked: true) }
    }

    @ViewBuilder private func buttons(stacked: Bool) -> some View {
        ForEach(DocumentWorkspace.allCases, id: \.self) { item in
            Button { open(item) } label: {
                Label(item.title, systemImage: item.symbol)
                    .font(.subheadline.weight(.medium))
                    .padding(.vertical, 6)
                    .padding(.horizontal, 9)
                    .frame(maxWidth: stacked ? .infinity : nil, minHeight: 44, alignment: .leading)
                    .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .accessibilityIdentifier("workspace." + item.rawValue)
        }
    }
}
