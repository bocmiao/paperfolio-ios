import SwiftUI
import FlatlyCore

/// A temporary choice for upcoming captures or an import. The picker never writes defaults.
struct ScanStyleButton: View {
    @Binding var recipe: PageRenderRecipe
    var forCamera = false
    var onPresentationChange: (Bool) -> Void = { _ in }
    @State private var choosing = false

    var body: some View {
        Button {
            onPresentationChange(true)
            choosing = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "camera.filters")
                Text(ScanPreferences.name(for: recipe)).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .font(.subheadline.weight(.semibold))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("扫描风格")
        .accessibilityValue(ScanPreferences.name(for: recipe))
        .accessibilityIdentifier(forCamera ? "camera.style" : "scan.style")
        .sheet(isPresented: $choosing, onDismiss: { onPresentationChange(false) }) {
            NavigationStack {
                List {
                    Section {
                        ForEach(ScanFilter.allCases, id: \.self) { filter in
                            option(filter.displayName, subtitle: filter.summary, filter: filter, adjustments: .none)
                                .accessibilityIdentifier("scan.style." + filter.rawValue)
                        }
                    } header: {
                        Text(forCamera ? "从下一张开始生效，已拍页面不变" : "用于本批图片，不改变默认设置")
                    }
                    let presets = ScanPreferences.presets
                    if !presets.isEmpty {
                        Section("我的风格") {
                            ForEach(presets) { preset in
                                option(preset.name, subtitle: preset.filter.displayName,
                                       filter: preset.filter, adjustments: preset.adjustments)
                            }
                        }
                    }
                    Button("恢复默认风格") {
                        let preferred = ScanPreferences.defaultRecipe
                        apply(preferred.filter, preferred.adjustments)
                    }
                }
                .navigationTitle("扫描风格")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { choosing = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func option(_ name: String, subtitle: String, filter: ScanFilter, adjustments: PageAdjustments) -> some View {
        let selected = recipe.filter == filter && recipe.adjustments == adjustments
        return Button { apply(filter, adjustments) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func apply(_ filter: ScanFilter, _ adjustments: PageAdjustments) {
        recipe.filter = filter
        recipe.adjustments = adjustments
        choosing = false
    }
}

struct ScanBatchControls: View {
    @Binding var recipe: PageRenderRecipe
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 18))
        layout {
            ScanStyleButton(recipe: $recipe)
            ScanQualityMenu(selection: Binding(
                get: { recipe.captureQuality ?? .standard },
                set: { recipe.captureQuality = $0 }
            ), compact: true)
        }
    }
}

extension ScanQuality {
    var title: String {
        switch self {
        case .compact: String(localized: "Compact")
        case .standard: String(localized: "Standard")
        case .detailed: String(localized: "High Resolution")
        }
    }

    var scanRecipe: PageRenderRecipe {
        PageRenderRecipe(filter: .original, captureQuality: self)
    }
}

struct ScanQualityMenu: View {
    @Binding var selection: ScanQuality
    var compact = false

    var body: some View {
        Menu {
            Section("本批所有页面 · 最长边") {
                Picker("本批扫描清晰度", selection: $selection) {
                    ForEach(ScanQuality.allCases, id: \.self) { quality in
                        Text("\(quality.title) · \(String(quality.maxPixelDimension)) px").tag(quality)
                    }
                }.pickerStyle(.inline)
            }
        } label: {
            HStack(spacing: 5) {
                Text(compact ? selection.title : "扫描清晰度 · \(selection.title)")
                    .font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.down").font(.caption2).accessibilityHidden(true)
            }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("本批扫描清晰度")
        .accessibilityValue("\(selection.title)，最长边 \(String(selection.maxPixelDimension)) 像素")
        .accessibilityHint("所选清晰度应用于本批全部页面。")
        .accessibilityIdentifier("scan.quality")
    }
}

/// Which camera "Scan" opens (`@AppStorage("cameraMode")`).
enum CameraMode: String, CaseIterable, Sendable {
    /// Offscan's own camera: keeps the full photo as the page's source, so edges can be re-adjusted
    /// any number of times, inward or outward.
    case flatly
    /// Apple's VisionKit document scanner: delivers pages already cropped.
    case apple

    var displayName: String {
        switch self {
        case .flatly: String(localized: "Offscan Camera")
        case .apple: String(localized: "Apple Document Scanner")
        }
    }

    /// One line on what the option means for the user, shown as the row's subtitle in Settings'
    /// Advanced section.
    var summary: String {
        switch self {
        case .flatly: String(localized: "Recommended. Keeps the whole photo, so you can adjust the edges again any time.")
        case .apple: String(localized: "Crops each page right away. Later you can only crop it smaller, not wider.")
        }
    }
}
