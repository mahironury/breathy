import AppKit
import SQLite3

/// macOS'un "Gizlilik ve Güvenlik" listelerinde (Erişilebilirlik, Tam Disk Erişimi, Ekran Kaydı…)
/// kaldırılmış uygulamalardan kalan izin kayıtları. Bu kayıtlar dosya değil, macOS'un izin veritabanındaki
/// (TCC) satırlardır; uygulama silinince çoğu zaman kendiliğinden gitmez.
struct PermissionEntry: Hashable, Sendable, Codable {
    /// Örn. "kTCCServiceAccessibility".
    let service: String
    /// Paket kimliği (örn. "com.mitchellh.ghostty") ya da program yolu.
    let client: String
    let isPath: Bool
    /// Sistem veritabanında (kaldırmak yönetici şifresi ister).
    let systemWide: Bool
    let allowed: Bool
}

struct PermissionLeftover: Identifiable, Hashable, Sendable, Codable {
    var id: String { client }
    let client: String
    let isPath: Bool
    let entries: [PermissionEntry]

    var name: String { PermissionLeftovers.displayName(for: client, isPath: isPath) }
    var needsAdmin: Bool { entries.contains(where: \.systemWide) }
    /// Paket kimliğiyle kaydedilmiş olanlar macOS'un kendi aracıyla (tccutil) kaldırılabilir; yolla
    /// kaydedilenler kaldırılamaz, Sistem Ayarları'ndan elle silinir.
    var removable: Bool { !isPath }
    var serviceTitles: [String] { entries.map { PermissionLeftovers.serviceTitle($0.service) }.uniqued().sorted() }
}

enum PermissionLeftovers {
    static let systemDatabase = URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC/TCC.db")
    static func userDatabase(home: URL) -> URL { home.appending(path: "Library/Application Support/com.apple.TCC/TCC.db") }

    /// Veritabanını salt okunur açıp izin satırlarını okur. Okunamazsa (Tam Disk Erişimi yok) nil.
    static func readEntries(_ url: URL, systemWide: Bool) -> [PermissionEntry]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        var db: OpaquePointer?
        let uri = "file:" + url.path + "?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let sql = "SELECT service, client, client_type, auth_value FROM access"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        var entries: [PermissionEntry] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let service = sqlite3_column_text(statement, 0), let client = sqlite3_column_text(statement, 1) else { continue }
            entries.append(PermissionEntry(
                service: String(cString: service), client: String(cString: client),
                isPath: sqlite3_column_int(statement, 2) == 1, systemWide: systemWide,
                allowed: sqlite3_column_int(statement, 3) >= 2))
        }
        return entries
    }

    struct Result: Sendable, Equatable {
        var leftovers: [PermissionLeftover]
        /// İzin veritabanı okunabildi mi (okunamazsa Tam Disk Erişimi gerekir).
        var readable: Bool
    }

    /// Kaldırılmış uygulamaların izinleri. `isInstalled`: paket kimliği bu Mac'te kurulu bir uygulamaya
    /// (ya da uygulamanın içindeki bir yardımcıya) ait mi.
    static func find(home: URL, systemDatabase: URL = systemDatabase,
                     isInstalled: (String) -> Bool = isInstalled,
                     pathExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Result {
        let system = readEntries(systemDatabase, systemWide: true)
        let user = readEntries(userDatabase(home: home), systemWide: false)
        guard system != nil || user != nil else { return Result(leftovers: [], readable: false) }
        let all = (system ?? []) + (user ?? [])
        var byClient: [String: [PermissionEntry]] = [:]
        for entry in all where !isSystemClient(entry) {
            let missing = entry.isPath ? !pathExists(entry.client) : !isInstalled(entry.client)
            if missing { byClient[entry.client, default: []].append(entry) }
        }
        let leftovers = byClient.map { PermissionLeftover(client: $0.key, isPath: $0.value[0].isPath, entries: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return Result(leftovers: leftovers, readable: true)
    }

    /// macOS'un kendi bileşenleri (dokunulmaz) ve geçici kopyalar.
    static func isSystemClient(_ entry: PermissionEntry) -> Bool {
        if entry.isPath {
            return ["/System/", "/usr/", "/bin/", "/sbin/", "/private/var/folders/", "/Library/Apple/"]
                .contains(where: entry.client.hasPrefix)
        }
        return entry.client.hasPrefix("com.apple.")
    }

    /// Paket kimliği kurulu bir uygulamaya ait mi: LaunchServices'e, bulamazsa Spotlight'a sorulur.
    /// Çöp'teki uygulama kurulu sayılmaz. Uygulamanın içindeki yardımcılar için üst kimlik de denenir
    /// (com.firma.uygulama.helper → com.firma.uygulama).
    static func isInstalled(_ bundleID: String) -> Bool {
        var candidate = bundleID
        while true {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: candidate), !url.path.contains("/.Trash/") {
                return true
            }
            if spotlightFinds(candidate) { return true }
            let parts = candidate.split(separator: ".")
            guard parts.count > 3 else { return false }
            candidate = parts.dropLast().joined(separator: ".")
        }
    }

    private static func spotlightFinds(_ bundleID: String) -> Bool {
        guard bundleID.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              let output = CommandRunner.output("/usr/bin/mdfind", ["kMDItemCFBundleIdentifier == '\(bundleID)'"], timeout: 5)
        else { return false }
        return output.split(separator: "\n").contains { !$0.contains("/.Trash/") && $0.hasPrefix("/") }
    }

    static func displayName(for client: String, isPath: Bool) -> String {
        if isPath { return (client as NSString).lastPathComponent }
        let known: [String: String] = [
            "com.mitchellh.ghostty": "Ghostty", "com.carriez.rustdesk": "RustDesk", "com.philandro.anydesk": "AnyDesk",
            "com.teamviewer.TeamViewer": "TeamViewer", "com.knollsoft.Rectangle": "Rectangle",
            "io.tailscale.ipn.macos": "Tailscale (App Store)", "us.zoom.xos": "Zoom",
        ]
        if let name = known[client] { return name }
        guard let last = client.split(separator: ".").last else { return client }
        return last.prefix(1).uppercased() + last.dropFirst()
    }

    static func serviceTitle(_ service: String) -> String {
        let titles: [String: String] = [
            "kTCCServiceAccessibility": "Erişilebilirlik",
            "kTCCServiceSystemPolicyAllFiles": "Tam Disk Erişimi",
            "kTCCServiceScreenCapture": "Ekran ve Sistem Sesi Kaydı",
            "kTCCServiceListenEvent": "Giriş İzleme",
            "kTCCServicePostEvent": "Erişilebilirlik (olay gönderme)",
            "kTCCServiceDeveloperTool": "Geliştirici Araçları",
            "kTCCServiceAppleEvents": "Otomasyon",
            "kTCCServiceMicrophone": "Mikrofon",
            "kTCCServiceCamera": "Kamera",
            "kTCCServiceEndpointSecurityClient": "Güvenlik yazılımı uzantısı",
            "kTCCServiceSystemPolicyAppBundles": "Uygulama Yönetimi",
            "kTCCServiceSystemPolicyAppData": "Diğer uygulamaların verileri",
            "kTCCServiceSystemPolicyDocumentsFolder": "Belgeler klasörü",
            "kTCCServiceSystemPolicyDesktopFolder": "Masaüstü klasörü",
            "kTCCServiceSystemPolicyDownloadsFolder": "İndirilenler klasörü",
            "kTCCServiceSystemPolicyNetworkVolumes": "Ağ birimleri",
            "kTCCServiceSystemPolicyRemovableVolumes": "Çıkarılabilir birimler",
            "kTCCServiceBluetoothAlways": "Bluetooth",
            "kTCCServiceAddressBook": "Kişiler",
            "kTCCServiceCalendar": "Takvimler",
            "kTCCServiceReminders": "Anımsatıcılar",
            "kTCCServicePhotos": "Fotoğraflar",
            "kTCCServiceMediaLibrary": "Medya ve Apple Music",
            "kTCCServiceSpeechRecognition": "Konuşma Tanıma",
            "kTCCServiceFileProviderDomain": "Dosya sağlayıcı",
        ]
        return titles[service] ?? service.replacingOccurrences(of: "kTCCService", with: "")
    }

    // MARK: - Kaldırma

    /// macOS'un kendi aracıyla (tccutil) uygulamanın bütün izinlerini sıfırlayan komutlar.
    static func resetCommands(for leftovers: [PermissionLeftover]) -> [String] {
        leftovers.filter(\.removable)
            .filter { $0.client.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil }
            .map { "/usr/bin/tccutil reset All '\($0.client)'" }
    }

    /// Kullanıcı veritabanındakiler şifresiz, sistem veritabanındakiler yönetici izniyle kaldırılır.
    /// Yönetici izni macOS'un kendi şifre penceresiyle istenir; pencerede "Breathy" yazar (komutu Breathy
    /// çalıştırır). Dönen değer: kullanıcı vazgeçmediyse true.
    @MainActor
    static func remove(_ leftovers: [PermissionLeftover]) -> Bool {
        let userOnly = leftovers.filter { !$0.needsAdmin }
        for command in resetCommands(for: userOnly) {
            let parts = command.split(separator: " ").map { $0.replacingOccurrences(of: "'", with: "") }
            _ = CommandRunner.output(parts[0], Array(parts.dropFirst()))
        }
        let admin = resetCommands(for: leftovers.filter(\.needsAdmin))
        guard !admin.isEmpty else { return true }
        let script = admin.joined(separator: "; ").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(script)\" with administrator privileges")?.executeAndReturnError(&error)
        return error == nil
    }
}
