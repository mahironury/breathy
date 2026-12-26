import AppKit
import Observation
import UniformTypeIdentifiers

enum TrashState: Sendable, Equatable {
    case unknown
    case needsPermission
    case ready(TrashSummary)
}

/// Yer açılınca panelde gösterilen "+X GB açıldı" kutusu.
struct Celebration: Equatable, Identifiable, Sendable {
    let id = UUID()
    /// Gerçekten açılan alan (kalıcı silinenler). Çöp'e taşınanlar sayılmaz.
    let bytes: Int64
    let detail: String?
}

/// Uygulamanın tek durum kaynağı. Diski arka planda taramaz; dakikada bir disk boş alanını ve takas
/// boyutunu okur (iki sistem çağrısı). Güvenlik denetimini günde bir kez arka planda çalıştırır.
@MainActor
@Observable
final class AppModel {
    private(set) var disk: DiskSnapshot?
    private(set) var swap: SwapInfo?
    private(set) var iCloud = ICloudStatus.read()
    private(set) var screenshotFolder = ScreenshotSettings.location()
    private(set) var trash: TrashState = .unknown
    private(set) var isEmptyingTrash = false
    /// Tarama sürerken dolu.
    private(set) var scanProgress: ScanProgress?
    private(set) var lastScan: ScanResult?
    /// Kısa süreli bilgi mesajı, örn. "✓ Mac'te 2,3 GB açıldı".
    private(set) var flash: String?
    /// Detaylar penceresindeki seçim (bulgu yolları). Taramadan sonra önerilenlerle dolar.
    var selection: Set<String> = []
    /// Detaylar penceresi açılınca gösterilecek kategori.
    var detailsCategory: ScanCategory?
    private(set) var cleanProgress: CleanProgress?
    private(set) var lastCleanReport: CleanReport?
    private(set) var celebration: Celebration?
    private(set) var loginItem: LoginItem.State = .unavailable
    /// "Bunu bir daha önerme" listesi.
    private(set) var ignored = IgnoreList.load()
    /// Kullanıcının seçtiği kullanım alanları (ilk açılışta sorulur).
    private(set) var areas = UsageProfile.load()
    /// Başka yerlerde kalmış eski Breathy kopyaları.
    private(set) var oldCopies: [OldCopy] = []
    /// Temizlik geçmişi (en yeni başta).
    private(set) var history: [CleanRecord] = CleanHistory.load()
    /// Docker kullanımı (Detaylar'daki Docker kartı açılınca sorulur).
    private(set) var docker: DockerState = .unknown
    /// Yerel Time Machine yedekleri (Sistem Verileri penceresi açılınca sorulur).
    private(set) var localSnapshots: [Date] = []
    /// false: aynı kopyanın başka bir süreci kapanıyor mu diye bekleniyor; simge boş, panel "başlıyor".
    /// Sadece görünümler okur. Sahne seviyesinde (App.body) değişken durum kullanılmaz: 0.2.2'de
    /// MenuBarExtra'nın isInserted'ını buna bağlamak, panel açılınca sonsuz sahne güncellemesine yol açtı.
    var isPrimaryInstance = true
    /// Son güvenlik denetiminin sonucu (günde bir kez yenilenir).
    private(set) var security: SecurityReport?
    private(set) var isCheckingSecurity = false
    /// Breathy'nin bu Mac'te bulduğu uyarı ve ciddi bulgular; denetimler arasında kalır (Keşifler).
    private(set) var discoveries: [Discovery] = []
    /// "Geliştirici koruması" açık mı (Detaylar'daki düğme; varsayılan açık).
    private(set) var devProtection = DevProtection.isOn
    /// Kaldırılmış uygulamalardan Gizlilik ve Güvenlik listelerinde kalan izinler.
    private(set) var permissionLeftovers: [PermissionLeftover] = []
    /// İzin veritabanı okunabildi mi (okunamazsa Tam Disk Erişimi gerekir).
    private(set) var permissionsReadable = true
    /// Kamera, mikrofon gibi kullanıcıya özel izinler görülebiliyor mu (macOS 27'den beri görülemiyor).
    private(set) var perUserPermissionsVisible = true
    private(set) var isRemovingPermissions = false
    /// Son boşaltmada Çöp'te kalanlar ve nedeni; panelde Çöp düğmesinin altında durur.
    private(set) var trashNotice: String?
    private(set) var trashBlocked: [URL] = []
    /// Son kaldırma denemesinin sonucu; izin penceresinde gösterilir.
    private(set) var permissionMessage: String?
    /// Güvenlik bulgularından "Yok say" denenler (kimlikleri).
    private(set) var securityIgnored = SecurityStore.ignored()
    /// GitHub'da daha yeni bir sürüm varsa dolu.
    private(set) var update: ReleaseInfo?
    private(set) var isUpdating = false
    @ObservationIgnored private var isCheckingUpdate = false
    @ObservationIgnored private var nextUpdateCheck = (UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date)
        .map { $0.addingTimeInterval(86_400) } ?? .distantPast

    var isScanning: Bool { scanProgress != nil }
    var isCleaning: Bool { cleanProgress != nil }

    @ObservationIgnored private let trashService: TrashService
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastTrashRefresh = Date.distantPast
    @ObservationIgnored private var keyWindowObserver: NSObjectProtocol?
    @ObservationIgnored private var flashTask: Task<Void, Never>?
    @ObservationIgnored private var celebrationTask: Task<Void, Never>?
    @ObservationIgnored private var lowSpace: LowSpaceNotifier?
    @ObservationIgnored private var scanWork: Task<ScanResult, Error>?
    @ObservationIgnored private var cleanWork: Task<CleanReport, Never>?
    /// Önizleme modunda sonuçlar diske yazılmaz.
    @ObservationIgnored private var persistsResults = true
    /// Gösterilen liste diskteki kayıttan mı geldi (Breathy'nin önceki açılışından)? O dosyayı başka bir program
    /// değiştirmiş olabilir: gösterilir ama silmede kullanılmaz, önce yeniden taranır.
    private(set) var scanIsStored = false

    init(trashService: TrashService = .user, loadStoredScan: Bool = true,
         storedScan: () -> ScanResult? = ResultStore.load) {
        self.trashService = trashService
        if loadStoredScan, var stored = storedScan() {
            ignored.apply(to: &stored)
            lastScan = stored
            scanIsStored = true
        }
        if loadStoredScan {
            security = SecurityStore.load()
            discoveries = DiscoveryLog.load()
        }
        resetSelection()
        refreshDisk()
        refreshTrash(force: true)

        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshDisk()
                self?.checkSecurityIfDue()
                self?.watchRemediatorIfDue()
            }
        }
        timer.tolerance = 30  // sistem uyanmaları birleştirebilsin
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        // Menü paneli her açıldığında anahtar pencere olur → taze veri.
        keyWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.panelOpened() }
        }
    }

    /// Sadece gerçek uygulamada çağrılır (testlerde, rapor ve önizleme modlarında değil):
    /// açılışta başlatma ve 10 GB uyarısı.
    func startBackgroundServices() {
        StatusItemMenu.install(model: self)  // simgeye sağ tık: aç, geçmiş, güncelle, çık
        LoginItem.configureOnFirstLaunch()
        loginItem = LoginItem.state
        let notifier = LowSpaceNotifier()
        notifier.onOpen = { [weak self] in self?.openDetails() }
        notifier.onSecurityOpen = { [weak self] in self?.showSecurity() }
        lowSpace = notifier
        if let disk { notifier.check(disk) }
        securityChecksEnabled = true
        // İlk güvenlik denetimi açılıştan yarım dakika sonra (açılışı yavaşlatmasın); sonra günde bir.
        Task {
            try? await Task.sleep(for: .seconds(30))
            // Disk izni yenilendiyse uyarısı, yeni sürüm geldiyse yokluğu ertesi günkü denetimi beklemesin.
            let access = await Task.detached(priority: .utility) { OwnAccessRule.live()?.finding?.id }.value
            if security != nil, access != security?.findings.first(where: { $0.id.hasPrefix(OwnAccessRule.findingPrefix) })?.id {
                runSecurityCheck()
            } else {
                checkSecurityIfDue()
            }
            refreshPermissionLeftovers()
        }

        // Güncellemeden sonraki ilk açılış: haber ver.
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: "lastRunVersion")
        // 0.2.1 ve öncesi bu kaydı tutmuyordu: o zaman "eskisinin yerini al" ile açılmış olmak yeterli.
        if previous.map({ $0 != Updater.currentVersion }) ?? SingleInstance.isReplacing {
            notifier.notifyUpdated(from: previous, to: Updater.currentVersion)
            show("✓ Breathy \(Updater.currentVersion) sürümüne güncellendi.")
        }
        defaults.set(Updater.currentVersion, forKey: "lastRunVersion")
        oldCopies = OldCopies.find()
        // İlk açılışta: "Bu Mac'i ne için kullanıyorsun?"
        if !UsageProfile.wasAsked() {
            Task {
                try? await Task.sleep(for: .seconds(1))
                showUsageProfile()
            }
        }
    }

    // MARK: - Eski kopyalar

    /// Geliştirme önizlemesi.
    func showOldCopiesForPreview(_ copies: [OldCopy]) {
        oldCopies = copies
    }

    /// Eski Breathy kopyasını Çöp'e taşır; o kopya hâlâ çalışıyorsa önce kapatır.
    func trashOldCopy(_ copy: OldCopy) {
        let id = Bundle.main.bundleIdentifier ?? "com.breathy.app"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.bundleURL?.resolvingSymlinksInPath().path == copy.path }
        SingleInstance.terminate(running.map(\.processIdentifier))
        Task {
            if !running.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            let url = URL(fileURLWithPath: copy.path)
            // Liste hazırlandıktan sonra yer ya da içerik değişmiş olabilir: hâlâ aynı eski Breathy mi?
            guard OldCopies.isStill(copy, bundleID: id) else {
                show("Bu klasör artık eski Breathy değil; dokunulmadı.")
                oldCopies = OldCopies.find()
                return
            }
            let bytes = FileSize.allocated(url)
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                addHistory(CleanRecord(date: Date(), kind: .oldCopy, freedBytes: 0, trashedBytes: bytes,
                                       items: [.init(path: copy.path, bytes: bytes, trashed: true, category: nil)],
                                       itemCount: 1))
                show("✓ Eski Breathy (\(copy.version)) Çöp'e taşındı.")
            } catch {
                show("Eski kopya taşınamadı. Finder'da kendin Çöp'e atabilirsin.")
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: copy.path)])
            }
            oldCopies = OldCopies.find()
        }
    }

    // MARK: - Temizlik geçmişi

    func addHistory(_ record: CleanRecord) {
        if persistsResults {
            history = CleanHistory.append(record, to: history)
        } else {
            history.insert(record, at: 0)
        }
    }

    func showHistory() {
        HistoryWindowController.shared.show(model: self)
    }

    // MARK: - Sistem Verileri

    var systemDataRows: [SystemDataRow] {
        SystemData.rows(scan: lastScan, swapBytes: swap?.fileBytes, purgeableBytes: disk?.purgeable,
                        localSnapshots: localSnapshots)
    }

    func showSystemData() {
        refreshDisk()
        SystemDataWindowController.shared.show(model: self)
        Task { localSnapshots = await SystemData.localSnapshots() }
    }

    // MARK: - Docker

    func refreshDocker() {
        guard docker != .cleaning else { return }
        Task {
            let state = await Docker.usage()
            if docker != .cleaning { docker = state }  // yanıt beklenirken temizlik başlamış olabilir
        }
    }

    /// Kullanılmayan imajlar ve derleme önbelleği. Container'lara ve volume'lara dokunulmaz.
    func cleanDocker() {
        guard case .ready(let before) = docker else { return }
        docker = .cleaning
        Task {
            let result = await Docker.pruneUnused(socket: before.socket)
            let after = await Docker.usage()
            docker = after
            let afterCleanable: Int64 = if case .ready(let usage) = after { usage.cleanable } else { 0 }
            let freed = max(before.cleanable - afterCleanable, 0)
            switch result {
            case .done:
                addHistory(CleanRecord(date: Date(), kind: .docker, freedBytes: freed, trashedBytes: 0,
                                       items: [], itemCount: 0))
                celebrate(freed, detail: "Docker'da kullanılmayan imajlar silindi. Docker Desktop yeri birkaç dakika içinde diske geri verir.")
            case .unreadableSettings:
                show("Docker temizlenmedi: ~/.docker/config.json okunamadı. Orada korunacak imajlar yazılı olabilir.")
            case .failed:
                show("Docker temizliği tamamlanamadı. Docker Desktop açık mı?")
            }
        }
    }

    // MARK: - Kullanım alanları

    func showUsageProfile() {
        UsageProfileWindowController.shared.show(model: self)
    }

    /// Seçimi kaydeder; eski sonuçtan artık seçili olmayan alanların bulgularını çıkarır.
    func setAreas(_ new: Set<UsageArea>) {
        let added = !new.subtracting(areas).isEmpty
        areas = new
        UsageProfile.save(new)
        if var scan = lastScan {
            let home = UserHome.path
            scan.removeFindings { !Scanner.isAllowed($0, in: new, home: home) }
            lastScan = scan
            selection = selection.filter { path in scan.findings.contains { $0.path == path } }
            if persistsResults { ResultStore.save(scan) }
        }
        show(added && lastScan != nil ? "Yeni seçtiğin alanlar için yeniden tara." : "✓ Kullanım alanları kaydedildi.")
    }

    /// Geliştirme önizlemesi: seçimi kaydetmeden gösterir.
    func showAreasForPreview(_ preview: Set<UsageArea>) {
        areas = preview
    }

    /// "Şimdilik atla": bütün alanlar taranmaya devam eder, ekran bir daha kendiliğinden açılmaz.
    func skipUsageProfile() {
        UsageProfile.markAsked()
    }

    func panelOpened() {
        refreshDisk()
        refreshTrash()
        iCloud = ICloudStatus.read()
        screenshotFolder = ScreenshotSettings.location()
        if lowSpace != nil {
            loginItem = LoginItem.state
            oldCopies = OldCopies.find()
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            try LoginItem.setEnabled(on)
        } catch {
            show("Açılışta başlatma değiştirilemedi. Sistem Ayarları → Genel → Oturum Açma Öğeleri'nden ayarlayabilirsin.")
        }
        loginItem = LoginItem.state
    }

    /// Ekran görüntüleri iCloud'a eşitlenen bir klasöre (Masaüstü/Belgeler) mi kaydediliyor?
    var screenshotsGoToICloud: Bool {
        guard iCloud.desktopDocumentsEnabled else { return false }
        let home = UserHome.path
        let path = screenshotFolder.path
        return ["Desktop", "Documents"].contains { path == "\(home)/\($0)" || path.hasPrefix("\(home)/\($0)/") }
    }

    /// Kullanıcı düğmeye basınca: ekran görüntülerini iCloud dışındaki ~/Pictures/Ekran Görüntüleri'ne kaydet.
    func moveScreenshotsOutOfICloud() {
        let target = ScreenshotSettings.suggestedFolder()
        do {
            try ScreenshotSettings.setLocation(target)
            screenshotFolder = ScreenshotSettings.location()
            show("✓ Yeni ekran görüntüleri Resimler/Ekran Görüntüleri'ne kaydedilecek.")
        } catch {
            show("Konum değiştirilemedi. ⌘⇧5 → Seçenekler'den değiştirebilirsin.")
        }
    }

    func refreshDisk() {
        disk = DiskStatus.read()
        swap = SwapInfo.read()
        if let disk { lowSpace?.check(disk) }
        if lowSpace != nil { checkForUpdatesIfDue() }  // sadece gerçek uygulamada; günde bir istek
    }

    // MARK: - Çöp

    /// Çöp'ü arka planda ölçer. Panel art arda açılırsa 5 sn içinde tekrar ölçmez.
    func refreshTrash(force: Bool = false) {
        guard !isEmptyingTrash else { return }
        guard force || Date().timeIntervalSince(lastTrashRefresh) > 5 else { return }
        lastTrashRefresh = Date()

        let service = trashService
        Task {
            let state = await Task.detached(priority: .utility) { () -> TrashState in
                do { return .ready(try service.summary()) } catch { return .needsPermission }
            }.value
            self.trash = state
            // Kalanlar Finder'dan silindiyse uyarı da kalksın.
            let blockedGone = !trashBlocked.isEmpty
                && trashBlocked.allSatisfy { (try? FileManager.default.attributesOfItem(atPath: $0.path)) == nil }
            if blockedGone || state == .ready(TrashSummary()) {
                trashNotice = nil
                trashBlocked = []
            }
        }
    }

    func emptyTrash() {
        guard case .ready(let summary) = trash, !summary.isEmpty, !isEmptyingTrash else { return }
        isEmptyingTrash = true
        trashNotice = nil
        trashBlocked = []

        let service = trashService
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> TrashEmptyResult? in
                try? service.empty()
            }.value
            if let result {
                finishEmptyingTrash(result)
            } else {
                trash = .needsPermission
            }
            isEmptyingTrash = false

            refreshTrash(force: true)
            refreshDisk()
            // APFS boş alanı birkaç saniye gecikmeli günceller.
            try? await Task.sleep(for: .seconds(3))
            refreshDisk()
        }
    }

    private func finishEmptyingTrash(_ result: TrashEmptyResult) {
        trashNotice = Self.trashNotice(for: result)
        trashBlocked = result.needsAdmin
        guard result.removed > 0 else { return }  // hiçbir şey silinmediyse "boşaltıldı" denmez, geçmişe yazılmaz
        addHistory(CleanRecord(date: Date(), kind: .trash, freedBytes: result.freedDiskBytes,
                               trashedBytes: 0, items: [], itemCount: result.removed))
        let cloud = result.freedICloudBytes > 0
            ? "iCloud çöpünden \(ByteFormat.string(result.freedICloudBytes)) silindi" : nil
        let complete = trashNotice == nil
        if result.freedDiskBytes > 0 {
            celebrate(result.freedDiskBytes, detail: cloud ?? (complete ? "Çöp boşaltıldı" : "Çöp'ün bir kısmı silindi"))
        } else if complete {
            show(["✓ Çöp boşaltıldı", cloud].compactMap { $0 }.joined(separator: " · "))
        }
    }

    /// Çöp'te kalanlar ve nedeni; hepsi silindiyse nil.
    nonisolated static func trashNotice(for result: TrashEmptyResult) -> String? {
        var parts: [String] = []
        if !result.needsAdmin.isEmpty {
            let names = result.needsAdmin.prefix(2).map(\.lastPathComponent).joined(separator: ", ")
                + (result.needsAdmin.count > 2 ? " ve \(result.needsAdmin.count - 2) öğe daha" : "")
            parts.append("\(names) sisteme ait; Breathy silemez.")
        }
        if result.failed > 0 { parts.append("\(result.failed) öğe silinemedi.") }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " ") + " Finder'dan Çöp'ü boşaltabilirsin."
    }

    /// Geliştirme önizlemesi: Çöp'te kalan öğe uyarısını göstermek için.
    func showTrashNoticeForPreview(_ summary: TrashSummary, blocked: [URL]) {
        trash = .ready(summary)
        trashBlocked = blocked
        trashNotice = Self.trashNotice(for: TrashEmptyResult(needsAdmin: blocked))
    }

    // MARK: - Tarama

    /// Taramayı en düşük öncelikte başlatır. Tam Disk Erişimi yoksa başlamaz
    /// (yoksa macOS her klasör için ayrı izin penceresi açardı).
    func startScan() {
        guard scanWork == nil else { return }
        guard case .ready = trash else {
            show("Taramadan önce Tam Disk Erişimi iznini ver.")
            return
        }

        let scanner = Scanner(env: .live(areas: areas))
        scanProgress = ScanProgress()
        let sink: @Sendable (ScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor in
                guard let self, self.scanWork != nil else { return }
                self.scanProgress = progress
            }
        }
        let work = Task.detached(priority: .background) { try scanner.run(report: sink) }
        scanWork = work

        Task {
            let outcome = await work.result
            scanWork = nil
            scanProgress = nil
            switch outcome {
            case .success(var result):
                result.compareGrowth(with: lastScan)
                ignored.apply(to: &result)
                lastScan = result
                scanIsStored = false
                lastCleanReport = nil
                resetSelection()
                if persistsResults { ResultStore.save(result) }
                show(result.blockedFolders == nil
                    ? "✓ Tarama bitti: \(ByteFormat.string(result.cleanableBytes)) temizlenebilir"
                    : "Tarama bitti ama eksik: bazı klasörlere izin yok.")
                refreshPermissionLeftovers()
            case .failure(let error) where error is CancellationError:
                show("Tarama iptal edildi.")
            case .failure:
                show("Tarama tamamlanamadı.")
            }
        }
    }

    func cancelScan() {
        scanWork?.cancel()
    }

    /// Geliştirme önizlemesi: verilen sonucu gösterir, diske yazmaz.
    func loadForPreview(_ result: ScanResult) {
        persistsResults = false
        lastScan = result
        scanIsStored = false
        resetSelection()
    }

    private func show(_ message: String) {
        flash = message
        flashTask?.cancel()
        flashTask = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { flash = nil }
        }
    }

    // MARK: - Güncelleme

    /// Günde bir kez (başarısız olursa saatte bir) GitHub'daki son sürüme bakar.
    func checkForUpdatesIfDue() {
        guard Updater.repo != nil, Date() >= nextUpdateCheck else { return }
        checkForUpdates(manual: false)
    }

    func checkForUpdates(manual: Bool) {
        guard Updater.repo != nil else {
            if manual { show("Güncelleme kaynağı ayarlı değil.") }
            return
        }
        guard !isCheckingUpdate, !isUpdating else { return }
        isCheckingUpdate = true
        nextUpdateCheck = Date().addingTimeInterval(3_600)
        Task {
            defer { isCheckingUpdate = false }
            do {
                let release = try await Updater.latestRelease()
                UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
                nextUpdateCheck = Date().addingTimeInterval(86_400)
                if Updater.isNewer(release.version, than: Updater.currentVersion) {
                    update = release
                } else {
                    update = nil
                    if manual { show("✓ Breathy güncel (\(Updater.currentVersion))") }
                }
            } catch {
                if manual { show("Güncelleme denetlenemedi. İnternet bağlantını kontrol et.") }
            }
        }
    }

    /// Geliştirme önizlemesi: güncelleme satırını göstermek için.
    func showUpdateForPreview(_ release: ReleaseInfo) {
        update = release
    }

    /// İndirir, imzayı doğrular, yerine koyar ve yeniden başlatır.
    func installUpdate() {
        guard let release = update, !isUpdating else { return }
        isUpdating = true
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try await Updater.install(release) }.value
                SystemLinks.relaunch()
            } catch {
                isUpdating = false
                let reason = (error as? LocalizedError)?.errorDescription ?? "beklenmeyen bir hata"
                show("Güncellenemedi: \(reason). Sürüm sayfası açılıyor.")
                NSWorkspace.shared.open(release.pageURL)
            }
        }
    }

    // MARK: - Güvenlik denetimi

    /// Testlerde ve önizlemede arka plan denetimi çalışmaz; yalnızca gerçek uygulamada açılır.
    @ObservationIgnored private var securityChecksEnabled = false
    /// macOS'un zararlı yazılım taraması kayıtlarına en son ne zaman bakıldı (açılıştaki denetim de bakar).
    @ObservationIgnored private var lastRemediatorWatch = Date()

    /// "Yok say" denmemiş bulgular, ağırdan hafife.
    var securityFindings: [SecurityFinding] { security?.visible(ignoring: securityIgnored) ?? [] }
    var securityCriticalCount: Int { security?.count(.critical, ignoring: securityIgnored) ?? 0 }
    var securityWarningCount: Int { security?.count(.warning, ignoring: securityIgnored) ?? 0 }
    /// Menü çubuğundaki işaret: yok sayılmamış ciddi bulgu var.
    var hasSecurityAlert: Bool { securityCriticalCount > 0 }

    func checkSecurityIfDue() {
        guard securityChecksEnabled, !isCheckingSecurity, SecurityStore.isDue(security) else { return }
        runSecurityCheck()
    }

    func runSecurityCheck() {
        guard !isCheckingSecurity else { return }
        isCheckingSecurity = true
        Task {
            let report = await Task.detached(priority: .utility) { SecurityScanner().run() }.value
            isCheckingSecurity = false
            security = report
            guard persistsResults else { return }
            SecurityStore.save(report)
            discoveries = DiscoveryLog.updated(discoveries, with: report)
            DiscoveryLog.save(discoveries)
            notifyNewCriticalFindings(report)
        }
    }

    /// macOS'un zararlı yazılım taraması sonuçları birkaç saat içinde silindiği için günlük denetimin arasında
    /// üç saatte bir yalnızca bu kayıtlara bakılır (birkaç saniyelik, şifresiz bir okuma). Yeni bir tespit
    /// varsa tam denetim başlar; bulgu ve bildirim oradan gelir.
    func watchRemediatorIfDue() {
        guard securityChecksEnabled, persistsResults, !isCheckingSecurity,
              Date().timeIntervalSince(lastRemediatorWatch) >= RemediatorChecks.watchInterval else { return }
        lastRemediatorWatch = Date()
        let known = Set(security?.findings.map(\.id) ?? [])
        Task {
            let detections = await Task.detached(priority: .utility) { RemediatorChecks.watch() }.value
            if !detections.subtracting(known).isEmpty { runSecurityCheck() }
        }
    }

    /// Keşifleri, kişisel bilgileri gizlenmiş bir Markdown dosyası olarak kaydeder.
    func exportDiscoveries() {
        let panel = NSSavePanel()
        panel.title = "Keşifleri dışa aktar"
        panel.nameFieldStringValue = "Breathy keşifleri.md"
        panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let entries = discoveries
        Task.detached(priority: .userInitiated) {
            let text = DiscoveryLog.markdown(entries, privateWords: DiscoveryLog.livePrivateWords(),
                                             home: UserHome.path, now: Date())
            try? Data(text.utf8).write(to: url, options: .atomic)
            await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    /// Yeni ciddi bulgular için tek bildirim. Aynı bulgu için her gün yeniden bildirim gelmez;
    /// bulgu kaybolup yeniden görünürse yine bildirilir.
    private func notifyNewCriticalFindings(_ report: SecurityReport) {
        let critical = report.findings.filter { $0.severity == .critical && !securityIgnored.contains($0.id) }
        let notified = SecurityStore.notified()
        let fresh = critical.filter { !notified.contains($0.id) }
        SecurityStore.setNotified(notified.intersection(critical.map(\.id)).union(fresh.map(\.id)))
        guard let first = fresh.first else { return }
        lowSpace?.notifySecurity(count: fresh.count, firstTitle: first.title)
    }

    func showSecurity() {
        SecurityWindowController.shared.show(model: self)
    }

    func ignoreSecurity(_ finding: SecurityFinding) {
        securityIgnored.insert(finding.id)
        SecurityStore.setIgnored(securityIgnored)
    }

    func unignoreSecurity(_ id: String) {
        securityIgnored.remove(id)
        SecurityStore.setIgnored(securityIgnored)
    }

    /// Geliştirme önizlemesi ve testler: hazır bir raporu göstermek için.
    func showSecurityForPreview(_ report: SecurityReport) {
        persistsResults = false
        security = report
        if discoveries.isEmpty { discoveries = DiscoveryLog.updated([], with: report) }
    }

    // MARK: - Kaldırılan uygulamaların izinleri

    func refreshPermissionLeftovers() {
        guard securityChecksEnabled else { return }
        Task {
            let home = UserHome.url
            let result = await Task.detached(priority: .utility) { PermissionLeftovers.find(home: home) }.value
            permissionLeftovers = result.leftovers
            permissionsReadable = result.readable
            perUserPermissionsVisible = result.perUserVisible
        }
    }

    func showPermissionLeftovers() {
        refreshPermissionLeftovers()
        PermissionLeftoversWindowController.shared.show(model: self)
    }

    /// Seçilen uygulamaların izinlerini macOS'un kendi aracıyla kaldırır (şifre gerekmez).
    /// Sonuç, veritabanı yeniden okunarak söylenir; izin penceresinde ve panelde görünür.
    func removePermissions(_ items: [PermissionLeftover]) {
        let removable = items.filter(\.removable)
        guard !removable.isEmpty, !isRemovingPermissions else { return }
        isRemovingPermissions = true
        permissionMessage = nil
        Task {
            let home = UserHome.url
            let result = await Task.detached(priority: .userInitiated) {
                PermissionLeftovers.remove(removable)
                return PermissionLeftovers.find(home: home)
            }.value
            permissionLeftovers = result.leftovers
            permissionsReadable = result.readable
            perUserPermissionsVisible = result.perUserVisible
            isRemovingPermissions = false
            let message = Self.permissionRemovalMessage(asked: removable, remaining: result.leftovers)
            permissionMessage = message
            show(message)
        }
    }

    nonisolated static func permissionRemovalMessage(asked: [PermissionLeftover], remaining: [PermissionLeftover]) -> String {
        let left = Set(remaining.map(\.client))
        let stuck = asked.filter { left.contains($0.client) }
        guard !stuck.isEmpty else {
            return asked.count == 1 ? "✓ \(asked[0].name) izinleri kaldırıldı."
                : "✓ \(asked.count) uygulamanın izinleri kaldırıldı."
        }
        let names = stuck.prefix(3).map(\.name).joined(separator: ", ") + (stuck.count > 3 ? "…" : "")
        return "\(names) izinleri kaldırılamadı. Sistem Ayarları → Gizlilik ve Güvenlik'te listeden seçip \"−\" ile kaldırabilirsin."
    }

    // MARK: - Bir daha önerme

    func ignore(_ finding: Finding) {
        ignored.add(finding.path)
        ignored.save()
        guard var scan = lastScan else { return }
        ignored.apply(to: &scan)
        lastScan = scan
        selection = selection.filter { path in scan.findings.contains { $0.path == path } }
        if persistsResults { ResultStore.save(scan) }
        show("Gizlendi. Detaylar'daki \"Önerilmeyenler\" listesinden geri alabilirsin.")
    }

    /// Listeden çıkarır; öğe bir sonraki taramada yeniden görünür.
    func unignore(_ path: String) {
        ignored.remove(path)
        ignored.save()
    }

    /// "+X GB açıldı" kutusunu 8 sn gösterir.
    func celebrate(_ bytes: Int64, detail: String?) {
        flash = nil
        celebration = Celebration(bytes: bytes, detail: detail)
        celebrationTask?.cancel()
        celebrationTask = Task {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { celebration = nil }
        }
    }
}

// MARK: - Seçim ve temizlik

extension AppModel {
    /// Açık bir uygulamaya ait olmayan, bilgi olmayan, kritik olmayan bulgular seçilebilir. Geliştirici
    /// koruması açıkken kullanılan simülatör, emülatör, yapay zekâ geçmişi ve modeller de seçilemez.
    nonisolated static func isSelectable(_ finding: Finding) -> Bool {
        finding.risk != .info && finding.inUseBy == nil && finding.critical == nil && !finding.isDevLocked
    }

    func setDevProtection(_ on: Bool) {
        DevProtection.set(on)
        devProtection = on
        if on, let scan = lastScan {
            selection.subtract(scan.findings.filter(\.isDevLocked).map(\.path))
        }
    }

    /// Kategorideki, uzun süredir kullanılmayan geliştirici verileri (simülatör, emülatör, model…).
    func unusedDeveloperData(in category: ScanCategory) -> [Finding] {
        findings(in: category).filter { $0.devGuard?.unused == true && Self.isSelectable($0) }
    }

    func selectUnusedDeveloperData(in category: ScanCategory) {
        selection.formUnion(unusedDeveloperData(in: category).map(\.path))
    }

    func findings(in category: ScanCategory) -> [Finding] {
        lastScan?.findings.filter { $0.category == category } ?? []
    }

    func isSelected(_ finding: Finding) -> Bool {
        selection.contains(finding.path)
    }

    func toggle(_ finding: Finding) {
        guard Self.isSelectable(finding) else { return }
        if selection.contains(finding.path) { selection.remove(finding.path) } else { selection.insert(finding.path) }
    }

    /// "Tümünü seç" geliştirici verisini atlar: onlar tek tek ya da "kullanılmayanları seç" ile seçilir.
    func setSelection(_ on: Bool, in category: ScanCategory) {
        let selectable = findings(in: category).filter(Self.isSelectable)
        if on {
            selection.formUnion(selectable.filter { $0.devGuard == nil }.map(\.path))
        } else {
            selection.subtract(selectable.map(\.path))
        }
    }

    /// Taramanın önerdiklerini seç (otomatik işaretleme).
    func resetSelection() {
        selection = Set(lastScan?.findings.filter(\.countsAsCleanable).map(\.path) ?? [])
    }

    var selectedFindings: [Finding] {
        lastScan?.findings.filter { selection.contains($0.path) && Self.isSelectable($0) } ?? []
    }

    /// Seçilenler; kategori verilirse sadece o kategoridekiler.
    func selectedFindings(in category: ScanCategory?) -> [Finding] {
        selectedFindings.filter { category == nil || $0.category == category }
    }

    func selectedBytes(in category: ScanCategory? = nil) -> Int64 {
        selectedFindings
            .filter { category == nil || $0.category == category }
            .reduce(0) { $0 + $1.bytes }
    }

    func openDetails(_ category: ScanCategory? = nil) {
        if let category { detailsCategory = category }
        DetailsWindowController.shared.show(model: self)
    }

    func dismissCleanReport() {
        lastCleanReport = nil
    }

    /// Panelden tek tıkla temizlenebilenler: sadece kendiliğinden yeniden oluşanlar (🟢),
    /// önerilmiş ve açık bir uygulamaya ait olmayanlar. Kişisel dosyalar bu listeye hiç girmez.
    var safeCleanable: [Finding] {
        lastScan?.findings.filter { $0.risk == .safe && $0.countsAsCleanable } ?? []
    }

    func cleanSafe() {
        clean(safeCleanable, kind: .quickClean)
    }

    /// Seçilenleri türüne göre temizler (🟢 sil, 🟡 Çöp'e taşı). Arka planda, iptal edilebilir.
    /// Kategori verilirse sadece o kategorideki seçilenler; diğer kategorilerdeki seçim olduğu gibi kalır.
    func cleanSelected(in category: ScanCategory? = nil) {
        clean(selectedFindings(in: category), kind: .selection)
    }

    /// Temizlik düğmelerine basılınca, onaydan önce: liste önceki açılıştan kaldıysa silmek yerine yeniden tarar.
    /// Döndürdüğü: temizliğe geçilebilir mi?
    func readyToClean() -> Bool {
        guard scanIsStored else { return true }
        show("Bu liste Breathy'nin önceki açılışından kalma. Önce yeniden taranıyor; bitince tekrar bas.")
        startScan()
        return false
    }

    private func clean(_ selected: [Finding], kind: CleanRecord.Kind) {
        guard cleanWork == nil, !isScanning, let scan = lastScan, !selected.isEmpty, readyToClean() else { return }
        // Geliştirici verisi (simülatör, emülatör, yapay zekâ geçmişi ya da modeli) seçildiyse ayrı onay.
        let guarded = selected.filter { $0.devGuard != nil }
        if !guarded.isEmpty, !Self.confirmDeveloperData(guarded) { return }

        let cleaner = Cleaner(
            home: UserHome.url,
            appDirs: [URL(fileURLWithPath: "/Applications"),
                      UserHome.url.appending(path: "Applications")],
            runningApps: RunningApps.snapshot()
        )
        cleanProgress = CleanProgress(total: selected.count)
        lastCleanReport = nil

        let sink: @Sendable (CleanProgress) -> Void = { [weak self] progress in
            Task { @MainActor in
                guard let self, self.cleanWork != nil else { return }
                self.cleanProgress = progress
            }
        }
        let all = scan.findings
        let work = Task.detached(priority: .utility) {
            cleaner.clean(selected, allFindings: all, progress: sink)
        }
        cleanWork = work

        Task {
            var report = await work.value
            if !report.needsAuthorization.isEmpty {
                report = await trashWithAuthorization(report, cleaner: cleaner)
            }
            cleanWork = nil
            cleanProgress = nil
            lastCleanReport = report
            if !report.cleanedPaths.isEmpty {
                addHistory(CleanHistory.record(from: report, kind: kind, findings: all))
            }
            removeCleaned(report.cleanedPaths)

            let trashedNote = report.trashedBytes > 0
                ? "\(ByteFormat.string(report.trashedBytes)) Çöp'e taşındı, Çöp boşaltılınca o da açılır"
                : nil
            if report.deletedBytes > 0 {
                celebrate(report.deletedBytes, detail: trashedNote ?? "Temizlik bitti")
            } else if let trashedNote {
                show("✓ " + trashedNote)
            }

            refreshTrash(force: true)
            refreshDisk()
            try? await Task.sleep(for: .seconds(3))  // APFS boş alanı gecikmeli günceller
            refreshDisk()
        }
    }

    func cancelCleaning() {
        cleanWork?.cancel()
    }

    /// Yönetici izni gerekenleri (ör. /Applications'taki uygulamalar) Finder üzerinden Çöp'e taşır;
    /// macOS şifre sorar, kullanıcı onaylarsa taşınır.
    /// macOS'un şifre penceresinde Breathy'nin adı yazmaz (işi Finder yapar); bu yüzden
    /// önce Breathy kendi adıyla ne isteneceğini ve açılacak pencerede ne yazacağını söyler. Böylece kullanıcı
    /// beklemediği bir şifre penceresini (zararlı yazılımların sahte pencereleri gibi) ayırt edebilir.
    private func trashWithAuthorization(_ report: CleanReport, cleaner: Cleaner) async -> CleanReport {
        var report = report
        guard Self.confirmAuthorization(for: report.needsAuthorization) else {
            for path in report.needsAuthorization {
                report.failed.append(CleanIssue(path: path, reason: "Yönetici izni istenmedi (vazgeçildi)"))
            }
            report.needsAuthorization = []
            return report
        }
        // Uyarı ekrandayken yer değişmiş olabilir: şifre istenmeden hemen önce yeniden denetlenir.
        let urls = report.needsAuthorization.map { URL(fileURLWithPath: $0) }.filter(cleaner.canAuthorize)
        let moved: Set<String> = urls.isEmpty ? [] : await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle(urls) { @Sendable result, _ in  // herhangi bir kuyrukta çağrılabilir
                continuation.resume(returning: Set(result.keys.map(\.path)))
            }
        }
        let sizes = Dictionary(uniqueKeysWithValues: (lastScan?.findings ?? []).map { ($0.path, $0.bytes) })
        for path in report.needsAuthorization {
            if moved.contains(path) {
                report.trashed.append(path)
                report.trashedBytes += sizes[path] ?? 0
            } else {
                report.failed.append(CleanIssue(path: path, reason: "Yönetici izni verilmedi"))
            }
        }
        report.needsAuthorization = []
        return report
    }

    /// Geliştirici verisi silinmeden önce ayrı onay: neyin gideceği ve son kullanımı tek tek yazılır.
    /// Testlerde ve önizlemede sorulmaz.
    private static func confirmDeveloperData(_ items: [Finding]) -> Bool {
        guard Bundle.main.bundleIdentifier != nil, NSApp != nil else { return true }
        let lines = items.prefix(8).map { item -> String in
            var parts = [item.devGuard?.kind.title ?? "", ByteFormat.string(item.bytes)]
            if let used = item.lastUsed {
                let days = Int(Date().timeIntervalSince(used) / 86_400)
                parts.append(days < 1 ? "bugün kullanıldı" : "son kullanım \(days) gün önce")
            }
            return "• \(item.displayName) (\(parts.joined(separator: ", ")))"
        }
        let more = items.count > 8 ? "\n… ve \(items.count - 8) öğe daha" : ""
        let alert = NSAlert()
        alert.messageText = "Breathy: geliştirici verisi silinecek"
        alert.informativeText = """
        Seçtiklerinin arasında geliştirme için önemli veriler var:

        \(lines.joined(separator: "\n"))\(more)

        Simülatör ve emülatörlerle birlikte içlerindeki uygulamalar ve veriler, yapay zekâ araçlarının geçmişi ya da indirilmiş modeller de gider. Hepsi Çöp'e taşınır; Çöp'ü boşaltana kadar geri alabilirsin.
        """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Vazgeç")
        alert.addButton(withTitle: "Yine de temizle")
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Şifre penceresinden önce Breathy'nin kendi uyarısı. Testlerde ve önizlemede sorulmaz.
    private static func confirmAuthorization(for paths: [String]) -> Bool {
        guard Bundle.main.bundleIdentifier != nil, NSApp != nil else { return true }
        let names = paths.prefix(3).joined(separator: ", ")
            + (paths.count > 3 ? " ve \(paths.count - 3) öğe daha" : "")
        let alert = NSAlert()
        alert.messageText = "Breathy: yönetici izni gerekecek"
        alert.informativeText = """
        \(names) yönetici izni olmadan Çöp'e taşınamıyor.

        "Devam et"e basınca macOS'un kendi şifre penceresi açılacak. O pencerede Finder'ın adı geçmeli, çünkü taşıma işini Finder yapar. Finder'ın adı geçmiyorsa ya da pencere bu düğmeye bastıktan hemen sonra çıkmadıysa şifreni girme.

        Breathy kendi adına hiçbir zaman şifre, kurtarma kodu ya da gizli bir bilgi istemez.
        """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Devam et")
        alert.addButton(withTitle: "Vazgeç")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Temizlenenleri sonuçtan çıkarır; tek kopyası kalan çift grupları da listeden düşer.
    private func removeCleaned(_ paths: Set<String>) {
        guard var scan = lastScan, !paths.isEmpty else { return }
        scan.removeFindings { paths.contains($0.path) }
        lastScan = scan
        selection.subtract(paths)
        if persistsResults { ResultStore.save(scan) }
    }
}
