import SwiftUI

/// All interactive marks are expressed relative to the visible image, excluding its letterbox.
struct StudioCanvas: View {
    let image: CGImage
    let mode: StudioMode
    let seam: Double
    let showSeam: Bool
    let rightFirst: Bool
    let regions: [CGRect]
    let before: Bool
    let moveSeam: (Double) -> Void
    let addRegion: (CGRect) -> Void
    @State private var draft: CGRect?

    var body: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / CGFloat(image.width), geometry.size.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                if !before {
                    if mode == .book && showSeam {
                        HStack {
                            orderMarker(rightFirst ? 2 : 1)
                            Spacer()
                            orderMarker(rightFirst ? 1 : 2)
                        }
                        .padding(5)
                        .frame(width: size.width, height: size.height, alignment: .bottom)
                        .allowsHitTesting(false)
                        ZStack {
                            Rectangle().fill(.orange).frame(width: 2)
                            Image(systemName: "arrow.left.and.right")
                                .font(.caption.bold()).foregroundStyle(.black)
                                .padding(6).background(.orange, in: Capsule())
                        }
                        .frame(width: 44, height: size.height)
                        .contentShape(Rectangle())
                        .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("studio.bookPage"))
                            .onChanged { value in
                                guard size.width > 0 else { return }
                                moveSeam(Double(min(0.9, max(0.1, value.location.x / size.width))))
                            })
                        .position(x: size.width * CGFloat(seam), y: size.height / 2)
                        .accessibilityHidden(true) // The labelled slider exposes the same position.
                    }
                    if mode == .worksheet || mode == .redact {
                        ForEach(Array(regions.enumerated()), id: \.offset) { _, region in
                            mark(region, size: size)
                        }
                        if let draft {
                            mark(draft, size: size)
                        }
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 2)
                                .onChanged { value in
                                    draft = unitRect(value.startLocation, value.location, size: size)
                                }
                                .onEnded { value in
                                    let rect = unitRect(value.startLocation, value.location, size: size)
                                    draft = nil
                                    if rect.width > 0 && rect.height > 0 { addRegion(rect) }
                                })
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .coordinateSpace(name: "studio.bookPage")
            .clipped()
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
    }

    private func orderMarker(_ number: Int) -> some View {
        Text(verbatim: String(number)).font(.caption2.bold()).monospacedDigit()
            .foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 2)
            .background(.black.opacity(0.78), in: Capsule()).accessibilityHidden(true)
    }

    private func mark(_ rect: CGRect, size: CGSize) -> some View {
        Rectangle().fill(mode == .redact ? Color.black : Color.white)
            .frame(width: rect.width * size.width, height: rect.height * size.height)
            .offset(x: rect.minX * size.width, y: rect.minY * size.height)
            .allowsHitTesting(false)
    }

    private func unitRect(_ start: CGPoint, _ end: CGPoint, size: CGSize) -> CGRect {
        guard size.width > 0 && size.height > 0 else { return .zero }
        let x0 = min(1, max(0, start.x / size.width))
        let x1 = min(1, max(0, end.x / size.width))
        let y0 = min(1, max(0, start.y / size.height))
        let y1 = min(1, max(0, end.y / size.height))
        return CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
    }
}
