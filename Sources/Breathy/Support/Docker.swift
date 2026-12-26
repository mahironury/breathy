import AppKit

/// Docker'ın yer kullanımı: imajlar, container'lar, volume'lar, derleme önbelleği.
struct DockerUsage: Sendable, Equatable {
    struct Row: Sendable, Equatable {
        let type: String
        let total: Int
        let active: Int
        let size: Int64
        let reclaimable: Int64
    }

    let rows: [Row]
    /// Bilginin geldiği soket: temizlik, kullanıcının gördüğü sayıların sahibi olan Docker'da yapılır.
    var socket = ""

    func row(_ type: String) -> Row? { rows.first { $0.type == type } }
    /// Hiçbir container'ın kullanmadığı imajlar.
    var unusedImages: Int64 { row("Images")?.reclaimable ?? 0 }
    var buildCache: Int64 { row("Build Cache")?.reclaimable ?? 0 }
    /// Breathy'nin temizlediği: kullanılmayan imajlar + derleme önbelleği. Container ve volume'lara dokunulmaz.
    var cleanable: Int64 { unusedImages + buildCache }
    var volumes: Int64 { row("Local Volumes")?.size ?? 0 }
}

enum DockerState: Sendable, Equatable {
    case unknown
    case notInstalled
    case notRunning
    case ready(DockerUsage)
    case cleaning
}

/// Docker'ın bu Mac'teki soketinden kullanım bilgisi ve güvenli temizlik.
/// `docker` komutu çalıştırılmaz: o komut ve kullandığı yardımcılar kullanıcının yazabildiği klasörlerde durur;
/// Breathy'den başlatılsalar Breathy'nin izinleriyle çalışırlardı. Soketten yalnızca veri gelir.
/// Sadece kullanılmayan imajlar ve derleme önbelleği silinir; container'lara (durmuş olsalar bile,
/// içlerinde veri olabilir) ve volume'lara (veritabanları) asla dokunulmaz.
enum Docker {
    static func sockets(home: String = UserHome.path) -> [String] {
        [home + "/.docker/run/docker.sock", "/var/run/docker.sock"]
    }

    static func usage(sockets: [String] = sockets()) async -> DockerState {
        await Task.detached(priority: .utility) { () -> DockerState in
            for socket in sockets {
                guard let reply = UnixHTTP.request("GET", "/system/df", socket: socket, timeout: 20),
                      reply.status == 200, var usage = parseUsage(reply.body) else { continue }
                usage.socket = socket
                return .ready(usage)
            }
            let known = sockets + ["/Applications/Docker.app"]
            return known.contains(where: FileManager.default.fileExists) ? .notRunning : .notInstalled
        }.value
    }

    /// `/system/df` yanıtı. Yeni Docker (API 1.52+) toplamları hazır verir; eskisinde listelerden hesaplanır.
    static func parseUsage(_ data: Data) -> DockerUsage? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func list(_ key: String) -> [[String: Any]] { object[key] as? [[String: Any]] ?? [] }
        func ready(_ type: String, _ keys: String...) -> DockerUsage.Row? {
            guard let group = keys.lazy.compactMap({ object[$0] as? [String: Any] }).first else { return nil }
            return DockerUsage.Row(type: type, total: count(group["TotalCount"]), active: count(group["ActiveCount"]),
                                   size: bytes(group["TotalSize"]), reclaimable: bytes(group["Reclaimable"]))
        }
        guard object["ImageUsage"] != nil || object["ImagesUsage"] != nil || object["LayersSize"] != nil else { return nil }

        let images = list("Images"), used = images.filter { count($0["Containers"]) > 0 }
        let layers = bytes(object["LayersSize"])
        let usedBytes = sum(used.map { max(bytes($0["Size"]) - bytes($0["SharedSize"]), 0) })
        let volumes = list("Volumes").map { $0["UsageData"] as? [String: Any] ?? [:] }
        let caches = list("BuildCache").filter { $0["Shared"] as? Bool != true }
        return DockerUsage(rows: [
            ready("Images", "ImageUsage", "ImagesUsage")
                ?? .init(type: "Images", total: images.count, active: used.count, size: layers,
                         reclaimable: max(layers - usedBytes, 0)),
            ready("Local Volumes", "VolumeUsage", "VolumesUsage")
                ?? .init(type: "Local Volumes", total: volumes.count, active: volumes.filter { count($0["RefCount"]) > 0 }.count,
                         size: sum(volumes.map { bytes($0["Size"]) }), reclaimable: 0),
            ready("Build Cache", "BuildCacheUsage")
                ?? .init(type: "Build Cache", total: caches.count, active: 0, size: sum(caches.map { bytes($0["Size"]) }),
                         reclaimable: sum(caches.filter { $0["InUse"] as? Bool != true }.map { bytes($0["Size"]) })),
        ])
    }

    // Sayılar başka bir programdan gelir: eksi (Docker'da "bilinmiyor") ve taşacak kadar büyük olanlar kırpılır.
    private static let maxBytes: Int64 = 1 << 50
    private static func bytes(_ value: Any?) -> Int64 {
        guard let number = value as? NSNumber else { return 0 }
        return Int64(min(max(number.doubleValue, 0), Double(maxBytes)))
    }
    private static func count(_ value: Any?) -> Int { Int(min(bytes(value), 1_000_000_000)) }
    private static func sum(_ values: [Int64]) -> Int64 { values.reduce(0) { min($0 + $1, maxBytes) } }

    // MARK: - Temizlik

    enum PruneResult: Sendable, Equatable {
        case done
        case failed
        /// Docker'ın ayar dosyası okunamadı; hiçbir istek gönderilmedi.
        case unreadableSettings
    }

    /// Kullanılmayan imajlar + derleme önbelleği (`docker image prune --all` ve `docker builder prune --all`
    /// ile aynı istekler).
    static func pruneUnused(socket: String, home: String = UserHome.path) async -> PruneResult {
        await Task.detached(priority: .utility) { () -> PruneResult in
            guard let requests = pruneRequests(home: home) else { return .unreadableSettings }
            let done = requests.allSatisfy { target in
                UnixHTTP.request("POST", target, socket: socket, timeout: 600)?.status == 200
            }
            return done ? .done : .failed
        }.value
    }

    /// Kullanıcı Docker ayarında "şunları silme" süzgeci tanımladıysa (pruneFilters) ona da uyulur.
    /// Ayar dosyası var ama okunamıyorsa nil: neyin korunacağı bilinmeden silinmez.
    static func pruneRequests(home: String) -> [String]? {
        let config = URL(fileURLWithPath: home + "/.docker/config.json")
        var filters: [String: [String]] = [:]
        if FileManager.default.fileExists(atPath: config.path) {
            guard let handle = RegularFile.open(config),
                  let data = try? handle.read(upToCount: 5_000_000) ?? Data() else { return nil }
            // Boş dosya: Docker da ayar yokmuş gibi davranır.
            guard let object = data.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { return nil }
            if let value = object["pruneFilters"], !(value is NSNull) {
                guard let list = value as? [String] else { return nil }
                for filter in list {
                    guard let equals = filter.firstIndex(of: "=") else { return nil }
                    filters[String(filter[..<equals]), default: []].append(String(filter[filter.index(after: equals)...]))
                }
            }
        }
        var images = filters
        images["dangling", default: []].append("false")  // yalnızca adsızlar değil, kullanılmayanların hepsi
        // Derleme önbelleğinin etiketi olmaz; etiket süzgeçleri yalnızca imajlar içindir.
        let builds = filters.filter { !$0.key.hasPrefix("label") }
        guard let imageQuery = encoded(images), let buildQuery = encoded(builds) else { return nil }
        return ["/images/prune?filters=" + imageQuery,
                "/build/prune?all=true" + (builds.isEmpty ? "" : "&filters=" + buildQuery)]
    }

    private static func encoded(_ filters: [String: [String]]) -> String? {
        guard let json = try? JSONSerialization.data(withJSONObject: filters, options: .sortedKeys) else { return nil }
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return String(decoding: json, as: UTF8.self).addingPercentEncoding(withAllowedCharacters: plain)
    }

    static func openDockerDesktop() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Docker.app"))
    }
}
