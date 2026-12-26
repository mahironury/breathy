import AppKit

/// Güçlü izinleri olan uygulamalar: Tam Disk Erişimi, Erişilebilirlik, Giriş İzleme ve Ekran Kaydı.
/// Bu izinler bir programa bütün dosyaları okumayı, tuşları kaydetmeyi, ekranı görmeyi ya da Mac'i
/// kullanıcı yerine kullanmayı sağlar; uzaktan erişim yazılımları (ör. LawfulRAT) tam olarak bunları ister.
/// macOS'un izin veritabanı salt okunur okunur. Breathy hiçbir izni değiştirmez; kararı kullanıcı verir.
enum PermissionChecks {
    /// Denetlenen izinler. macOS 27.3'teki "System & App Protection Override" izninin veritabanındaki adı
    /// henüz bilinmiyor; bilinmeden eklenmez (yanlış adla hiçbir şey yakalanmaz, sessizce geçerdi).
    static let strongServices: Set<String> = [
        "kTCCServiceSystemPolicyAllFiles", "kTCCServiceAccessibility", "kTCCServiceListenEvent",
        "kTCCServiceScreenCapture", "kTCCServicePostEvent",
    ]

    /// İzni taşıyan, bu Mac'te bulunan program.
    struct Holder: Equatable {
        let client: String
        let name: String
        let path: String
        let services: [String]
        let signature: CodeSignature
    }

    enum Verdict: Equatable {
        /// macOS'un kendi programı ya da geçici güvenilir kopya: listelenmez.
        case skip
        /// Olağan: yalnızca "güçlü izinli uygulamalar" listesinde görünür.
        case list
        case finding(SecurityFinding)
    }

    static func findings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summary: SecurityCheckSummary) {
        let name = "Güçlü izinli uygulamalar"
        guard let entries = env.permissions() else {
            return ([], SecurityCheckSummary(area: .apps, name: name, passed: nil,
                                             note: "denetlenemedi: Breathy'nin Tam Disk Erişimi gerekiyor"))
        }
        var byClient: [String: [PermissionEntry]] = [:]
        for entry in entries where entry.allowed && strongServices.contains(entry.service) && entry.client != env.ownBundleID {
            byClient[entry.client, default: []].append(entry)
        }
        var findings = [env.ownAccessRule()?.finding].compactMap { $0 }
        let own = findings.count
        var listed: [Holder] = []
        for client in byClient.keys.sorted() {
            let list = byClient[client] ?? []
            guard let holder = resolve(client, isPath: list.first?.isPath ?? false,
                                       services: list.map(\.service), env) else { continue }
            switch evaluate(holder, env) {
            case .skip: continue
            case .list: listed.append(holder)
            case .finding(let finding): findings.append(finding)
            }
        }
        let total = findings.count - own + listed.count
        if !listed.isEmpty { findings.append(listFinding(listed)) }
        let problems = findings.filter { $0.severity > .info }.count
        return (findings, SecurityCheckSummary(area: .apps, name: name, passed: problems == 0,
                                               note: "\(total) uygulama"))
    }

    /// İzin kaydının sahibini bulur. Bu Mac'te olmayanlar (silinmiş uygulamaların izinleri) burada
    /// değil, izin kalıntıları bölümünde gösterilir.
    static func resolve(_ client: String, isPath: Bool, services: [String], _ env: SecurityEnvironment) -> Holder? {
        let url: URL
        if isPath {
            guard FileManager.default.fileExists(atPath: client) else { return nil }
            url = URL(fileURLWithPath: client)
        } else {
            guard let found = env.locateApp(client) else { return nil }
            url = found
        }
        let titles = services.map(PermissionLeftovers.serviceTitle).uniqued().sorted()
        return Holder(client: client, name: displayName(url, env), path: url.path,
                      services: titles, signature: env.signature(url))
    }

    /// Uygulamalar klasöründekiler Finder'daki adıyla; başka yerdekiler (kullanıcının pek görmediği)
    /// paketin kendi bildirdiği adla gösterilir ("claude.app" → "Claude Code"). Program bir paketin
    /// içindeyse ad paketten alınır.
    static func displayName(_ url: URL, _ env: SecurityEnvironment) -> String {
        let path = url.path
        guard let range = path.range(of: ".app/") ?? (path.hasSuffix(".app") ? path.range(of: ".app", options: .backwards) : nil) else {
            return url.lastPathComponent
        }
        let app = URL(fileURLWithPath: String(path[..<range.lowerBound]) + ".app")
        let folderName = app.deletingPathExtension().lastPathComponent
        let applications = [env.system("Applications"), env.inHome("Applications")].map { $0.path + "/" }
        if applications.contains(where: app.path.hasPrefix) { return folderName }
        let info = (try? Data(contentsOf: app.appending(path: "Contents/Info.plist")))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        let declared = (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String)
        return declared.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? folderName
    }

    static func evaluate(_ holder: Holder, _ env: SecurityEnvironment) -> Verdict {
        let signature = holder.signature
        if signature.kind == .apple { return .skip }
        let protected = ["System", "usr", "bin", "sbin", "Library/Apple"].map { env.system($0).path + "/" }
        if protected.contains(where: holder.path.hasPrefix) { return .skip }
        // Güvenilir imzalı ya da kendi sertifikasıyla imzalı (geliştiricinin kendi derlemesi).
        let vouched = signature.isTrusted || signature.kind == .otherCertificate
        let temporary = ["private/var/folders", "var/folders"].map { env.system($0).path + "/" }
        let inTemporary = temporary.contains(where: holder.path.hasPrefix)
        // Tarayıcıların güncelleme sırasında geçici klasöre koyduğu imzalı kopyalar (ör. Chrome'un code_sign_clone'u).
        if inTemporary && vouched { return .skip }

        let home = env.home.path
        let imitation = holder.client.hasPrefix("com.apple.") || holder.client.hasPrefix("apple.")
            || StartupChecks.systemAppNames.contains(holder.name)
        // Gizli klasör, /tmp, ortak klasör ve önbellek imzalı program için de olağan değildir. ~/Library ise
        // olağandır (Claude Code, JetBrains araçları, otomatik güncelleyiciler oraya kurulur); orada
        // yalnızca imzasız ya da geçici imzalı program şüphelidir.
        let place = StartupChecks.suspiciousLocation(holder.path, env)
            ?? (inTemporary ? "geçici klasörde (/var/folders)" : nil)
            ?? (!vouched && holder.path.hasPrefix(home + "/Library/") ? "Kitaplık klasöründe (~/Library)" : nil)

        let severity: SecuritySeverity
        let title: String
        if imitation {
            severity = .critical
            title = "\(holder.name) Apple programı gibi görünüyor ama değil"
        } else if let place {
            severity = vouched ? .warning : .critical
            title = "Güçlü izinli \(holder.name) \(place)"
        } else if signature.kind == .invalid {
            severity = .critical
            title = "Güçlü izinli \(holder.name) değiştirilmiş olabilir"
        } else if !vouched {
            severity = .warning
            title = "\(holder.name) imzasız ama güçlü izinleri var"
        } else {
            return .list
        }
        let lists = holder.services.joined(separator: ", ")
        let detail = [
            "İzinler: \(lists).",
            "Konum: " + shortPath(holder.path, home: home) + (holder.client != holder.path ? " · \(holder.client)" : ""),
            "İmza: \(signature.description)",
        ].joined(separator: "\n")
        let advice = severity == .critical
            ? "Bu programı tanımıyorsan izinlerini hemen kapat: Sistem Ayarları → Gizlilik ve Güvenlik'te \(lists) listelerinde \(holder.name) satırını kapat ya da \"−\" ile sil. Sonra programı Çöp'e taşı. Bu izinlerle tuşlarını, ekranını ve dosyalarını görebilir; son günlerde girdiğin şifreleri başka bir cihazdan değiştir."
            : "Kendi kurduğun ya da derlediğin bir programsa olağan; \"Yok say\" ile gizle. Tanımıyorsan Sistem Ayarları → Gizlilik ve Güvenlik'te \(lists) listelerinden iznini kapat."
        return .finding(SecurityFinding(
            id: "strongperm-" + holder.client, area: .apps, severity: severity, title: title,
            detail: detail, advice: advice, path: holder.path, action: .openPrivacySecuritySettings))
    }

    /// Olağan görünen güçlü izinli uygulamaların listesi. Kimliği listedeki uygulamalardan üretilir:
    /// "Yok say" ile gizlense de listeye yeni bir uygulama girince yeniden görünür.
    static func listFinding(_ holders: [Holder]) -> SecurityFinding {
        let sorted = holders.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let key = holders.map(\.client).sorted().joined(separator: "\n").stableHash
        return SecurityFinding(
            id: "strongperm-list-" + key, area: .apps, severity: .info,
            title: "Güçlü izinleri olan \(holders.count) uygulama",
            detail: sorted.map { "• \($0.name): \($0.services.joined(separator: ", "))" }.joined(separator: "\n"),
            advice: "Bu uygulamalar bütün dosyalarını okuyabilir, ekranını görebilir ya da Mac'i senin yerine kullanabilir. Hepsini tanıyor ve kullanıyorsan sorun yok. Tanımadığın ya da artık kullanmadığın varsa Sistem Ayarları → Gizlilik ve Güvenlik'te iznini kapat. \"Yok say\" dersen listeye yeni bir uygulama girene kadar gizlenir.",
            action: .openPrivacySecuritySettings)
    }

    // MARK: - Uygulamada

    /// İki izin veritabanını salt okunur okur. Güçlü izinler sistem veritabanındadır; o okunamazsa nil.
    static func livePermissions(home: URL) -> [PermissionEntry]? {
        let system = PermissionLeftovers.readEntries(PermissionLeftovers.systemDatabase, systemWide: true)
        let user = PermissionLeftovers.readEntries(PermissionLeftovers.userDatabase(home: home), systemWide: false)
        guard let system else { return nil }
        return system + (user ?? [])
    }

    /// Paket kimliğinin bu Mac'teki uygulaması; Çöp'teki sayılmaz.
    static func liveLocate(_ bundleID: String) -> URL? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              !url.path.contains("/.Trash/") else { return nil }
        return url
    }
}
