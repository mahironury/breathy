import Darwin
import Foundation

/// Bu Mac'teki bir programın soketine (UNIX soketi) tek bir HTTP isteği gönderir. Ağa çıkmaz, başka bir
/// program çalıştırmaz. HTTP/1.0 kullanılır: sunucu yanıtı bitince bağlantıyı kapatır, yanıt parçalanmaz.
enum UnixHTTP {
    struct Reply: Equatable {
        let status: Int
        let body: Data
    }

    /// Bağlanılamazsa, süre dolarsa ya da yanıt anlaşılmazsa nil.
    static func request(_ method: String, _ target: String, socket path: String, timeout: TimeInterval,
                        maxBytes: Int = 64_000_000) -> Reply? {
        guard var address = LiveSocket.address(for: path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var on: Int32 = 1  // karşı taraf kapanırsa uygulama sinyalle sonlanmasın
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return nil }

        let deadline = Date().addingTimeInterval(timeout)
        var pending = Array("\(method) \(target) HTTP/1.0\r\nHost: localhost\r\nUser-Agent: Breathy\r\nContent-Length: 0\r\n\r\n".utf8)
        while !pending.isEmpty {
            guard wait(fd, POLLOUT, until: deadline) else { return nil }
            let sent = write(fd, pending, pending.count)
            if sent < 0 {
                if errno == EAGAIN || errno == EINTR { continue }
                return nil
            }
            pending.removeFirst(sent)
        }

        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            guard wait(fd, POLLIN, until: deadline) else { return nil }
            let count = read(fd, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EAGAIN || errno == EINTR { continue }
                return nil
            }
            received.append(contentsOf: buffer[0..<count])
            guard received.count <= maxBytes else { return nil }
        }
        return parse(received)
    }

    static func parse(_ data: Data) -> Reply? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2, first[0].hasPrefix("HTTP/1."), let status = Int(first[1]) else { return nil }
        // HTTP/1.0 yanıtı parçalı gelmez; gelirse yanlış okumaktansa hiç okuma.
        guard !lines.contains(where: { $0.lowercased().hasPrefix("transfer-encoding:") }) else { return nil }
        return Reply(status: status, body: Data(data[end.upperBound...]))
    }

    private static func wait(_ fd: Int32, _ events: Int32, until deadline: Date) -> Bool {
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return false }
            var item = pollfd(fd: fd, events: Int16(events), revents: 0)
            let result = poll(&item, 1, Int32(min(left * 1000, 60_000)) + 1)
            if result > 0 { return true }
            if result < 0 && errno != EINTR { return false }
        }
    }
}
