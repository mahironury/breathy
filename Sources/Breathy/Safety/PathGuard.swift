import Foundation

/// Breathy'nin asla dokunmayacağı yerler. Her silme ve her tarama bu kontrolden geçer.
enum PathGuard {
    /// Ev klasörüne göre korunan yollar: içine girilmez, içindeki hiçbir şey silinmez.
    static let protectedRelative: [String] = [
        ".ssh", ".gnupg",
        "Library/Keychains",
        "Library/Mail",
        "Library/Messages",
        "Library/Mobile Documents",      // iCloud Drive (ayrı ve dikkatli ele alınır)
        "Library/CloudStorage",          // Dropbox, Google Drive, OneDrive
        "Library/Safari",
        "Library/Cookies",
        "Library/Accounts",
        "Library/Calendars",
        "Library/IdentityServices",
        "Library/Photos",
        "Library/Preferences",
        "Library/Application Support/AddressBook",
        "Library/Application Support/com.apple.TCC",
        "Library/Containers/com.apple.mail",
    ]

    /// Kendisi silinemeyen ama içindekiler aday olabilen klasörler.
    static let undeletableRelative: Set<String> = [
        "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music",
        "Public", "Sites", "Applications", "Library",
        "Library/Caches", "Library/Logs", "Library/Application Support",
        "Library/Containers", "Library/Group Containers", "Library/Developer",
    ]

    private static let protectedFolded = protectedRelative.map(fold)
    private static let undeletableFolded = Set(undeletableRelative.map(fold))

    /// Tarama sırasında bu klasörün içine girilebilir mi?
    static func isWalkable(_ url: URL, home: URL) -> Bool {
        guard let rel = relativePath(of: url, home: home) else { return true }
        return !isProtected(rel)
    }

    /// Bu öğe Breathy tarafından silinebilir / Çöp'e taşınabilir mi?
    static func canDelete(_ url: URL, home: URL, appDirs: [URL]) -> Bool {
        let path = normalize(url)
        // Fotoğraflar kütüphanesinin kendisi ve içi her zaman korunur.
        if url.pathComponents.contains(where: { $0.lowercased().hasSuffix(".photoslibrary") }) { return false }

        if let rel = relativePath(of: url, home: home) {
            if rel.isEmpty || undeletableFolded.contains(rel) || isProtected(rel) { return false }
            return true
        }
        // Ev klasörü dışında sadece uygulama klasörlerindeki .app paketleri.
        for dir in appDirs {
            let base = normalize(dir)
            if path.hasPrefix(base + "/"), path.lowercased().hasSuffix(".app") { return true }
        }
        return false
    }

    // MARK: - Diske bakan denetim

    /// Yolun yazılışına değil, diskte gerçekte nereye gittiğine bakar; silmeye engel varsa nedenini döndürür.
    /// `canDelete` yalnızca metne bakar: taramadan sonra üst klasörlerden biri kısa yola (sembolik bağ)
    /// çevrilirse aynı yol bambaşka bir klasörü gösterir. Silmeden hemen önce çağrılır.
    static func diskRefusal(_ url: URL, home: URL, appDirs: [URL]) -> String? {
        let path = normalize(url)
        // Ev klasöründen (ya da uygulama klasöründen) öğeye kadar inen klasörler.
        guard let base = ([home] + appDirs).map(normalize).first(where: { path.hasPrefix($0 + "/") }) else {
            return "Korunan konum"
        }
        let protected = identities(protectedRelative, home: home)
        var current = base
        let components = path.dropFirst(base.count + 1).split(separator: "/")
        for (index, component) in components.enumerated() {
            current += "/" + component
            var info = stat()
            guard lstat(current, &info) == 0 else { return "Zaten yok" }
            let id = Identity(info)
            if protected.contains(id) { return "Korunan konum" }
            if index == components.count - 1 {
                if identities(Array(undeletableRelative) + [""], home: home).contains(id) { return "Korunan konum" }
            } else if info.st_mode & S_IFMT != S_IFDIR {
                return "Üst klasörlerden biri kısa yol; gerçek yeri başka"
            }
        }
        return nil
    }

    /// Dosya sistemindeki kimlik: harf büyüklüğü, yazılış ya da kısa yol farkı bunu değiştirmez.
    private struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
        init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
    }

    private static func identities(_ relative: [String], home: URL) -> Set<Identity> {
        let base = normalize(home)
        return Set(relative.compactMap { rel in
            var info = stat()
            return stat(rel.isEmpty ? base : base + "/" + rel, &info) == 0 ? Identity(info) : nil
        })
    }

    // MARK: -

    /// macOS diski büyük-küçük harf ayırmaz ("library/Mail" ile "Library/Mail" aynı klasördür).
    private static func fold(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil)
    }

    /// `rel`: `relativePath`ten gelen, harf farkı giderilmiş yol.
    private static func isProtected(_ rel: String) -> Bool {
        protectedFolded.contains { rel == $0 || rel.hasPrefix($0 + "/") }
    }

    /// Sadece metin üzerinden "." ve ".." çözümlemesi. `standardizedFileURL` kullanılmaz:
    /// o, "/private" önekini dosya var mı yok mu diye bakarak kısalttığı için tutarsız sonuç verir.
    static func normalize(_ url: URL) -> String {
        var parts: [String] = []
        for component in url.pathComponents {
            switch component {
            case "/", ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(component)
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Ev klasörünün içindeyse göreli yol ("" = ev klasörünün kendisi), değilse nil. Harf farkı giderilmiştir.
    private static func relativePath(of url: URL, home: URL) -> String? {
        let path = fold(normalize(url))
        let homePath = fold(normalize(home))
        if path == homePath { return "" }
        guard path.hasPrefix(homePath + "/") else { return nil }
        return String(path.dropFirst(homePath.count + 1))
    }
}
