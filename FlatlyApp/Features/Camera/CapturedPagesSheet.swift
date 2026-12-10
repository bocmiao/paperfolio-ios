import SwiftUI

/// Full-page review during a camera session. Only the selected shot decodes a large source image.
struct CapturedPagesSheet: View {
    let pages: CameraPageQueue
    let canFinish: Bool
    let onDelete: (UUID) -> Void
    let onFinish: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection: UUID
    @State private var confirmsRemoval = false

    init(pages: CameraPageQueue, initialShotID: UUID? = nil, canFinish: Bool, onDelete: @escaping (UUID) -> Void, onFinish: @escaping () -> Void) {
        self.pages = pages
        self.canFinish = canFinish
        self.onDelete = onDelete
        self.onFinish = onFinish
        _selection = State(initialValue: initialShotID ?? pages.shots.last?.id ?? UUID())
    }

    private var selectedIndex: Int? {
        pages.shots.firstIndex { $0.id == selection }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let index = selectedIndex {
                    HStack {
                        Text("拍摄原图").font(.headline)
                        Spacer()
                        Text("第 \(index + 1) / \(pages.count) 页")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("camera.pages.position")
                        Button(role: .destructive) {
                            confirmsRemoval = true
                        } label: {
                            Image(systemName: "trash")
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel(Text("Delete Page"))
                        .accessibilityIdentifier("camera.pages.delete")
                        .confirmationDialog("删除第 \(index + 1) 页？", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                            Button("Delete Page", role: .destructive) { removePage(at: index) }
                            Button("Cancel", role: .cancel) {}
                        }
                    }
                    .padding(.horizontal)
                    let shot = pages.shots[index]
                    Text("\(ScanPreferences.name(for: shot.recipe)) · \((shot.recipe.captureQuality ?? .standard).title) · 原片 \(MeasuredExport.sizeLabel(Int64(shot.sourceByteCount)))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("camera.pages.settings")
                }
                TabView(selection: $selection) {
                    ForEach(Array(pages.shots.enumerated()), id: \.element.id) { index, shot in
                        CapturedPhotoPreview(pages: pages, shot: shot, number: index + 1, isSelected: selection == shot.id)
                            .tag(shot.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                if pages.count > 1 {
                    CapturePageStrip(pages: pages, selection: selection, identifierPrefix: "camera.pages.select") { selection = $0 }
                }
                Button(action: onFinish) {
                    Text("Finish Scanning")
                        .font(.headline)
                        .onAccentForeground()
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!canFinish)
                .accessibilityIdentifier("camera.pages.finish")
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(Text("Scanned Pages"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Keep Scanning") { dismiss() }
                        .accessibilityIdentifier("camera.pages.keepScanning")
                }
            }
        }
    }

    private func removePage(at index: Int) {
        guard pages.shots.indices.contains(index), pages.shots[index].id == selection else { return }
        let removed = selection
        if index + 1 < pages.count {
            selection = pages.shots[index + 1].id
        } else if index > 0 {
            selection = pages.shots[index - 1].id
        }
        onDelete(removed)
    }
}

struct CapturePageStrip: View {
    let pages: CameraPageQueue
    let selection: UUID
    let identifierPrefix: String
    let onSelect: (UUID) -> Void
    private static let thumbnailHeight: CGFloat = 50
    @ScaledMetric(relativeTo: .caption) private var numberHeight: CGFloat = 20

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(Array(pages.shots.enumerated()), id: \.element.id) { index, shot in
                        Button { onSelect(shot.id) } label: {
                            VStack(spacing: 2) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 5).fill(Color(uiColor: .secondarySystemGroupedBackground))
                                    if let image = shot.thumbnail {
                                        Image(decorative: image, scale: 1).resizable().scaledToFit().padding(3)
                                    } else if shot.isStaging {
                                        ProgressView()
                                    } else {
                                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 48, height: Self.thumbnailHeight)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(selection == shot.id ? Color.accentColor : .clear, lineWidth: 2)
                                }
                                Text(verbatim: String(index + 1)).font(.caption.monospacedDigit())
                            }
                        }
                        .id(shot.id)
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Page \(index + 1)"))
                        .accessibilityAddTraits(selection == shot.id ? .isSelected : [])
                        .accessibilityIdentifier("\(identifierPrefix).\(index + 1)")
                    }
                }
                .padding(.horizontal)
            }
            .scrollIndicators(.hidden)
            .onChange(of: selection, initial: true) { _, id in proxy.scrollTo(id, anchor: .center) }
        }
        // A horizontal ScrollView can otherwise take half the canvas height in the surrounding VStack.
        .frame(height: Self.thumbnailHeight + 2 + numberHeight)
    }
}

private struct CapturedPhotoPreview: View {
    let pages: CameraPageQueue
    let shot: CameraPageQueue.Shot
    let number: Int
    let isSelected: Bool

    @Environment(AppServices.self) private var services
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                ZoomableScanImage(image: image, label: String(localized: "Page \(number)"))
                    .accessibilityIdentifier("camera.pages.image.\(number)")
            } else if failed {
                ContentUnavailableView("无法读取这张照片", systemImage: "photo.badge.exclamationmark")
            } else if isSelected {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: isSelected) {
            image = nil
            failed = false
            guard isSelected else { return }
            let page = await pages.page(for: shot.id)
            guard !Task.isCancelled else { return }
            if let page,
               let source = try? await services.processor.loadImage(pageID: page.id, kind: .source, maxDimension: ScanProcessor.reviewMaxDimension) {
                guard !Task.isCancelled else { return }
                image = source
            } else if !Task.isCancelled {
                failed = true
            }
        }
    }
}
