import Foundation

/// Bütün güvenlik kontrollerini sırayla çalıştırır. Salt okunur: hiçbir dosyaya dokunmaz,
/// hiçbir şeyi silmez ya da kapatmaz, ağa çıkmaz. Kullanıcıya ne bulduğunu ve ne yapması
/// gerektiğini söyler; kararı kullanıcı verir.
struct SecurityScanner: Sendable {
    let env: SecurityEnvironment

    init(env: SecurityEnvironment = .live) {
        self.env = env
    }

    func run() -> SecurityReport {
        let started = Date()
        var findings: [SecurityFinding] = []
        var checks: [SecurityCheckSummary] = []

        let history = CommandChecks.historyFindings(env)
        findings += history.findings; checks.append(history.summary)
        let rc = CommandChecks.startupFileFindings(env)
        findings += rc.findings; checks.append(rc.summary)

        let known = StartupChecks.knownBadFindings(env)
        findings += known
        checks.append(SecurityCheckSummary(area: .startup, name: "Bilinen zararlı izleri", passed: known.isEmpty,
                                           note: "\(StartupChecks.knownBadHomePaths.count) iz"))
        let launch = StartupChecks.launchItemFindings(env)
        findings += launch.findings; checks.append(launch.summary)
        let hidden = StartupChecks.hiddenAppFindings(env)
        findings += hidden.findings; checks.append(hidden.summary)
        let processes = StartupChecks.processFindings(env)
        findings += processes.findings; checks.append(processes.summary)
        checks.append(SecurityCheckSummary(
            area: .startup, name: "Oturum açma öğeleri", passed: nil,
            note: "Yönetici izni olmadan okunamıyor; Sistem Ayarları → Genel → Oturum Açma Öğeleri'nden bak"))

        let apps = AppChecks.findings(env)
        findings += apps.findings; checks.append(apps.summary)
        let strong = PermissionChecks.findings(env)
        findings += strong.findings; checks.append(strong.summary)

        let remote = AccessChecks.remoteFindings(env)
        findings += remote.findings; checks += remote.summaries

        let browser = BrowserChecks.findings(env)
        findings += browser.findings; checks.append(browser.summary)
        let browserAge = BrowserChecks.ageFindings(env)
        findings += browserAge.findings; checks.append(browserAge.summary)

        let protections = AccessChecks.protectionFindings(env)
        findings += protections.findings; checks += protections.summaries
        let updates = UpdateChecks.findings(env)
        findings += updates.findings; checks += updates.summaries
        let xprotect = UpdateChecks.xprotectFindings(env)
        findings += xprotect.findings; checks.append(xprotect.summary)
        let remediator = RemediatorChecks.findings(env)
        findings += remediator.findings; checks.append(remediator.summary)

        // Aynı kimlikli bulgular (ör. iki geçmiş dosyasındaki aynı komut) tek kalır; ağır olan kazanır.
        var unique: [String: SecurityFinding] = [:]
        for finding in findings {
            if let existing = unique[finding.id], existing.severity >= finding.severity { continue }
            unique[finding.id] = finding
        }
        let ordered = findings.map(\.id).uniqued().compactMap { unique[$0] }
        return SecurityReport(date: env.now(), findings: ordered, checks: checks,
                              duration: Date().timeIntervalSince(started))
    }
}

/// Son güvenlik raporu ve "Yok say" listesi.
/// Konum: ~/Library/Application Support/Breathy/security-report.json
enum SecurityStore {
    static var fileURL: URL { ResultStore.directory.appending(path: "security-report.json") }
    private static let ignoredKey = "securityIgnored"
    private static let notifiedKey = "securityNotified"
    static let interval: TimeInterval = 86_400

    static func load() -> SecurityReport? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SecurityReport.self, from: data)
    }

    static func save(_ report: SecurityReport) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(report) else { return }
        try? FileManager.default.createDirectory(at: ResultStore.directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    static func ignored(_ defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: ignoredKey) ?? [])
    }

    static func setIgnored(_ ids: Set<String>, _ defaults: UserDefaults = .standard) {
        defaults.set(ids.sorted(), forKey: ignoredKey)
    }

    /// Bildirimi daha önce gönderilmiş ciddi bulgular (aynı bulgu için her gün bildirim gelmesin).
    static func notified(_ defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: notifiedKey) ?? [])
    }

    static func setNotified(_ ids: Set<String>, _ defaults: UserDefaults = .standard) {
        defaults.set(ids.sorted(), forKey: notifiedKey)
    }

    static func isDue(_ report: SecurityReport?, now: Date = Date()) -> Bool {
        guard let report else { return true }
        return now.timeIntervalSince(report.date) >= interval
    }
}
