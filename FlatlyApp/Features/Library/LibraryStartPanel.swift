import SwiftUI

struct LibraryStartPanel: View {
    let scan: () -> Void
    let photos: () -> Void
    let files: () -> Void
    let bindPDF: () -> Void
    let backup: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Button(action: scan) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("拍摄文稿").font(.title.bold())
                            Text("自动裁边 · 连续拍摄").font(.subheadline)
                            Image(systemName: "arrow.right.circle.fill")
                                .font(.title2).padding(.top, 6).accessibilityHidden(true)
                        }
                        Spacer(minLength: 0)
                        PaperCaptureMark().frame(width: 90, height: 108).accessibilityHidden(true)
                    }
                    .padding(24).frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(.white)
                    .background(LinearGradient(colors: [Color(red: 0.04, green: 0.27, blue: 0.25),
                        Color(red: 0.08, green: 0.39, blue: 0.35)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 22))
                }.buttonStyle(.plain).accessibilityIdentifier("library.scanButton")

                VStack(spacing: 0) {
                    row("Import from Photos", "photo.on.rectangle", action: photos)
                        .accessibilityIdentifier("library.empty.importPhotos")
                    Divider().padding(.leading, 56)
                    row("Import from Files", "doc.badge.plus", action: files)
                        .accessibilityIdentifier("library.empty.importFiles")
                }.background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))

                VStack(alignment: .leading, spacing: 8) {
                    Text("资料工具").font(.headline).padding(.leading, 4)
                    VStack(spacing: 0) {
                        row("PDF 原件装订", "doc.on.doc", action: bindPDF)
                        Divider().padding(.leading, 56)
                        row("备份与恢复", "externaldrive", action: backup)
                    }.background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
                }
            }.padding().frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }.background(Color(.systemGroupedBackground))
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 28)
                Text(title).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }.padding(.horizontal, 15).padding(.vertical, 13).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct PaperCaptureMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.22)).rotationEffect(.degrees(-13)).offset(x: -7, y: 2)
            RoundedRectangle(cornerRadius: 6).fill(Color(red: 0.98, green: 0.97, blue: 0.91))
            VStack(alignment: .leading, spacing: 8) {
                Capsule().frame(width: 28, height: 5)
                Capsule().frame(width: 47, height: 3)
                Capsule().frame(width: 39, height: 3)
                Capsule().frame(width: 44, height: 3)
            }.foregroundStyle(Color(red: 0.18, green: 0.38, blue: 0.34))
            Capsule().fill(Color(red: 0.91, green: 0.54, blue: 0.33)).frame(height: 4).offset(y: 25)
        }.rotationEffect(.degrees(6))
    }
}
