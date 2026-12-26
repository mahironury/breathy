import Foundation

/// Chrome tabanlı tarayıcıların (Chrome, Brave, Edge, Arc, Opera, Vivaldi…) eklentileri.
/// Her sitede çalışıp panoyu okuyabilen, bilgisayardaki programlarla konuşabilen ya da mağaza dışından
/// kurulmuş eklentiler gösterilir.
enum BrowserChecks {
    static let browsers: [(name: String, folder: String)] = [
        ("Chrome", "Google/Chrome"), ("Chrome Beta", "Google/Chrome Beta"), ("Brave", "BraveSoftware/Brave-Browser"),
        ("Edge", "Microsoft Edge"), ("Arc", "Arc/User Data"), ("Opera", "com.operasoftware.Opera"),
        ("Opera GX", "com.operasoftware.OperaGX"), ("Opera Air", "com.operasoftware.OperaAir"),
        ("Vivaldi", "Vivaldi"), ("Chromium", "Chromium"), ("Dia", "Dia/User Data"), ("Comet", "Comet"),
    ]

    /// Mağazaların güncelleme adresleri: bunların dışındaki eklentiler elle (mağaza dışından) kurulmuştur.
    static let storeUpdateHosts = ["clients2.google.com", "edge.microsoft.com", "extension-updates.opera.com",
                                   "update.googleapis.com", "addons.opera.com"]

    static let broadHosts: Set<String> = ["<all_urls>", "*://*/*", "http://*/*", "https://*/*", "file:///*"]
    /// Her sitede çalışan bir eklentide uyarı nedeni olan izinler.
    static let riskyPermissions: [String: String] = [
        "clipboardRead": "panoyu okuyabilir",
        "debugger": "sayfaların içine tam erişebilir (debugger)",
        "proxy": "trafiği başka sunucuya yönlendirebilir",
    ]
    /// Şifre yöneticisi, reklam engelleyici gibi olağan eklentilerde de bulunan; tek başına uyarı
    /// nedeni olmayan ama ayrıntıda belirtilen izinler.
    static let notablePermissions: [String: String] = [
        "nativeMessaging": "bilgisayardaki programlarla konuşabilir",
        "webRequestBlocking": "istekleri değiştirebilir",
        "management": "diğer eklentileri yönetebilir",
        "cookies": "oturum çerezlerini okuyabilir",
    ]

    struct Extension: Equatable {
        let id: String
        let name: String
        let browser: String
        let broadAccess: Bool
        let risky: [String]
        var notable: [String] = []
        let fromStore: Bool
        let path: String
    }

    static func extensions(_ env: SecurityEnvironment) -> [Extension] {
        let fm = FileManager.default
        var result: [Extension] = []
        let support = env.inHome("Library/Application Support")
        for browser in browsers {
            let base = support.appending(path: browser.folder)
            guard let profiles = try? fm.contentsOfDirectory(atPath: base.path) else { continue }
            // Opera'da profil klasörü yok; eklentiler doğrudan altında.
            let candidates = profiles.map { base.appending(path: $0) } + [base]
            for profile in candidates {
                let folder = profile.appending(path: "Extensions")
                guard let ids = try? fm.contentsOfDirectory(atPath: folder.path) else { continue }
                for id in ids where id.count == 32 {
                    let versions = (try? fm.contentsOfDirectory(atPath: folder.appending(path: id).path)) ?? []
                    guard let version = versions.filter({ !$0.hasPrefix(".") }).sorted().last else { continue }
                    let dir = folder.appending(path: id).appending(path: version)
                    if let ext = read(dir, id: id, browser: browser.name) { result.append(ext) }
                }
            }
        }
        return result
    }

    static func read(_ dir: URL, id: String, browser: String) -> Extension? {
        guard let data = try? Data(contentsOf: dir.appending(path: "manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let permissions = (manifest["permissions"] as? [Any] ?? []).compactMap { $0 as? String }
        let hostPermissions = (manifest["host_permissions"] as? [Any] ?? []).compactMap { $0 as? String }
        let scripts = (manifest["content_scripts"] as? [[String: Any]] ?? [])
            .flatMap { ($0["matches"] as? [String]) ?? [] }
        let broad = (permissions + hostPermissions + scripts).contains { broadHosts.contains($0) }
        let risky = riskyPermissions.keys.sorted().filter { permissions.contains($0) }.compactMap { riskyPermissions[$0] }
        let notable = notablePermissions.keys.sorted().filter { permissions.contains($0) }.compactMap { notablePermissions[$0] }
        let update = manifest["update_url"] as? String
        let fromStore = update.map { url in storeUpdateHosts.contains { url.contains($0) } } ?? false
        return Extension(id: id, name: localizedName(manifest, dir: dir) ?? id, browser: browser,
                         broadAccess: broad, risky: risky, notable: notable, fromStore: fromStore, path: dir.path)
    }

    /// "__MSG_appName__" gibi adları eklentinin kendi dil dosyasından çözer.
    static func localizedName(_ manifest: [String: Any], dir: URL) -> String? {
        guard let name = manifest["name"] as? String else { return nil }
        guard name.hasPrefix("__MSG_"), name.hasSuffix("__") else { return name }
        let key = String(name.dropFirst(6).dropLast(2)).lowercased()
        let locales = [manifest["default_locale"] as? String, "tr", "en", "en_US"].compactMap { $0 }
        for locale in locales {
            let file = dir.appending(path: "_locales/\(locale)/messages.json")
            guard let data = try? Data(contentsOf: file),
                  let messages = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for (k, v) in messages where k.lowercased() == key {
                if let message = (v as? [String: Any])?["message"] as? String { return message }
            }
        }
        return nil
    }

    static func findings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summary: SecurityCheckSummary) {
        let all = extensions(env)
        var findings: [SecurityFinding] = []
        for ext in all {
            let sideloaded = !ext.fromStore
            let sensitive = ext.broadAccess && !ext.risky.isEmpty
            guard sideloaded || sensitive else { continue }
            var lines: [String] = []
            if ext.broadAccess { lines.append("Gezdiğin her sitede çalışabilir.") }
            let abilities = ext.risky + ext.notable
            if !abilities.isEmpty { lines.append("Ayrıca " + abilities.joined(separator: ", ") + ".") }
            if sideloaded { lines.append("Mağazadan değil, elle (mağaza dışından) kurulmuş.") }
            lines.append("Tarayıcı: \(ext.browser) · Kimlik: \(ext.id)")
            findings.append(SecurityFinding(
                id: "ext-\(ext.browser)-\(ext.id)",
                area: .browser,
                severity: sideloaded && ext.broadAccess ? .critical : .warning,
                title: "Eklenti: \(ext.name)",
                detail: lines.joined(separator: "\n"),
                advice: sideloaded
                    ? "Mağaza dışından kurulan ve her sitede çalışan eklentiler zararlıların sık kullandığı bir yol. Bu eklentiyi sen kurmadıysan tarayıcının Eklentiler sayfasından hemen kaldır ve o tarayıcıda kayıtlı şifrelerini değiştir."
                    : "Şifre yöneticisi ya da reklam engelleyici gibi güvendiğin bir eklentiyse olağan; \"Yok say\" ile gizle. Tanımıyorsan tarayıcının Eklentiler sayfasından kaldır.",
                path: ext.path,
                action: .revealInFinder))
        }
        return (findings, SecurityCheckSummary(area: .browser, name: "Tarayıcı eklentileri",
                                               passed: !findings.contains { $0.severity == .critical },
                                               note: "\(all.count) eklenti"))
    }

    // MARK: - Eski kalmış tarayıcılar

    /// Kendi güncelleyicisi olan tarayıcılar. Safari yok: macOS ile güncellenir (bkz. UpdateChecks).
    static let appIDs = [
        "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.Browser",
        "com.operasoftware.Opera", "com.operasoftware.OperaGX", "com.operasoftware.OperaAir", "com.vivaldi.Vivaldi",
        "company.thebrowser.Browser", "company.thebrowser.dia", "com.duckduckgo.macos.browser",
        "org.torproject.torbrowser", "com.openai.atlas", "ai.perplexity.comet",
    ]
    /// Tarayıcılar güvenlik düzeltmelerini birkaç haftada bir alır; bundan yaşlı kopya geride kalmıştır.
    static let oldDays = 60

    /// Kurulu kopyanın yaşına, geliştiricinin imzasındaki zaman damgasından bakar. Ağa çıkılmaz; en yeni
    /// sürümün hangisi olduğu bilinmez, bu yüzden yalnızca yaş söylenir.
    static func ageFindings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summary: SecurityCheckSummary) {
        var findings: [SecurityFinding] = []
        var dated = 0
        for id in appIDs {
            guard let url = env.locateApp(id), let signed = env.signature(url).signedAt else { continue }
            dated += 1
            let days = Int(env.now().timeIntervalSince(signed) / 86_400)
            guard days > oldDays else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            let info = (try? Data(contentsOf: url.appending(path: "Contents/Info.plist")))
                .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
            let version = (info?["CFBundleShortVersionString"] as? String).map { "Kurulu sürüm: \($0). " } ?? ""
            let day = signed.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "tr_TR")))
            findings.append(SecurityFinding(
                // Güncellenip yeniden eskirse "Yok say" denmiş olsa bile yeniden görünür.
                id: "old-browser-\(id)-\(Int(signed.timeIntervalSince1970))", area: .browser, severity: .warning,
                title: "\(name) \(days) günlük bir sürüm",
                detail: version + "Geliştiricisi bu kopyayı \(day) tarihinde imzalamış. Tarayıcılar güvenlik düzeltmelerini birkaç haftada bir alır.",
                advice: "\(name) uygulamasını aç ve menüsünden Hakkında bölümüne bak; yeni sürüm varsa oradan iner. Artık kullanmıyorsan uygulamayı kaldır. Breathy internete sormaz, yalnızca kopyanın yaşına bakar.",
                path: url.path, action: .revealInFinder))
        }
        let note = dated == 0 ? "Safari macOS ile güncellenir" : findings.isEmpty ? "\(dated) tarayıcı" : "\(findings.count) eski sürüm"
        return (findings, SecurityCheckSummary(area: .browser, name: "Tarayıcı sürümleri", passed: findings.isEmpty, note: note))
    }
}
