import SwiftUI
import FlatlyCore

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
