import SwiftUI
import FlatlyCore

/// The live canvas uses the same slots as the full-resolution writer, including clipping limits.
/// Selection rings and controls are overlays and never enter the exported image.
struct CollageCanvas: View {
    let pages: [ScanPage]
    let sizes: [CGSize]
    let layout: CollageExporter.Layout
    @Binding var draft: CollageDraft
    /// SwiftUI resets these on cancellation as well as normal completion. Neither gesture
    /// retains a copy of the selection or restores another page's edits.
    @GestureState private var drag: Drag? = nil
    @GestureState private var pinch: Pinch? = nil
    private struct Drag: Sendable { let id: UUID; let translation: CGSize }
    private struct Pinch: Sendable { let id: UUID; let factor: CGFloat }

    var body: some View {
        GeometryReader { proxy in
            let ratio = min(proxy.size.width / layout.size.width, proxy.size.height / layout.size.height)
            let sheet = CGSize(width: layout.size.width * ratio, height: layout.size.height * ratio)
            let turns = draft.options(for: sizes).transforms.map(\.turns)
            ZStack(alignment: .topLeading) {
                Color.white
                ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                    if layout.slots.indices.contains(index), turns.indices.contains(index) {
                        tile(page, index: index, turns: turns[index], ratio: ratio, sheet: sheet)
                    }
                }
            }
            .frame(width: sheet.width, height: sheet.height)
            .clipped()
            .shadow(color: .black.opacity(0.15), radius: 9, y: 3)
            .position(x: proxy.size.width * 0.5, y: proxy.size.height * 0.5)
        }
        .coordinateSpace(name: "collage.canvas")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("collage.canvas")
    }

    @ViewBuilder
    private func tile(_ page: ScanPage, index: Int, turns: Int, ratio: CGFloat, sheet: CGSize) -> some View {
        let slot = liveFrame(for: page.id) ?? layout.slots[index]
        let w = slot.width * ratio, h = slot.height * ratio
        let sideways = !turns.isMultiple(of: 2)
        let active = (pinch?.id ?? drag?.id ?? draft.activeID) == page.id
        let image = PageImageView(page: page, kind: .processed, maxDimension: 900)
            .frame(width: sideways ? h : w, height: sideways ? w : h)
            .rotationEffect(.degrees(Double(turns) * 90))
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .overlay {
                if active {
                    Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("第 \(index + 1) 张"))
            .accessibilityIdentifier("collage.tile.\(index)")
            .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { draft.focused = page.id }
            .onTapGesture { draft.focused = page.id }
        Group {
            if draft.mode == .freeform {
                image.highPriorityGesture(moveGesture(page.id, sheet: sheet))
                    .simultaneousGesture(zoomGesture(page.id))
            } else {
                image
            }
        }
        .position(x: slot.midX * ratio, y: slot.midY * ratio)
    }

    private func liveFrame(for id: UUID) -> CGRect? {
        guard drag?.id == id || pinch?.id == id else { return nil }
        let delta = drag?.id == id ? drag?.translation ?? .zero : .zero
        let factor = pinch?.id == id ? pinch?.factor ?? 1 : 1
        return draft.placement(for: id, sizes: sizes, translation: delta, magnification: factor)?.frame
    }

    private func moveGesture(_ id: UUID, sheet: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("collage.canvas"))
            .updating($drag) { value, state, _ in
                state = Drag(id: id, translation: CGSize(width: value.translation.width / max(1, sheet.width),
                                                        height: value.translation.height / max(1, sheet.height)))
            }
            .onEnded { value in
                let delta = CGSize(width: value.translation.width / max(1, sheet.width),
                                   height: value.translation.height / max(1, sheet.height))
                draft.commitPlacement(for: id, sizes: sizes, translation: delta)
            }
    }

    private func zoomGesture(_ id: UUID) -> some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in
                state = Pinch(id: id, factor: value.magnification)
            }
            .onEnded { value in
                draft.commitPlacement(for: id, sizes: sizes, magnification: value.magnification)
            }
    }
}

struct CollageFullPreview: View {
    let input: CollageInput
    let layout: CollageExporter.Layout
    @Environment(\.dismiss) private var dismiss
    @State private var image: CGImage?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    AdjustmentZoomPreview(image: image)
                } else if let errorMessage {
                    ContentUnavailableView("无法预览拼图", systemImage: "exclamationmark.triangle",
                                           description: Text(errorMessage))
                } else {
                    ProgressView("正在生成预览")
                }
            }
            .navigationTitle("拼图预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("collage.closePreview")
                }
            }
        }
        .task {
            do { image = try await input.preview(layout) }
            catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
        }
    }
}
