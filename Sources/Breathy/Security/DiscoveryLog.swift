import Foundation

/// Breathy'nin bu Mac'te ilk kez bulduğu uyarı ve ciddi bulgular ("Keşifler"). Bulgu sonradan düzelse,
/// hafiflese ya da "Yok say" ile gizlense de kayıt kalır; ne zaman bulunduğu ve artık görülüp görülmediği tutulur.
/// Kayıt yalnızca bu Mac'te durur, hiçbir yere gönderilmez. Dışa aktarırken kişisel bilgiler gizlenir.
struct Discovery: Codable, Identifiable, Hashable, Sendable {
    /// Bulgunun kimliği (aynı sorun her denetimde aynı kimliği alır).
    let id: String
    let area: SecurityArea
    /// Görülen en ağır hâli.
    var severity: SecuritySeverity
    /// İlk bulunduğu andaki başlık ve açıklama.
    let title: String
    let detail: String
    let firstSeen: Date
    var lastSeen: Date
    /// Sonraki bir denetimde artık görülmediği an; yeniden görünürse silinir.
    var goneSince: Date?
}

enum DiscoveryLog {
    /// Bu ağırlıktan başlayan bulgular kaydedilir.
    static let minimumSeverity: SecuritySeverity = .warning

    static var fileURL: URL { ResultStore.directory.appending(path: "discoveries.json") }

    static func updated(_ log: [Discovery], with report: SecurityReport) -> [Discovery] {
        var entries = log
        let present = Dictionary(report.findings.map { ($0.id, $0) }, uniquingKeysWith: { $0.severity >= $1.severity ? $0 : $1 })
        for index in entries.indices {
            if let finding = present[entries[index].id] {
                entries[index].lastSeen = report.date
                entries[index].goneSince = nil
                entries[index].severity = max(entries[index].severity, finding.severity)
            } else if entries[index].goneSince == nil {
                entries[index].goneSince = report.date
            }
        }
        let known = Set(entries.map(\.id))
        for finding in report.findings where finding.severity >= minimumSeverity && !known.contains(finding.id) {
            entries.append(Discovery(id: finding.id, area: finding.area, severity: finding.severity, title: finding.title,
                                     detail: finding.detail, firstSeen: report.date, lastSeen: report.date))
        }
        return entries.sorted { ($0.firstSeen, $0.severity) > ($1.firstSeen, $1.severity) }
    }

    static func load() -> [Discovery] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Önceki derlemenin kaydettiği komutlarda şifre ya da jeton kalmış olabilir: okurken gizlenir.
        return ((try? decoder.decode([Discovery].self, from: data)) ?? []).map { entry in
            Discovery(id: entry.id, area: entry.area, severity: entry.severity, title: entry.title,
                      detail: SecretMask.mask(entry.detail), firstSeen: entry.firstSeen, lastSeen: entry.lastSeen,
                      goneSince: entry.goneSince)
        }
    }

    static func save(_ log: [Discovery]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(log) else { return }
        try? FileManager.default.createDirectory(at: ResultStore.directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: - Dışa aktarma

    /// Paylaşılabilir Markdown. Ev klasörü "~" olur; kullanıcı adı, tam ad, bilgisayar adı, bu Mac'teki öbür
    /// hesapların adları ve komutlardaki şifre ve jetonlar "[gizlendi]" olur. Bulgudaki adlar başkasının (bir
    /// uygulamanın, bir komutun) yazdığı metindir: başlıkta biçim işaretleri etkisizleştirilir, ayrıntı düz metin
    /// bloğu olur. Böylece paylaşılan dosyada bağlantı, görsel ya da sahte satır oluşturamazlar.
    static func markdown(_ log: [Discovery], privateWords: [String], home: String, now: Date) -> String {
        let clean = { (text: String) in sanitize(text, privateWords: privateWords, home: home) }
        let title = { (text: String) in inert(clean(text)) }
        var lines = [
            "# Breathy keşifleri",
            "",
            "Breathy'nin bu Mac'te bulduğu uyarı ve ciddi bulgular (\(log.count) kayıt, \(day(now)) tarihinde dışa aktarıldı).",
            "Kullanıcı adı, bilgisayar adı, ev klasörünün yolu ve komutlardaki şifre ve jetonlar gizlendi. Gizleme her şeyi yakalayamayabilir; paylaşmadan önce oku.",
            "",
            "| İlk görüldü | Ağırlık | Alan | Ne bulundu | Durum |",
            "|---|---|---|---|---|",
        ]
        for entry in log {
            lines.append("| \(day(entry.firstSeen)) | \(entry.severity.title) | \(entry.area.title) | \(title(entry.title)) | \(status(entry)) |")
        }
        lines += ["", "## Ayrıntılar"]
        for entry in log {
            lines += ["", "### \(title(entry.title))", "", "\(day(entry.firstSeen)) · \(entry.severity.title) · \(entry.area.title) · \(status(entry))", "",
                      block(clean(entry.detail))]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func status(_ entry: Discovery) -> String {
        entry.goneSince.map { "\(day($0)) tarihinden beri görülmüyor" } ?? "sürüyor"
    }

    static func sanitize(_ text: String, privateWords: [String], home: String) -> String {
        var result = home.isEmpty ? text : text.replacingOccurrences(of: home, with: "~")
        // Uzun olanlar önce: "Ad Soyad" tam ad, "Ad"dan önce gizlensin.
        for word in Set(privateWords.filter { !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: word) + "(?![\\p{L}\\p{N}])"
            result = result.replacingOccurrences(of: pattern, with: "[gizlendi]", options: [.regularExpression, .caseInsensitive])
        }
        return SecretMask.mask(result)
    }

    /// Tek satırlık, biçimsiz metin: satır sonu ve denetim karakterleri boşluk olur, Markdown işaretleri kaçırılır,
    /// adresler tıklanamaz hâle gelir.
    static func inert(_ text: String) -> String {
        let flat = String(String.UnicodeScalarView(text.unicodeScalars.map { isUnsafe($0) ? " " : $0 }))
            .replacingOccurrences(of: "://", with: "[:]//")
            .replacingOccurrences(of: "www.", with: "www[.]", options: .caseInsensitive)
            .replacingOccurrences(of: "@", with: "(at)")
        return flat.reduce(into: "") { result, character in
            if "\\`*_[]<>#|!~&".contains(character) { result.append("\\") }
            result.append(character)
        }
    }

    /// Düz metin bloğu. Çit, metindeki en uzun ` dizisinden uzundur; metin bloğu kapatamaz.
    static func block(_ text: String) -> String {
        let plain = String(String.UnicodeScalarView(text.unicodeScalars.map { $0 != "\n" && isUnsafe($0) ? " " : $0 }))
        let longest = plain.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return "\(fence)text\n\(plain)\n\(fence)"
    }

    /// Denetim karakterleri, satır ayırıcılar ve yazı yönünü değiştiren görünmez karakterler.
    private static func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: true
        default: false
        }
    }

    /// Kullanıcı adı, tam adı ve parçaları, bilgisayar adı ve bu Mac'teki öbür hesaplar.
    static func livePrivateWords() -> [String] {
        let full = NSFullUserName()
        var words = [NSUserName(), full] + full.split(separator: " ").map(String.init).filter { $0.count >= 3 }
        words += [Host.current().localizedName, ProcessInfo.processInfo.hostName.split(separator: ".").first.map(String.init)]
            .compactMap { $0 }
        if let text = CommandRunner.output("/usr/bin/dscl", [".", "-list", "/Users", "UniqueID"]) {
            words += text.split(separator: "\n").compactMap { line -> String? in
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count == 2, let uid = Int(parts[1]), uid >= 500 else { return nil }
                return String(parts[0])
            }
        }
        return words
    }

    private static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "tr_TR")))
    }
}
