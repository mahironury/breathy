import Foundation

/// Yalnızca sıradan dosyaları açar. Adlandırılmış boru (FIFO) ya da aygıt dosyası açılırken veya okunurken
/// sonsuza dek bekletebilir; böyle tek bir dosya bütün taramayı ya da güvenlik denetimini durdururdu.
enum RegularFile {
    static func open(_ url: URL) -> FileHandle? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            return nil
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// Boru, soket ya da aygıt dosyası mı? (Kısa yollar izlenir.)
    static func isSpecial(_ path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { return false }
        return ![S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT)
    }
}
