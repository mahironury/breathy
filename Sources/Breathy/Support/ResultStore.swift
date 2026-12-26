import Foundation

/// Son tarama sonucunu saklar; panel açılınca anında gösterilir. Yalnızca göstermek içindir: dosyayı başka bir
/// program değiştirmiş olabilir, bu yüzden silmeden önce yeni tarama gerekir (bkz. AppModel.scanIsStored).
/// Konum: ~/Library/Application Support/Breathy/last-scan.json
enum ResultStore {
    static var directory: URL {
        UserHome.url.appending(path: "Library/Application Support/Breathy", directoryHint: .isDirectory)
    }

    static var fileURL: URL { directory.appending(path: "last-scan.json") }

    static func load() -> ScanResult? {
        guard let data = try? Data(contentsOf: fileURL),
              var result = try? JSONDecoder().decode(ScanResult.self, from: data) else { return nil }
        result.findings = result.findings.map(Self.guardLegacyDeveloperData)
        return result
    }

    /// Geliştirici korumasından önceki sürümlerin sakladığı sonuçlar: simülatör klasörünün tamamı,
    /// Xcode arşivleri ve model önbellekleri yeni tarama yapılana kadar korunur.
    static func guardLegacyDeveloperData(_ finding: Finding) -> Finding {
        guard finding.devGuard == nil, finding.risk != .info else { return finding }
        let path = finding.path
        let kind: DevGuard.Kind?
        if path.hasSuffix("/Library/Developer/CoreSimulator/Devices") || path.contains("/Library/Developer/CoreSimulator/Devices/") {
            kind = .simulator
        } else if path.contains("/.android/avd") {
            kind = .emulator
        } else if path.contains("/Library/Developer/Xcode/Archives/") {
            kind = .xcodeArchive
        } else if Scanner.modelCacheNames.contains(where: { path.hasSuffix("/.cache/\($0)") }) {
            kind = .aiModel
        } else {
            kind = nil
        }
        guard let kind else { return finding }
        var guarded = finding
        guarded.devGuard = DevGuard(kind: kind, unused: false)
        guarded.suggested = false
        guarded.risk = .review
        return guarded
    }

    static func save(_ result: ScanResult) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(result) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
