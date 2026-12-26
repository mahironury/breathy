import Foundation

/// Uygulamalar klasöründeki uygulamaların imzaları. Bir uygulamanın içine sonradan konmuş program
/// (gerçek programın yerine geçip onu "_real" adıyla çalıştıran sahte pencere gibi) imzayı bozar
/// ya da paketin içinde başka bir imzayla durur; ikisi de burada yakalanır.
enum AppChecks {
    /// Son bu kadar gün içinde gelen imzasız uygulamalar uyarı, daha eskileri bilgi olarak gösterilir.
    static let recentDays = 90

    static func applicationURLs(_ env: SecurityEnvironment) -> [URL] {
        let fm = FileManager.default
        var apps: [URL] = []
        for folder in [env.system("Applications"), env.inHome("Applications")] {
            let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names.sorted() {
                let url = folder.appending(path: name)
                if name.hasSuffix(".app") {
                    apps.append(url)
                } else if !name.hasPrefix("."), isDirectory(url) {
                    // "Adobe …" gibi klasörlerin içindeki uygulamalar (bir kat).
                    let inner = (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
                    apps += inner.filter { $0.hasSuffix(".app") }.sorted().map { url.appending(path: $0) }
                }
            }
        }
        return apps
    }

    static func findings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summary: SecurityCheckSummary) {
        let apps = applicationURLs(env)
        let findings = apps.compactMap { evaluate($0, env: env) }
        let problems = findings.filter { $0.severity > .info }.count
        return (findings, SecurityCheckSummary(area: .apps, name: "Uygulama imzaları", passed: problems == 0,
                                               note: "\(apps.count) uygulama"))
    }

    static func evaluate(_ app: URL, env: SecurityEnvironment) -> SecurityFinding? {
        let home = env.home.path
        let fm = FileManager.default
        let infoURL = app.appending(path: "Contents/Info.plist")
        let info = (try? Data(contentsOf: infoURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        let bundleID = info?["CFBundleIdentifier"] as? String
        if let own = env.ownBundleID, bundleID == own { return nil }
        let name = app.deletingPathExtension().lastPathComponent
        let signature = env.signature(app)

        // Paketin program klasöründe ana programdan başka program var mı, imzaları tutuyor mu?
        let executable = info?["CFBundleExecutable"] as? String
        let macOS = app.appending(path: "Contents/MacOS")
        var extras: [String] = []
        for item in (try? fm.contentsOfDirectory(atPath: macOS.path)) ?? [] where item != executable {
            let url = macOS.appending(path: item)
            guard !isDirectory(url) else { continue }
            let suspiciousName = item.lowercased().hasSuffix("_real") || item.lowercased().hasSuffix("-real")
            if suspiciousName {
                extras.append("\(item) (gerçek programın yerine geçen sahte program kalıbı)")
                continue
            }
            guard CodeSignatureReader.isMachO(url) else { continue }
            let inner = env.signature(url)
            if !inner.isTrusted && inner.kind != .otherCertificate {
                extras.append("\(item) (\(inner.description))")
            } else if let team = signature.teamID, let innerTeam = inner.teamID, team != innerTeam {
                extras.append("\(item) (başka bir geliştiricinin imzası: \(innerTeam))")
            }
        }

        var severity: SecuritySeverity?
        var lines: [String] = []
        var title: String?
        var launcher = false
        if !extras.isEmpty {
            severity = .critical
            lines.append("Uygulamanın içine sonradan program eklenmiş: " + extras.joined(separator: ", ") + ".")
        }
        switch signature.kind {
        case .invalid:
            // Bazı araçlar, imzalı programlarına giden kısa yolu bir paketin içine koyar (paket imzası
            // tutmaz ama çalışan program imzalıdır). Çalışan program güvenilir imzalıysa daha hafif.
            let main = executable.map { macOS.appending(path: $0).resolvingSymlinksInPath() }
            let mainSignature = main.map(env.signature)
            if extras.isEmpty, let mainSignature, mainSignature.isTrusted,
               let main, !main.path.hasPrefix(app.path + "/") {
                // Komut satırı araçlarının bağlantı yardımcıları (ör. Claude Code URL Handler): paket yalnızca
                // Info.plist ve imzalı programa giden kısa yoldan oluşur. Hedef bir betik yorumlayıcısıysa
                // (bash, python…) ya da pakette başka bir şey varsa uyarı kalır.
                launcher = isBareLauncher(app, executable: executable) && !isInterpreter(main)
                severity = launcher ? .info : .warning
                title = launcher ? "\(name): imzalı bir programa kısa yol" : "\(name): paket imzası tutmuyor"
                lines.append("Paket imzası tutmuyor ama içindeki program başka bir yerdeki imzalı programa kısa yol (\(shortPath(main.path, home: home)), \(mainSignature.description)).")
            } else {
                severity = .critical
                lines.append("İmzası bozuk: uygulama imzalandıktan sonra değiştirilmiş.")
            }
        case .unsigned, .adHoc:
            let added = (try? fm.attributesOfItem(atPath: app.path)[.creationDate] as? Date) ?? .distantPast
            let recent = env.now().timeIntervalSince(added) < Double(recentDays) * 86_400
            if severity == nil { severity = recent ? .warning : .info }
            lines.append("\(signature.description): kimin yaptığı doğrulanamıyor.")
        case .apple, .appStore, .developerID, .otherCertificate, .notCode:
            break
        }
        guard let severity else { return nil }
        lines.append("Konum: \(shortPath(app.path, home: home))" + (bundleID.map { " · \($0)" } ?? ""))
        if signature.kind != .invalid { lines.append("İmza: \(signature.description)") }
        return SecurityFinding(
            id: "appsig-" + app.path,
            area: .apps,
            severity: severity,
            title: title ?? (severity == .critical ? "\(name) değiştirilmiş olabilir" : "\(name) imzasız"),
            detail: lines.joined(separator: "\n"),
            advice: launcher
                ? "Komut satırı araçları, tarayıcıdaki bağlantıları kendilerine yönlendirmek için böyle küçük bir paket kurar; paketin içinde bu kısa yoldan başka bir şey yok ve gösterdiği program imzalı. Programı tanıyorsan olağan; \"Yok say\" ile gizle. Tanımıyorsan paketi Çöp'e taşı."
                : severity == .critical
                ? "Bu uygulamayı açma. Mac'i internetten ayır, uygulamayı Çöp'e taşı ve yalnızca üreticinin resmi sitesinden yeniden indir. Bu uygulamaya son günlerde şifre, kurtarma kodu ya da gizli bir bilgi girdiysen o bilgiyi hemen başka bir cihazdan geçersiz kıl."
                : "Açık kaynaklı ya da kendi derlediğin bir uygulamaysa olağan; \"Yok say\" ile gizle. Nereden geldiğini bilmiyorsan Çöp'e taşı.",
            path: app.path,
            action: .revealInFinder)
    }

    /// Paket yalnızca Info.plist'ten (ve isteğe bağlı PkgInfo'dan) ve ana programın kısa yolundan mı oluşuyor?
    static func isBareLauncher(_ app: URL, executable: String?) -> Bool {
        guard let executable else { return false }
        let allowed: Set<String> = ["Contents", "Contents/Info.plist", "Contents/PkgInfo", "Contents/MacOS",
                                    "Contents/MacOS/\(executable)"]
        guard let items = FileManager.default.enumerator(atPath: app.path) else { return false }
        var sawExecutable = false
        while let item = items.nextObject() as? String {  // kısa yolların içine girmez
            guard allowed.contains(item) else { return false }
            if item == "Contents/MacOS/\(executable)" { sawExecutable = true }
        }
        let link = app.appending(path: "Contents/MacOS/\(executable)").path
        return sawExecutable && (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) != nil
    }

    /// Betik yorumlayıcısı mı (bash, python3.12, node…)? Kısa yol bunlara gidiyorsa ne çalıştırdığı belli değildir.
    static func isInterpreter(_ program: URL) -> Bool {
        let base = program.lastPathComponent.lowercased()
            .replacingOccurrences(of: #"[\d.]+$"#, with: "", options: .regularExpression)
        return StartupChecks.interpreters.contains(base)
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
