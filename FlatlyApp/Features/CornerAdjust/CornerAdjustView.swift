import SwiftUI
import CoreGraphics
import FlatlyCore

/// Full-screen editor showing `image` with four draggable corner handles (pre-filled from `quad`),
/// edge midpoint handles that move a whole edge, and a magnifier loupe while dragging. `quad` uses
/// FlatlyCore's normalised bottom-left-origin coordinates.
///
/// The view embeds its own `NavigationStack` (navigation bar: Cancel and Done; a one-line
/// instruction above a captioned bottom control row: Reset, Full Page and, in batch review,
/// "Use All"), so present it modally
/// (`.sheet` / `.fullScreenCover`) or as a whole screen — do not push it onto another navigation
/// stack. It always uses the dark appearance (white title and status bar on the black canvas,
/// bright accent outline); everything outside the outline is dimmed so the page keeps its colour.
/// Optional step indicator / hint banner: `.cornerAdjustCaption(step:hint:)`.
/// When `onConfirmAll` is set (batch review), "Use All" passes the current outline like Done and
/// lets the caller accept the remaining pages without review. When `onDiscard` is set (batch
/// review), the row starts with "Delete Page", which drops this page and shows the next one.
struct CornerAdjustView: View {
    let image: CGImage
    let initialQuad: Quadrilateral
    let onConfirm: (Quadrilateral) -> Void
    let onCancel: () -> Void
    let onConfirmAll: ((Quadrilateral) -> Void)?
    let onDiscard: (() -> Void)?

    @State private var quad: Quadrilateral
    @Environment(\.cornerAdjustCaption) private var caption

    init(
        image: CGImage,
        quad: Quadrilateral,
        onConfirm: @escaping (Quadrilateral) -> Void,
        onCancel: @escaping () -> Void,
        onConfirmAll: ((Quadrilateral) -> Void)? = nil,
        onDiscard: (() -> Void)? = nil
    ) {
        self.image = image
        self.initialQuad = quad
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        self.onConfirmAll = onConfirmAll
        self.onDiscard = onDiscard
        _quad = State(initialValue: quad)
    }

    var body: some View {
        NavigationStack {
            CornerAdjustCanvas(image: image, quad: $quad)
                .background(Color.black.ignoresSafeArea())
                .overlay(alignment: .top) { banners }
                .safeAreaInset(edge: .bottom, spacing: 0) { bottomControls }
                .navigationTitle(Text("Adjust Edges"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbarContent }
                .toolbarBackground(.visible, for: .navigationBar)
        }
        // Black canvas: white title and status bar, dark glass, the bright dark-mode accent.
        .preferredColorScheme(.dark)
        // Dragging the top handles must never swipe-dismiss a hosting sheet.
        .interactiveDismissDisabled()
    }

    // MARK: Banners

    private var banners: some View {
        VStack(spacing: 8) {
            if let hint = caption.hint {
                banner(Text(hint), systemImage: "viewfinder")
                    .accessibilityIdentifier("corner.hint")
            }
            if !quad.isValidCrop {
                banner(Text("边界交叉或过窄，请调整裁边点。"), systemImage: "exclamationmark.triangle.fill")
                    .accessibilityIdentifier("corner.invalidShape")
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.2), value: quad.isValidCrop)
    }

    private func banner(_ text: Text, systemImage: String) -> some View {
        Label { text } icon: { Image(systemName: systemImage) }
            .font(.footnote)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .transition(.opacity)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", action: onCancel)
                .accessibilityIdentifier("corner.cancel")
        }
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                Text("Adjust Edges").font(.headline)
                if let step = caption.step {
                    Text(step).font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("corner.title")
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { onConfirm(quad) }
                .disabled(!quad.isValidCrop)
                .accessibilityHint(Text("Uses the outlined area as the page."))
                .accessibilityIdentifier("corner.done")
        }
    }

    // MARK: Bottom controls

    /// A one-line instruction (always shown, also under the "No document detected" banner: this is
    /// the general how-to, the banner the warning), then captioned secondary controls, each taking
    /// an equal share of the width (like the page editor's tool bar). Bottom-bar toolbar items would
    /// render icon-only on iOS 26.
    private var bottomControls: some View {
        VStack(spacing: 4) {
            instruction
            controlRow
        }
        .padding(.vertical, 4)
    }

    /// Tells this tool apart from Crop, whose handles look alike.
    private var instruction: some View {
        Text("Drag the handles to the edges of the paper to straighten the page.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            // Same cap as the tool bar below, so accessibility sizes can't eat the canvas.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityIdentifier("corner.instruction")
    }

    private var controlRow: some View {
        HStack(spacing: 0) {
            if let onDiscard {
                Button(role: .destructive) {
                    onDiscard()
                } label: {
                    Label("Delete Page", systemImage: "trash")
                }
                .accessibilityHint(Text("Removes this page from the scan and shows the next one."))
                .accessibilityIdentifier("corner.deletePage")
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) { quad = initialQuad }
            } label: {
                Label("Reset", systemImage: "arrow.counterclockwise")
            }
            .disabled(quad == initialQuad)
            .accessibilityHint(Text("Restores the detected corners."))
            .accessibilityIdentifier("corner.reset")

            if let onConfirmAll {
                Button {
                    onConfirmAll(quad)
                } label: {
                    Label("Use All", systemImage: "checkmark.circle")
                }
                .fontWeight(.semibold)
                .disabled(!quad.isValidCrop)
                .accessibilityHint(Text("Uses this outline and the detected edges for every remaining page."))
                .accessibilityIdentifier("corner.useAll")
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) { quad = .fullFrame }
            } label: {
                Label("Full Page", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .disabled(quad == .fullFrame)
            .accessibilityHint(Text("Uses the whole image."))
            .accessibilityIdentifier("corner.fullPage")
        }
        .labelStyle(.toolbarCaption)
        .padding(.horizontal, 8)
    }
}

/// A draggable outline on the original source, shared by both review screens.
struct CornerAdjustCanvas: View {
    let image: CGImage
    @Binding var quad: Quadrilateral
    @State private var drag: DragState?
    @GestureState private var gestureActive = false
    @State private var selectedPoint: QuadHandle?
    @State private var placingPoint = false

    private struct DragState: Equatable {
        let handle: QuadHandle
        let startQuad: Quadrilateral
    }

    private static let canvasSpace = "cornerAdjust.canvas"
    /// Padding around the image so handles on the image border stay fully touchable.
    private static let canvasInset: CGFloat = 28
    /// Normalised step for VoiceOver nudge actions.
    private static let nudgeStep: CGFloat = 0.01

    // MARK: Canvas

    var body: some View {
        GeometryReader { area in
            // In a landscape phone's short review pane, give the image the full height.
            let side = area.size.height < 265 && area.size.width > area.size.height * 1.35
            let layout = side ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                surface
                if side {
                    ScrollView(.vertical) {
                        VStack(spacing: 0) { tools(compact: true) }
                    }
                    .frame(width: 48)
                } else {
                    HStack(spacing: 0) { tools(compact: false) }
                        .frame(maxWidth: 520, minHeight: 44)
                        .padding(.horizontal, 4)
                }
            }
        }
        .onChange(of: gestureActive) { _, active in
            // An interrupted gesture (for example, backgrounding) can skip onEnded.
            if !active { drag = nil }
        }
        .onChange(of: quad) { _, updated in
            if let selectedPoint, !updated.extraHandles.contains(selectedPoint) { self.selectedPoint = nil }
            placingPoint = false
        }
    }

    private var surface: some View {
        GeometryReader { geo in
            let bounds = CGRect(origin: .zero, size: geo.size).insetBy(dx: Self.canvasInset, dy: Self.canvasInset)
            let fit = FittedImageRect(imageSize: CGSize(width: image.width, height: image.height), in: bounds)
            ZStack {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: fit.rect.width, height: fit.rect.height)
                    .position(x: fit.rect.midX, y: fit.rect.midY)
                    .accessibilityHidden(true)

                QuadDimmingShape(quad: quad)
                    .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                    .overlay(QuadOverlayShape(quad: quad).stroke(outlineColor, style: StrokeStyle(lineWidth: 2, lineJoin: .round)))
                    .overlay(SpreadGuideShape(quad: quad).stroke(.yellow, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                    .frame(width: fit.rect.width, height: fit.rect.height)
                    .position(x: fit.rect.midX, y: fit.rect.midY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                if placingPoint {
                    ForEach(quad.availableSegments) { part in
                        insertionButton(part, fit: fit)
                    }
                } else {
                    ForEach(visibleEdges(in: fit), id: \.self) { edge in
                        let anchor = fit.viewPoint(QuadHandle.edge(edge).point(in: quad))
                        let grip = gripPosition(edge, fit: fit)
                        if grip != anchor {
                            Path { path in
                                path.move(to: anchor)
                                path.addLine(to: grip)
                            }
                            .stroke(.white, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                        handleView(.edge(edge), fit: fit)
                    }
                    ForEach(quad.extraHandles, id: \.self) { point in
                        handleView(point, fit: fit)
                    }
                    ForEach(QuadCorner.allCases, id: \.self) { corner in
                        handleView(.corner(corner), fit: fit)
                    }
                }

                if let drag {
                    let normalised = drag.handle.point(in: quad)
                    let diameter = MagnifierLoupe.diameter(in: geo.size)
                    MagnifierLoupe(image: image, displayedSize: fit.rect.size, focus: fit.localPoint(normalised),
                                   quad: quad, diameter: diameter)
                        .position(MagnifierLoupe.center(for: fit.viewPoint(normalised), in: geo.size, diameter: diameter))
                        .transition(.opacity.combined(with: .scale(scale: 0.6)))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .coordinateSpace(.named(Self.canvasSpace))
            .animation(.easeOut(duration: 0.15), value: drag == nil)
            .sensoryFeedback(.selection, trigger: drag?.handle) { _, new in new != nil }
        }
    }

    private func handleView(_ handle: QuadHandle, fit: FittedImageRect) -> some View {
        let point = handle.point(in: quad)
        return CornerHandle(style: handle.style, isActive: drag?.handle == handle || selectedPoint == handle,
                            angle: edgeAngle(handle, fit: fit))
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.canvasSpace))
                    .updating($gestureActive) { _, active, _ in active = true }
                    .onChanged { value in
                        let start: Quadrilateral
                        if let drag, drag.handle == handle {
                            start = drag.startQuad
                        } else {
                            guard drag == nil else { return }
                            start = quad
                            selectedPoint = handle.isExtra ? handle : nil
                            drag = DragState(handle: handle, startQuad: quad)
                        }
                        let moved = start.moving(handle, by: fit.normalisedDelta(value.translation))
                        // Keep a control point on its own segment instead of crossing its neighbour.
                        if !handle.isExtra || moved.isValidCrop || !start.isValidCrop { quad = moved }
                    }
                    .onEnded { _ in if drag?.handle == handle { drag = nil } }
            )
            .accessibilityElement()
            .accessibilityLabel(Text(handle.accessibilityLabel))
            .accessibilityValue(Text("\(percent(point.x)) percent from left, \(percent(1 - point.y)) percent from top"))
            .accessibilityHint(Text("Drag to adjust the document outline, or use the actions to move it."))
            .accessibilityIdentifier(handle.accessibilityIdentifier)
            .accessibilityAddTraits(selectedPoint == handle ? .isSelected : [])
            .accessibilityActions {
                if handle.isExtra {
                    Button("删除点") { remove(handle) }
                }
                Button("Move up") { nudge(handle, dx: 0, dy: Self.nudgeStep) }
                Button("Move down") { nudge(handle, dx: 0, dy: -Self.nudgeStep) }
                Button("Move left") { nudge(handle, dx: -Self.nudgeStep, dy: 0) }
                Button("Move right") { nudge(handle, dx: Self.nudgeStep, dy: 0) }
            }
            .position(position(handle, fit: fit))
    }

    private func position(_ handle: QuadHandle, fit: FittedImageRect) -> CGPoint {
        if case .edge(let edge) = handle { return gripPosition(edge, fit: fit) }
        return fit.viewPoint(handle.point(in: quad))
    }

    /// Keep the whole-edge grip reachable even after subdividing a short edge.
    /// A leader connects an offset grip to the true point shown in the loupe.
    private func gripPosition(_ edge: QuadEdge, fit: FittedImageRect) -> CGPoint {
        let part = quad.gripSegment(on: edge)
        return fit.gripPosition(for: part, hasExtraPoints: !quad.points(onEdge: edge.rawValue).isEmpty)
    }

    /// Preserve the original four-corner visibility rule when extra points are added.
    private func visibleEdges(in fit: FittedImageRect) -> [QuadEdge] {
        QuadEdge.allCases.filter { edge in
            // Never remove the handle being dragged, or its gesture would be cancelled mid-drag.
            if drag?.handle == .edge(edge) { return true }
            let (a, b) = edge.corners
            let p = fit.viewPoint(quad[a]), q = fit.viewPoint(quad[b])
            return hypot(q.x - p.x, q.y - p.y) > CornerHandle.hitSize * 2.5
        }
    }

    private func edgeAngle(_ handle: QuadHandle, fit: FittedImageRect) -> Angle {
        guard case .edge(let edge) = handle else { return .zero }
        let part = quad.gripSegment(on: edge)
        let p = fit.viewPoint(part.start), q = fit.viewPoint(part.end)
        return .radians(atan2(q.y - p.y, q.x - p.x))
    }

    private func nudge(_ handle: QuadHandle, dx: CGFloat, dy: CGFloat) {
        let moved = quad.moving(handle, by: CGVector(dx: dx, dy: dy))
        if !handle.isExtra || moved.isValidCrop || !quad.isValidCrop { quad = moved }
        selectedPoint = handle.isExtra ? handle : nil
    }

    private func percent(_ value: CGFloat) -> Int { Int((value * 100).rounded()) }

    private var outlineColor: Color { quad.isValidCrop ? Color.accentColor : Color.red }

    // MARK: Extra points

    @ViewBuilder private func tools(compact: Bool) -> some View {
        if placingPoint {
            if !compact {
                Text("点按边线上的加号，选择要调整的位置。")
                    .font(.footnote)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity)
            }
            tool("Cancel", icon: "xmark.circle", id: "corner.addPoint", compact: compact) { placingPoint = false }
                .frame(maxWidth: compact ? 48 : 76)
        } else {
            if let current = quad.spreadLayout {
                tool(current == .leftRight ? "切换为上下两页" : "切换为左右两页",
                     icon: current == .leftRight ? "rectangle.split.1x2" : "rectangle.split.2x1",
                     id: "corner.flipSpread", compact: compact) { applySpread(current.opposite) }
                    .disabled(!quad.isConvex)
            } else {
                tool("双页六点", icon: "book", id: "corner.sixPoints", compact: compact) {
                    applySpread(quad.suggestedSpread(in: CGSize(width: image.width, height: image.height)))
                }
                .disabled(!quad.isConvex)
            }
            tool("加裁边点", icon: "plus.circle", id: "corner.addPoint", compact: compact) {
                placingPoint = true
            }
            .disabled(!quad.isValidCrop || quad.availableSegments.isEmpty)
            if quad.hasExtraPoints {
                tool("删除点", icon: "minus.circle", id: "corner.removePoint", compact: compact) {
                    if let selectedPoint { remove(selectedPoint) }
                }
                .disabled(selectedPoint == nil)
                tool("恢复四角", icon: "viewfinder", id: "corner.fourCorners", compact: compact) {
                    quad.resetExtraPoints()
                    selectedPoint = nil
                }
            }
        }
    }

    private func tool(_ title: LocalizedStringKey, icon: String, id: String, compact: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 17, weight: .medium))
                if !compact {
                    Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.72)
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                }
            }
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(drag != nil)
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(id)
    }

    private func applySpread(_ layout: CropSpreadLayout) {
        let updated = quad.spread(layout)
        quad = updated
        selectedPoint = updated.extraHandles.first
    }

    private func remove(_ handle: QuadHandle) {
        quad = quad.removingPoint(handle)
        selectedPoint = nil
    }

    private func insertionButton(_ part: CropEdgeSegment, fit: FittedImageRect) -> some View {
        Button {
            guard let updated = quad.addingPoint(on: part.edge, segment: part.index) else { return }
            quad = updated
            selectedPoint = part.id
            placingPoint = false
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 27, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.black, .yellow)
                .shadow(color: .black.opacity(0.5), radius: 2)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(part.edge.accessibilityLabel)第 \(part.index + 1) 段加点"))
        .accessibilityIdentifier("corner.segment.\(part.edge.name).\(part.index + 1)")
        .position(fit.viewPoint(part.midpoint))
    }

}

private extension QuadHandle {
    var isExtra: Bool {
        if case .extra = self { return true }
        return false
    }

    var style: CornerHandle.Style {
        switch self {
        case .corner: .corner
        case .edge: .edge
        case .extra: .extra
        }
    }
}
