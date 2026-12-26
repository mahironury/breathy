import Foundation

/// Bekleyen macOS güncellemesi ve otomatik güvenlik güncellemeleri. Ağa çıkılmaz: macOS'un kendi
/// denetiminden kalan kayıt okunur (izin gerekmez). Apple bu dosyanın biçimini belgelemiyor; okunamazsa
/// "denetlenemedi" yazılır, tahmin yürütülmez.
enum UpdateChecks {
    static let record = "Library/Preferences/com.apple.SoftwareUpdate.plist"
    /// macOS bu kadar gündür güncelleme aramamışsa "bekleyen yok" sonucu güvenilir değildir.
    static let staleDays = 14

    struct Pending: Equatable {
        let version: String
        let offered: Date?
    }

    static func findings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summaries: [SecurityCheckSummary]) {
        let updateName = "macOS güncellemesi", autoName = "Otomatik güvenlik güncellemeleri"
        guard let data = try? Data(contentsOf: env.system(record)),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return ([], [updateName, autoName].map {
                SecurityCheckSummary(area: .protections, name: $0, passed: nil, note: "denetlenemedi")
            })
        }
        var findings: [SecurityFinding] = []
        var summaries: [SecurityCheckSummary] = []

        if let pending = pendingUpdate(dict, installed: env.macOSVersion) {
            let since = pending.offered.map { "Bu Mac'e \(day($0)) tarihinden beri öneriliyor. " } ?? ""
            findings.append(SecurityFinding(
                id: "macos-update-" + pending.version, area: .protections, severity: .warning,
                title: "macOS \(pending.version) kurulmayı bekliyor",
                detail: since + "Kurulu sürüm: \(env.macOSVersion).",
                advice: "Güncellemeler bilinen güvenlik açıklarını kapatır. İşlerini kaydet, sonra Sistem Ayarları → Genel → Yazılım Güncelleme'den kur; Mac yeniden başlar.",
                action: .openSoftwareUpdateSettings))
            summaries.append(SecurityCheckSummary(area: .protections, name: updateName, passed: false,
                                                  note: "macOS \(pending.version) bekliyor"))
        } else {
            let last = dict["LastSuccessfulDate"] as? Date
            let fresh = last.map { env.now().timeIntervalSince($0) < Double(staleDays) * 86_400 } ?? false
            summaries.append(SecurityCheckSummary(
                area: .protections, name: updateName, passed: fresh ? true : nil,
                note: fresh ? "macOS \(env.macOSVersion)"
                    : last.map { "macOS en son \(day($0)) tarihinde güncelleme aramış" } ?? "macOS henüz güncelleme aramamış"))
        }

        let off = disabledAutomation(dict)
        if !off.isEmpty {
            findings.append(SecurityFinding(
                id: "auto-security-updates", area: .protections, severity: .warning,
                title: "Otomatik güvenlik güncellemeleri kapalı",
                detail: "Kapalı olan: " + off.joined(separator: ", ") + ".",
                advice: "Sistem Ayarları → Genel → Yazılım Güncelleme'de otomatik güncellemelerin ayrıntılarını aç ve güvenlikle ilgili seçenekleri etkinleştir. Kendin kapatmadıysan ciddiye al; bazı zararlılar güncellemeleri kapatır.",
                action: .openSoftwareUpdateSettings))
        }
        summaries.append(SecurityCheckSummary(area: .protections, name: autoName, passed: off.isEmpty, note: nil))
        return (findings, summaries)
    }

    /// Kurulu ana sürümün bekleyen en yeni güncellemesi. Yeni bir ana sürüme geçiş (27 → 28) önerisi
    /// sayılmaz: o bir tercih, eski ana sürüm de güvenlik düzeltmesi almaya devam eder. Güncellemeden
    /// sonra kayıtta kalan eski öneri, kurulu sürümle karşılaştırılarak elenir.
    static func pendingUpdate(_ dict: [String: Any], installed: String) -> Pending? {
        let offers = dict["RecommendedUpdates"] as? [[String: Any]] ?? []
        let dates = dict["FirstOfferDateDictionary"] as? [String: Any] ?? [:]
        let major = installed.prefix { $0 != "." }
        var best: Pending?
        for offer in offers {
            let identifier = offer["Identifier"] as? String ?? ""
            let name = offer["Display Name"] as? String ?? ""
            guard identifier.hasPrefix("MSU_UPDATE_") || name.hasPrefix("macOS "),
                  let version = offer["Display Version"] as? String,
                  version.prefix(while: { $0 != "." && $0 != " " }) == major,
                  Updater.isNewer(version, than: installed),
                  best.map({ Updater.isNewer(version, than: $0.version) }) ?? true else { continue }
            best = Pending(version: version, offered: dates[identifier] as? Date)
        }
        return best
    }

    /// Açıkça kapatılmış otomatik güncelleme seçenekleri. Kayıtta olmayan seçenek macOS'ta açık sayılır.
    static func disabledAutomation(_ dict: [String: Any]) -> [String] {
        func isOff(_ key: String) -> Bool { (dict[key] as? NSNumber)?.boolValue == false }
        var off: [String] = []
        if isOff("AutomaticCheckEnabled") { off.append("güncellemeleri kendiliğinden arama") }
        if isOff("CriticalUpdateInstall") || isOff("ConfigDataInstall") {
            off.append("güvenlik düzeltmelerini ve sistem dosyalarını kendiliğinden kurma")
        }
        return off
    }

    // MARK: - XProtect

    /// XProtect'in (macOS'un zararlı yazılım tanımları) iki konumu. macOS 15'ten beri yenisi iCloud'dan
    /// gelir ve /var/protected altında durur; eskisi Yazılım Güncelleme ile gelmeye devam eder.
    static let xprotectBundles = [
        "Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist",
        "private/var/protected/xprotect/XProtect.bundle/Contents/Info.plist",
    ]
    /// Daha yeni tanımlar indiği hâlde bu kadar gündür devreye girmediyse uyarılır. Apple dağıtımı
    /// birkaç gün sürebiliyor (Aralık 2026'da bu Mac'te yaklaşık dört gün sürdü).
    static let xprotectStuckDays = 7
    /// Etkin tanımlar bu kadar gündür değişmediyse not düşülür (Apple genellikle birkaç haftada bir günceller).
    static let xprotectOldDays = 60

    struct XProtectState: Equatable {
        var active: Int?
        var installed: Date?
        var downloaded: Int?
    }

    static func xprotectState(_ env: SecurityEnvironment) -> XProtectState {
        var state = XProtectState()
        // "Version: 5380 Installed: 2026-12-18 20:06:14 +0000" (macOS 15+; şifre gerekmez)
        if let text = env.run("/usr/bin/xprotect", ["version"]) {
            if let match = text.firstMatch(of: /Version:\s*(\d+)/) { state.active = Int(match.1) }
            if let match = text.firstMatch(of: /Installed:\s*(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} [+-]\d{4})/) {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
                state.installed = formatter.date(from: String(match.1))
            }
        }
        state.downloaded = xprotectBundles.compactMap { path -> Int? in
            guard let data = try? Data(contentsOf: env.system(path)),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let version = info["CFBundleShortVersionString"] as? String else { return nil }
            return Int(version)
        }.max()
        return state
    }

    static func xprotectFindings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summary: SecurityCheckSummary) {
        let name = "XProtect (zararlı yazılım tanımları)"
        let state = xprotectState(env)
        // xprotect aracı olmayan eski macOS'ta etkin olan, paketteki sürümdür.
        guard let active = state.active ?? state.downloaded else {
            return ([], SecurityCheckSummary(area: .protections, name: name, passed: nil, note: "denetlenemedi"))
        }
        let since = state.installed.map { " · \(day($0))" } ?? ""
        if let downloaded = state.downloaded, downloaded > active {
            let seen = env.firstSeen("xprotect-\(active)-\(downloaded)")
            let days = Int(env.now().timeIntervalSince(seen) / 86_400)
            guard days >= xprotectStuckDays else {
                return ([], SecurityCheckSummary(area: .protections, name: name, passed: true,
                                                 note: "XProtect \(active)\(since); \(downloaded) indi, devreye girmesi bekleniyor"))
            }
            return ([SecurityFinding(
                id: "xprotect-stuck-\(downloaded)", area: .protections, severity: .warning,
                title: "XProtect'in yeni tanımları devreye girmemiş",
                detail: "Mac \(downloaded) sürümünü indirmiş ama \(days) gündür \(active) sürümünü kullanıyor\(state.installed.map { " (\(day($0)) tarihinden beri)" } ?? ""). Yeni tanımlar son çıkan zararlı yazılımları tanır.",
                advice: "Önce Mac'i yeniden başlat; bekleyen bir macOS güncellemesi varsa onu da kur. Birkaç gün içinde düzelmezse Terminal'de \"sudo xprotect update\" komutuyla elle güncelleyebilirsin; şifreyi macOS'un kendisi sorar, Breathy sormaz.",
                action: .openSoftwareUpdateSettings)],
                SecurityCheckSummary(area: .protections, name: name, passed: false, note: "\(downloaded) devreye girmemiş"))
        }
        if let installed = state.installed,
           env.now().timeIntervalSince(installed) > Double(xprotectOldDays) * 86_400 {
            let days = Int(env.now().timeIntervalSince(installed) / 86_400)
            return ([SecurityFinding(
                id: "xprotect-old-\(active)", area: .protections, severity: .info,
                title: "XProtect \(days) gündür güncellenmemiş",
                detail: "Etkin sürüm: \(active)\(since). Apple bu tanımları genellikle birkaç haftada bir yeniler.",
                advice: "Mac internete bağlıyken güncellemeler kendiliğinden gelir. Yazılım Güncelleme'de otomatik güncellemelerin açık olduğunu denetle ve Mac'i yeniden başlat.",
                action: .openSoftwareUpdateSettings)],
                SecurityCheckSummary(area: .protections, name: name, passed: nil, note: "XProtect \(active)\(since)"))
        }
        return ([], SecurityCheckSummary(area: .protections, name: name, passed: true, note: "XProtect \(active)\(since)"))
    }

    private static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "tr_TR")))
    }
}
