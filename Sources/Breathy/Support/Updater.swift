import AppKit
import CryptoKit
import Security

/// GitHub'daki son sürüm.
struct ReleaseInfo: Sendable, Equatable {
    let version: String
    let notes: String
    let pageURL: URL
    let zipURL: URL
    /// GitHub'ın paket için kaydettiği SHA-256 özeti (onaltılık). İndirilen dosya bununla karşılaştırılır.
    var sha256: String? = nil
}

enum UpdateError: LocalizedError, Equatable {
    case notConfigured
    case noPackage
    /// Taslak ya da ön sürüm: kurulmaz.
    case notFinal
    /// Paket bu deponun GitHub sürüm sayfasından gelmiyor.
    case untrustedSource
    /// İndirilen paketin özeti GitHub'daki kayıtla tutmuyor (yolda değiştirilmiş ya da bozuk).
    case checksumMismatch
    /// GitHub'daki kayıtta özet yok: paket karşılaştırılamaz.
    case checksumMissing
    case unzipFailed
    case appNotFound
    /// İndirilen uygulama bu kopyayla aynı sertifikayla imzalı değil.
    case signatureMismatch
    /// Bu kopya yerel sertifikayla imzalı değil (ör. geçici imza): neyle karşılaştıracağımızı bilemeyiz.
    case unsignedCurrentApp
    case notNewer
    case cannotReplace

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Güncelleme kaynağı ayarlı değil"
        case .noPackage: "Sürümde indirilecek paket yok"
        case .notFinal: "Bu sürüm henüz son hâlinde yayınlanmamış"
        case .untrustedSource: "Paket beklenmeyen bir adresten geliyor; kurulmadı"
        case .checksumMismatch: "İndirilen paketin özeti GitHub'daki kayıtla tutmuyor; kurulmadı"
        case .checksumMissing: "GitHub'da bu paketin özeti yok; kurulmadı"
        case .unzipFailed: "Paket açılamadı"
        case .appNotFound: "Pakette Breathy.app bulunamadı"
        case .signatureMismatch: "İndirilen uygulamanın imzası tutmuyor; kurulmadı"
        case .unsignedCurrentApp: "Bu kopya yerel sertifikayla imzalı değil; güncellemeyi elle kur"
        case .notNewer: "İndirilen sürüm daha yeni değil"
        case .cannotReplace: "Uygulama yerine konamadı (yazma izni yok)"
        }
    }
}

/// Hafif güncelleyici: günde bir kez GitHub'daki son sürüme bakar. Kullanıcı "Güncelle"ye basınca
/// paketi indirir ve üç kez denetler: adres bu deponun sürüm sayfası mı, dosyanın SHA-256 özeti
/// GitHub'daki kayıtla aynı mı, içindeki uygulama bu kopyayla aynı sertifikayla imzalı mı.
/// Biri bile tutmazsa kurulmaz. Paket diske yazılmadan bellekte denetlenir ve bellekten açılır
/// (bkz. UpdatePackage); arada değiştirilebilecek bir dosya yoktur. İmza aynı olduğu için Tam Disk Erişimi izni korunur.
/// Ağ isteği sadece api.github.com ve indirme.
enum Updater {
    /// Info.plist → BreathyUpdateRepo, örn. "kullanici/breathy". Boşsa güncelleme denetimi kapalı.
    static var repo: String? {
        let value = Bundle.main.object(forInfoDictionaryKey: "BreathyUpdateRepo") as? String
        return value.flatMap { $0.isEmpty ? nil : $0 }
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: - Sürüm karşılaştırma

    /// "v0.10.2" → [0, 10, 2]
    static func versionParts(_ version: String) -> [Int] {
        let trimmed = version.hasPrefix("v") || version.hasPrefix("V") ? String(version.dropFirst()) : version
        return trimmed.split(separator: ".").map { part in Int(part.prefix { $0.isNumber }) ?? 0 }
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = versionParts(candidate), b = versionParts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: - GitHub

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
            /// "sha256:…" (GitHub her yüklenen dosya için kaydeder).
            let digest: String?
        }
        let tag_name: String
        let html_url: URL
        let body: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]
    }

    /// `repo` verilirse paketin o deponun GitHub sürüm adresinden geldiği de denetlenir.
    static func parseRelease(_ data: Data, repo: String? = nil) throws -> ReleaseInfo {
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard release.draft != true, release.prerelease != true else { throw UpdateError.notFinal }
        guard let zip = release.assets.first(where: { $0.name.lowercased().hasSuffix(".zip") }) else {
            throw UpdateError.noPackage
        }
        if let repo {
            let url = zip.browser_download_url
            guard url.scheme == "https", url.host?.lowercased() == "github.com",
                  url.path.lowercased().hasPrefix("/\(repo.lowercased())/releases/download/") else {
                throw UpdateError.untrustedSource
            }
        }
        let version = release.tag_name.hasPrefix("v") ? String(release.tag_name.dropFirst()) : release.tag_name
        let sha256 = zip.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)).lowercased() : nil }
        return ReleaseInfo(version: version, notes: release.body ?? "", pageURL: release.html_url,
                           zipURL: zip.browser_download_url, sha256: sha256)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func latestRelease() async throws -> ReleaseInfo {
        guard let repo, let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            throw UpdateError.notConfigured
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Breathy/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try parseRelease(data, repo: repo)
    }

    // MARK: - Kurulum

    /// İndirir, doğrular ve çalışan uygulamanın yerine koyar. Başarılıysa yeniden başlatmak çağırana kalır.
    static func install(_ release: ReleaseInfo) async throws {
        guard let expected = release.sha256 else { throw UpdateError.checksumMissing }
        guard let requirement = ownRequirement() else { throw UpdateError.unsignedCurrentApp }
        let (package, response) = try await URLSession.shared.data(from: release.zipURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        guard sha256(package) == expected else { throw UpdateError.checksumMismatch }
        try install(package, over: Bundle.main.bundleURL, requirement: requirement, newerThan: currentVersion)
    }

    static func install(_ package: Data, over current: URL, requirement: SecRequirement, newerThan version: String,
                        bundleID: String? = Bundle.main.bundleIdentifier) throws {
        let fm = FileManager.default
        // Uygulamayla aynı diskte geçici klasör: yer değiştirme tek adımda olsun.
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: current, create: true)
        defer { try? fm.removeItem(at: work) }
        let newApp = try prepare(package, in: work, requirement: requirement, newerThan: version, bundleID: bundleID)
        try swap(current, with: newApp, requirement: requirement, work: work)
    }

    /// Yeni kopyayı yerine koyar ve yerinde bir kez daha denetler. Denetimle yer değiştirme arasında
    /// dokunulmuşsa eski kopya geri konur ve hata verilir; uygulama yeniden başlatılmaz.
    static func swap(_ current: URL, with newApp: URL, requirement: SecRequirement, work: URL) throws {
        let fm = FileManager.default
        let previous = work.appending(path: "onceki.app", directoryHint: .isDirectory)
        do {
            try fm.copyItem(at: current, to: previous)
            _ = try fm.replaceItemAt(current, withItemAt: newApp)
        } catch {
            throw UpdateError.cannotReplace
        }
        guard isSigned(current, satisfying: requirement, strict: false) else {
            if isSigned(previous, satisfying: requirement, strict: false) {
                _ = try? fm.replaceItemAt(current, withItemAt: previous)
            }
            throw UpdateError.signatureMismatch
        }
    }

    /// Paketi açar, içindeki Breathy.app'in imzasını, kimliğini ve (istenirse) sürümünü denetler.
    static func prepare(_ package: Data, in work: URL, requirement: SecRequirement, newerThan current: String?,
                        bundleID: String? = Bundle.main.bundleIdentifier) throws -> URL {
        let app = try UpdatePackage.extractApp(from: package, into: work)
        guard isSigned(app, satisfying: requirement) else { throw UpdateError.signatureMismatch }
        let info = Bundle(url: app)?.infoDictionary
        guard info?["CFBundleIdentifier"] as? String == bundleID else { throw UpdateError.signatureMismatch }
        if let current {
            let version = info?["CFBundleShortVersionString"] as? String ?? "0"
            guard isNewer(version, than: current) else { throw UpdateError.notNewer }
        }
        return app
    }

    // MARK: - İmza

    /// Çalışan kopyanın "atanmış gereksinimi": kimlik com.breathy.app + yerel sertifikanın parmak izi.
    /// Geçici (ad-hoc) imzalı kopyada sertifika yoktur; o durumda güncelleme yapılmaz.
    static func ownRequirement() -> SecRequirement? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess,
              let requirement else { return nil }
        guard text(of: requirement)?.contains("certificate leaf") == true else { return nil }
        return requirement
    }

    static func text(of requirement: SecRequirement) -> String? {
        var text: CFString?
        guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess else { return nil }
        return text as String?
    }

    /// `strict`: pakette imza dışında bırakılmış ek bilgi de olamaz. Kurulu kopyada kapalı: Finder'ın
    /// klasöre eklediği etiket gibi bilgiler imzayı bozmaz.
    static func isSigned(_ app: URL, satisfying requirement: SecRequirement, strict: Bool = true) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            return false
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode
            | (strict ? kSecCSStrictValidate : 0))
        return SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess
    }
}
