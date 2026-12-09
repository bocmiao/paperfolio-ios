import SwiftUI
import CoreGraphics
import FlatlyCore

/// Row of four equal tiles, one per scan filter, spanning the bar's width (at most 440 pt, leading
/// aligned like the caption above it). Each tile has a live preview of the page rendered in the
/// background by `ScanProcessor.preview`; thumbnails show the top of the page filling the tile,
/// so the filters' treatment of text and paper is visible. Names wrap to two lines instead of
/// shrinking. Previews reload when the page, its crop, rotation or edges change, never after a
/// filter or signature change (they don't affect them). Like the tool bar beneath it, the row
/// stops growing at `.xxxLarge` text size; at accessibility sizes a long-press on a filter or on
/// Apply to All shows it in the Large Content Viewer.
struct FilterPickerBar: View {
    let pageID: UUID
    /// The page's current recipe; previews keep its crop and rotation.
    let recipe: PageRenderRecipe
    /// Quad that produced the page's stored `original` (nil for camera scans whose edges were never
    /// adjusted). Previews are rendered from `original` plus crop and rotation only, so they reload
    /// when this, the crop or the rotation changes, but not after a filter or signature change.
    let quad: Quadrilateral?
    let onSelect: (ScanFilter) -> Void
    /// Applies the current filter to every page of the document; nil hides the button (single
    /// page, or every page already uses this filter).
    var onApplyToAll: (() -> Void)? = nil

    @Environment(AppServices.self) private var services
    @State private var previews: [ScanFilter: CGImage] = [:]
    /// The page `previews` belong to (the editor pages through the document with the same bar).
    @State private var previewsPageID: UUID?

    private struct PreviewKey: Hashable {
        let pageID: UUID
        let recipe: PageRenderRecipe
        let quad: Quadrilateral?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            selectionCaption
                .padding(.horizontal)
                .padding(.top, 8)
            // Four equal columns: they fill an iPhone's width in portrait; in landscape and on iPad
            // the row stops at 440 pt.
            HStack(alignment: .top, spacing: 8) {
                ForEach(ScanFilter.allCases, id: \.self) { filter in
                    filterButton(filter)
                }
            }
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .background(.bar)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .task(id: PreviewKey(pageID: pageID, recipe: previewBase, quad: quad)) {
            await loadPreviews()
        }
    }

    private func filterButton(_ filter: ScanFilter) -> some View {
        let isSelected = recipe.filter == filter
        return Button {
            onSelect(filter)
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                    if previews[filter] == nil {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 84)
                // The page fills the tile's width, anchored at its top (an overlay keeps the tile's
                // size while the taller image overflows downwards and is clipped).
                .overlay(alignment: .top) {
                    if let image = previews[filter] {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .allowsHitTesting(false)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                // After the clip, so the offset checkmark isn't cut off.
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isSelected ? Color.accentColor : Color(.separator), lineWidth: isSelected ? 3 : 1)
                }
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.onAccent, Color.accentColor)
                            .offset(x: 6, y: -6)
                            .accessibilityHidden(true)
                    }
                }
                // Wraps to a second line instead of shrinking below its neighbours.
                Text(filter.displayName)
                    .font(.caption)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity)
            // The whole column is tappable, including the space beside a short caption.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The label is a thumbnail plus a capped caption: show the filter name in the HUD.
        .accessibilityShowsLargeContentViewer {
            Label(filter.displayName, systemImage: "camera.filters")
        }
        .accessibilityLabel(Text(filter.displayName))
        .accessibilityHint(Text(filter.summary))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier("editor.filter.\(filter.rawValue)")
    }

    /// "Color — White paper, true colors" for the page's current filter, with "Apply to All" next to it
    /// (or below it, when both don't fit on one line) when `onApplyToAll` is set.
    @ViewBuilder
    private var selectionCaption: some View {
        if onApplyToAll == nil {
            captionText
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    captionText
                    Spacer(minLength: 8)
                    applyToAllButton
                }
                VStack(alignment: .leading, spacing: 6) {
                    captionText
                    applyToAllButton
                }
            }
        }
    }

    private var applyToAllButton: some View {
        Button("Apply to All") { onApplyToAll?() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .font(.footnote)
            .accessibilityShowsLargeContentViewer()
            .accessibilityLabel(Text("Apply this filter to all pages"))
            .accessibilityIdentifier("editor.applyFilterToAllButton")
    }

    private var captionText: some View {
        // Wraps to a second line instead of shrinking or truncating a long summary; the name and
        // dash stay level with its first line.
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(recipe.filter.displayName)
                .fontWeight(.semibold)
            Text(verbatim: "—")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(recipe.filter.summary)
                .foregroundStyle(.secondary)
        }
        .font(.footnote)
        .lineLimit(2)
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("editor.filterCaption")
    }

    /// Recipe used for previews: same geometry, no signature, filter replaced per thumbnail.
    private var previewBase: PageRenderRecipe {
        var r = recipe
        r.filter = .original
        r.signature = nil
        return r
    }

    private func loadPreviews() async {
        // Another page: its thumbnails must not stand in for this one's. Same page (crop, rotation
        // or edges changed): keep the old thumbnails until each new one replaces it, so the strip
        // never blanks to spinners.
        if previewsPageID != pageID {
            previews = [:]
            previewsPageID = pageID
        }
        let processor = services.processor
        let id = pageID
        let base = previewBase
        for filter in ScanFilter.allCases {
            if Task.isCancelled { return }
            var r = base
            r.filter = filter
            // 400 px: a tile is about 90-100 pt wide, so the top-anchored fill isn't upscaled at 3x.
            if let image = try? await processor.preview(pageID: id, recipe: r, maxDimension: 400), !Task.isCancelled {
                previews[filter] = image
            }
        }
    }
}

/// A page-local draft. The source, crop, rotation, signature and saved text stay untouched
/// while previewing. Only an explicit save writes the processed image.
struct PageAdjustmentSheet: View {
    let document: ScanDocument
    let pageID: UUID

    @State private var savedRecipe: PageRenderRecipe
    @State private var savedVersion: Int
    @State private var draft: PageRenderRecipe
    @State private var filterBeforeEnhancement: ScanFilter = .original
    @State private var compareOriginal = false
    @State private var originalImage: CGImage?
    @State private var effect: Preview?
    @State private var retry = 0
    @State private var originalError: String?
    @State private var effectError: String?
    @State private var saveError: String?
    @State private var saving = false
    @State private var expand = false
    @State private var showExport = false
    @State private var confirmExport = false

    @Environment(AppServices.self) private var services
    @Environment(ImageCache.self) private var cache
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Preview {
        let recipe: PageRenderRecipe
        let image: CGImage
    }

    private struct PreviewRequest: Hashable {
        let recipe: PageRenderRecipe
        let version: Int
        let retry: Int
    }

    init(document: ScanDocument, pageID: UUID, recipe: PageRenderRecipe, imageVersion: Int) {
        self.document = document
        self.pageID = pageID
        _draft = State(initialValue: recipe)
        _savedRecipe = State(initialValue: recipe)
        _savedVersion = State(initialValue: imageVersion)
    }

    private var currentPage: ScanPage? {
        guard document.deletedAt == nil else { return nil }
        return document.pages.first { $0.id == pageID }
    }

    private var isCurrent: Bool {
        currentPage?.recipe == savedRecipe
            && !services.assembler.isRendering(pageID: pageID)
            && services.assembler.imageVersion(pageID: pageID) == savedVersion
    }

    private var originalColour: PageRenderRecipe {
        var original = draft
        original.filter = .original
        if draft.signature == nil { original.flattenBook = false }
        original.adjustments = .none
        return original
    }

    private var rawRequest: PreviewRequest {
        PreviewRequest(recipe: originalColour, version: savedVersion, retry: retry)
    }

    private var effectRequest: PreviewRequest {
        PreviewRequest(recipe: draft, version: savedVersion, retry: retry)
    }

    private var requested: PreviewRequest { compareOriginal ? rawRequest : effectRequest }

    private var previewError: String? { requested.recipe == originalColour ? originalError : effectError }

    private func cached(_ recipe: PageRenderRecipe) -> CGImage? {
        if recipe == originalColour, let originalImage { return originalImage }
        return effect?.recipe == recipe ? effect?.image : nil
    }

    private var canFinish: Bool {
        isCurrent && !saving && (draft == savedRecipe || cached(draft) != nil)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                if geometry.size.width >= 650 && geometry.size.width > geometry.size.height {
                    HStack(alignment: .top, spacing: 22) {
                        preview
                        ScrollView {
                            adjustmentControls
                        }
                        .frame(width: min(geometry.size.width * 0.44, 480))
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                } else {
                    ScrollView {
                        VStack(spacing: 10) {
                            preview
                                .frame(height: min(520, max(190, geometry.size.height * 0.46)))
                            adjustmentControls
                        }
                        .frame(maxWidth: 720)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .background(Color.scanCanvas)
            .safeAreaInset(edge: .bottom, spacing: 0) { finishBar }
            .navigationTitle(document.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(saving)
                        .accessibilityIdentifier("adjustment.cancel")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if draft == savedRecipe {
                            finish(export: true)
                        } else {
                            confirmExport = true
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("导出文稿")
                    .accessibilityIdentifier("adjustment.export")
                    .disabled(!canFinish)
                    .confirmationDialog("保存调整后导出整份文稿？", isPresented: $confirmExport, titleVisibility: .visible) {
                        Button("保存调整并导出") { finish(export: true) }
                            .accessibilityIdentifier("adjustment.confirmExport")
                        Button("取消", role: .cancel) {}
                    }
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .task(id: rawRequest) { await loadPreview(rawRequest, original: true) }
        .task(id: effectRequest) {
            // Comparing the original must not cancel validation of an unsaved effect.
            if draft != originalColour { await loadPreview(effectRequest, original: false) }
        }
        .sheet(isPresented: $showExport) { ExportSheet(document: document) }
        .fullScreenCover(isPresented: $expand) {
            NavigationStack {
                Group {
                    if isCurrent, let image = cached(requested.recipe) {
                        AdjustmentZoomPreview(image: image)
                    } else {
                        ContentUnavailableView("预览已更新", systemImage: "doc")
                    }
                }
                .navigationTitle(document.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("返回调整") { expand = false }
                            .accessibilityIdentifier("adjustment.collapse")
                    }
                }
            }
        }
        .alert("未能保存调整", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("好", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    @ViewBuilder
    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .fill(Color(uiColor: .systemGray5))
            if saving || isCurrent {
                if let image = cached(requested.recipe) {
                    Image(image, scale: 1, label: Text(compareOriginal ? "原彩对照" : "调整效果"))
                        .resizable()
                        .scaledToFit()
                        .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
                        .padding(16)
                        .accessibilityIdentifier("adjustment.preview")
                } else if let previewError {
                    VStack(spacing: 6) {
                        Text(previewError).font(.footnote)
                        Button("重试") { retry += 1 }
                    }
                    .padding()
                } else {
                    ProgressView("正在生成预览…")
                }
            } else if currentPage == nil {
                Text("此页已移除").foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    Text("此页已在其他位置更新。").font(.subheadline)
                    Button("重新载入页面") { reload() }
                        .disabled(services.assembler.isRendering(pageID: pageID))
                        .accessibilityIdentifier("adjustment.reload")
                }
                .padding()
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let page = currentPage {
                Text(verbatim: "\(page.index + 1) / \(document.pages.count)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                    .padding(8)
                    .accessibilityLabel(Text("第 \(page.index + 1) 页，共 \(document.pages.count) 页"))
                    .accessibilityIdentifier("adjustment.pageIndicator")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if isCurrent, cached(requested.recipe) != nil {
                Button { expand = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .padding(7)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("放大页面")
                .accessibilityIdentifier("adjustment.expand")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var adjustmentControls: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 3) { comparisonChoices }
                VStack(spacing: 3) { comparisonChoices }
            }
            .padding(3)
            .background(Color(uiColor: .secondarySystemFill), in: Capsule())
            .padding(.vertical, 4)
            if compareOriginal, draft != savedRecipe, effectError != nil {
                Button("调整效果未载入，点此重试") { retry += 1 }
                    .font(.footnote)
            }
            HStack(spacing: 12) {
                Button {
                    if draft.filter == .color {
                        draft.filter = filterBeforeEnhancement
                    } else {
                        filterBeforeEnhancement = draft.filter
                        draft.filter = .color
                    }
                    compareOriginal = false
                } label: {
                    Label("智能增强", systemImage: draft.filter == .color ? "checkmark.circle.fill" : "wand.and.stars")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .accessibilityAddTraits(draft.filter == .color ? .isSelected : [])
                .accessibilityIdentifier("adjustment.enhance")
                Spacer()
                Button {
                    draft.flattenBook.toggle()
                    compareOriginal = false
                } label: {
                    Label("书页展平", systemImage: draft.flattenBook ? "checkmark.circle.fill" : "book")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .accessibilityHint("根据弯曲字行自动校正，未检测到时保留原页。")
                .accessibilityAddTraits(draft.flattenBook ? .isSelected : [])
                .accessibilityIdentifier("adjustment.book")
                .disabled(draft.signature != nil)
                Spacer()
                Button("恢复原彩") {
                    draft.filter = .original
                    draft.adjustments = .none
                    compareOriginal = false
                }
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
                .disabled(draft.filter == .original && draft.adjustments == .none)
                .accessibilityIdentifier("adjustment.reset")
            }
            if draft.signature != nil {
                Text("此页已有签名。请先移除签名再调整展平，避免签名错位。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            level("增亮", icon: "sun.max", id: "brightness", selection: $draft.adjustments.brightness)
            Divider()
            level("去阴影", icon: "circle.lefthalf.filled", id: "shadows", selection: $draft.adjustments.shadows)
            Divider()
            level("文字对比", icon: "textformat", id: "contrast", selection: $draft.adjustments.contrast)
            Divider()
            level("锐化", icon: "triangle", id: "sharpness", selection: $draft.adjustments.sharpness)
        }
        .disabled(saving || !isCurrent)
    }

    @ViewBuilder
    private var comparisonChoices: some View {
        compareButton("原彩对照", original: true)
        compareButton("调整效果", original: false)
    }

    private func compareButton(_ title: LocalizedStringKey, original: Bool) -> some View {
        let selected = compareOriginal == original
        return Button {
            compareOriginal = original
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: true, vertical: true)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(selected ? Color(uiColor: .systemBackground) : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier(original ? "adjustment.compare.original" : "adjustment.compare.effect")
    }

    private func level(_ title: LocalizedStringKey, icon: String, id: String, selection: Binding<AdjustmentStrength>) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Label { Text(title).font(.subheadline.weight(.semibold)) } icon: {
                Image(systemName: icon).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 2) {
                ForEach(AdjustmentStrength.allCases, id: \.self) { strength in
                    let selected = strength == selection.wrappedValue
                    Button {
                        selection.wrappedValue = strength
                        compareOriginal = false
                    } label: {
                        Text(strength.adjustmentTitle)
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .multilineTextAlignment(.center)
                            .frame(minWidth: 44, minHeight: 44)
                            .padding(.horizontal, 1)
                            .background(selected ? Color(uiColor: .systemBackground) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(selected ? Color.accentColor : .primary)
                    .accessibilityLabel(Text(title) + Text(verbatim: "，") + Text(strength.adjustmentTitle))
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .accessibilityIdentifier("adjustment.\(id).\(strength.adjustmentID)")
                }
            }
            .padding(2)
            .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(.vertical, 3)
    }

    private var finishBar: some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                finish(export: false)
            } label: {
                HStack(spacing: 8) {
                    if saving { ProgressView() } else { Image(systemName: "checkmark") }
                    Text(saving ? "正在保存…" : "完成编辑")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .onAccentForeground()
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 14))
            .disabled(!canFinish)
            .accessibilityIdentifier("adjustment.complete")
            .frame(maxWidth: 680)
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }

    private func loadPreview(_ request: PreviewRequest, original: Bool) async {
        if original { originalError = nil } else { effectError = nil }
        guard isCurrent, cached(request.recipe) == nil else { return }
        do {
            try await Task.sleep(for: .milliseconds(65))
            let image = try await services.processor.preview(pageID: pageID, recipe: request.recipe, maxDimension: 1600)
            try Task.checkCancellation()
            guard request == (original ? rawRequest : effectRequest), isCurrent else { return }
            if original {
                originalImage = image
            } else {
                effect = Preview(recipe: request.recipe, image: image)
            }
        } catch {
            guard !Task.isCancelled, request == (original ? rawRequest : effectRequest), isCurrent else { return }
            if original {
                originalError = error.localizedDescription
            } else {
                effectError = error.localizedDescription
            }
        }
    }

    private func reload() {
        guard let page = currentPage, !services.assembler.isRendering(pageID: pageID) else { return }
        originalImage = nil
        effect = nil
        savedVersion = services.assembler.imageVersion(pageID: pageID)
        savedRecipe = page.recipe
        draft = savedRecipe
        filterBeforeEnhancement = .original
        compareOriginal = false
        retry += 1
    }

    private func finish(export: Bool) {
        guard canFinish, let page = currentPage else { return }
        guard draft != savedRecipe else {
            if export { showExport = true } else { dismiss() }
            return
        }
        let recipe = draft
        let version = savedVersion
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                guard isCurrent else { saveError = "此页已更新，请重新载入后再保存。"; return }
                try await services.assembler.applyDeferringOCR(recipe: recipe, to: page)
                cache.invalidate(pageID: pageID)
                guard currentPage?.recipe == recipe, !services.assembler.isRendering(pageID: pageID),
                      services.assembler.imageVersion(pageID: pageID) == version + 1 else {
                    saveError = "此页已更新，请重新载入后再继续。"
                    return
                }
                savedVersion = version + 1
                savedRecipe = recipe
                Haptics.lightImpact()
                if export { showExport = true } else { dismiss() }
            } catch {
                saveError = error.localizedDescription
            }
        }
    }
}

private extension AdjustmentStrength {
    var adjustmentTitle: LocalizedStringKey {
        switch self {
        case .off: "关"
        case .light: "轻"
        case .standard: "标准"
        case .strong: "强"
        }
    }

    var adjustmentID: String {
        switch self {
        case .off: "off"
        case .light: "light"
        case .standard: "standard"
        case .strong: "strong"
        }
    }
}

/// Zooms the actual draft raster, including unsaved image adjustments.
private struct AdjustmentZoomPreview: View {
    let image: CGImage
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        GeometryReader { geo in
            let scale = clamped(zoom * pinch)
            ScrollView([.horizontal, .vertical], showsIndicators: scale > 1) {
                Image(decorative: image, scale: 1)
                    .resizable().scaledToFit()
                    .frame(width: geo.size.width * scale, height: geo.size.height * scale)
                    .accessibilityHidden(true)
            }
            .scrollDisabled(scale <= 1)
            .simultaneousGesture(
                MagnifyGesture()
                    .updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { zoom = clamped(zoom * $0.magnification) }
            )
            .onTapGesture(count: 2) { zoom = zoom > 1 ? 1 : 2 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("页面预览")
            .accessibilityValue(Text(verbatim: "\(Int(scale * 100))%"))
            .accessibilityZoomAction { action in
                switch action.direction {
                case .zoomIn: zoom = clamped(zoom * 1.5)
                case .zoomOut: zoom = clamped(zoom / 1.5)
                @unknown default: break
                }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func clamped(_ value: CGFloat) -> CGFloat { min(max(1, value), 5) }
}
