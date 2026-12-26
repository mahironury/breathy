import AppKit
import Security
import SQLite3

/// Breathy'nin kendi Tam Disk Erişimi kaydı hangi kopyaları kabul ediyor?
/// macOS izni, verildiği andaki imza kuralıyla saklar. Derleme 20'den itibaren kural "en az şu derleme"
/// şartı taşır (bkz. build.sh); ondan önce verilmiş bir izin eski kopyalar için de geçerli kalır.
/// Listedeki anahtarı kapatıp açmak yetmez: macOS var olan kaydın eski kuralını saklar (macOS 27'de görüldü).
/// Kayıt silinip yeniden oluşmalıdır; bunu kullanıcı isterse `renew()` başlatır, izni yine kullanıcı verir.
struct OwnAccessRule: Equatable, Sendable {
    let stored: String
    let current: String

    static let findingPrefix = "own-access-"

    /// Kuraldaki en küçük derleme numarası; şart yoksa 0.
    static func minimumBuild(_ rule: String) -> Int {
        guard let match = rule.firstMatch(of: /info\s*\[CFBundleVersion\]\s*>=\s*"?(\d+)"?/) else { return 0 }
        return Int(match.1) ?? 0
    }

    var finding: SecurityFinding? {
        let needed = Self.minimumBuild(current)
        guard Self.minimumBuild(stored) < needed else { return nil }
        return SecurityFinding(
            id: Self.findingPrefix + "\(needed)", area: .apps, severity: .warning,
            title: "Breathy'nin disk iznini bir kez yenile",
            detail: "Bu Mac'teki Tam Disk Erişimi izni eski bir sürümde verilmiş ve eski Breathy kopyaları için de geçerli. Yenilersen izin yalnızca bu sürüm ve sonrası için geçerli olur.",
            advice: "\"İzni yenile…\" düğmesine bas: Breathy yalnızca kendi eski kaydını siler ve Sistem Ayarları'nı açar; orada Breathy'ye izni yeniden ver. Listedeki anahtarı kapatıp açmak yetmez, macOS eski kaydı saklar.",
            action: .renewFullDiskAccess)
    }

    // MARK: - Yenileme

    /// Önce ne olacağını Breathy'nin adıyla anlatır. Onaylanırsa yalnızca Breathy'nin Tam Disk Erişimi kaydını
    /// macOS'un kendi aracıyla siler (şifre gerekmez) ve izni yeniden vermek için Sistem Ayarları'nı açar.
    @MainActor
    static func renew() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let alert = NSAlert()
        alert.messageText = "Breathy: disk iznini yenile"
        alert.informativeText = """
        Breathy, Tam Disk Erişimi listesindeki kendi eski kaydını silecek ve Sistem Ayarları'nı açacak. Orada Breathy'yi aç. Listede yoksa Finder'da gösterilen Breathy'yi listeye sürükle.

        Sistem Ayarları bu değişiklik için Touch ID ya da Mac şifreni isteyebilir. O pencereyi Breathy değil, Sistem Ayarları açar.

        İzni yeniden verene kadar Breathy tarama yapamaz ve Çöp'ü göremez.
        """ + (SystemLinks.limitedAccessHint().map { "\n\n" + $0 } ?? "")
        alert.addButton(withTitle: "Sil ve Ayarları aç")
        alert.addButton(withTitle: "Vazgeç")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            let done = await Task.detached(priority: .userInitiated) { reset(bundleID) }.value
            if !done {
                let failure = NSAlert()
                failure.messageText = "Breathy: eski kayıt silinemedi"
                failure.informativeText = "Sistem Ayarları'nda Breathy'yi seçip \"−\" ile listeden kaldır, sonra yeniden ekle. Anahtarı kapatıp açmak yetmez."
                failure.runModal()
            }
            SystemLinks.revealApp()
            SystemLinks.openFullDiskAccess()
        }
    }

    static func resetArguments(_ bundleID: String) -> [String] { ["reset", "SystemPolicyAllFiles", bundleID] }

    private static func reset(_ bundleID: String) -> Bool {
        CommandRunner.output("/usr/bin/tccutil", resetArguments(bundleID))?.contains("Successfully reset") == true
    }

    static func live() -> OwnAccessRule? {
        guard let bundleID = Bundle.main.bundleIdentifier,
              let own = Updater.ownRequirement().flatMap(Updater.text(of:)),
              let stored = storedRule(PermissionLeftovers.systemDatabase, bundleID: bundleID) else { return nil }
        return OwnAccessRule(stored: stored, current: own)
    }

    /// İzin kaydındaki kuralın metni. Kayıt yoksa ya da okunamazsa nil; kayıt kuralsızsa boş metin.
    static func storedRule(_ database: URL, bundleID: String) -> String? {
        var db: OpaquePointer?
        guard sqlite3_open_v2("file:" + database.path + "?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let sql = "SELECT client, csreq FROM access WHERE service = 'kTCCServiceSystemPolicyAllFiles' AND client_type = 0 AND auth_value >= 2"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let client = sqlite3_column_text(statement, 0), String(cString: client) == bundleID else { continue }
            guard let blob = sqlite3_column_blob(statement, 1) else { return "" }
            let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 1)))
            var requirement: SecRequirement?
            guard SecRequirementCreateWithData(data as CFData, [], &requirement) == errSecSuccess, let requirement else { return nil }
            return Updater.text(of: requirement)
        }
        return nil
    }
}
