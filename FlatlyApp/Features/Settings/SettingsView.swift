import SwiftUI
import UIKit
import FlatlyCore

/// App settings, presented as a sheet from the library.
struct SettingsView: View {
    @Environment(AppLockManager.self) private var lock
    @Environment(\.dismiss) private var dismiss
    @State private var scanSummary = ""
    /// Read by `ScanCaptureSheet` to choose between Offscan's camera and Apple's scanner.
    @AppStorage("cameraMode") private var cameraMode: CameraMode = .flatly
    /// Camera batches always open for adjustment. This preference applies to imports.
    @AppStorage("reviewEdgesAfterScan") private var reviewEdgesAfterScan = false

    @State private var lockToggle = false
    @State private var isUpdatingLock = false
    @State private var lockError: String?

    var body: some View {
        NavigationStack {
            Form {
                scanningSection
                privacySection
                securitySection
                advancedSection
                aboutSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("settings.doneButton")
                }
            }
            .onAppear {
                lock.refreshBiometryState()
                lockToggle = lock.isEnabled
            }
            .onChange(of: lockToggle) { _, newValue in
                updateLock(newValue)
            }
        }
    }

    // MARK: Sections

    private var privacySection: some View {
        Section {
            Label("扫描、图像增强和文字识别在设备上完成。", systemImage: "lock.shield")
            NavigationLink {
                LibraryArchiveView()
            } label: {
                Label("备份与恢复", systemImage: "icloud")
            }
            .accessibilityIdentifier("settings.backup")
            Label("No ads, no subscriptions.", systemImage: "heart")
        } header: {
            Text("Privacy")
        } footer: {
            Text("启用 iCloud 备份后，原图、编辑结果和已有文字等资料会保存到你的 iCloud。仅在你主动操作时连接 WebDAV 或 Paperless-ngx。")
        }
    }

    private var securitySection: some View {
        Section {
            Toggle(isOn: $lockToggle) {
                Text(lockToggleTitle)
            }
            // Turning the lock off stays possible even when the device can no longer authenticate:
            // AppLockManager then applies it without a prompt (no passcode).
            .disabled(isUpdatingLock || (!lock.canAuthenticate && !lock.isEnabled))
            .accessibilityIdentifier("settings.lockToggle")
        } header: {
            Text("Security")
        } footer: {
            if let lockError {
                Text(lockError)
            } else if !lock.canAuthenticate {
                Text("Set a device passcode to use the app lock.")
            } else if !lock.canUseBiometrics {
                Text("Offscan locks when you leave the app and unlocks with your device passcode.")
            } else {
                Text("Offscan locks when you leave the app. Your device passcode works as a fallback.")
            }
        }
    }

    private var scanningSection: some View {
        Section {
            NavigationLink {
                ScanPreferencesView()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "viewfinder").font(.title3).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("扫描偏好").font(.headline)
                        Text(scanSummary).font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 4)
            }
            .accessibilityIdentifier("settings.scanPreferences")
            .onAppear {
                let recipe = ScanPreferences.defaultRecipe
                scanSummary = [ScanPreferences.name(for: recipe), (recipe.captureQuality ?? .standard).title,
                               ScanPreferences.outputLabel].joined(separator: " · ")
            }
        }
    }

    /// Scanner selection and the optional edge review for imported images.
    private var advancedSection: some View {
        Section {
            Picker("Camera", selection: $cameraMode) {
                ForEach(CameraMode.allCases, id: \.self) { mode in
                    // Each option explains itself, like the default-filter rows.
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mode.displayName)
                        Text(mode.summary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .accessibilityIdentifier("settings.cameraModePicker")
            Toggle("导入图片时逐页确认裁边", isOn: $reviewEdgesAfterScan)
                .accessibilityIdentifier("settings.reviewEdgesToggle")
        } header: {
            Text("Advanced")
        } footer: {
            Text("拍摄完成后会进入页面调整。从资料库导入图片时，开启此项可逐页检查，关闭后会自动采用可靠边缘。")
        }
    }

    private var aboutSection: some View {
        Section {
            LabeledContent("文字提取", value: String(localized: "按需手动提取"))
                .accessibilityHint("拍摄、导入和导出图片 PDF 都不会启动文字提取。")
            LabeledContent("Version", value: versionString)
            NavigationLink("开源许可") { PaperfolioLicensesView() }
                .accessibilityIdentifier("settings.licenses")
        } header: {
            Text("About")
        }
    }

    // MARK: Helpers

    private var lockToggleTitle: LocalizedStringKey {
        // Without biometrics the device passcode is what unlocks Offscan: name it plainly.
        guard lock.canUseBiometrics else { return "Require Passcode" }
        return switch lock.biometryType {
        case .faceID: "Require Face ID"
        case .touchID: "Require Touch ID"
        case .opticID: "Require Optic ID"
        default: "Require authentication"
        }
    }

    private var versionString: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        guard let build = info?["CFBundleVersion"] as? String else { return version }
        return "\(version) (\(build))"
    }

    private func updateLock(_ enabled: Bool) {
        guard enabled != lock.isEnabled else { return }
        isUpdatingLock = true
        lockError = nil
        Task {
            let applied = await lock.setEnabled(enabled)
            if !applied {
                lockError = lock.errorMessage
                lockToggle = lock.isEnabled
            }
            isUpdatingLock = false
        }
    }
}

private struct PaperfolioLicensesView: View {
    private var revision: String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "PaperfolioSourceRevision") as? String,
              value.count == 40, value.allSatisfy(\.isHexDigit) else { return nil }
        return value
    }

    var body: some View {
        List {
            Section {
                if let url = URL(string: "https://github.com/bocmiao/paperfolio-ios/tree/" + (revision ?? "main")) {
                    Link(destination: url) {
                        Label("在 GitHub 查看源码", systemImage: "arrow.up.right.square")
                    }
                    .accessibilityIdentifier("licenses.source")
                }
                if let revision {
                    Text(verbatim: revision)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            } header: {
                Text("项目源码")
            }
            Section {
                NavigationLink("第三方声明") {
                    LicenseTextView(title: "第三方声明", contents: resource("ThirdPartyNotices"))
                }
                .accessibilityIdentifier("licenses.thirdParty")
                NavigationLink("GNU AGPL 3.0") {
                    LicenseTextView(title: "GNU AGPL 3.0", contents: resource("AGPL-3.0"))
                }
                .accessibilityIdentifier("licenses.agpl")
                NavigationLink("PDF 组件许可") {
                    LicenseTextView(title: "PDF 组件许可", contents: PDFComponentNotices.text)
                }
                .accessibilityIdentifier("licenses.pdf")
            }
        }
        .navigationTitle("开源许可")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func resource(_ name: String) -> String? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "txt") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

private struct LicenseTextView: View {
    let title: LocalizedStringKey
    let contents: String?

    var body: some View {
        ScrollView {
            if let contents, !contents.isEmpty {
                Text(verbatim: contents)
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding()
                    .accessibilityIdentifier("licenses.text")
            } else {
                ContentUnavailableView("无法读取许可文件", systemImage: "doc.badge.ellipsis")
            }
        }
        .navigationTitle(Text(title))
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if DEBUG
struct SettingsView_Previews: PreviewProvider {
    static var previews: some View {
        SettingsView()
            .environment(AppLockManager())
    }
}
#endif

/// Presets deliberately have no fields for document geometry, signatures or identity.
struct ScanStylePreset: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var filter: ScanFilter
    var adjustments: PageAdjustments

    init(id: UUID = UUID(), name: String, filter: ScanFilter, adjustments: PageAdjustments) {
        self.id = id
        self.name = name
        self.filter = filter
        self.adjustments = adjustments
    }
}

enum ScanPreferences {
    static let styleKey = "scanDefaultStyle.v1"
    static let presetsKey = "scanNamedStyles.v1"

    static func recipe(in defaults: UserDefaults) -> PageRenderRecipe {
        let quality = defaults.string(forKey: "scanQuality").flatMap(ScanQuality.init(rawValue:)) ?? .standard
        let style = defaults.data(forKey: styleKey).flatMap { try? JSONDecoder().decode(ScanStylePreset.self, from: $0) }
        return PageRenderRecipe(filter: style?.filter ?? .original, adjustments: style?.adjustments ?? .none,
                                captureQuality: quality)
    }

    static var defaultRecipe: PageRenderRecipe { recipe(in: .standard) }
    static var presets: [ScanStylePreset] { presets(in: .standard) }

    static func presets(in defaults: UserDefaults) -> [ScanStylePreset] {
        guard let data = defaults.data(forKey: presetsKey) else { return [] }
        return (try? JSONDecoder().decode([ScanStylePreset].self, from: data)) ?? []
    }

    static func name(for recipe: PageRenderRecipe) -> String {
        if recipe.adjustments == .none { return recipe.filter.displayName }
        return presets.first { $0.filter == recipe.filter && $0.adjustments == recipe.adjustments }?.name
            ?? String(localized: "自定义")
    }

    static func setDefault(_ recipe: PageRenderRecipe, style: Bool, quality: Bool, in defaults: UserDefaults = .standard) {
        if style {
            let copy = ScanStylePreset(name: "", filter: recipe.filter, adjustments: recipe.adjustments)
            if let encoded = try? JSONEncoder().encode(copy) { defaults.set(encoded, forKey: styleKey) }
        }
        if quality, let value = recipe.captureQuality { defaults.set(value.rawValue, forKey: "scanQuality") }
    }

    @discardableResult
    static func savePreset(name: String, recipe: PageRenderRecipe, in defaults: UserDefaults = .standard) -> Bool {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 32 else { return false }
        var items = presets(in: defaults)
        if let i = items.firstIndex(where: { $0.name == clean }) {
            items[i].filter = recipe.filter
            items[i].adjustments = recipe.adjustments
        } else {
            items.append(ScanStylePreset(name: clean, filter: recipe.filter, adjustments: recipe.adjustments))
        }
        guard let encoded = try? JSONEncoder().encode(items) else { return false }
        defaults.set(encoded, forKey: presetsKey)
        return true
    }

    static func removePreset(_ id: UUID, in defaults: UserDefaults = .standard) {
        let remaining = presets(in: defaults).filter { $0.id != id }
        if let data = try? JSONEncoder().encode(remaining) { defaults.set(data, forKey: presetsKey) }
    }

    static var outputFormat: ExportFormat {
        UserDefaults.standard.string(forKey: "exportFormat").flatMap(ExportFormat.init(rawValue:)) ?? .pdf
    }
    static var compression: CompressionLevel {
        UserDefaults.standard.string(forKey: "exportCompression").flatMap(CompressionLevel.init(rawValue:)) ?? .medium
    }
    static var pngResolution: PNGExportResolution {
        UserDefaults.standard.string(forKey: "exportPNGResolution").flatMap(PNGExportResolution.init(rawValue:)) ?? .original
    }
    static func pngTitle(_ resolution: PNGExportResolution) -> String {
        switch resolution {
        case .original: String(localized: "原尺寸")
        case .standard: String(localized: "均衡")
        case .compact: String(localized: "小尺寸")
        }
    }
    static var outputLabel: String {
        let format = outputFormat
        return format.displayName + " · " + (format == .png ? pngTitle(pngResolution) : compression.displayName)
    }
    static func estimatedBytes(width: Int, height: Int) -> Int64 {
        ExportSizeEstimate.bytes(width: width, height: height, format: outputFormat,
                                 compression: compression, pngResolution: pngResolution)
    }
}

struct ScanPreferencesView: View {
    @AppStorage("scanQuality") private var quality: ScanQuality = .standard
    @AppStorage("autoCapture") private var automatic = false
    @AppStorage("exportFormat") private var format: ExportFormat = .pdf
    @AppStorage("exportCompression") private var compression: CompressionLevel = .medium
    @AppStorage("exportPNGResolution") private var png: PNGExportResolution = .original
    @State private var recipe = ScanPreferences.defaultRecipe
    @State private var named = ScanPreferences.presets
    @State private var previews: [ScanFilter: CGImage] = [:]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Form {
            Section {
                LazyVGrid(columns: grid, spacing: 14) {
                    ForEach(ScanFilter.allCases, id: \.self) { filter in
                        filterButton(filter)
                    }
                }.padding(.vertical, 8)
                ForEach(named) { item in
                    Button {
                        choose(item.filter, adjustments: item.adjustments)
                    } label: {
                        HStack {
                            Label(item.name, systemImage: "slider.horizontal.3")
                            Spacer()
                            if item.filter == recipe.filter && item.adjustments == recipe.adjustments {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            ScanPreferences.removePreset(item.id)
                            named = ScanPreferences.presets
                        } label: { Label("删除", systemImage: "trash") }
                    }
                }
            } header: { Text("默认扫描风格") } footer: {
                Text("在校对页可以保存自己的风格。只保留滤镜与微调参数，不包含裁边和签名。")
            }
            Section {
                Picker("默认扫描清晰度", selection: $quality) {
                    ForEach(ScanQuality.allCases, id: \.self) { value in Text(value.title).tag(value) }
                }.pickerStyle(.segmented).accessibilityIdentifier("settings.quality")
                Toggle("识别稳定后自动拍摄", isOn: $automatic).accessibilityIdentifier("settings.autoCapture")
            } header: { Text("拍摄") } footer: {
                Text("校正后长边最多 \(String(quality.maxPixelDimension)) 像素。小图保持原尺寸。拍摄时临时调整风格或清晰度不会改写这里的设置。")
            }
            Section {
                Picker("文件格式", selection: $format) {
                    ForEach(ExportFormat.allCases) { option in Text(option.displayName).tag(option) }
                }.pickerStyle(.segmented).accessibilityIdentifier("settings.format")
                if format == .png {
                    Picker("图片尺寸", selection: $png) {
                        ForEach(PNGExportResolution.allCases, id: \.self) { option in
                            Text(ScanPreferences.pngTitle(option)).tag(option)
                        }
                    }
                } else {
                    Picker("分享画质", selection: $compression) {
                        ForEach(CompressionLevel.allCases, id: \.self) { level in Text(level.displayName).tag(level) }
                    }.accessibilityIdentifier("settings.compression")
                }
            } header: { Text("默认分享") } footer: {
                Text("分享时可单独改画质和限制文件大小，扫描原稿保持不变。文字提取默认关闭。")
            }
        }
        .navigationTitle("扫描偏好")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard previews.isEmpty, let sample = Self.sample() else { return }
            let values = await Task.detached(priority: .utility) { () -> [ScanFilter: CGImage] in
                var rendered: [ScanFilter: CGImage] = [:]
                for kind in ScanFilter.allCases {
                    rendered[kind] = try? PageRenderer().render(sample, recipe: PageRenderRecipe(filter: kind))
                }
                return rendered
            }.value
            if !Task.isCancelled { previews = values }
        }
    }

    private var grid: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 2 : 3)
    }

    private func choose(_ filter: ScanFilter, adjustments: PageAdjustments = .none) {
        recipe = PageRenderRecipe(filter: filter, adjustments: adjustments, captureQuality: quality)
        ScanPreferences.setDefault(recipe, style: true, quality: false)
    }

    private func filterButton(_ filter: ScanFilter) -> some View {
        let selected = recipe.filter == filter && recipe.adjustments == .none
        return Button { choose(filter) } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    if let image = previews[filter] {
                        Image(decorative: image, scale: 1).resizable()
                            .frame(maxWidth: .infinity).frame(height: 68).clipped()
                    } else {
                        Color.secondary.opacity(0.09).frame(height: 68)
                    }
                    if selected {
                        Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor).padding(5)
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : .secondary.opacity(0.2), lineWidth: selected ? 2 : 1))
                Text(filter.displayName).font(.footnote.weight(.medium)).foregroundStyle(selected ? Color.accentColor : Color.primary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings.style." + filter.rawValue)
    }

    /// Synthetic paper. No document from the library is read to populate Settings.
    private static func sample() -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 260, height: 184), format: format).image { context in
            let cg = context.cgContext
            UIColor(white: 0.96, alpha: 1).setFill()
            cg.fill(CGRect(x: 0, y: 0, width: 260, height: 184))
            let title: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 22), .foregroundColor: UIColor.black]
            let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.darkGray]
            ("项目验收单" as NSString).draw(at: CGPoint(x: 16, y: 13), withAttributes: title)
            ("清单编号  0618     材料明细" as NSString).draw(at: CGPoint(x: 16, y: 53), withAttributes: body)
            ("装订材料           12         合格" as NSString).draw(at: CGPoint(x: 16, y: 93), withAttributes: body)
            ("彩色样本           36         合格" as NSString).draw(at: CGPoint(x: 16, y: 128), withAttributes: body)
            cg.setStrokeColor(UIColor.gray.cgColor)
            for y in [81, 117, 153] { cg.stroke(CGRect(x: 15, y: CGFloat(y), width: 230, height: 0.5)) }
            cg.setStrokeColor(UIColor.systemRed.cgColor)
            cg.setLineWidth(3)
            cg.strokeEllipse(in: CGRect(x: 181, y: 105, width: 56, height: 56))
            let shades = [UIColor.black.withAlphaComponent(0.32).cgColor, UIColor.clear.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: shades, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 146, y: 22), options: [])
            }
        }.cgImage
    }
}
