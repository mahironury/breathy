import Foundation

/// Açılışta çalışan öğeler, gizli yerlere konmuş uygulamalar, bilinen zararlı izleri ve çalışan süreçler.
enum StartupChecks {
    /// Geliştirici araçlarının programlarını koyduğu, gizli ama olağan klasörler.
    static let ordinaryHiddenFolders: Set<String> = [
        ".local", ".cargo", ".rustup", ".bun", ".nvm", ".volta", ".deno", ".orbstack", ".docker", ".colima",
        ".npm", ".pyenv", ".rbenv", ".sdkman", ".gem", ".claude", ".cursor", ".vscode", ".codeium", ".ollama",
        ".lima", ".fnm", ".asdf", ".mise", ".config", ".oh-my-zsh", ".dotnet", ".gradle", ".m2", ".pub-cache",
        ".swiftpm", ".kube", ".terraform.d", ".zsh", ".nix-profile", ".tailscale", ".pnpm", ".yarn", ".nuget",
        ".cache", ".wasmtime", ".foundry", ".android", ".gcloud", ".aws", ".codex", ".gemini", ".windsurf",
    ]

    /// macOS'un kendi uygulama ve süreç adları: bunları taklit eden, Apple imzalı olmayan her şey şüphelidir.
    static let systemAppNames: Set<String> = [
        "Finder", "System Settings", "System Preferences", "Terminal", "Safari", "Dock", "Spotlight",
        "Software Update", "SoftwareUpdate", "App Store", "Activity Monitor", "Keychain Access", "loginwindow",
        "AccountsHelper", "Accounts", "Console", "Siri", "Notification Center", "SystemUIServer", "Login Items",
        "CoreServicesUIAgent", "XProtect", "MRT", "Installer",
    ]

    /// Bilinen zararlı yazılımların bıraktığı izler (ev klasörüne göre). Güvenlik firmalarının
    /// 2025–2026 raporlarından.
    static let knownBadHomePaths: [(path: String, what: String)] = [
        ("Library/Caches/com.apple.finder/Finder.app", "Finder taklidi yapan bir arka kapı (MacSync/PamStealer ailesi)"),
        ("Library/Application Support/com.apple.finder.monitor", "Finder taklidi yapan bir casus yazılımın klasörü"),
        ("Library/Caches/com.apple.finder.monitor", "Finder taklidi yapan bir casus yazılımın klasörü"),
        ("Library/HTTPStorages/com.apple.finder.monitor", "Finder taklidi yapan bir casus yazılımın klasörü"),
        ("Library/Application Support/.com.apple.accountsd", "Hesap hizmeti taklidi yapan gizli klasör (AMOS ailesi)"),
        ("Library/Application Support/com.apple.updateservice", "Apple güncellemesi taklidi yapan bir uzaktan erişim yazılımının klasörü (LawfulRAT)"),
        ("Library/Caches/com.apple.softwareupdate/SoftwareUpdate", "Yazılım Güncelleme taklidi yapan bir bilgi hırsızı (DownTheDRAIN)"),
        ("Library/Caches/com.apple.softwareupdate/suagent", "Yazılım Güncelleme taklidi yapan bir bilgi hırsızı (DownTheDRAIN)"),
        ("Library/Caches/com.apple.frameworks/com.apple.syslogd", "Sistem hizmeti taklidi yapan bir bilgi hırsızı (DownTheDRAIN)"),
        ("Library/Caches/com.apple.securityd/com.apple.periodic", "Sistem hizmeti taklidi yapan bir bilgi hırsızı (DownTheDRAIN)"),
        ("Library/Caches/com.apple.update", "Apple güncellemesi taklidi yapan bir bilgi hırsızı (DownTheDRAIN)"),
        (".agent", "AMOS arka kapısının başlatıcı betiği"),
        (".mainhelper", "AMOS arka kapısının programı"),
        (".helper", "AMOS arka kapısının programı"),
    ]

    /// Tanınmış şirketlerin başlangıç öğesi önekleri ve imzalarındaki ekip kimliği. Bu önekle başlayıp
    /// başka biri tarafından imzalanmış öğe taklittir.
    static let vendorLabels: [(prefix: String, teamID: String?, name: String)] = [
        ("com.apple.", nil, "Apple"),
        ("com.google.", "EQHXZ8M8AV", "Google"),
        ("com.microsoft.", "UBF8T346G9", "Microsoft"),
    ]

    static let interpreters: Set<String> = ["bash", "sh", "zsh", "dash", "ksh", "osascript", "python", "python3",
                                            "perl", "ruby", "node"]

    /// Yol şüpheli bir yerdeyse nedenini verir.
    static func suspiciousLocation(_ path: String, _ env: SecurityEnvironment) -> String? {
        let home = env.home.path
        let tempRoots = ["tmp", "private/tmp", "private/var/tmp", "var/tmp"].map { env.system($0).path + "/" }
        if tempRoots.contains(where: path.hasPrefix) { return "geçici klasörde (/tmp)" }
        if path.hasPrefix(env.system("Users/Shared").path + "/") { return "ortak klasörde (/Users/Shared)" }
        if path.hasPrefix(home + "/Library/Caches/") { return "önbellek klasöründe" }
        let relative = path.hasPrefix(home + "/") ? String(path.dropFirst(home.count + 1)) : path
        let components = relative.split(separator: "/").map(String.init)
        if let hidden = components.dropLast().first(where: { $0.hasPrefix(".") && $0 != "." && $0 != ".." }),
           !ordinaryHiddenFolders.contains(hidden) {
            return "gizli bir klasörde (\(hidden))"
        }
        if let last = components.last, last.hasPrefix("."), path.hasPrefix(home + "/") {
            return "gizli bir dosya olarak"
        }
        return nil
    }

    // MARK: - Başlangıç öğeleri (launchd)

    static func launchItemFindings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summary: SecurityCheckSummary) {
        let folders: [(URL, String)] = [
            (env.inHome("Library/LaunchAgents"), "oturum açınca çalışır"),
            (env.system("Library/LaunchAgents"), "her kullanıcı oturumunda çalışır"),
            (env.system("Library/LaunchDaemons"), "Mac açılınca yönetici yetkisiyle çalışır"),
        ]
        let home = env.home.path
        var findings: [SecurityFinding] = []
        var count = 0
        for (folder, when) in folders {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names.sorted() where name.hasSuffix(".plist") {
                count += 1
                let plist = folder.appending(path: name)
                guard let data = try? Data(contentsOf: plist),
                      let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                else { continue }
                let label = dict["Label"] as? String ?? String(name.dropLast(6))
                let arguments = dict["ProgramArguments"] as? [String] ?? []
                guard var program = dict["Program"] as? String ?? arguments.first else { continue }
                if program.hasPrefix("~/") { program = home + program.dropFirst(1) }
                if let finding = evaluateLaunchItem(label: label, program: program, arguments: arguments,
                                                    interval: dict["StartInterval"] as? Int, plist: plist,
                                                    when: when, env: env) {
                    findings.append(finding)
                }
            }
        }
        let problems = findings.filter { $0.severity > .info }.count
        return (findings, SecurityCheckSummary(area: .startup, name: "Başlangıç öğeleri",
                                               passed: problems == 0, note: "\(count) öğe"))
    }

    static func evaluateLaunchItem(label: String, program: String, arguments: [String], interval: Int?,
                                   plist: URL, when: String, env: SecurityEnvironment) -> SecurityFinding? {
        let home = env.home.path
        let fm = FileManager.default
        var severity: SecuritySeverity?
        var reasons: [String] = []
        var signatureText: String?
        func raise(_ level: SecuritySeverity, _ reason: String) {
            severity = max(severity ?? level, level)
            reasons.append(reason)
        }

        if label == "com.finder.helper" {
            raise(.critical, "Bu ad, AMOS adlı casus yazılımın arka kapısına ait.")
        }
        let base = (program as NSString).lastPathComponent
        if interpreters.contains(base) {
            let rest = Array(arguments.dropFirst())
            if let verdict = CommandAnalysis.analyze(([base] + rest).joined(separator: " ")), verdict.severity > .info {
                raise(verdict.severity, verdict.reason)
            }
            if let script = rest.first(where: { $0.hasPrefix("/") || $0.hasPrefix("~") }) {
                let path = script.hasPrefix("~") ? home + script.dropFirst(1) : script
                if let place = suspiciousLocation(path, env) {
                    raise(.critical, "\(shortPath(path, home: home)) betiğini çalıştırıyor; betik \(place).")
                } else if !fm.fileExists(atPath: path) {
                    raise(.warning, "Çalıştırdığı betik artık yok (\(shortPath(path, home: home))).")
                }
            }
            if base == "osascript", severity == nil {
                raise(.warning, "Açılışta bir AppleScript/JavaScript betiği çalıştırıyor.")
            }
            if let interval, interval <= 120, severity != nil {
                reasons.append("Her \(interval) saniyede bir yeniden çalışıyor.")
            }
        } else if !fm.fileExists(atPath: program) {
            raise(.warning, "Programı silinmiş; ayar dosyası kalıntı olarak duruyor.")
        } else {
            let signature = env.signature(URL(fileURLWithPath: program))
            signatureText = signature.description
            let place = suspiciousLocation(program, env)
            switch signature.kind {
            case .invalid:
                raise(.critical, "Programın imzası bozuk: imzalandıktan sonra değiştirilmiş.")
            case .unsigned, .adHoc, .notCode:
                if let place {
                    raise(.critical, "İmzasız bir program \(place) duruyor.")
                } else {
                    raise(.warning, "Program imzasız; kimin yaptığı doğrulanamıyor.")
                }
            case .otherCertificate:
                if let place { raise(.warning, "Program \(place) duruyor.") }
            case .apple, .appStore, .developerID:
                if let place { raise(.info, "Program \(place) duruyor ama imzası geçerli (\(signature.description)).") }
            }
            for vendor in vendorLabels where label.hasPrefix(vendor.prefix) {
                let genuine = vendor.teamID.map { signature.teamID == $0 } ?? (signature.kind == .apple)
                if !genuine {
                    raise(.critical, "Adı \(vendor.name)'a ait gibi görünüyor ama \(vendor.name) imzalı değil (taklit).")
                }
            }
        }
        guard let severity else { return nil }
        var lines = reasons
        lines.append("Etiket: \(label) · \(when)")
        lines.append("Program: \(shortPath(program, home: home))" + (signatureText.map { " · \($0)" } ?? ""))
        lines.append("Ayar dosyası: \(shortPath(plist.path, home: home))")
        let isLeftover = reasons.contains { $0.hasPrefix("Programı silinmiş") || $0.hasPrefix("Çalıştırdığı betik artık yok") }
        return SecurityFinding(
            id: "launchd-" + plist.path,
            area: .startup,
            severity: severity,
            title: severity == .critical ? "Açılışta çalışan şüpheli bir program"
                : isLeftover ? "Programı silinmiş başlangıç öğesi"
                : severity == .warning ? "Açılışta çalışan, doğrulanamayan bir program" : "Başlangıç öğesi",
            detail: lines.joined(separator: "\n"),
            advice: isLeftover
                ? "Kaldırılmış bir uygulamadan kalmış. Ayar dosyasını Çöp'e taşıyabilirsin (sistem klasöründeyse yönetici şifresi ister)."
                : severity == .critical
                ? "Tanımadığın bir öğeyse: Mac'i internetten ayır, ayar dosyasını ve programı sil, şifrelerini başka bir cihazdan değiştir. Kesin temizlik için Mac'i silip yeni kurmak gerekir."
                : "Programı tanıyorsan sorun yok; \"Yok say\" ile gizle. Tanımıyorsan ayar dosyasını ve programı kaldır.",
            path: plist.path,
            action: .revealInFinder)
    }

    // MARK: - Bilinen izler ve gizli yerlerdeki uygulamalar

    static func knownBadFindings(_ env: SecurityEnvironment) -> [SecurityFinding] {
        let home = env.home.path
        return knownBadHomePaths.compactMap { item in
            let url = env.inHome(item.path)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return SecurityFinding(
                id: "ioc-" + item.path,
                area: .startup,
                severity: .critical,
                title: "Bilinen bir zararlı yazılımın izi",
                detail: "\(item.what).\nKonum: \(shortPath(url.path, home: home))",
                advice: "Bu ad, güvenlik firmalarının bildirdiği bir zararlıya ait. Mac'i internetten ayır; kayıtlı şifrelerini, oturumlarını ve anahtarlarını başka bir cihazdan yenile. Kesin temizlik için Mac'i silip yeni kurmak gerekir.",
                path: url.path,
                action: .revealInFinder)
        }
    }

    /// Uygulamaların durmaması gereken yerler: önbellek, Application Support, gizli klasörler, /tmp.
    static func hiddenAppFindings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summary: SecurityCheckSummary) {
        let fm = FileManager.default
        let home = env.home.path
        var roots = ["Library/Caches", "Library/Application Support", "Library/HTTPStorages"].map(env.inHome)
        roots += ["Users/Shared", "private/tmp", "private/var/tmp"].map(env.system)
        let homeEntries = (try? fm.contentsOfDirectory(atPath: home)) ?? []
        roots += homeEntries.filter { $0.hasPrefix(".") && !ordinaryHiddenFolders.contains($0) && $0 != ".Trash" }
            .map(env.inHome)
        var findings: [SecurityFinding] = []
        var seen = Set<String>()
        var checked = 0
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                // Ev klasöründe gizli bir dosya: program ise şüpheli.
                if root.deletingLastPathComponent().path == home, CodeSignatureReader.isMachO(root),
                   !knownBadHomePaths.contains(where: { env.inHome($0.path) == root }) {
                    findings.append(SecurityFinding(
                        id: "hidden-" + root.path, area: .startup, severity: .critical,
                        title: "Ev klasöründe gizli bir program",
                        detail: "\(shortPath(root.path, home: home)) bir program dosyası ve gizli.\nİmza: \(env.signature(root).description)",
                        advice: "Gizli program dosyaları casus yazılımların sık kullandığı bir yöntem. Tanımıyorsan Mac'i internetten ayır ve dosyayı bir uzmana göster.",
                        path: root.path, action: .revealInFinder))
                }
                continue
            }
            guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                             options: [.skipsPackageDescendants]) else { continue }
            for case let url as URL in walker {
                if walker.level >= 4 { walker.skipDescendants() }  // en çok 4 klasör derinlik
                guard url.pathExtension == "app", seen.insert(url.path).inserted else { continue }
                checked += 1
                if let finding = evaluateHiddenApp(url, env: env) { findings.append(finding) }
            }
        }
        let problems = findings.filter { $0.severity > .info }.count
        return (findings, SecurityCheckSummary(area: .startup, name: "Gizli yerlerdeki uygulamalar",
                                               passed: problems == 0, note: "\(checked) uygulama paketi"))
    }

    /// Geliştirici araçlarının indirdiği test tarayıcıları vb. (önbellekte durmaları olağan).
    static let developerCacheFolders = ["/ms-playwright/", "/puppeteer/", "/Cypress/", "/electron/", "/node-gyp/",
                                        "/selenium/", "/chrome-for-testing/"]

    static func evaluateHiddenApp(_ url: URL, env: SecurityEnvironment) -> SecurityFinding? {
        let home = env.home.path
        // Adı ".app" ile biten her klasör uygulama değildir (ör. "com.firma.app" önbellek klasörü).
        guard let infoData = try? Data(contentsOf: url.appending(path: "Contents/Info.plist")) else { return nil }
        if developerCacheFolders.contains(where: url.path.contains) { return nil }
        let info = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any]
        let bundleID = info?["CFBundleIdentifier"] as? String
        if let own = env.ownBundleID, bundleID == own { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        let signature = env.signature(url)
        let imitatesSystem = systemAppNames.contains(name)
            || (bundleID.map { $0.hasPrefix("com.apple.") || $0.hasPrefix("apple.") } ?? false)
        let place = suspiciousLocation(url.path, env)
        var severity: SecuritySeverity?
        var reason = ""
        if imitatesSystem && signature.kind != .apple {
            severity = .critical
            reason = "\(name) adında, macOS'un kendi uygulaması gibi görünen ama Apple imzalı olmayan bir uygulama."
        } else if let place, !signature.isTrusted {
            // Önbellek tek başına o kadar şüpheli değil; gizli klasör, /tmp ve ortak klasör öyle.
            severity = place == "önbellek klasöründe" ? .warning : .critical
            reason = "\(signature.description) bir uygulama \(place) duruyor."
        } else if signature.kind == .invalid {
            severity = .critical
            reason = "Uygulamanın imzası bozuk: imzalandıktan sonra değiştirilmiş."
        } else if !signature.isTrusted && signature.kind != .otherCertificate {
            severity = .warning
            reason = "\(signature.description) bir uygulama, uygulamaların normalde durmadığı bir klasörde."
        }
        guard let severity else { return nil }
        return SecurityFinding(
            id: "app-" + url.path,
            area: .startup,
            severity: severity,
            title: severity == .critical ? "Gizli yerde şüpheli bir uygulama" : "Beklenmedik yerde imzasız bir uygulama",
            detail: "\(reason)\nKonum: \(shortPath(url.path, home: home))" + (bundleID.map { "\nKimlik: \($0)" } ?? ""),
            advice: severity == .critical
                ? "Zararlı yazılımlar kendilerini Finder gibi sistem uygulamalarının adıyla önbellek ya da gizli klasörlere saklar. Tanımıyorsan Mac'i internetten ayır, şifrelerini başka bir cihazdan değiştir; kesin temizlik için Mac'i silip yeni kur."
                : "Bir geliştirici aracına aitse sorun yok; \"Yok say\" ile gizle.",
            path: url.path,
            action: .revealInFinder)
    }

    // MARK: - Çalışan süreçler

    static func processFindings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summary: SecurityCheckSummary) {
        let home = env.home.path
        let paths = env.processes().uniqued()
        let finder = "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"
        var findings: [SecurityFinding] = []
        for path in paths {
            let name = (path as NSString).lastPathComponent
            var reason: String?
            if name == "Finder", path != finder {
                reason = "İkinci bir \"Finder\" çalışıyor ama gerçek Finder'ın yerinde değil."
            } else if let place = suspiciousLocation(path, env) {
                let signature = env.signature(URL(fileURLWithPath: path))
                if !signature.isTrusted { reason = "\(signature.description) bir program \(place) çalışıyor." }
            }
            guard let reason else { continue }
            findings.append(SecurityFinding(
                id: "proc-" + path,
                area: .startup,
                severity: .critical,
                title: "Şüpheli bir program şu an çalışıyor",
                detail: "\(reason)\nProgram: \(shortPath(path, home: home))",
                advice: "Mac'i hemen internetten ayır (Wi-Fi'yi kapat, kabloyu çıkar). Bu Mac'te hiçbir hesaba girme; şifrelerini başka bir cihazdan değiştir. Kesin temizlik için Mac'i silip yeni kur.",
                path: path,
                action: .revealInFinder))
        }
        return (findings, SecurityCheckSummary(area: .startup, name: "Çalışan programlar",
                                               passed: paths.isEmpty ? nil : findings.isEmpty,
                                               note: "\(paths.count) süreç"))
    }
}
