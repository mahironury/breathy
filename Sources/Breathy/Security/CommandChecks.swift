import Foundation

/// Tek bir komut satırının tehlikeli olup olmadığına bakar. "ClickFix" denen saldırıda sahte bir
/// "doğrulama" sayfası kullanıcıya Terminal'e komut yapıştırtır; komut çoğu zaman base64 ile
/// gizlenmiştir ve internetten bir betik indirip `osascript` ya da kabukla çalıştırır.
enum CommandAnalysis {
    struct Verdict: Equatable, Sendable {
        let severity: SecuritySeverity
        let reason: String
        /// Komutta ve gizlenmiş katmanlarında geçen adresler.
        let urls: [String]
        /// Gizlenmiş katmanın çözülmüş hali (varsa).
        let decoded: String?
    }

    /// Boruyla gelen metni çalıştıran yorumlayıcı. "-c" ile kendi kodunu alan yorumlayıcı (python3 -c '…')
    /// gelen metni veri olarak okur; o sayılmaz.
    private static let interpreter =
        #"(?:sudo\s+)?(?:/usr/bin/env\s+)?(?:/bin/|/usr/bin/|/usr/local/bin/|/opt/homebrew/bin/)?(?:(?:ba|z|k|da|fi)?sh|osascript|python3?|perl|ruby|source|eval)\b(?!\s+-c\b)"#
    private static let fetchAndRun = try! NSRegularExpression(
        pattern: #"\b(?:curl|wget)\b[^\n]*\|\s*"# + interpreter, options: [.caseInsensitive])
    private static let fetchToOsascript = try! NSRegularExpression(
        pattern: #"\b(?:curl|wget)\b[^\n]*\|\s*(?:/usr/bin/)?osascript\b"#, options: [.caseInsensitive])
    private static let decodeAndRun = try! NSRegularExpression(
        pattern: #"\bbase64\s+(?:-d|-D|--decode)\b[^\n]*\|\s*"# + interpreter, options: [.caseInsensitive])
    /// Boru kullanmadan, parantez içindeki komutun çıktısını çalıştıran biçimlerin başı:
    /// `bash <(…`, `source <(…`, `. <(…`, `bash -c "$(…`, `eval "$(…`, `eval `…`.
    /// Başka bir adın sonu (`kur.sh "$(curl …)"`) kabuk sayılmaz.
    private static let runsOutputOf =
        #"(?:(?<![\w.-])(?:(?:ba|z|k|da|fi)?sh|osascript|python3?|perl|ruby|source|eval)\s+(?:-\S+\s+(?:JavaScript\s+)?)*["']?(?:<\(|\$\(|`)|(?:^|[;&|({]\s*)\.\s+<\()\s*"#
    private static let downloader = #"(?:(?:sudo|command|env)\s+)*(?:/usr/bin/|/opt/homebrew/bin/|/usr/local/bin/)?(?:curl|wget)\b"#
    private static let fetchInline = try! NSRegularExpression(
        pattern: runsOutputOf + downloader, options: [.caseInsensitive])
    private static let fetchInlineToOsascript = try! NSRegularExpression(
        pattern: #"(?<![\w.-])osascript\s+(?:-\S+\s+(?:JavaScript\s+)?)*["']?(?:<\(|\$\(|`)\s*"# + downloader, options: [.caseInsensitive])
    /// Aynı biçimler, içinde base64 çözme varken. Parantez kapandıktan sonraki `base64 -d` sayılmaz
    /// (`eval "$(ssh-agent)"; echo … | base64 -d > dosya` olağan bir komuttur).
    private static let decodeInline = try! NSRegularExpression(
        pattern: runsOutputOf + #"[^\n)]*\bbase64\s+(?:-d|-D|--decode)\b"#, options: [.caseInsensitive])
    private static let evalOfPrintedText = try! NSRegularExpression(
        pattern: #"\beval\s+["']?\$\(\s*(?:printf|echo)\b"#, options: [.caseInsensitive])
    private static let javascriptOsascript = try! NSRegularExpression(
        pattern: #"\bosascript\s+-l\s+javascript\b"#, options: [.caseInsensitive])
    private static let tempExecution = try! NSRegularExpression(
        pattern: #"(?:/private)?/tmp/\S+[^\n]*(?:chmod\s+\+?[0-7x]|nohup|xattr\s+-[a-z]*[cd])|(?:chmod\s+\+?[0-7x]|nohup|xattr\s+-[a-z]*[cd])[^\n]*(?:/private)?/tmp/"#,
        options: [.caseInsensitive])
    private static let quarantineRemoval = try! NSRegularExpression(
        pattern: #"\bxattr\s+(?:-[a-z]+\s+)*(?:-d\s+)?com\.apple\.quarantine\b|\bxattr\s+-[a-z]*c[a-z]*\b"#,
        options: [.caseInsensitive])
    private static let urlPattern = try! NSRegularExpression(pattern: #"https?://[^\s'"|;)<>\\`]+"#)
    private static let base64Candidate = try! NSRegularExpression(pattern: #"[A-Za-z0-9+/]{24,}={0,2}"#)

    /// `curl … | sh` ile kurulan bilinen geliştirici araçları (resmi kurulum betikleri).
    static let trustedInstallers = [
        "brew.sh", "raw.githubusercontent.com/homebrew/", "sh.rustup.rs", "static.rust-lang.org",
        "astral.sh", "bun.sh", "deno.land", "get.pnpm.io", "install.python-poetry.org", "get.sdkman.io",
        "starship.rs", "claude.ai/install", "ollama.com/install", "raw.githubusercontent.com/nvm-sh/",
        "raw.githubusercontent.com/ohmyzsh/", "install.ohmyz.sh", "fnm.vercel.app", "get.volta.sh", "mise.run",
        "tailscale.com/install", "get.docker.com", "cursor.com/install", "opencode.ai/install",
        "install.determinate.systems", "nixos.org/nix/install", "pyenv.run", "sh.uv", "foundry.paradigm.xyz",
    ]

    static func analyze(_ raw: String) -> Verdict? {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
        let layers = decodeHidden(line)
        let parts = [line] + layers
        let urls = parts.flatMap(extractURLs).uniqued()
        let decoded = layers.last

        func matches(_ regex: NSRegularExpression) -> Bool {
            parts.contains { regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
        }
        let hidden = !layers.isEmpty
        let downloads = matches(fetchAndRun) || matches(fetchInline)
        let toOsascript = matches(fetchToOsascript) || matches(fetchInlineToOsascript) || (matches(javascriptOsascript) && !urls.isEmpty)
        let decodesAndRuns = matches(decodeAndRun) || matches(decodeInline) || matches(evalOfPrintedText)

        if hidden && (downloads || toOsascript || decodesAndRuns) {
            return Verdict(severity: .critical,
                           reason: "Gizlenmiş (base64) bir komut çözülüp çalıştırılıyor"
                               + (urls.isEmpty ? "." : " ve internetten bir program indiriyor."),
                           urls: urls, decoded: decoded)
        }
        if toOsascript {
            return Verdict(severity: .critical,
                           reason: "İnternetten indirilen bir betik osascript ile çalıştırılıyor.",
                           urls: urls, decoded: decoded)
        }
        if decodesAndRuns {
            return Verdict(severity: .critical, reason: "Gizlenmiş bir komut çözülüp kabukta çalıştırılıyor.",
                           urls: urls, decoded: decoded)
        }
        if downloads {
            let untrusted = urls.filter { !isTrustedInstaller($0) }
            if urls.isEmpty || !untrusted.isEmpty {
                let rawIP = untrusted.contains { host(of: $0).map(isIPAddress) ?? false }
                return Verdict(severity: rawIP ? .critical : .warning,
                               reason: rawIP
                                   ? "Bir IP adresinden indirilen betik doğrudan çalıştırılıyor."
                                   : "İnternetten indirilen bir betik doğrudan çalıştırılıyor.",
                               urls: urls, decoded: decoded)
            }
            return nil
        }
        if matches(tempExecution) {
            return Verdict(severity: .warning,
                           reason: "Geçici klasöre (/tmp) konan bir program çalıştırılabilir yapılıyor ya da arka planda başlatılıyor.",
                           urls: urls, decoded: decoded)
        }
        if matches(quarantineRemoval) {
            return Verdict(severity: .info,
                           reason: "Bir dosyanın \"internetten indirildi\" işareti kaldırılmış; macOS o dosyayı denetlemeden açar.",
                           urls: urls, decoded: decoded)
        }
        return nil
    }

    static func isTrustedInstaller(_ url: String) -> Bool {
        if let host = host(of: url)?.lowercased(),
           host == "localhost" || host.hasPrefix("127.") || host == "::1" || host.hasSuffix(".local") {
            return true  // bu Mac'in kendisi
        }
        let lower = url.lowercased()
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
        return trustedInstallers.contains { lower.hasPrefix($0) || lower.hasPrefix("www." + $0) }
    }

    static func extractURLs(_ text: String) -> [String] {
        urlPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    static func host(of url: String) -> String? {
        URL(string: url)?.host
    }

    static func isIPAddress(_ host: String) -> Bool {
        host.split(separator: ".").count == 4 && host.allSatisfy { $0.isNumber || $0 == "." }
    }

    /// Komutun içindeki base64 bloklarını çözer (en çok üç katman). Sadece okunabilir metin
    /// çıkan bloklar kabul edilir; hiçbiri çalıştırılmaz.
    static func decodeHidden(_ text: String, depth: Int = 0) -> [String] {
        guard depth < 3 else { return [] }
        var layers: [String] = []
        for match in base64Candidate.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            var candidate = String(text[range])
            candidate += String(repeating: "=", count: (4 - candidate.count % 4) % 4)
            guard let data = Data(base64Encoded: candidate), data.count >= 8,
                  let decoded = String(data: data, encoding: .utf8), isReadable(decoded) else { continue }
            layers.append(decoded)
            layers.append(contentsOf: decodeHidden(decoded, depth: depth + 1))
        }
        return layers
    }

    private static func isReadable(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        let printable = scalars.filter { $0.value == 9 || $0.value == 10 || (32..<127).contains($0.value) }.count
        return Double(printable) / Double(max(scalars.count, 1)) > 0.92 && text.contains(where: \.isLetter)
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

/// Terminal geçmişi ve kabuk açılış dosyaları.
enum CommandChecks {
    struct HistoryEntry: Equatable {
        let command: String
        let date: Date?
        let file: URL
    }

    static func historyFiles(_ env: SecurityEnvironment) -> [URL] {
        var files = [".zsh_history", ".bash_history", ".sh_history", ".local/share/fish/fish_history"]
            .map(env.inHome)
        let sessions = env.inHome(".zsh_sessions")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: sessions.path)) ?? []
        files += names.filter { $0.hasSuffix(".history") || $0.hasSuffix(".historynew") }
            .sorted().map { sessions.appending(path: $0) }
        return files.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// zsh geçmişini okur. zsh, ASCII dışı baytları 0x83 ile "işaretleyerek" yazar; çözülür.
    /// Genişletilmiş biçimdeki ": 1700000000:0;komut" satırlarından tarih alınır.
    static func readHistory(_ url: URL) -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(data.count)
        var meta = false
        for byte in data {
            if meta { bytes.append(byte ^ 0x20); meta = false }
            else if byte == 0x83 { meta = true }
            else { bytes.append(byte) }
        }
        let text = String(decoding: bytes, as: UTF8.self)
        var entries: [HistoryEntry] = []
        var lastDate: Date?
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = Substring(rawLine)
            if line.hasPrefix(": "), let semicolon = line.firstIndex(of: ";") {
                let stamp = line.dropFirst(2).prefix { $0.isNumber }
                lastDate = Double(stamp).map { Date(timeIntervalSince1970: $0) }
                line = line[line.index(after: semicolon)...]
            } else if line.hasPrefix("- cmd: ") {  // fish
                line = line.dropFirst(7)
            }
            var command = String(line)
            if command.hasSuffix("\\") { command.removeLast() }
            entries.append(HistoryEntry(command: command, date: lastDate, file: url))
        }
        return entries
    }

    static func historyFindings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summary: SecurityCheckSummary) {
        let files = historyFiles(env)
        struct Hit { var verdict: CommandAnalysis.Verdict; var files: [URL]; var date: Date? }
        var hits: [String: Hit] = [:]
        var order: [String] = []
        for file in files {
            for entry in readHistory(file) {
                let command = entry.command.trimmingCharacters(in: .whitespaces)
                guard let verdict = CommandAnalysis.analyze(command) else { continue }
                if var hit = hits[command] {
                    if !hit.files.contains(file) { hit.files.append(file) }
                    if let date = entry.date, hit.date.map({ date < $0 }) ?? true { hit.date = date }
                    hits[command] = hit
                } else {
                    hits[command] = Hit(verdict: verdict, files: [file], date: entry.date)
                    order.append(command)
                }
            }
        }
        let home = env.home.path
        let findings = order.compactMap { command -> SecurityFinding? in
            guard let hit = hits[command] else { return nil }
            var lines = [hit.verdict.reason]
            if let date = hit.date {
                lines.append("Zaman: " + date.formatted(.dateTime.day().month(.wide).year().hour().minute()
                    .locale(Locale(identifier: "tr_TR"))))
            }
            lines.append("Komut: " + SecretMask.command(command))
            if let decoded = hit.verdict.decoded {
                lines.append("Gizlenmiş kısım: " + SecretMask.command(decoded.replacingOccurrences(of: "\n", with: " ")).defanged)
            }
            let hosts = hit.verdict.urls.compactMap(CommandAnalysis.host).uniqued()
            if !hosts.isEmpty { lines.append("Adresler: " + hosts.map(\.defanged).joined(separator: ", ")) }
            lines.append("Kayıt: " + hit.files.map { shortPath($0.path, home: home) }.joined(separator: ", "))
            let critical = hit.verdict.severity == .critical
            return SecurityFinding(
                id: "cmd-" + command.stableHash,
                area: .commands,
                severity: hit.verdict.severity,
                title: critical ? "Terminal'de tehlikeli bir komut çalıştırılmış"
                    : hit.verdict.severity == .warning ? "Terminal'de dikkat gerektiren bir komut" : "Terminal'de bir komut",
                detail: lines.joined(separator: "\n"),
                advice: critical
                    ? "Bu komutu bir web sayfası \"doğrulama\" ya da \"düzeltme\" için istediyse Mac'e zararlı yazılım bulaşmış olabilir. Hiçbir gerçek site Terminal'e komut yapıştırmanı istemez. Mac'i internetten ayır; kayıtlı şifrelerini başka bir cihazdan değiştir; buradaki diğer bulgulara bak. Kesin temizlik için Mac'i silip yeni kurmak gerekir."
                    : "Komutu sen bilerek çalıştırdıysan ve kaynağına güveniyorsan sorun yok; \"Yok say\" ile gizleyebilirsin. Hatırlamıyorsan adresleri kontrol et.",
                path: hit.files.first?.path,
                action: .revealInFinder)
        }
        let summary = SecurityCheckSummary(
            area: .commands, name: "Terminal geçmişi", passed: files.isEmpty ? nil : findings.allSatisfy { $0.severity == .info },
            note: files.isEmpty ? "Geçmiş dosyası yok" : "\(files.count) geçmiş dosyası tarandı")
        return (findings, summary)
    }

    static let startupFiles = [".zshrc", ".zprofile", ".zshenv", ".zlogin", ".bashrc", ".bash_profile", ".profile",
                               ".config/fish/config.fish"]
    static let systemStartupFiles = ["etc/zshrc", "etc/zprofile", "etc/profile", "etc/bashrc", "etc/zshenv"]

    private static let backgroundLaunch = try! NSRegularExpression(
        pattern: #"\b(?:nohup|launchctl\s+(?:load|bootstrap|submit)|osascript)\b|(?:^|[;&|]\s*)(?:/private)?/tmp/\S+"#,
        options: [.caseInsensitive])

    /// Tek `&` ile (ya da nohup/disown ile) arka plana atma. `&&`, `2>&1` ve `&>` sayılmaz.
    private static let toBackground = try! NSRegularExpression(
        pattern: #"(?<![&><|])&(?=\s|$|[);]|disown)|\b(?:nohup|disown)\b"#, options: [.caseInsensitive])
    private static let userLibraryPath = try! NSRegularExpression(
        pattern: #"(?:~|\$HOME|\$\{HOME\}|/Users/[^/\s"']+)["']?/Library/[^"'\n;&|]+"#)
    private static let appleLookalikePath = try! NSRegularExpression(
        pattern: #"/Library/(?:Application\\?\s+Support|Caches|HTTPStorages|Logs|LaunchAgents)/(?:[^"'\n;&|]*/)?\.?com\.apple\."#)

    /// Kullanıcının ~/Library klasöründeki bir programı arka planda başlatan satır mı? Programın klasörü
    /// Apple adını taklit ediyorsa ciddidir: Apple kendi programlarını kabuk dosyasından ya da git
    /// kancasından başlatmaz (LawfulRAT'in yöntemi, Jamf, Aralık 2026).
    static func hiddenLibraryLaunch(_ line: String) -> SecuritySeverity? {
        let range = NSRange(line.startIndex..., in: line)
        guard toBackground.firstMatch(in: line, range: range) != nil,
              userLibraryPath.firstMatch(in: line, range: range) != nil else { return nil }
        return appleLookalikePath.firstMatch(in: line, range: range) != nil ? .critical : .warning
    }

    static func startupFileFindings(_ env: SecurityEnvironment) -> (findings: [SecurityFinding], summary: SecurityCheckSummary) {
        let home = env.home.path
        let files = startupFiles.map(env.inHome) + systemStartupFiles.map(env.system)
        var findings: [SecurityFinding] = []
        var scanned = 0
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            scanned += 1
            for (number, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#") else { continue }
                var severity: SecuritySeverity?
                var reason = ""
                if let verdict = CommandAnalysis.analyze(line), verdict.severity > .info {
                    severity = verdict.severity
                    reason = verdict.reason
                }
                if let level = hiddenLibraryLaunch(line), level > severity ?? .info {
                    severity = level
                    reason = level == .critical
                        ? "Her Terminal açılışında, Apple adını taklit eden bir klasördeki programı gizlice başlatan satır."
                        : "Her Terminal açılışında ~/Library içindeki bir programı arka planda başlatan satır."
                } else if severity == nil, backgroundLaunch.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                    severity = .warning
                    reason = "Her Terminal açılışında arka planda bir program başlatan satır."
                }
                guard let severity else { continue }
                findings.append(SecurityFinding(
                    id: "rc-" + (file.path + line).stableHash,
                    area: .commands,
                    severity: severity,
                    title: "Kabuk açılış dosyasında şüpheli satır",
                    detail: "\(reason)\nDosya: \(shortPath(file.path, home: home)), satır \(number + 1)\nSatır: \(SecretMask.command(line))",
                    advice: "Bu satırı sen eklemediysen dosyayı aç ve satırı sil; zararlı yazılımlar kendini her açılışta yeniden başlatmak için buraya yazar.",
                    path: file.path,
                    action: .revealInFinder))
            }
        }
        return (findings, SecurityCheckSummary(area: .commands, name: "Kabuk açılış dosyaları",
                                               passed: findings.isEmpty, note: "\(scanned) dosya"))
    }
}

func shorten(_ text: String, _ limit: Int) -> String {
    text.count > limit ? String(text.prefix(limit)) + "…" : text
}

func shortPath(_ path: String, home: String) -> String {
    path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}
