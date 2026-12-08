import AppIntents

struct ScanDocumentIntent: AppIntent {
    static var title: LocalizedStringResource { "扫描纸质文稿" }
    static var openAppWhenRun: Bool { true }

    @MainActor
    func perform() async throws -> some IntentResult {
        QuickActionInbox.shared.pending = .shortcutScan
        return .result()
    }
}

struct PaperfolioShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ScanDocumentIntent(),
                    phrases: ["用\(.applicationName)扫描文稿", "Scan a document with \(.applicationName)"],
                    shortTitle: "扫描文稿", systemImageName: "doc.viewfinder")
    }
}
