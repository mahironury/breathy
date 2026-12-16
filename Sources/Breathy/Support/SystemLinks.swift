import AppKit

/// Sistem Ayarları'na ve Finder'a kısayollar.
enum SystemLinks {
    /// Sistem Ayarları → Gizlilik ve Güvenlik → Tam Disk Erişimi.
    static func openFullDiskAccess() {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
        ]
        for string in candidates {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }

    /// Sistem Ayarları → Apple Hesabı (iCloud → Depolamayı Yönet buradan).
    static func openICloudSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings",
            "x-apple.systempreferences:com.apple.preferences.AppleIDPrefPane",
        ]
        for string in candidates {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }

    /// Klasörü Finder'da aç.
    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    /// Güvenlik bulgusunun önerdiği yer: Finder ya da Sistem Ayarları'nın ilgili bölümü.
    static func perform(_ action: SecurityAction, path: String?) {
        let pane: String
        switch action {
        case .revealInFinder:
            guard let path else { return }
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: path) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                NSWorkspace.shared.open(url.deletingLastPathComponent())
            }
            return
        case .openSharingSettings: pane = "com.apple.Sharing-Settings.extension"
        case .openLoginItemsSettings: pane = "com.apple.LoginItems-Settings.extension"
        case .openPrivacySecuritySettings: pane = "com.apple.settings.PrivacySecurity.extension"
        case .openFileVaultSettings: pane = "com.apple.settings.PrivacySecurity.extension?FileVault"
        case .openFirewallSettings: pane = "com.apple.Network-Settings.extension?Firewall"
        case .openNetworkSettings: pane = "com.apple.Network-Settings.extension"
        case .openUsersSettings: pane = "com.apple.Users-Groups-Settings.extension"
        case .openProfilesSettings: pane = "com.apple.Profiles-Settings.extension"
        }
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }

    /// Breathy.app'i Finder'da seçili göster (izin listesine sürüklemek için).
    static func openTrash() {
        NSWorkspace.shared.open(TrashService.user.localTrash)
    }

    static func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// Yeniden başlat (izin verildikten sonra ya da güncellemeden sonra). Yeni açılan kopya
    /// `--replace-running` ile başlar: tek Breathy kuralı onu tutar, bu süreci kapatır
    /// (bu süreç kendiliğinden kapanmazsa zorla).
    @MainActor
    static func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = [SingleInstance.replaceFlag]
        // Tamamlanma arka plan kuyruğunda çağrılır; @Sendable olmazsa ana aktör denetimi çökertir.
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { @Sendable _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }
}
