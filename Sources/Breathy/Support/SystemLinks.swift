import AppKit

/// Sistem Ayarları'na ve Finder'a kısayollar.
enum SystemLinks {
    /// Sistem Ayarları → Gizlilik ve Güvenlik → Tam Disk Erişimi.
    /// Eski bağlantı macOS 27.3'te desteklenmiyor; yalnızca yenisi hiç açılamazsa denenir.
    static let fullDiskAccessLinks = [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
    ]

    /// macOS 27.3'ten beri izin ekranı farklı: listeye sürüklenemiyor, uygulama "+" ile ekleniyor ve önce yalnızca
    /// bazı klasörleri seçmek öneriliyor.
    static func hasFolderChoice(_ version: OperatingSystemVersion) -> Bool {
        (version.majorVersion, version.minorVersion) >= (27, 3)
    }

    /// Tam Disk Erişimi'ni verme adımları. Bağlantı 27.3'te yalnızca "Gizlilik ve Güvenlik" sayfasını açabildiği için
    /// yol baştan yazılır. Ayarlar sistem dilinde göründüğünden düğmelerin İngilizce adları da verilir
    /// (adlar 27.3.1'in kendi metinlerinden).
    static func fullDiskAccessSteps(
        _ version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        app: URL = Bundle.main.bundleURL
    ) -> String {
        guard hasFolderChoice(version) else {
            return "Sistem Ayarları → Gizlilik ve Güvenlik → Tam Disk Erişimi'nde Breathy'yi aç. Listede yoksa Finder'da gösterilen Breathy'yi listeye sürükle."
        }
        let folder = (app.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        return """
        1. Sistem Ayarları → Gizlilik ve Güvenlik → Tam Disk Erişimi (Full Disk Access) sayfasına git.
        2. Breathy listede kapalıysa aç, yoksa "+" ile ekle. Bulunduğu klasör: \(folder)
        3. Sorulursa "Klasörleri Seç" (Choose Folders) yerine "Sistem Korumalarını Atla"yı (Bypass System Protections) seç; yalnızca klasör seçersen tarama eksik kalır.
        4. Çıkan maddeleri onayla ve "Tam Disk Erişimini Aç"a (Turn On Full Disk Access) bas.
        """
    }

    static func openFullDiskAccess() {
        for string in fullDiskAccessLinks {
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
    @MainActor
    static func perform(_ action: SecurityAction, path: String?) {
        let pane: String
        switch action {
        case .revealInFinder:
            guard let path else { return }
            NSWorkspace.shared.activateFileViewerSelecting([revealTarget(for: path)])
            return
        case .openSharingSettings: pane = "com.apple.Sharing-Settings.extension"
        case .openLoginItemsSettings: pane = "com.apple.LoginItems-Settings.extension"
        case .openPrivacySecuritySettings: pane = "com.apple.settings.PrivacySecurity.extension"
        case .renewFullDiskAccess:
            OwnAccessRule.renew()
            return
        case .openFileVaultSettings: pane = "com.apple.settings.PrivacySecurity.extension?FileVault"
        case .openFirewallSettings: pane = "com.apple.Network-Settings.extension?Firewall"
        case .openNetworkSettings: pane = "com.apple.Network-Settings.extension"
        case .openUsersSettings: pane = "com.apple.Users-Groups-Settings.extension"
        case .openProfilesSettings: pane = "com.apple.Profiles-Settings.extension"
        case .openSoftwareUpdateSettings: pane = "com.apple.Software-Update-Settings.extension"
        }
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }

    /// Finder'da gösterilecek yer: dosya yoksa hâlâ duran en yakın üst klasör. Yalnızca seçili gösterilir, hiçbir
    /// zaman açılmaz: üst klasör bir uygulama paketiyse açmak o uygulamayı çalıştırırdı.
    static func revealTarget(for path: String) -> URL {
        var url = URL(fileURLWithPath: path)
        while url.path != "/", !FileManager.default.fileExists(atPath: url.path) { url.deleteLastPathComponent() }
        return url
    }

    static func openTrash() {
        NSWorkspace.shared.open(TrashService.user.localTrash)
    }

    /// Breathy.app'i Finder'da seçili göster (izin listesine eklerken yerini görmek için).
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
