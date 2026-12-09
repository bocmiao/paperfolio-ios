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

    /// First, so the promise is visible without scrolling.
    private var privacySection: some View {
        Section {
            Label("Everything is processed on your device. Offscan never connects to the internet.", systemImage: "lock.shield")
            Label("No ads, no subscriptions.", systemImage: "heart")
        } header: {
            Text("Privacy")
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

    /// Technical choices most people never change: which camera Scan opens and, for Offscan's
    /// camera, edge review. Every section has a header, so the spacing between them is even.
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
            LabeledContent("文字提取", value: "按需手动提取")
                .accessibilityHint("拍摄、导入和导出图片 PDF 都不会启动文字提取。")
            LabeledContent("Version", value: versionString)
            NavigationLink("开源许可") { ScrollView { Text((try? String(contentsOf: Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt") ?? URL(fileURLWithPath: "/"), encoding: .utf8)) ?? "Offscan · MIT · Copyright 2026 Bartosz Piech").font(.footnote).textSelection(.enabled).padding() }.navigationTitle("开源许可") }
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

#if DEBUG
struct SettingsView_Previews: PreviewProvider {
    static var previews: some View {
        SettingsView()
            .environment(AppLockManager())
    }
}
#endif
