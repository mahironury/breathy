import Foundation

/// Kullanıcının gerçek ev klasörü. macOS'un kullanıcı kaydından okunur: `homeDirectoryForCurrentUser` bir ortam
/// değişkeniyle (CFFIXED_USER_HOME) başka bir klasöre çevrilebiliyor; o zaman koruma listesi yanlış yere bakar.
enum UserHome {
    static let url: URL = {
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        if getpwuid_r(getuid(), &entry, &buffer, buffer.count, &result) == 0, result != nil, let dir = entry.pw_dir {
            let path = String(cString: dir)
            if path.hasPrefix("/"), path != "/" { return URL(fileURLWithPath: path, isDirectory: true) }
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }()

    static var path: String { url.path }
}
