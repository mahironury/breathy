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
    /// Sistem veritabanında mı (Tam Disk Erişimi, Erişilebilirlik, Ekran Kaydı gibi güçlü izinler orada).
    let systemWide: Bool
    let allowed: Bool
}

struct PermissionLeftover: Identifiable, Hashable, Sendable, Codable {
    var id: String { client }
    let client: String
    let isPath: Bool
    let entries: [PermissionEntry]

    var name: String { PermissionLeftovers.displayName(for: client, isPath: isPath) }
    /// Paket kimliğiyle kaydedilmiş olanlar macOS'un kendi aracıyla (tccutil) kaldırılabilir; yolla
    /// kaydedilenler kaldırılamaz, Sistem Ayarları'ndan elle silinir.
    var removable: Bool { !isPath }
    var serviceTitles: [String] { entries.map { PermissionLeftovers.serviceTitle($0.service) }.uniqued().sorted() }
}

enum PermissionLeftovers {
    static let systemDatabase = URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC/TCC.db")
    static func userDatabase(home: URL) -> URL { home.appending(path: "Library/Application Support/com.apple.TCC/TCC.db") }

    /// Veritabanını salt okunur açıp izin satırlarını okur. Okunamazsa (Tam Disk Erişimi yok) nil.
    /// Sistem veritabanı her Mac'te vardır: görünmüyorsa "boş" değil "okunamadı" demektir. Kullanıcınınki
    /// ise macOS 27'den beri yalnızca macOS'un görebildiği bir yerdedir ve burada bulunmaz.
    static func readEntries(_ url: URL, systemWide: Bool) -> [PermissionEntry]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return systemWide ? nil : [] }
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
        /// Sistemin izin veritabanı okunabildi mi (okunamazsa Tam Disk Erişimi gerekir).
        var readable: Bool
        /// Kamera, mikrofon ve otomasyon gibi kullanıcıya özel izinler de görülebildi mi.
        var perUserVisible = true
    }

    /// Kaldırılmış uygulamaların izinleri. `isInstalled`: paket kimliği bu Mac'te kurulu bir uygulamaya
    /// (ya da uygulamanın içindeki bir yardımcıya) ait mi.
    static func find(home: URL, systemDatabase: URL = systemDatabase,
                     isInstalled: (String) -> Bool = isInstalled,
                     pathExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Result {
        let system = readEntries(systemDatabase, systemWide: true)
        let user = readEntries(userDatabase(home: home), systemWide: false)
        guard let system else { return Result(leftovers: [], readable: false) }
        let perUserVisible = user != nil && FileManager.default.fileExists(atPath: userDatabase(home: home).path)
        let all = system + (user ?? [])
        var byClient: [String: [PermissionEntry]] = [:]
        for entry in all where !isSystemClient(entry) {
            let missing = entry.isPath ? !pathExists(entry.client) : !isInstalled(entry.client)
            if missing { byClient[entry.client, default: []].append(entry) }
        }
        let leftovers = byClient.map { PermissionLeftover(client: $0.key, isPath: $0.value[0].isPath, entries: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return Result(leftovers: leftovers, readable: true, perUserVisible: perUserVisible)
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

    /// Yer tutucuların kısa süre durduğu klasör. LaunchServices /tmp altındaki uygulamaları tanımadığı için
    /// kullanıcı klasöründe; her kaldırmadan sonra silinir.
    static var placeholderDirectory: URL {
        ResultStore.directory.appending(path: "izin-temizligi", directoryHint: .isDirectory)
    }

    /// Yolla kaydedilenler ve tuhaf karakterli kimlikler elenir.
    static func resettableClients(_ leftovers: [PermissionLeftover]) -> [String] {
        leftovers.filter(\.removable).map(\.client)
            .filter { $0.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil }
    }

    /// Silinmiş uygulamaların izin kayıtlarını macOS'un kendi aracıyla (tccutil) kaldırır. Şifre gerekmez.
    ///
    /// tccutil yalnızca bu Mac'te kurulu bir uygulamanın kimliğini kabul eder ("No such bundle identifier");
    /// silinmiş uygulama için tek başına hiçbir şey yapmaz. Bu yüzden aynı kimlikte, hiçbir şey yapmayan
    /// bir paket bir anlığına tanıtılır (çalıştırılmaz), kayıt silinir, paket hemen kaldırılır.
    /// Sonuca tccutil'in sözüyle değil, veritabanı yeniden okunarak karar verilir (bkz. AppModel).
    static func remove(_ leftovers: [PermissionLeftover], in directory: URL = placeholderDirectory,
                       isInstalled: (String) -> Bool = isInstalled) {
        for client in resettableClients(leftovers) {
            // Bu arada yeniden kurulduysa dokunma: geçerli izinlerini silerdik.
            guard !isInstalled(client) else { continue }
            withPlaceholder(client, in: directory) {
                _ = CommandRunner.output("/usr/bin/tccutil", ["reset", "All", client])
            }
        }
    }

    static func withPlaceholder(_ bundleID: String, in directory: URL, _ body: () -> Void) {
        let fm = FileManager.default
        let app = directory.appending(path: "\(UUID().uuidString).app", directoryHint: .isDirectory)
        defer {
            _ = CommandRunner.output(lsregister, ["-u", app.path])
            try? fm.removeItem(at: directory)
        }
        let info: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleName": "Breathy yer tutucu",
                                   "CFBundlePackageType": "APPL", "CFBundleVersion": "1",
                                   "CFBundleExecutable": "yer-tutucu"]
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        let program = contents.appending(path: "MacOS/yer-tutucu")  // program dosyası yoksa tccutil paketi tanımıyor
        guard let data = try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0),
              (try? fm.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil,
              (try? data.write(to: contents.appending(path: "Info.plist"))) != nil,
              fm.createFile(atPath: program.path, contents: Data("#!/bin/sh\nexit 0\n".utf8),
                            attributes: [.posixPermissions: 0o755]),
              LSRegisterURL(app as CFURL, true) == noErr else { return }
        body()
    }

    private static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/"
        + "LaunchServices.framework/Support/lsregister"
}
