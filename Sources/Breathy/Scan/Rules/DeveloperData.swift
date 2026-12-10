import Foundation

/// Geliştirici için önemli veriler: iOS simülatörleri, Android emülatörleri, indirilmiş yapay zekâ
/// modelleri (tek tek, son kullanım tarihiyle) ve yapay zekâ araçlarının geçmişi/hafızası. Bunlar
/// hiçbir zaman otomatik seçilmez; "Geliştirici koruması" açıkken kullanılanlar seçilemez, uzun süredir
/// kullanılmayanlar seçilebilir; silmeden önce her zaman ayrı onay istenir.
extension Scanner {
    /// Yapay zekâ araçlarının adlarında geçen parçalar (uygulama artığı bunlardan biriyse geçmiş içerir).
    static let aiToolNames = ["claude", "anthropic", "cursor", "windsurf", "codeium", "codex", "openai", "chatgpt",
                              "gemini", "antigravity", "copilot", "continue.dev", "aider", "lmstudio", "lm-studio",
                              "ollama", "perplexity", "jan.ai"]
    /// Yapay zekâ ajanlarının hafıza ve kural dosyaları: bunları içeren bir klasör korunur.
    static let agentMemoryNames: Set<String> = ["CLAUDE.md", "AGENTS.md", "GEMINI.md", "MEMORY.md", ".cursorrules",
                                                ".windsurfrules", ".clinerules", ".claude", ".cursor", ".codex"]

    func developerData(_ ctx: ScanContext) throws -> [Finding] {
        var out: [Finding] = []
        out += try simulators(ctx)
        out += try androidEmulators(ctx)
        out += try aiModels(ctx)
        return out
    }

    // MARK: - iOS simülatörleri

    func simulators(_ ctx: ScanContext) throws -> [Finding] {
        let root = env.home.appending(path: "Library/Developer/CoreSimulator/Devices")
        var out: [Finding] = []
        var total: Int64 = 0
        for dir in subfolders(root) {
            try ctx.checkpoint(dir)
            guard let info = plist(dir.appending(path: "device.plist")) else { continue }
            let measured = try measureWithNewest(dir, ctx)
            total += measured.bytes
            guard measured.bytes >= limits.minItemBytes else { continue }
            let name = info["name"] as? String ?? dir.lastPathComponent
            let runtime = Self.runtimeName(info["runtime"] as? String)
            let guardInfo = DevGuard.make(.simulator, lastUsed: measured.newest, now: env.now)
            let note = "\(runtime) simülatörü — içindeki uygulamalar ve test verileriyle" + unusedNote(guardInfo, measured.newest)
            if var finding = makeFinding(dir, .xcode, .review, bytes: measured.bytes, suggested: false,
                                         lastUsed: measured.newest, note: note, ctx: ctx) {
                finding.devGuard = guardInfo
                finding.label = "\(name) · \(runtime)"
                out.append(finding)
            }
        }
        if total > 0 { ctx.addSize("Library/Developer/CoreSimulator/Devices", total) }
        return out
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-18-0" → "iOS 18.0"
    static func runtimeName(_ identifier: String?) -> String {
        guard let identifier, let last = identifier.split(separator: ".").last else { return "Simülatör" }
        let parts = last.split(separator: "-")
        guard let platform = parts.first else { return String(last) }
        let version = parts.dropFirst().joined(separator: ".")
        return version.isEmpty ? String(platform) : "\(platform) \(version)"
    }

    // MARK: - Android emülatörleri

    func androidEmulators(_ ctx: ScanContext) throws -> [Finding] {
        let root = env.home.appending(path: ".android/avd")
        var out: [Finding] = []
        for dir in subfolders(root) where dir.pathExtension == "avd" {
            try ctx.checkpoint(dir)
            let measured = try measureWithNewest(dir, ctx)
            guard measured.bytes >= limits.minItemBytes else { continue }
            let name = dir.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
            let guardInfo = DevGuard.make(.emulator, lastUsed: measured.newest, now: env.now)
            if var finding = makeFinding(dir, .xcode, .review, bytes: measured.bytes, suggested: false,
                                         lastUsed: measured.newest,
                                         note: "Android emülatörü — içindeki uygulamalar ve verilerle" + unusedNote(guardInfo, measured.newest),
                                         ctx: ctx) {
                finding.devGuard = guardInfo
                finding.label = name
                out.append(finding)
            }
        }
        return out
    }

    // MARK: - Yapay zekâ modelleri

    func aiModels(_ ctx: ScanContext) throws -> [Finding] {
        var out: [Finding] = []
        let areas: Set<UsageArea> = [.development, .aiCoding]
        func add(_ url: URL, label: String, note: String) throws {
            try ctx.checkpoint(url)
            let measured = try measureWithNewest(url, ctx)
            guard measured.bytes >= limits.minItemBytes else { return }
            let guardInfo = DevGuard.make(.aiModel, lastUsed: measured.newest, now: env.now)
            if var finding = makeFinding(url, .devCaches, .review, bytes: measured.bytes, suggested: false,
                                         lastUsed: measured.newest, note: note + unusedNote(guardInfo, measured.newest),
                                         areas: areas, ctx: ctx) {
                finding.devGuard = guardInfo
                finding.label = label
                out.append(finding)
            }
        }
        // Hugging Face: her model ve veri seti ayrı ("models--kurum--ad").
        for dir in subfolders(env.home.appending(path: ".cache/huggingface/hub")) {
            let parts = dir.lastPathComponent.components(separatedBy: "--")
            guard parts.count >= 3, ["models", "datasets", "spaces"].contains(parts[0]) else { continue }
            let kind = parts[0] == "datasets" ? "veri seti" : "model"
            try add(dir, label: parts.dropFirst().joined(separator: "/"),
                    note: "Hugging Face \(kind) — silersen yeniden indirilir")
        }
        // LM Studio: yayıncı/model.
        for root in [".lmstudio/models", ".cache/lm-studio/models"].map({ env.home.appending(path: $0) }) {
            for publisher in subfolders(root) {
                for model in subfolders(publisher) {
                    try add(model, label: "\(publisher.lastPathComponent)/\(model.lastPathComponent)",
                            note: "LM Studio modeli — silersen yeniden indirilir")
                }
            }
        }
        // Ollama: modeller ortak parçaları paylaştığı için tek tek silmek "ollama rm" ile yapılır.
        let ollama = env.home.appending(path: ".ollama/models")
        if FileManager.default.fileExists(atPath: ollama.path) {
            try add(ollama, label: "Ollama modelleri", note: "Tek tek silmek için 'ollama rm <model>'")
        }
        return out
    }

    // MARK: - Diğer bulgulardaki geliştirici verisi

    /// Diğer kuralların bulduklarını işaretler: Xcode arşivleri, ~/.cache'teki modeller, yapay zekâ
    /// araçlarının artıkları, ajan hafıza dosyası içeren klasörler ve .md dosyaları.
    func markDeveloperData(_ findings: [Finding]) -> [Finding] {
        var out = findings
        for index in out.indices where out[index].devGuard == nil && out[index].risk != .info {
            guard let kind = developerKind(of: out[index]) else { continue }
            let finding = out[index]
            let lastUsed = finding.lastUsed ?? (try? finding.url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            out[index].devGuard = DevGuard.make(kind, lastUsed: lastUsed, now: env.now)
            out[index].suggested = false
            out[index].risk = .review  // geliştirici verisi hiçbir zaman kalıcı silinmez, Çöp'e gider
        }
        return out
    }

    func developerKind(of finding: Finding) -> DevGuard.Kind? {
        let lowerName = finding.name.lowercased()
        if finding.path.contains("/Library/Developer/Xcode/Archives/") { return .xcodeArchive }
        if finding.category == .devCaches, Self.modelCacheNames.contains(lowerName) { return .aiModel }
        // Kaldırılmış bir yapay zekâ aracının artığı ya da ~/.codex gibi gizli klasöründeki eski bir alt klasör.
        if [.appLeftovers, .appData, .hiddenFolders].contains(finding.category),
           Self.isAIToolPath(finding.path, home: env.home.path) { return .aiHistory }
        if lowerName.hasSuffix(".md") || Self.containsAgentMemory(finding.url) { return .aiHistory }
        return nil
    }

    /// Ev klasöründen sonraki ilk iki bileşenden biri bir yapay zekâ aracının adını taşıyor mu
    /// (~/.codex/…, ~/Library/Application Support/Cursor/…, ~/Library/…/com.anthropic.claude…).
    static func isAIToolPath(_ path: String, home: String) -> Bool {
        guard path.hasPrefix(home + "/") else { return false }
        var parts = path.dropFirst(home.count + 1).split(separator: "/").map { $0.lowercased() }
        if parts.first == "library" { parts = Array(parts.dropFirst(2)) }  // Library/<Application Support|Caches…>
        return parts.prefix(2).contains { part in aiToolNames.contains(where: part.contains) }
    }

    /// Klasörün en üstünde yapay zekâ ajanlarının hafıza ya da kural dosyası var mı (ucuz denetim).
    static func containsAgentMemory(_ url: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return false }
        return names.contains(where: agentMemoryNames.contains)
    }

    // MARK: - Yardımcılar

    private func subfolders(_ url: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
        return items.filter {
            let values = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true && values?.isSymbolicLink != true
        }.sorted { $0.path < $1.path }
    }

    private func plist(_ url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
        }
    }

    private func unusedNote(_ guardInfo: DevGuard, _ lastUsed: Date?) -> String {
        guard guardInfo.unused, let lastUsed else { return "" }
        return " · \(Int(daysSince(lastUsed))) gündür kullanılmıyor"
    }
}
