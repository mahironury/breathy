import Foundation

/// Tarama her yere bakabildi mi? macOS 27.3'ten beri Tam Disk Erişimi yalnızca seçilen klasörler için de
/// verilebiliyor; Çöp'ün okunabilmesi artık bütün diskin okunabildiğini göstermiyor. Okunamayan klasör
/// taramada sessizce boş görünür; burada adı konur ki eksik sonuç tam sanılmasın.
enum DiskAccess {
    /// Taramanın zaten baktığı, macOS'un ayrı ayrı koruduğu klasörler (ev klasörüne göre). Taramanın
    /// bakmadığı bir yer eklenmez: yalnızca yoklamak için yeni bir izin penceresi açılabilirdi.
    static let folders: [(path: String, title: String)] = [
        ("Desktop", "Masaüstü"), ("Documents", "Belgeler"), ("Downloads", "İndirilenler"),
        ("Pictures", "Resimler"), ("Movies", "Filmler"), ("Music", "Müzik"),
        ("Library/Mobile Documents", "iCloud Drive"), ("Library/Containers", "Uygulama verileri"),
        ("Library/Messages/Attachments", "Mesajlar ekleri"),
    ]

    /// Klasörü açmayı dener; açılamazsa hata kodu, açılırsa 0.
    static func openError(_ path: String) -> Int32 {
        guard let dir = opendir(path) else { return errno }
        closedir(dir)
        return 0
    }

    /// macOS'un izin vermediği klasörlerin adları. Yalnızca EPERM sayılır: macOS'un gizlilik koruması bunu
    /// verir. Olmayan klasör (ENOENT) ve dosya izinleri kapalı klasör (EACCES) izin eksikliği değildir.
    static func blocked(home: URL, open: (String) -> Int32 = openError) -> [String] {
        folders.filter { open(home.appending(path: $0.path).path) == EPERM }.map(\.title)
    }

    /// macOS 27.3'ten beri yalnızca bazı klasörlere izni olan uygulama Tam Disk Erişimi'nde değil,
    /// "Dosyalar ve Klasörler" listesinde duruyor.
    static func warning(
        _ blocked: [String], _ version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> String {
        let missing = "Tarama eksik: macOS şu klasörlere izin vermedi: \(blocked.joined(separator: ", "))."
        guard SystemLinks.hasFolderChoice(version) else {
            return missing + " Tam Disk Erişimi'nde Breathy'yi \"−\" ile kaldırıp yeniden ekle ve bütün diske erişim ver."
        }
        return missing + " Yalnızca bazı klasörlere izin verdiysen Breathy \"Dosyalar ve Klasörler\" (Files & Folders) listesinde durur. Bütün disk için Tam Disk Erişimi'nde (Full Disk Access) \"+\" ile ekle, zaten oradaysa önce \"−\" ile kaldır; sonra \"Sistem Korumalarını Atla\"yı (Bypass System Protections) seç."
    }
}
