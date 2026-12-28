import Darwin
import Foundation

/// Bir klasörün içinde çalışan bir programın bağlantı dosyası (UNIX soketi) var mı?
/// Bazı komut satırı araçları arka plan servisleriyle ~/.cache altındaki bir soketten konuşur;
/// klasör silinirse çalışan servis erişilemez kalır (açık terminal oturumları kaybolabilir).
/// Programı kapanmış, geride kalmış soketler engel sayılmaz.
enum LiveSocket {
    /// Klasördeki ilk canlı soketin sahibi program; yoksa nil.
    static func owner(in folder: URL) -> String? {
        guard let e = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.fileResourceTypeKey], options: [], errorHandler: { _, _ in true }
        ) else { return nil }
        var listeners: Listeners?  // yalnızca gerekirse, klasör başına bir kez çıkarılır
        while let child = e.nextObject() as? URL {
            if isSocket(child), let program = owner(of: child, listeners: &listeners) { return program }
        }
        return nil
    }

    static func isSocket(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.fileResourceTypeKey]))?.fileResourceType == .socket
    }

    /// Soketi dinleyen programın adı. Kimse dinlemiyorsa nil. Emin olunamıyorsa (yol çok uzun, izin yok,
    /// başka türden bir soket) kullanımda sayılır. Bağlantı hemen kapatılır, hiçbir veri gönderilmez.
    static func owner(of socketFile: URL) -> String? {
        var listeners: Listeners?
        return owner(of: socketFile, listeners: &listeners)
    }

    private static func owner(of socketFile: URL, listeners: inout Listeners?) -> String? {
        guard var address = address(for: socketFile.path) else { return unknown }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return unknown }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) }
        }
        let code = errno
        if result != 0 {
            if code == ENOENT { return nil }
            guard code == ECONNREFUSED else { return unknown }
            // Dinleyen yoksa da, dinleyenin bağlantı kuyruğu doluysa da aynı hata gelir: süreçlere bakılır.
            let known = listeners ?? Listeners.current()
            listeners = known
            return known.owner(of: socketFile.path)
        }

        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0, pid > 0 else { return unknown }
        return programName(pid) ?? unknown
    }

    /// Soket yolunun sistem çağrılarındaki biçimi; yol sığmayacak kadar uzunsa nil.
    static func address(for path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    static let unknown = "Bir program"

    /// Uygulamaysa adı ("Docker"), değilse programın adı ("zellij").
    fileprivate static func programName(_ pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let count = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard count > 0 else { return nil }
        let parts = String(decoding: buffer.prefix(Int(count)), as: UTF8.self).split(separator: "/").map(String.init)
        if let app = parts.first(where: { $0.lowercased().hasSuffix(".app") }) { return String(app.dropLast(4)) }
        // Bazı araçların dosya adı sadece sürüm numarasıdır ("2.1.353"); kullanıcıya bir şey anlatmaz.
        return parts.last.flatMap { $0.contains(where: \.isLetter) ? $0 : nil }
    }
}

/// Kullanıcının çalışan programlarının dinlediği UNIX soketleri (süreçlerin açık dosyalarından; izin gerekmez).
private struct Listeners {
    private var sockets: [(path: String, pid: pid_t)] = []
    /// Kullanıcının bütün süreçleri okunabildi mi? Okunamadıysa "dinleyen yok" denemez.
    private var complete = true

    /// Soketi dinleyen program; dinleyen yoksa nil, emin olunamıyorsa `LiveSocket.unknown`.
    func owner(of path: String) -> String? {
        var file = stat()
        guard lstat(path, &file) == 0 else { return errno == ENOENT ? nil : LiveSocket.unknown }
        // Başka bir kullanıcının süreçleri okunamaz.
        guard file.st_uid == getuid() else { return LiveSocket.unknown }
        let name = (path as NSString).lastPathComponent
        for socket in sockets {
            var bound = stat()
            if socket.path.hasPrefix("/"), stat(socket.path, &bound) == 0 {
                guard bound.st_dev == file.st_dev, bound.st_ino == file.st_ino else { continue }
                return LiveSocket.programName(socket.pid) ?? LiveSocket.unknown
            }
            // Göreli yolla açılmış ya da klasörü sonradan taşınmış olabilir: adı aynıysa kullanımda sayılır.
            if (socket.path as NSString).lastPathComponent == name, Self.mayHaveMoved(from: socket.path, to: path) {
                return LiveSocket.programName(socket.pid) ?? LiveSocket.unknown
            }
        }
        return complete ? nil : LiveSocket.unknown
    }

    /// Yerinde olmayan soket buraya taşınmış olabilir mi? Dosya, eski yolun hâlâ duran en yakın üst klasörünün
    /// altında olmalı; yoksa silinmiş "s" gibi bir soketi dinleyen ilgisiz bir program bütün "s"leri engellerdi.
    static func mayHaveMoved(from old: String, to path: String) -> Bool {
        guard old.hasPrefix("/") else { return true }
        var parent = URL(fileURLWithPath: old).deletingLastPathComponent()
        while parent.path != "/", !FileManager.default.fileExists(atPath: parent.path) { parent.deleteLastPathComponent() }
        guard let root = realpath(parent.path, nil), let file = realpath(path, nil) else { return true }
        defer { free(root); free(file) }
        return String(cString: file).hasPrefix(String(cString: root) + "/")
    }

    static func current() -> Listeners {
        var result = Listeners()
        var pids = [pid_t](repeating: 0, count: Int(max(proc_listallpids(nil, 0), 0)) + 256)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        guard count > 0, count < pids.count else {
            result.complete = false
            return result
        }
        for pid in pids.prefix(count) where pid > 0 {
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size, info.pbsi_uid == getuid() else { continue }
            result.add(pid)
        }
        return result
    }

    private mutating func add(_ pid: pid_t) {
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds: [proc_fdinfo] = []
        var used = 0
        // Liste iki çağrı arasında büyüyebilir; tampon dolduysa daha büyüğüyle yeniden okunur.
        repeat {
            errno = 0
            let needed = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0))
            guard needed > 0 else {
                if errno != 0 && errno != ESRCH { complete = false }
                return
            }
            fds = [proc_fdinfo](repeating: proc_fdinfo(), count: max(needed / stride, fds.count) + 64)
            used = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))) / stride
        } while used >= fds.count

        for fd in fds.prefix(used) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size else {
                if errno == EPERM { complete = false }  // o sırada kapanan soket (EBADF) sorun değil
                continue
            }
            guard info.psi.soi_family == AF_UNIX, Int32(info.psi.soi_options) & SO_ACCEPTCONN != 0 else { continue }
            let path = withUnsafeBytes(of: &info.psi.soi_proto.pri_un.unsi_addr.ua_sun.sun_path) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            if !path.isEmpty { sockets.append((path, pid)) }
        }
    }
}
