import Foundation

struct CleanIssue: Sendable, Equatable, Hashable {
    let path: String
    let reason: String
    var name: String { (path as NSString).lastPathComponent }
}

struct CleanReport: Sendable, Equatable {
    var deletedBytes: Int64 = 0
    var trashedBytes: Int64 = 0
    var deleted: [String] = []
    var trashed: [String] = []
    var skipped: [CleanIssue] = []
    var failed: [CleanIssue] = []
    /// Çöp'e taşımak için yönetici izni gerekenler (ör. /Applications'taki uygulamalar).
    var needsAuthorization: [String] = []
    var wasCancelled = false

    var cleanedPaths: Set<String> { Set(deleted + trashed) }
    var issues: [CleanIssue] { skipped + failed }
}

struct CleanProgress: Sendable, Equatable {
    var done = 0
    var total = 0
    var current = ""
}

/// Seçilen bulguları türüne göre temizler:
///   🟢 safe   → doğrudan silinir (kendiliğinden yeniden oluşur)
///   🟡 review → Çöp'e taşınır (geri alınabilir)
///   🔴 info   → asla
/// Her öğe silinmeden hemen önce yeniden denetlenir (PathGuard, kritik veri, açık uygulama, canlı soket, çift grubunda kalan kopya).
struct Cleaner: Sendable {
    let home: URL
    let appDirs: [URL]
    /// Temizlik anında açık uygulamalar: küçük harfli bundle ID → ad.
    let runningApps: [String: String]
    var moveToTrash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    var deletePermanently: @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }

    func clean(_ selected: [Finding], allFindings: [Finding], progress: (CleanProgress) -> Void) -> CleanReport {
        var report = CleanReport()
        let selectedPaths = Set(selected.map(\.path))
        var queue = selected

        // Çift gruplarında en az bir kopya mutlaka kalır.
        let groups = Dictionary(grouping: allFindings.filter { $0.groupID != nil }) { $0.groupID! }
        for members in groups.values where members.allSatisfy({ selectedPaths.contains($0.path) }) {
            let keeper = members.first { !$0.suggested } ?? members[0]
            queue.removeAll { $0.path == keeper.path }
            report.skipped.append(CleanIssue(path: keeper.path, reason: "Bütün kopyalar seçilmişti; bu kopya korundu"))
        }
        let removing = Set(queue.map(\.path))

        var state = CleanProgress(total: queue.count)
        for finding in queue {
            if Task.isCancelled {
                report.wasCancelled = true
                break
            }
            state.current = finding.name
            progress(state)
            defer { state.done += 1 }

            if let reason = refusal(for: finding, groups: groups, removing: removing) {
                report.skipped.append(CleanIssue(path: finding.path, reason: reason))
                continue
            }
            // Yukarıdaki denetim dosyaları okuduğu için sürebilir: yer, silmeden hemen önce bir kez daha denetlenir.
            if let reason = PathGuard.diskRefusal(finding.url, home: home, appDirs: appDirs) {
                report.skipped.append(CleanIssue(path: finding.path, reason: reason))
                continue
            }
            do {
                switch finding.risk {
                case .safe:
                    try deletePermanently(finding.url)
                    report.deleted.append(finding.path)
                    report.deletedBytes += finding.bytes
                case .review:
                    try moveToTrash(finding.url)
                    report.trashed.append(finding.path)
                    report.trashedBytes += finding.bytes
                case .info:
                    continue
                }
            } catch {
                if finding.risk == .review, Self.isPermissionError(error), canAuthorize(finding.url) {
                    report.needsAuthorization.append(finding.path)
                } else {
                    report.failed.append(CleanIssue(path: finding.path, reason: Self.describe(error)))
                }
            }
        }
        state.current = ""
        progress(state)
        return report
    }

    /// Silmeye engel bir durum varsa nedenini döndürür.
    func refusal(for finding: Finding, groups: [String: [Finding]], removing: Set<String>) -> String? {
        let fm = FileManager.default
        if finding.risk == .info { return "Sadece bilgi; Breathy bunu silmez" }
        if finding.isDevLocked {
            return "Geliştirici koruması açık: \(finding.devGuard?.kind.title ?? "geliştirici verisi") silinmez"
        }
        guard (try? fm.attributesOfItem(atPath: finding.path)) != nil else { return "Zaten yok" }
        if let reason = locationRefusal(finding.url) { return reason }
        // Kritik veri: taramada işaretlenmiş olsun olmasın (eski sonuçlar, süreye sığmayan içerik) yeniden bakılır.
        if let reason = finding.critical ?? CriticalData.check(finding, home: home.path, budget: nil)?.reason {
            return "Kritik — \(reason). Breathy bunu silmez"
        }
        if let owner = currentOwner(of: finding) { return "\(owner) açık — önce kapat" }
        if [.caches, .devCaches].contains(finding.category), let program = LiveSocket.owner(in: finding.url) {
            return "\(program) bu önbelleği şu an kullanıyor — önce kapat"
        }
        if let groupID = finding.groupID {
            let survivors = (groups[groupID] ?? []).filter {
                !removing.contains($0.path) && fm.fileExists(atPath: $0.path)
            }
            if survivors.isEmpty { return "Korunacak kopya bulunamadı" }
        }
        return nil
    }

    /// Yer denetimi: yolun kendisi ve diskte gösterdiği yer.
    func locationRefusal(_ url: URL) -> String? {
        guard PathGuard.canDelete(url, home: home, appDirs: appDirs) else { return "Korunan konum" }
        return PathGuard.diskRefusal(url, home: home, appDirs: appDirs)
    }

    /// Yönetici şifresiyle taşınabilir mi? Yalnızca doğrudan /Applications gibi bir uygulama klasöründeki
    /// uygulamalar: ev klasöründeki bir üst klasör, şifre penceresi açıkken başka bir yere çevrilebilir.
    func canAuthorize(_ url: URL) -> Bool {
        let parent = PathGuard.normalize(url.deletingLastPathComponent())
        let homePath = PathGuard.normalize(home)
        return url.pathExtension.lowercased() == "app" && locationRefusal(url) == nil
            && appDirs.map(PathGuard.normalize).contains { $0 == parent && !$0.hasPrefix(homePath + "/") }
    }

    /// Bu öğenin sahibi uygulama şu an açık mı? (tarama sonrası açılmış olabilir)
    func currentOwner(of finding: Finding) -> String? {
        switch finding.category {
        case .caches, .devCaches:
            // Uygulamanın veri klasöründeki önbellek ("Slack/Cache"): sahibi klasör adından anlaşılmaz.
            let name = finding.name.lowercased()
            return runningApps[Scanner.cacheOwners[name] ?? name]
                ?? Scanner.knownAppOwner(of: finding.path, home: home.path, runningApps: runningApps)
        case .unusedApps:
            guard let id = Bundle(url: finding.url)?.bundleIdentifier?.lowercased() else { return nil }
            return runningApps[id]
        case .mediaCaches:
            return Scanner.mediaCacheOwner(of: finding.path, runningApps: runningApps)
        case .hiddenFolders:
            return Scanner.hiddenFolderOwner(of: finding.path, home: home.path, runningApps: runningApps)
        case .devTools, .games:
            return Scanner.knownAppOwner(of: finding.path, home: home.path, runningApps: runningApps)
        default:
            return finding.inUseBy
        }
    }

    static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteNoPermissionError { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain, [EACCES, EPERM].contains(Int32(underlying.code)) { return true }
        return ns.domain == NSPOSIXErrorDomain && [EACCES, EPERM].contains(Int32(ns.code))
    }

    static func describe(_ error: Error) -> String {
        if isPermissionError(error) { return "İzin yok" }
        return (error as NSError).localizedDescription
    }
}
