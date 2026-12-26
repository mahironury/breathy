import Foundation

/// Güvenlik bulgusunun ağırlığı. Ciddi bulgular bildirim gönderir ve menü çubuğunda işaret çıkarır.
enum SecuritySeverity: Int, Codable, Comparable, Sendable, CaseIterable {
    case info = 0
    case warning = 1
    case critical = 2

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .critical: "Ciddi"
        case .warning: "Uyarı"
        case .info: "Bilgi"
        }
    }
}

/// Kontrollerin gruplandığı alanlar.
enum SecurityArea: String, Codable, CaseIterable, Sendable {
    case commands
    case startup
    case apps
    case remote
    case browser
    case protections

    var title: String {
        switch self {
        case .commands: "Terminal komutları"
        case .startup: "Açılışta çalışanlar"
        case .apps: "Uygulamalar"
        case .remote: "Uzaktan erişim ve hesaplar"
        case .browser: "Tarayıcılar"
        case .protections: "Temel korumalar"
        }
    }

    var icon: String {
        switch self {
        case .commands: "terminal"
        case .startup: "power"
        case .apps: "app.badge.checkmark"
        case .remote: "person.2.wave.2"
        case .browser: "puzzlepiece.extension"
        case .protections: "lock.shield"
        }
    }
}

/// Kullanıcıya ne yapacağını gösteren bağlantı.
enum SecurityAction: String, Codable, Sendable {
    case revealInFinder
    case openSharingSettings
    case openLoginItemsSettings
    case openPrivacySecuritySettings
    /// Breathy'nin kendi Tam Disk Erişimi kaydını silip Sistem Ayarları'nı açar (önce sorar).
    case renewFullDiskAccess
    case openFileVaultSettings
    case openFirewallSettings
    case openNetworkSettings
    case openUsersSettings
    case openProfilesSettings
    case openSoftwareUpdateSettings
}

struct SecurityFinding: Codable, Identifiable, Hashable, Sendable {
    /// Sabit anahtar: aynı sorun her denetimde aynı kimliği alır ("Bunu yok say" bununla çalışır).
    let id: String
    let area: SecurityArea
    let severity: SecuritySeverity
    let title: String
    let detail: String
    let advice: String
    var path: String?
    var action: SecurityAction?
}

/// Sorunsuz geçen ya da yapılamayan bir kontrolün kaydı (pencerede "Geçen kontroller").
struct SecurityCheckSummary: Codable, Hashable, Sendable {
    let area: SecurityArea
    let name: String
    /// nil: kontrol yapılamadı (izin yok, komut çalışmadı).
    let passed: Bool?
    var note: String?
}

struct SecurityReport: Codable, Equatable, Sendable {
    let date: Date
    var findings: [SecurityFinding]
    var checks: [SecurityCheckSummary]
    var duration: TimeInterval

    func visible(ignoring ignored: Set<String>) -> [SecurityFinding] {
        findings.filter { !ignored.contains($0.id) }
            .sorted { ($0.severity, $1.title) > ($1.severity, $0.title) }
    }

    func count(_ severity: SecuritySeverity, ignoring ignored: Set<String>) -> Int {
        findings.filter { $0.severity == severity && !ignored.contains($0.id) }.count
    }
}

/// Kod imzasının türü. Breathy kimseye ağ üzerinden sormaz; sadece imzanın yerel kaydına bakar.
struct CodeSignature: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// macOS'un kendi programı.
        case apple
        case appStore
        /// Apple'ın doğruladığı bir geliştirici kimliği.
        case developerID
        /// Başka bir sertifika (kendi kendine imzalı, geliştirme sertifikası).
        case otherCertificate
        /// Sertifikasız, "geçici" imza.
        case adHoc
        case unsigned
        /// İmza var ama tutmuyor: dosya imzalandıktan sonra değiştirilmiş.
        case invalid
        /// Kod değil (betik, veri) ya da okunamadı.
        case notCode
    }

    let kind: Kind
    var teamID: String?
    var identifier: String?
    /// Geliştiricinin imzayı attığı an (imzadaki zaman damgası); yoksa nil.
    var signedAt: Date?

    static let unsigned = CodeSignature(kind: .unsigned)
    static let notCode = CodeSignature(kind: .notCode)

    /// Apple'ın tanıdığı bir kimlikle imzalı (macOS, App Store ya da Developer ID).
    var isTrusted: Bool { kind == .apple || kind == .appStore || kind == .developerID }

    var description: String {
        switch kind {
        case .apple: "Apple imzalı"
        case .appStore: "App Store"
        case .developerID: teamID.map { "Geliştirici imzalı (\($0))" } ?? "Geliştirici imzalı"
        case .otherCertificate: "Kendi sertifikasıyla imzalı"
        case .adHoc: "Geçici imzalı (sertifikasız)"
        case .unsigned: "İmzasız"
        case .invalid: "İmzası bozuk"
        case .notCode: "Program değil"
        }
    }
}

extension String {
    /// Kalıcı kimlikler için kararlı özet (Swift'in hashValue'su her açılışta değişir).
    var stableHash: String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    /// Alan adlarını tıklanamaz hale getirir: "kotu.site" → "kotu[.]site".
    var defanged: String {
        replacingOccurrences(of: "http://", with: "hxxp://")
            .replacingOccurrences(of: "https://", with: "hxxps://")
            .replacingOccurrences(of: ".", with: "[.]")
    }
}
