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
        while let child = e.nextObject() as? URL {
            if isSocket(child), let program = owner(of: child) { return program }
        }
        return nil
    }

    static func isSocket(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.fileResourceTypeKey]))?.fileResourceType == .socket
    }

    /// Soketi dinleyen programın adı. Kimse dinlemiyorsa nil. Emin olunamıyorsa (yol çok uzun, izin yok,
    /// başka türden bir soket) kullanımda sayılır. Bağlantı hemen kapatılır, hiçbir veri gönderilmez.
    static func owner(of socketFile: URL) -> String? {
        guard var address = address(for: socketFile.path) else { return unknown }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return unknown }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) }
        }
        if result != 0 { return [ECONNREFUSED, ENOENT].contains(errno) ? nil : unknown }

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
    private static func programName(_ pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let count = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard count > 0 else { return nil }
        let parts = String(decoding: buffer.prefix(Int(count)), as: UTF8.self).split(separator: "/").map(String.init)
        if let app = parts.first(where: { $0.lowercased().hasSuffix(".app") }) { return String(app.dropLast(4)) }
        // Bazı araçların dosya adı sadece sürüm numarasıdır ("2.1.353"); kullanıcıya bir şey anlatmaz.
        return parts.last.flatMap { $0.contains(where: \.isLetter) ? $0 : nil }
    }
}
