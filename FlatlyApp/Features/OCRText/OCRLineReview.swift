import Foundation
#if canImport(FlatlyCore)
import FlatlyCore
#endif

/// Keep independently edited table cells when saving text. A new recognition or conflicting
/// correction must never silently replace the draft on screen.
enum OCRReviewEdits {
    static func applyingText(_ lines: [OCRLine], original: OCRResult, current: OCRResult?) -> OCRResult? {
        guard var current, current.recognitionFailed != true, current.lines == original.lines else { return nil }
        current.lines = lines
        current.manuallyReviewed = true
        return current
    }

    static func applyingTable(_ cells: [[String]], original: OCRResult, current: OCRResult?) -> OCRResult? {
        guard var current, current.recognitionFailed != true, current.lines == original.lines,
              current.tableOverride == original.tableOverride else { return nil }
        current.tableOverride = cells
        return current
    }
}

#if canImport(UIKit)
import SwiftUI
import UIKit

struct ReviewExitControls: ViewModifier {
    let changed: Bool
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var leaving = false
    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(changed)
            .toolbar {
                if changed {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("返回", systemImage: "chevron.left") { leaving = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).disabled(!changed)
                        .accessibilityIdentifier("review.save")
                }
            }
            .confirmationDialog("校对内容尚未保存", isPresented: $leaving, titleVisibility: .visible) {
                Button("保存并返回", action: save)
                Button("放弃本页修改", role: .destructive) { dismiss() }
                Button("继续校对", role: .cancel) {}
            }
    }
}

struct OCRLineReview: View {
    let page: ScanPage
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var original: OCRResult
    @State private var lines: [OCRLine]
    @State private var selection = 0
    @State private var conflict = false
    @State private var measuredAspect: CGFloat?
    @FocusState private var editing: Bool

    init(page: ScanPage, result: OCRResult) {
        self.page = page
        _original = State(initialValue: result)
        _lines = State(initialValue: result.lines)
    }

    var body: some View {
        List {
            if lines.indices.contains(selection) {
                Section {
                    GeometryReader { geo in
                        let ratio = page.widthPx > 0 && page.heightPx > 0
                            ? CGFloat(page.widthPx) / CGFloat(page.heightPx) : (measuredAspect ?? 210 / 297)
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
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(height: editing ? 115 : 185)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("原图已定位到第 \(selection + 1) 行")
                    HStack {
                        Button { selection -= 1 } label: {
                            Image(systemName: "chevron.up").frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("上一行").disabled(selection == 0)
                        Spacer()
                        Text("第 \(selection + 1) / \(lines.count) 行").monospacedDigit()
                        Spacer()
                        Button { selection += 1 } label: {
                            Image(systemName: "chevron.down").frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("下一行").disabled(selection + 1 >= lines.count)
                    }.buttonStyle(.borderless)
                    TextField("本行文字", text: $lines[selection].text, axis: .vertical)
                        .lineLimit(1...5).focused($editing)
                        .accessibilityLabel("第 \(selection + 1) 行文字")
                        .accessibilityIdentifier("review.lineText")
                    Menu("调整本行阅读顺序", systemImage: "arrow.up.arrow.down") {
                        Button("上移一行") { move(-1) }.disabled(selection == 0)
                        Button("下移一行") { move(1) }.disabled(selection + 1 >= lines.count)
                    }.disabled(lines.count < 2)
                }
                Section("本页文字") {
                    ForEach(lines.indices, id: \.self) { index in
                        Button {
                            selection = index
                            editing = false
                        } label: {
                            HStack {
                                Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                Text(lines[index].text.isEmpty ? "（空行）" : lines[index].text).lineLimit(2)
                                Spacer()
                                if index == selection { Image(systemName: "scope").accessibilityHidden(true) }
                            }
                        }.foregroundStyle(.primary)
                            .accessibilityAddTraits(index == selection ? .isSelected : [])
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("第 \(page.index + 1) 页校对")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(ReviewExitControls(changed: lines != original.lines, save: save))
        .alert("无法保存本页校对", isPresented: $conflict) { Button("好") {} } message: {
            Text("页面已更新或移除。可先拷贝修改后的文字，再返回检查最新原稿。")
        }
        .task(id: page.id) {
            if page.widthPx <= 0 || page.heightPx <= 0,
               let image = try? await services.processor.loadImage(pageID: page.id, kind: .processed, maxDimension: 600),
               image.height > 0 {
                measuredAspect = CGFloat(image.width) / CGFloat(image.height)
            }
        }
    }

    private func move(_ step: Int) {
        let next = selection + step
        guard lines.indices.contains(next) else { return }
        lines.swapAt(selection, next)
        selection = next
    }

    private func save() {
        guard let current = services.store.page(id: page.id), current.document?.deletedAt == nil,
              !services.assembler.isRendering(pageID: current.id),
              let update = OCRReviewEdits.applyingText(lines, original: original, current: current.ocr) else {
            conflict = true
            return
        }
        services.store.updateOCR(current, result: update)
        UIAccessibility.post(notification: .announcement, argument: "已保存第 \(current.index + 1) 页文字")
        dismiss()
    }
}
#endif
