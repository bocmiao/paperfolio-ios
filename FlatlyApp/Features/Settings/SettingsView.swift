import SwiftUI
import FlatlyCore

/// App settings, presented as a sheet from the library.
struct SettingsView: View {
    @Environment(AppLockManager.self) private var lock
    @Environment(\.dismiss) private var dismiss
    @AppStorage("scanQuality") private var scanQuality: ScanQuality = .standard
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
                privacySection
                securitySection
                scanningSection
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
            ScanQualityMenu(selection: $scanQuality)
        } header: {
            Text("扫描清晰度")
        } footer: {
            Text("按最长边保留像素，小图保持原尺寸。拍摄、相册和文件导入共用这个选项。纸序相机保留原色，增强可在编辑时选择。")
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
