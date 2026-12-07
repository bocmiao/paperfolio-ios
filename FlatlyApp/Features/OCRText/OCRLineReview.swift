import SwiftUI
import FlatlyCore

/// Correct the text while its measured rectangle stays anchored to the processed image.
struct OCRLineReview: View {
    let page: ScanPage
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [OCRLine]
    @State private var selection = 0
    @State private var baseline: Data?
    @State private var conflict = false
    @State private var changed = false
    @FocusState private var editing: Bool

    init(page: ScanPage, result: OCRResult) {
        self.page = page
        _lines = State(initialValue: result.lines)
        _baseline = State(initialValue: page.ocrData)
    }

    var body: some View {
        VStack(spacing: 8) {
            if lines.indices.contains(selection) {
                GeometryReader { geo in
                    let ratio = CGFloat(max(1, page.widthPx)) / CGFloat(max(1, page.heightPx))
                    let width = min(geo.size.width, geo.size.height * ratio)
                    let height = width / ratio
                    let box = lines[selection].boundingBox.standardized
                    PageImageView(page: page, kind: .processed, maxDimension: 1600)
                        .frame(width: width, height: height)
                        .overlay(alignment: .topLeading) {
                            Rectangle().fill(Color.yellow.opacity(0.25))
                                .overlay { Rectangle().stroke(Color.orange, lineWidth: 2) }
                                .frame(width: max(1, box.width * width), height: max(1, box.height * height))
                                .offset(x: box.minX * width, y: (1 - box.maxY) * height)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(minHeight: 110, maxHeight: editing ? 160 : 310)
                HStack {
                    Button("上一行", systemImage: "chevron.up") { selection -= 1 }.disabled(selection == 0)
                    Spacer()
                    Text("\(selection + 1) / \(lines.count)").font(.subheadline.monospacedDigit())
                    Spacer()
                    Button("下一行", systemImage: "chevron.down") { selection += 1 }.disabled(selection + 1 >= lines.count)
                }.padding(.horizontal)
                TextField("校对这行文字", text: $lines[selection].text, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.roundedBorder).focused($editing).padding(.horizontal)
                List(lines.indices, id: \.self) { index in
                    Button {
                        selection = index
                        editing = false
                    } label: {
                        HStack {
                            Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text(lines[index].text.isEmpty ? "（空行）" : lines[index].text).lineLimit(2)
                            Spacer()
                            if index == selection { Image(systemName: "scope").accessibilityLabel("已定位") }
                        }
                    }.foregroundStyle(.primary)
                }.listStyle(.plain)
            }
        }
        .onChange(of: lines) { changed = true }
        .navigationTitle("第 \(page.index + 1) 页校对")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    guard page.ocrData == baseline, var result = page.ocr else { conflict = true; return }
                    result.lines = lines
                    result.manuallyReviewed = true
                    // A hand-corrected spreadsheet is an independent transcription; keep it.
                    services.store.updateOCR(page, result: result)
                    dismiss()
                }.disabled(!changed)
            }
        }
        .alert("页面已重新识别，请返回后再校对。", isPresented: $conflict) { Button("好") {} }
    }
}
