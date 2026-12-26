import Foundation

/// Uzaktan erişim, yönetici hesapları ve macOS'un temel korumaları.
enum AccessChecks {
    /// Bilinen uzaktan erişim araçları: (uygulama adı, başlangıç öğesi adında geçen parça).
    static let remoteTools: [(app: String, label: String)] = [
        ("AnyDesk", "anydesk"), ("TeamViewer", "teamviewer"), ("TeamViewerHost", "teamviewer"),
        ("RustDesk", "rustdesk"), ("Alpemix", "alpemix"), ("AlpemixPro", "alpemix"),
        ("Splashtop Streamer", "splashtop"), ("Jump Desktop Connect", "jumpdesktop"), ("NoMachine", "nomachine"),
        ("Parsec", "parsec"), ("LogMeIn Client", "logmein"), ("Zoho Assist", "zohoassist"),
        ("RemotePC", "remotepc"), ("DWAgent", "dwagent"), ("Chrome Remote Desktop Host", "chromoting"),
        ("ScreenConnect Client", "screenconnect"), ("ConnectWise Control", "connectwise"), ("Remote Utilities", "rutserv"),
    ]

    // MARK: - Uzaktan erişim

    static func remoteFindings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summaries: [SecurityCheckSummary]) {
        var findings: [SecurityFinding] = []
        var summaries: [SecurityCheckSummary] = []

        // Paylaşma hizmetleri. Ağ kapılarının listesi (netstat) Yerel Ağ izni olmayan uygulamalara boş
        // döndüğü için hizmetlerin açık/kapalı kaydına bakılır; Uzaktan Yönetim, ajanının çalışmasından anlaşılır.
        var open: [(id: String, title: String, detail: String)] = []
        if let disabled = env.run("/bin/launchctl", ["print-disabled", "system"]) {
            let states = serviceStates(disabled)
            if states["com.openssh.sshd"] == true {
                open.append(("ssh", "Uzaktan Oturum Açma (SSH) açık",
                             "Bu Mac'e ağ üzerinden kullanıcı adı ve şifreyle (ya da SSH anahtarıyla) komut satırından girilebilir."))
            }
            if states["com.apple.screensharing"] == true {
                open.append(("screensharing", "Ekran Paylaşma açık", "Bu Mac'in ekranı ağ üzerinden görülüp yönetilebilir."))
            }
        }
        if env.processes().contains(where: { $0.hasSuffix("/ARDAgent.app/Contents/MacOS/ARDAgent") }) {
            open.append(("ard", "Uzaktan Yönetim açık", "Bu Mac Apple Remote Desktop ile uzaktan yönetilebilir."))
        }
        for service in open {
            findings.append(SecurityFinding(
                id: "sharing-" + service.id, area: .remote, severity: .warning, title: service.title,
                detail: service.detail,
                advice: "Kullanmıyorsan kapat: Sistem Ayarları → Genel → Paylaşma. Kullanıyorsan güçlü bir şifre kullan ve yalnızca güvendiğin ağlarda açık tut.",
                action: .openSharingSettings))
        }
        summaries.append(SecurityCheckSummary(area: .remote, name: "Paylaşma hizmetleri", passed: open.isEmpty,
                                              note: open.isEmpty ? nil : "\(open.count) hizmet açık"))

        // Kurulu uzaktan erişim araçları.
        let fm = FileManager.default
        let launchFolders = ["Library/LaunchDaemons", "Library/LaunchAgents"].map(env.system) + [env.inHome("Library/LaunchAgents")]
        let launchNames = launchFolders.flatMap { (try? fm.contentsOfDirectory(atPath: $0.path)) ?? [] }.map { $0.lowercased() }
        var toolFindings = 0
        for tool in remoteTools {
            let app = [env.system("Applications/\(tool.app).app"), env.inHome("Applications/\(tool.app).app")]
                .first { fm.fileExists(atPath: $0.path) }
            let autostart = launchNames.contains { $0.contains(tool.label) }
            guard app != nil || autostart else { continue }
            if findings.contains(where: { $0.id == "remote-" + tool.label }) { continue }
            var lines = [app != nil ? "\(tool.app) kurulu." : "\(tool.app) kaldırılmış ama başlangıç öğesi duruyor."]
            if autostart { lines.append("Mac açılınca kendiliğinden başlıyor.") }
            var severity: SecuritySeverity = .warning
            if tool.label == "anydesk", let conf = try? String(contentsOf: env.system("etc/anydesk/system.conf"), encoding: .utf8),
               conf.range(of: #"unattended_access\.enabled\s*=\s*(1|true)"#, options: .regularExpression) != nil {
                lines.append("Gözetimsiz erişim açık: şifreyi bilen biri, sen bilgisayarın başında olmadan bağlanabilir.")
                severity = .critical
            }
            toolFindings += 1
            findings.append(SecurityFinding(
                id: "remote-" + tool.label, area: .remote, severity: severity,
                title: "Uzaktan erişim aracı: \(tool.app)",
                detail: lines.joined(separator: "\n"),
                advice: "Bu aracı sen kurmadıysan ya da artık kullanmıyorsan kaldır (başlangıç öğeleriyle birlikte). Kullanıyorsan gözetimsiz erişimi kapat ve gelen bağlantı geçmişine bak. Dolandırıcılar \"destek\" bahanesiyle bu araçları kurdurur.",
                path: app?.path,
                action: app == nil ? nil : .revealInFinder))
        }
        summaries.append(SecurityCheckSummary(area: .remote, name: "Uzaktan erişim araçları", passed: toolFindings == 0, note: nil))

        // Yönetici hesapları.
        if let output = env.run("/usr/bin/dscl", [".", "-read", "/Groups/admin", "GroupMembership"]) {
            let members = output.replacingOccurrences(of: "GroupMembership:", with: "")
                .split(whereSeparator: \.isWhitespace).map(String.init)
                .filter { $0 != "root" && $0 != env.currentUser }
            for member in members {
                findings.append(SecurityFinding(
                    id: "admin-" + member, area: .remote, severity: .warning,
                    title: "Başka bir yönetici hesabı: \(member)",
                    detail: "Bu Mac'te senden başka yönetici yetkisi olan bir hesap var: \(member).",
                    advice: "Hesap senin ya da tanıdığın birininse sorun yok; \"Yok say\" ile gizle. Tanımıyorsan Sistem Ayarları → Kullanıcılar ve Gruplar'dan kaldır; saldırganlar kalıcı erişim için gizli yönetici hesabı açabilir.",
                    action: .openUsersSettings))
            }
            summaries.append(SecurityCheckSummary(area: .remote, name: "Yönetici hesapları", passed: members.isEmpty,
                                                  note: "\(members.count + 1) yönetici"))
        }
        return (findings, summaries)
    }

    /// `launchctl print-disabled system` çıktısı: hizmet → açık mı. Yeni macOS "=> enabled/disabled",
    /// eskisi "=> false/true" (devre dışı mı) yazar.
    static func serviceStates(_ text: String) -> [String: Bool] {
        var states: [String: Bool] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.components(separatedBy: "=>")
            guard parts.count == 2 else { continue }
            let label = parts[0].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            switch parts[1].trimmingCharacters(in: .whitespaces) {
            case "enabled", "false": states[label] = true
            case "disabled", "true": states[label] = false
            default: break
            }
        }
        return states
    }

    // MARK: - Temel korumalar

    static func protectionFindings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summaries: [SecurityCheckSummary]) {
        var findings: [SecurityFinding] = []
        var summaries: [SecurityCheckSummary] = []
        func check(_ name: String, _ tool: String, _ args: [String], ok: (String) -> Bool,
                   finding: () -> SecurityFinding) {
            guard let output = env.run(tool, args) else {
                summaries.append(SecurityCheckSummary(area: .protections, name: name, passed: nil, note: "denetlenemedi"))
                return
            }
            let passed = ok(output)
            summaries.append(SecurityCheckSummary(area: .protections, name: name, passed: passed, note: nil))
            if !passed { findings.append(finding()) }
        }
        check("Gatekeeper", "/usr/sbin/spctl", ["--status"], ok: { $0.contains("assessments enabled") }) {
            SecurityFinding(id: "gatekeeper", area: .protections, severity: .critical, title: "Gatekeeper kapalı",
                            detail: "macOS, internetten indirilen uygulamaları açmadan önce denetlemiyor.",
                            advice: "Terminal'de `sudo spctl --master-enable` ile aç; Sistem Ayarları → Gizlilik ve Güvenlik'te \"App Store ve tanınmış geliştiriciler\" seçili olsun. Kendin kapatmadıysan bunu bir zararlı yapmış olabilir.",
                            action: .openPrivacySecuritySettings)
        }
        check("Sistem Bütünlüğü Koruması (SIP)", "/usr/bin/csrutil", ["status"],
              ok: { $0.contains("enabled.") || $0.contains("unknown") }) {
            SecurityFinding(id: "sip", area: .protections, severity: .critical, title: "Sistem Bütünlüğü Koruması kapalı",
                            detail: "macOS'un kendi dosyaları değiştirilmeye karşı korunmuyor.",
                            advice: "Kurtarma modunda Terminal'den `csrutil enable` ile aç. Kendin kapatmadıysan ciddiye al.",
                            action: nil)
        }
        check("FileVault", "/usr/bin/fdesetup", ["status"], ok: { $0.contains("FileVault is On") }) {
            SecurityFinding(id: "filevault", area: .protections, severity: .warning, title: "FileVault kapalı",
                            detail: "Disk şifrelenmemiş: Mac çalınırsa dosyaların okunabilir.",
                            advice: "Sistem Ayarları → Gizlilik ve Güvenlik → FileVault'tan aç.",
                            action: .openFileVaultSettings)
        }
        check("Güvenlik duvarı", "/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"],
              ok: { $0.contains("enabled") }) {
            SecurityFinding(id: "firewall", area: .protections, severity: .warning, title: "Güvenlik duvarı kapalı",
                            detail: "Bu Mac'teki programlara ağdan gelen bağlantılar süzülmüyor.",
                            advice: "Sistem Ayarları → Ağ → Güvenlik Duvarı'ndan aç (özellikle SSH ya da Ekran Paylaşma açıksa).",
                            action: .openFirewallSettings)
        }

        // Ağ yönlendirmeleri: hosts dosyası ve vekil sunucu.
        let hosts = hostsFindings(env)
        findings += hosts
        summaries.append(SecurityCheckSummary(area: .protections, name: "hosts dosyası",
                                              passed: !hosts.contains { $0.severity > .info }, note: nil))
        if let proxy = env.run("/usr/sbin/scutil", ["--proxy"]) {
            let enabled = proxyServers(proxy)
            if !enabled.isEmpty {
                findings.append(SecurityFinding(
                    id: "proxy-" + enabled.joined().stableHash, area: .protections, severity: .warning,
                    title: "İnternet trafiği bir vekil sunucudan geçiyor",
                    detail: "Etkin vekil sunucu ayarı: " + enabled.joined(separator: ", "),
                    advice: "Şirket ya da VPN ayarı değilse Sistem Ayarları → Ağ → (bağlantın) → Ayrıntılar → Vekil Sunucular'dan kapat. Zararlılar trafiği okumak için vekil sunucu ayarlar.",
                    action: .openNetworkSettings))
            }
            summaries.append(SecurityCheckSummary(area: .protections, name: "Vekil sunucu", passed: enabled.isEmpty, note: nil))
        }
        if let profiles = env.run("/usr/bin/profiles", ["list"]) {
            let none = profiles.contains("There are no configuration profiles") || profiles.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !none {
                findings.append(SecurityFinding(
                    id: "profiles-" + profiles.stableHash, area: .protections, severity: .warning,
                    title: "Yapılandırma profili yüklü",
                    detail: "Bu kullanıcıda bir yapılandırma profili var. Profiller sertifika, vekil sunucu ve kısıtlama ekleyebilir.\n" + shorten(profiles.trimmingCharacters(in: .whitespacesAndNewlines), 300),
                    advice: "Şirketin ya da okulun yüklemediyse Sistem Ayarları → Genel → Aygıt Yönetimi'nden kaldır.",
                    action: .openProfilesSettings))
            }
            summaries.append(SecurityCheckSummary(area: .protections, name: "Yapılandırma profilleri", passed: none, note: nil))
        }
        if let hooks = gitHooksPath(env), let launch = hiddenHookLaunch(hooks, env) {
            findings.append(SecurityFinding(
                id: "githooks-run-" + (launch.file.path + launch.line).stableHash, area: .protections, severity: .critical,
                title: "Git kancaları gizlice bir program başlatıyor",
                detail: "\(launch.reason)\nDosya: \(shortPath(launch.file.path, home: env.home.path))\nSatır: \(SecretMask.command(launch.line))\n~/.gitconfig: core.hooksPath = \(hooks)",
                advice: "Bunu sen ayarlamadıysan Mac'i internetten ayır ve buradaki diğer bulgulara bak; bu, geliştiricileri hedef alan bir casus yazılımın yöntemi. Şifrelerini ve anahtarlarını başka bir cihazdan yenile. Kesin temizlik için Mac'i silip yeni kurmak gerekir.",
                path: launch.file.path, action: .revealInFinder))
        } else if let hooks = gitHooksPath(env) {
            findings.append(SecurityFinding(
                id: "githooks-" + hooks, area: .protections, severity: .warning,
                title: "Git kancaları ortak bir klasöre yönlendirilmiş",
                detail: "~/.gitconfig: core.hooksPath = \(hooks)\nBu klasördeki betikler her git işleminde (commit, push…) çalışır.",
                advice: "Bunu sen ayarlamadıysan ~/.gitconfig'ten satırı sil ve klasördeki betiklere bak; bazı zararlılar git kancalarına kod yerleştirir.",
                path: env.inHome(".gitconfig").path, action: .revealInFinder))
        }
        return (findings, summaries)
    }

    /// hosts dosyasında tanınmış sitelerin başka adrese yönlendirilmesi.
    static let sensitiveDomains = [
        "apple.com", "icloud.com", "google.com", "gmail.com", "github.com", "microsoft.com", "live.com",
        "cloudflare.com", "paypal.com", "binance.com", "coinbase.com", "kraken.com", "ledger.com", "trezor.io",
        "metamask.io", "exodus.com", "okx.com", "bybit.com", "x.com", "twitter.com", "facebook.com", "instagram.com",
        "whatsapp.com", "telegram.org", "amazon.com", "garanti.com.tr", "isbank.com.tr", "akbank.com",
        "ziraatbank.com.tr", "yapikredi.com.tr", "turkiye.gov.tr", "virustotal.com", "malwarebytes.com",
    ]

    static func hostsFindings(_ env: SecurityEnvironment) -> [SecurityFinding] {
        guard let text = try? String(contentsOf: env.system("etc/hosts"), encoding: .utf8) else { return [] }
        let ignored: Set<String> = ["localhost", "broadcasthost", "ip6-localhost", "ip6-loopback"]
        var sensitive: [String] = []
        var others: [String] = []
        for raw in text.split(separator: "\n") {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 2 else { continue }
            for name in fields.dropFirst() where !ignored.contains(name.lowercased()) {
                let lower = name.lowercased()
                if sensitiveDomains.contains(where: { lower == $0 || lower.hasSuffix("." + $0) }) {
                    sensitive.append("\(name) → \(fields[0])")
                } else {
                    others.append("\(name) → \(fields[0])")
                }
            }
        }
        var findings: [SecurityFinding] = []
        let path = env.system("etc/hosts").path
        if !sensitive.isEmpty {
            findings.append(SecurityFinding(
                id: "hosts-" + sensitive.joined().stableHash, area: .protections, severity: .critical,
                title: "Tanınmış siteler başka adrese yönlendirilmiş",
                detail: "/etc/hosts: " + sensitive.joined(separator: ", "),
                advice: "Bu siteleri açtığında sahte bir sunucuya gidiyor olabilirsin. Satırları sen eklemediysen /etc/hosts'tan sil (yönetici şifresi gerekir) ve o sitelerdeki şifrelerini değiştir.",
                path: path, action: .revealInFinder))
        }
        if !others.isEmpty {
            findings.append(SecurityFinding(
                id: "hosts-other-" + others.joined().stableHash, area: .protections, severity: .info,
                title: "hosts dosyasında özel kayıtlar var",
                detail: "/etc/hosts: " + others.prefix(8).joined(separator: ", ") + (others.count > 8 ? " …" : ""),
                advice: "Geliştirme için eklediysen olağan. Tanımadığın satırlar varsa sil.",
                path: path, action: .revealInFinder))
        }
        return findings
    }

    /// `scutil --proxy` çıktısından etkin vekil sunucular.
    static func proxyServers(_ text: String) -> [String] {
        var values: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { values[parts[0]] = parts[1] }
        }
        var servers: [String] = []
        for kind in ["HTTP", "HTTPS", "SOCKS"] where values["\(kind)Enable"] == "1" {
            servers.append("\(kind) \(values["\(kind)Proxy"] ?? "?"):\(values["\(kind)Port"] ?? "?")")
        }
        if values["ProxyAutoConfigEnable"] == "1" {
            servers.append("otomatik ayar " + (values["ProxyAutoConfigURLString"] ?? "?"))
        }
        return servers
    }

    /// Ortak kanca klasöründeki betiklerde, gizlice program başlatan ya da tehlikeli bir komut çalıştıran
    /// ilk satır. Betikler yalnızca okunur.
    static func hiddenHookLaunch(_ hooksPath: String, _ env: SecurityEnvironment) -> (file: URL, line: String, reason: String)? {
        var path = hooksPath.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if path.hasPrefix("~/") { path = env.home.path + path.dropFirst(1) }
        guard path.hasPrefix("/") else { return nil }
        let folder = URL(fileURLWithPath: path)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasSuffix(".sample") }
        for name in names.sorted().prefix(60) {
            let file = folder.appending(path: name).resolvingSymlinksInPath()
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true, (values?.fileSize ?? .max) <= 262_144,
                  let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for raw in text.split(separator: "\n") {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#") else { continue }
                if CommandChecks.hiddenLibraryLaunch(line) != nil {
                    return (file, line, "Her git işleminde (commit, checkout…) ~/Library içindeki bir program arka planda başlatılıyor.")
                }
                if let verdict = CommandAnalysis.analyze(line), verdict.severity == .critical {
                    return (file, line, verdict.reason)
                }
            }
        }
        return nil
    }

    /// ~/.gitconfig'te core.hooksPath (git'i çalıştırmadan okunur; Komut Satırı Araçları yoksa
    /// /usr/bin/git kurulum penceresi açardı).
    static func gitHooksPath(_ env: SecurityEnvironment) -> String? {
        guard let text = try? String(contentsOf: env.inHome(".gitconfig"), encoding: .utf8) else { return nil }
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.lowercased().hasPrefix("hookspath") else { continue }
            return line.split(separator: "=", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }
}
