import Foundation

/// macOS'un kendi zararlı yazılım taraması (XProtect Remediator). macOS arka planda birkaç saatte bir tarar;
/// bulduğunu çoğu zaman sessizce temizler, kullanıcıya hiçbir şey söylemez. Sonuçlar yalnızca sistem
/// kayıtlarında durur ve macOS 27'de kayıtlar çok kısa süre (çoğu zaman birkaç saat) saklanır.
/// Breathy kayıtları okur (şifre gerekmez) ve gördüğü tespitleri kendi ayarlarında saklar; kayıt silinse de
/// kullanıcı tespiti görür.
enum RemediatorChecks {
    static let name = "macOS'un zararlı yazılım taraması (XProtect Remediator)"
    /// Apple'ın tarama programlarının klasörü; macOS korur (SIP), başka bir program buraya dosya koyamaz.
    /// Aynı kayıt adını (subsystem) her program kullanabildiği için sonuç yalnızca buradan gelirse kabul edilir.
    static let programFolder = "/Library/Apple/System/Library/CoreServices/XProtect.app/Contents/MacOS/"
    /// Kayıtlar zaten kısa süre saklanıyor; geniş pencere sorguyu belirgin yavaşlatmıyor (bu Mac'te 3 sn).
    static let logArguments = [
        "show", "--last", "7d", "--style", "ndjson", "--predicate",
        "subsystem == \"com.apple.XProtectFramework.PluginAPI\" AND category == \"XPEvent.structured\""
            + " AND processImagePath BEGINSWITH \"\(programFolder)\"",
    ]
    /// Bir tespit bu kadar gün gösterilir ("Yok say" ile daha önce gizlenebilir).
    static let keepDays = 90
    /// Günlük denetimin arasında yalnızca bu kayıtlara bakılır: kayıtlar silinmeden tespit yakalansın.
    static let watchInterval: TimeInterval = 3 * 3600

    /// Bilinen, tehdit olmayan hata sonuçları (The Eclectic Light Company'nin incelemeleri):
    /// 30 PlugInCanceled (tarama süresi doldu), 31 BadPluginServiceSignature (Apple'ın kendi imza sorunu).
    static let knownErrorCodes: Set<Int> = [30, 31]

    // MARK: - Kayıtları okuma

    static func events(from ndjson: String) -> [RemediatorEvent] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        return ndjson.split(separator: "\n").compactMap { line -> RemediatorEvent? in
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let message = row["eventMessage"] as? String,
                  let body = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any],
                  let stamp = row["timestamp"] as? String, let date = formatter.date(from: stamp),
                  let path = row["processImagePath"] as? String, path.hasPrefix(programFolder) else { return nil }
            let program = String(path.dropFirst(programFolder.count))
            guard !program.isEmpty, !program.contains("/") else { return nil }
            let module = program.hasPrefix("XProtectRemediator") ? String(program.dropFirst("XProtectRemediator".count)) : program
            let causes = (body["caused_by"] as? [Any] ?? []).map { item -> String in
                if let text = item as? String { return text }
                if let dict = item as? [String: Any] {
                    return dict.keys.sorted().compactMap { dict[$0].map { "\($0)" } }.joined(separator: " ")
                }
                return "\(item)"
            }
            return RemediatorEvent(date: date, module: module.isEmpty ? "?" : module,
                                   code: (body["status_code"] as? NSNumber)?.intValue,
                                   message: body["status_message"] as? String ?? "", causedBy: causes)
        }
    }

    // MARK: - Denetim

    static func findings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summary: SecurityCheckSummary) {
        let text = env.run("/usr/bin/log", logArguments)
        let current = text.map(events) ?? []
        let history = env.remediatorHistory(current, env.now())
        let home = env.home.path

        var findings = recentDetections(history, now: env.now()).map { detectionFinding($0, home: home) }
        // Tehdit gibi görünmeyen ama beklenmeyen sonuçlar (ör. yeni bir hata kodu): bilgi olarak, modül başına bir kez.
        var seen = Set<String>()
        for event in current where event.verdict == .unexpected {
            let key = "\(event.module)-\(event.code.map(String.init) ?? event.message)"
            guard seen.insert(key).inserted else { continue }
            findings.append(SecurityFinding(
                id: "xpr-odd-\(key.stableHash)", area: .protections, severity: .info,
                title: "macOS'un zararlı yazılım taraması beklenmedik bir sonuç verdi",
                detail: "\(stamp(event.date)) · \"\(event.module)\" modülü: \(event.message.isEmpty ? "açıklama yok" : event.message)\(event.code.map { " (kod \($0))" } ?? ""). Bu bir tehdit bulunduğu anlamına gelmiyor; ama taramanın bir bölümü düzgün çalışmamış olabilir.",
                advice: "Mac'i yeniden başlat ve bekleyen macOS güncellemesi varsa kur. Breathy sonraki taramalarda bu modülün sonucuna yeniden bakar.",
                action: .openSoftwareUpdateSettings))
        }

        let detections = findings.filter { $0.severity == .critical }.count
        guard let last = history.lastScan else {
            return (findings, SecurityCheckSummary(
                area: .protections, name: name, passed: detections > 0 ? false : nil,
                note: text == nil ? "denetlenemedi" : "kayıtlarda tarama görünmüyor; macOS bu kayıtları kısa süre saklıyor"))
        }
        let modules = history.modules > 0 ? " · \(history.modules) modül" : ""
        let result = detections > 0 ? "\(detections) tespit" : "tehdit yok"
        return (findings, SecurityCheckSummary(area: .protections, name: name, passed: detections == 0,
                                               note: "son tarama \(stamp(last))\(modules), \(result)"))
    }

    static func recentDetections(_ history: RemediatorHistory, now: Date) -> [RemediatorEvent] {
        history.detections
            .filter { now.timeIntervalSince($0.date) < Double(keepDays) * 86_400 }
            .sorted { $0.date > $1.date }
    }

    static func findingID(_ event: RemediatorEvent) -> String { "xpr-\(event.key.stableHash)" }

    static func detectionFinding(_ event: RemediatorEvent, home: String) -> SecurityFinding {
        let files = event.causedBy.prefix(5).map { shortPath($0, home: home) }
        var detail = "\(stamp(event.date)) · macOS'un kendi zararlı yazılım taraması (XProtect Remediator) \"\(event.module)\" modülüyle bir şey buldu. Sonuç: \(event.message.isEmpty ? "açıklama yok" : event.message)\(event.code.map { " (kod \($0))" } ?? "")."
        if !files.isEmpty { detail += "\nİlgili: " + files.joined(separator: ", ") + (event.causedBy.count > 5 ? " ve \(event.causedBy.count - 5) tane daha" : "") }
        detail += "\nmacOS bulduğunu çoğu zaman kendisi temizler ama haber vermez; bu kayıt da birkaç saat içinde silinir. Breathy onu senin için sakladı."
        let path = event.causedBy.first { $0.hasPrefix("/") }
        return SecurityFinding(
            id: findingID(event), area: .protections, severity: .critical,
            title: "macOS bir zararlı yazılım buldu (\(event.module))",
            detail: detail,
            advice: "Mac'i yeniden başlat, sonra Breathy'de \"Şimdi denetle\"ye basıp açılışta çalışanlara ve son kurduğun uygulamalara bak. Listede bir dosya varsa ve hâlâ duruyorsa açma; Finder'da bulup Çöp'e taşı. Aynı tespit yeniden görünürse Apple Destek'e ya da bir güvenlik uzmanına danış.",
            path: path,
            action: path == nil ? .openPrivacySecuritySettings : .revealInFinder)
    }

    private static func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).hour().minute().locale(Locale(identifier: "tr_TR")))
    }

    // MARK: - Ara bakış

    /// Günlük denetimin arasında yalnızca kayıtları okur ve tespitleri saklar. Döndürdüğü, gösterilecek tespitlerin
    /// bulgu kimlikleri: yeni bir kimlik varsa uygulama tam denetimi başlatır.
    static func watch(_ env: SecurityEnvironment = .live) -> Set<String> {
        guard let text = env.run("/usr/bin/log", logArguments) else { return [] }
        let history = env.remediatorHistory(events(from: text), env.now())
        return Set(recentDetections(history, now: env.now()).map(findingID))
    }
}

struct RemediatorEvent: Codable, Hashable, Sendable {
    let date: Date
    let module: String
    let code: Int?
    let message: String
    let causedBy: [String]

    enum Verdict { case clean, knownError, detection, unexpected }

    var verdict: Verdict {
        if !causedBy.isEmpty { return .detection }
        if code == 20 || message == "NoThreatDetected" { return .clean }
        if code == 0, message == "Success" || message.isEmpty { return .clean }  // MRTv3 ve Conductor böyle yazar
        if let code, RemediatorChecks.knownErrorCodes.contains(code) { return .knownError }
        let lower = message.lowercased()
        if ["threat", "detect", "remediat", "malware", "infect"].contains(where: lower.contains) { return .detection }
        return .unexpected
    }

    var key: String { "\(module)-\(Int(date.timeIntervalSince1970))-\(code.map(String.init) ?? "")" }
}

/// Breathy'nin gördüğü taramaların özeti: kayıtlar silinse de son tarama ve tespitler kalır.
struct RemediatorHistory: Codable, Equatable, Sendable {
    var lastScan: Date?
    /// Son tarama turunda sonuç veren modül sayısı.
    var modules = 0
    var detections: [RemediatorEvent] = []

    func merged(with events: [RemediatorEvent], now: Date) -> RemediatorHistory {
        var result = self
        if let newest = events.map(\.date).max(), newest > (lastScan ?? .distantPast) {
            result.lastScan = newest
            // Bir tarama turu birkaç dakika sürer; son iki saatteki modüller aynı tura sayılır.
            result.modules = Set(events.filter { newest.timeIntervalSince($0.date) < 7200 }.map(\.module)).count
        }
        var known = Set(detections.map(\.key))
        for event in events where event.verdict == .detection && known.insert(event.key).inserted {
            result.detections.append(event)
        }
        result.detections.removeAll { now.timeIntervalSince($0.date) >= Double(RemediatorChecks.keepDays) * 86_400 }
        return result
    }
}

/// Kalıcı kayıt (UserDefaults: securityRemediator).
enum RemediatorHistoryStore {
    static let key = "securityRemediator"

    static func update(with events: [RemediatorEvent], now: Date, defaults: UserDefaults = .standard) -> RemediatorHistory {
        let stored = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(RemediatorHistory.self, from: $0) }
        let merged = (stored ?? RemediatorHistory()).merged(with: events, now: now)
        if merged != stored, let data = try? JSONEncoder().encode(merged) { defaults.set(data, forKey: key) }
        return merged
    }
}
