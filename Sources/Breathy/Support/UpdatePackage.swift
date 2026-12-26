import Compression
import Darwin
import Foundation

/// Güncelleme paketini (zip) bellekten açar. Başka bir program çalıştırılmaz ve paket diske yazılıp yeniden
/// okunmaz: denetlenen baytlarla açılan baytlar aynıdır. Dosyalar, yeni oluşturulan klasöre onun açık
/// tutulan tanıtıcısı üzerinden yazılır; araya konan bir kısayol yazmayı başka bir yere yönlendiremez.
enum UpdatePackage {
    static let appName = "Breathy.app"
    static let maxEntries = 2_000
    static let maxUnpackedBytes = 300_000_000

    struct Entry: Equatable {
        let path: [String]
        let isDirectory: Bool
        let isExecutable: Bool
        let isDeflated: Bool
        let packed: Range<Int>
        let size: Int
    }

    /// Paketteki Breathy.app'i `work` içinde yeni bir klasöre çıkarır ve yerini döner.
    static func extractApp(from zip: Data, into work: URL) throws -> URL {
        let bytes = [UInt8](zip)
        let app = try appEntries(entries(bytes))

        let workFolder = open(work.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard workFolder >= 0 else { throw UpdateError.unzipFailed }
        defer { close(workFolder) }
        let name = "paket-" + UUID().uuidString
        guard mkdirat(workFolder, name, 0o700) == 0 else { throw UpdateError.unzipFailed }
        let writer = Writer(root: openat(workFolder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC))
        guard writer.root >= 0 else { throw UpdateError.unzipFailed }

        for entry in app {
            if entry.isDirectory {
                close(try writer.folder(entry.path[...]))
            } else {
                try writer.file(entry.path, content(of: entry, in: bytes), executable: entry.isExecutable)
            }
        }
        // Klasörün gerçek yeri adından değil, açık tanıtıcıdan öğrenilir.
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(writer.root, F_GETPATH, &buffer) == 0 else { throw UpdateError.unzipFailed }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        return URL(fileURLWithPath: path, isDirectory: true).appending(path: appName, directoryHint: .isDirectory)
    }

    /// Breathy.app'e ait girdiler, yolları Breathy.app'ten başlayacak biçimde. Uygulama paketin en üstünde
    /// ya da bir alt klasörünün içindedir.
    static func appEntries(_ entries: [Entry]) throws -> [Entry] {
        guard let depth = [0, 1].first(where: { depth in
            entries.contains { $0.path.count > depth + 1 && $0.path[depth] == appName }
        }) else { throw UpdateError.appNotFound }
        let parent = entries.first { $0.path.count > depth + 1 && $0.path[depth] == appName }?.path.prefix(depth) ?? []
        return entries.filter { $0.path.count > depth && $0.path[depth] == appName && $0.path.prefix(depth) == parent }
            .map { Entry(path: Array($0.path.dropFirst(depth)), isDirectory: $0.isDirectory, isExecutable: $0.isExecutable,
                         isDeflated: $0.isDeflated, packed: $0.packed, size: $0.size) }
    }

    // MARK: - Zip

    /// İçindekiler listesi. Kısayol, şifreli girdi, klasör dışına çıkan ad ya da tutarsız sayı varsa paket reddedilir.
    static func entries(_ b: [UInt8]) throws -> [Entry] {
        guard b.count >= 22,
              let end = stride(from: b.count - 22, through: max(0, b.count - 65_557), by: -1)
                .first(where: { le32(b, $0) == 0x0605_4B50 }) else { throw UpdateError.unzipFailed }
        let count = le16(b, end + 10), listStart = le32(b, end + 16)
        guard count <= maxEntries, listStart <= end, le32(b, end + 12) <= end - listStart else { throw UpdateError.unzipFailed }

        var result: [Entry] = []
        var total = 0
        var i = listStart
        for _ in 0..<count {
            guard i + 46 <= end, le32(b, i) == 0x0201_4B50 else { throw UpdateError.unzipFailed }
            let flags = le16(b, i + 8), method = le16(b, i + 10)
            let packedSize = le32(b, i + 20), size = le32(b, i + 24)
            let nameEnd = i + 46 + le16(b, i + 28)
            let mode = le32(b, i + 38) >> 16, local = le32(b, i + 42)
            guard nameEnd <= end, let name = String(bytes: b[(i + 46)..<nameEnd], encoding: .utf8),
                  flags & 1 == 0, method == 0 || method == 8, method == 8 || packedSize == size,
                  local + 30 <= listStart, le32(b, local) == 0x0403_4B50 else { throw UpdateError.unzipFailed }
            let start = local + 30 + le16(b, local + 26) + le16(b, local + 28)
            let isDirectory = name.hasSuffix("/")
            let type = mode & Int(S_IFMT)
            total += size
            guard start + packedSize <= listStart, total <= maxUnpackedBytes,
                  type == 0 || type == Int(isDirectory ? S_IFDIR : S_IFREG) else { throw UpdateError.unzipFailed }
            let path = (isDirectory ? String(name.dropLast()) : name).components(separatedBy: "/")
            guard path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.utf8.contains(0) && $0.utf8.count <= 255 })
            else { throw UpdateError.unzipFailed }
            result.append(Entry(path: path, isDirectory: isDirectory, isExecutable: mode & 0o111 != 0,
                                isDeflated: method == 8, packed: start..<(start + packedSize), size: size))
            i = nameEnd + le16(b, i + 30) + le16(b, i + 32)
        }
        return result
    }

    static func content(of entry: Entry, in b: [UInt8]) throws -> [UInt8] {
        guard entry.isDeflated else { return Array(b[entry.packed]) }
        // Bir bayt fazlası: bildirilenden uzun çıkan içerik de fark edilsin.
        var output = [UInt8](repeating: 0, count: entry.size + 1)
        let written = b[entry.packed].withUnsafeBufferPointer { source -> Int in
            guard let base = source.baseAddress else { return 0 }
            return compression_decode_buffer(&output, output.count, base, source.count, nil, COMPRESSION_ZLIB)
        }
        guard written == entry.size else { throw UpdateError.unzipFailed }
        output.removeLast()
        return output
    }

    private static func le16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
    private static func le32(_ b: [UInt8], _ i: Int) -> Int { le16(b, i) | le16(b, i + 2) << 16 }

    // MARK: - Yazma

    private final class Writer {
        let root: Int32
        private var made: Set<String> = []

        init(root: Int32) { self.root = root }
        deinit { if root >= 0 { close(root) } }

        /// Klasörü (gerekirse üsttekilerle) oluşturur ve açar; kapatmak çağırana kalır.
        /// Bizim oluşturmadığımız bir şey aynı adda duruyorsa kullanılmaz.
        func folder(_ path: ArraySlice<String>) throws -> Int32 {
            var current = dup(root)
            guard current >= 0 else { throw UpdateError.unzipFailed }
            var key = ""
            for part in path {
                key += "/" + part
                let isNew = made.insert(key).inserted
                let next = isNew && mkdirat(current, part, 0o755) != 0
                    ? -1 : openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                close(current)
                guard next >= 0 else { throw UpdateError.unzipFailed }
                current = next
            }
            return current
        }

        func file(_ path: [String], _ content: [UInt8], executable: Bool) throws {
            let parent = try folder(path.dropLast())
            defer { close(parent) }
            let fd = openat(parent, path[path.count - 1], O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw UpdateError.unzipFailed }
            defer { close(fd) }
            var done = 0
            while done < content.count {
                let written = content[done...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw UpdateError.unzipFailed }
                done += written
            }
            guard fchmod(fd, executable ? 0o755 : 0o644) == 0 else { throw UpdateError.unzipFailed }
        }
    }
}
