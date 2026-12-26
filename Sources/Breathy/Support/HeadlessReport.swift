// Geliştirici araçları: sadece `./build.sh --dev-tools` derlemesinde bulunur.
// Yayın sürümünde yoktur; aksi hâlde Tam Disk Erişimi olan Breathy'yi başka bir program
// bu modlarla başlatıp korunan klasörlerin dökümünü alabilirdi.
#if BREATHY_DEV_TOOLS
import AppKit
import SwiftUI

/// "Sadece raporla" modu (geliştirme ve doğrulama için). Hiçbir şey silmez.
///   open -n -W Breathy.app --args --report <çıktı.json>
/// Menü çubuğunda simge göstermeden tam tarama yapar, sonucu verilen dosyaya (ve panelde görünsün
/// diye ResultStore'a) yazar, sonra çıkar. `open` ile başlatıldığı için Breathy'nin kendi
/// Tam Disk Erişimi izniyle çalışır.
@MainActor
enum HeadlessReport {
    static var outputPath: URL? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--report"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }

    static func run(into url: URL) {
        Task { @MainActor in
            defer { NSApp.terminate(nil) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

            guard (try? TrashService.user.summary()) != nil else {
                try? Data(#"{"error":"noPermission"}"#.utf8).write(to: url)
                return
            }
            let scanner = Scanner(env: .live())
            do {
                var result = try await Task.detached(priority: .background) {
                    try scanner.run(report: { _ in })
                }.value
                result.compareGrowth(with: ResultStore.load())
                IgnoreList.load().apply(to: &result)
                ResultStore.save(result)
                try encoder.encode(result).write(to: url)
            } catch {
                try? Data(#"{"error":"\#(error.localizedDescription)"}"#.utf8).write(to: url)
            }
        }
    }
}

/// Güncelleme paketinin imza denetimini kurmadan dener (geliştirme ve doğrulama için):
///   open -n -W Breathy.app --args --verify-update <paket.zip> <çıktı.json>
/// Paketi geçici bir klasöre açar, içindeki Breathy.app'in bu kopyayla aynı sertifikayla
/// imzalı olup olmadığını yazar. Hiçbir şeyi değiştirmez.
@MainActor
enum VerifyUpdateTool {
    static var arguments: (zip: URL, output: URL)? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--verify-update"), i + 2 < args.count else { return nil }
        return (URL(fileURLWithPath: args[i + 1]), URL(fileURLWithPath: args[i + 2]))
    }

    static func run(zip: URL, output: URL) {
        Task { @MainActor in
            defer { NSApp.terminate(nil) }
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appending(path: "breathy-verify-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? fm.removeItem(at: work) }
            var report: [String: String] = ["current": Updater.currentVersion]
            do {
                try fm.createDirectory(at: work, withIntermediateDirectories: true)
                guard let requirement = Updater.ownRequirement() else { throw UpdateError.unsignedCurrentApp }
                let app = try Updater.prepare(Data(contentsOf: zip), in: work, requirement: requirement, newerThan: nil)
                report["ok"] = "true"
                report["version"] = Bundle(url: app)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
            } catch {
                report["ok"] = "false"
                report["error"] = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
            let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try? data?.write(to: output)
        }
    }
}

/// Geliştirici modlarından biri istendiyse başlatır ve true döner.
/// Arayüz duman testi: uygulama normal açılır (menü çubuğu, tek Breathy kuralı, servisler), sonra
/// Detaylar ve kullanım alanı pencereleri açılır ve 5 sn boyunca boşta ne kadar işlemci yakıldığı ölçülür.
/// Menü çubuğuna tıklayamayan otomasyon için: 0.2.2'deki sahne döngüsü pencere öne gelince başlıyordu.
///   open -n Breathy.app --args --ui-smoke <çıktı.json>
@MainActor
enum UISmokeTest {
    static var outputPath: URL? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--ui-smoke"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    static func residentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.resident_size) / 1_000_000 : -1
    }

    /// Küçük ekranı taklit eden yükseklik: panel buna sığmalı, orta bölüm kaydırılmalı.
    static let smallScreenHeight: CGFloat = 520

    @MainActor final class MenuBox { var menu: NSMenu? }

    /// Simgeye sağ tıklanmış gibi bir olay gönderir, açılan menünün başlıklarını okur ve menüyü kapatır.
    static func rightClickMenuTitles() async -> [String] {
        guard let window = NSApp.windows.first(where: StatusItemMenu.isStatusItemWindow),
              let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: NSPoint(x: window.frame.width / 2, y: window.frame.height / 2),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { return [] }
        let box = MenuBox()
        let observer = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { note in
            nonisolated(unsafe) let menu = note.object as? NSMenu  // bildirim ana kuyrukta gelir
            MainActor.assumeIsolated { box.menu = menu }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        NSApp.postEvent(event, atStart: false)
        for _ in 0..<30 where box.menu == nil { try? await Task.sleep(for: .milliseconds(100)) }
        let titles = box.menu?.items.map(\.title) ?? []
        box.menu?.cancelTracking()
        try? await Task.sleep(for: .milliseconds(300))
        return titles
    }

    /// Simgeye gerçek bir sol tık olayı gönderir (fare bas + bırak); gönderilemezse performClick.
    static func postClick(_ button: NSButton) {
        guard let window = button.window else { button.performClick(nil); return }
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        var posted = false
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
                with: type, location: center, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                NSApp.postEvent(event, atStart: false)
                posted = true
            }
        }
        if !posted { button.performClick(nil) }
    }

    static func schedule(model: AppModel, out: URL) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            var button = StatusItemMenu.statusButton()
            let candidates = StatusItemMenu.statusButtons()
            @MainActor func panelWindow() -> NSWindow? {
                NSApp.windows.first { $0.isVisible && String(describing: type(of: $0)).contains("MenuBarExtra") }
            }
            /// Paneli aç ya da kapat ve gerçekten açılıp kapandığını bekle. Açılmazsa sıradaki aday düğme
            /// denenir (macOS 27'de birden çok durum çubuğu penceresi olabiliyor); açan düğme hatırlanır.
            @MainActor func setPanel(open: Bool) async {
                let order = ([button].compactMap { $0 } + candidates.filter { $0 !== button })
                // Her aday önce performClick, açılmazsa gerçek fare olayıyla denenir (macOS sürümüne göre biri işliyor).
                for (index, candidate) in (order + order).enumerated() {
                    if (panelWindow() != nil) == open { return }
                    NSApp.activate()
                    if index < order.count { candidate.performClick(nil) } else { postClick(candidate) }
                    for _ in 0..<20 where (panelWindow() != nil) != open {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    if (panelWindow() != nil) == open { button = candidate; return }
                }
            }

            // 0. Isınma: macOS 27'de arka planda açılan uygulama kendini öne getiremiyor ve panel açılmıyor;
            //    simgeye gönderilen sağ tık menüsü uygulamayı öne getiriyor.
            _ = await rightClickMenuTitles()

            // Menü çubuğu paneli programla açılamazsa (macOS 27.2'de hiçbir yolla açılmıyor) aynı panel
            // görünümü ekranda normal bir pencerede açılır ve ölçümler orada yapılır. Rapor hangisinin
            // kullanıldığını söyler ("panelMode").
            var hosted: NSWindow?
            var mode = "menubar"
            @MainActor func showPanel() async {
                await setPanel(open: true)
                guard panelWindow() == nil else { return }
                mode = "hosted"
                let window = NSWindow(contentViewController: NSHostingController(rootView: MenuPanel(model: model)))
                window.styleMask = [.borderless]
                window.isReleasedWhenClosed = false
                if let screen = NSScreen.main?.visibleFrame {
                    window.setFrameTopLeftPoint(NSPoint(x: screen.maxX - 340, y: screen.maxY))
                }
                window.orderFrontRegardless()
                hosted = window
            }
            @MainActor func hidePanel() async {
                if let window = hosted { window.orderOut(nil); hosted = nil } else { await setPanel(open: false) }
            }
            @MainActor func currentPanel() -> NSWindow? { panelWindow() ?? hosted.flatMap { $0.isVisible ? $0 : nil } }

            // 1. Küçük ekran: panel sığmalı (orta bölüm kaydırılır), boşta işlemci harcamamalı.
            MenuPanel.previewScreenHeight = smallScreenHeight
            await showPanel()  // menü çubuğu panelini aç (kullanıcının tıklaması gibi)
            try? await Task.sleep(for: .seconds(1))
            let panelHeight = currentPanel()?.frame.height ?? -1
            let cpu0 = cpuSeconds(), mem0 = residentMB(), t0 = Date()
            try? await Task.sleep(for: .seconds(5))
            let cpu = cpuSeconds() - cpu0
            let wall = Date().timeIntervalSince(t0)

            // 2. Simgeye sağ tık: menü açılmalı, içinde Çık olmalı.
            let titles = await rightClickMenuTitles()
            await hidePanel()
            try? await Task.sleep(for: .milliseconds(300))

            // 3. İçerik kısalınca pencere de küçülmeli (0.2.5 (8)'de macOS 26'da tarama başlayınca eski
            //    çerçeve kalıyordu). Panel ekran boyunda açılır, sonra tarama başlayınca içerik kısalır.
            MenuPanel.previewScreenHeight = 760
            await showPanel()
            try? await Task.sleep(for: .seconds(1))
            let tallHeight = currentPanel()?.frame.height ?? -1
            model.startScan()
            try? await Task.sleep(for: .milliseconds(1500))
            let shrunkWindow = currentPanel().map { $0.contentRect(forFrameRect: $0.frame).height } ?? -1
            let shrunkTarget = PanelWindowFitter.lastTarget
            model.cancelScan()

            let report: [String: Double] = [
                "panelOpened": button == nil ? 0 : 1,
                "idleCPUSeconds": cpu,
                "wallSeconds": wall,
                "memoryStartMB": mem0,
                "memoryEndMB": residentMB(),
                "panelHeight": Double(panelHeight),
                "screenLimit": Double(smallScreenHeight),
                "contextMenuItems": Double(titles.count),
                "contextMenuQuit": titles.contains("Breathy'den çık") ? 1 : 0,
                "resizeTallHeight": Double(tallHeight),
                "resizeWindowHeight": Double(shrunkWindow),
                "resizeContentHeight": Double(shrunkTarget),
            ]
            // Panel bulunamazsa nedenini görmek için: açık pencerelerin türleri (macOS sürümleri arasında değişebilir).
            var output: [String: Any] = report
            output["windows"] = NSApp.windows.map {
                "\(type(of: $0)) visible=\($0.isVisible) occl=\($0.occlusionState.contains(.visible)) main=\($0.screen == NSScreen.main) frame=\(Int($0.frame.minX)),\(Int($0.frame.minY)),\(Int($0.frame.width))x\(Int($0.frame.height))"
            }
            output["statusButtonCandidates"] = candidates.count
            output["panelMode"] = mode
            await hidePanel()
            let data = try? JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
            try? data?.write(to: out)
            NSApp.terminate(nil)
        }
    }
}

/// Güvenlik denetimi raporu (yayın görevlisi, paketi yapan Mac'in temiz olduğunu bununla doğrular).
///   open -n -W Breathy.app --args --security-report <çıktı.json>
@MainActor
enum SecurityReportTool {
    static var outputPath: URL? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--security-report"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }

    static func run(into url: URL) {
        Task { @MainActor in
            let report = await Task.detached(priority: .userInitiated) { SecurityScanner().run() }.value
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(report).write(to: url)
            NSApp.terminate(nil)
        }
    }
}

@MainActor
enum DevTools {
    static func run(model: AppModel) -> Bool {
        if let out = SecurityReportTool.outputPath {
            SecurityReportTool.run(into: out)
            return true
        }
        // Duman testi uygulamayı normal açar (false döner), sadece ölçümü zamanlar.
        if let out = UISmokeTest.outputPath {
            UISmokeTest.schedule(model: model, out: out)
            return false
        }
        if let out = HeadlessReport.outputPath {
            HeadlessReport.run(into: out)
            return true
        }
        if let check = VerifyUpdateTool.arguments {
            VerifyUpdateTool.run(zip: check.zip, output: check.output)
            return true
        }
        if let out = DebugSnapshot.outputDirectory {
            DebugSnapshot.run(model: model, into: out)
            return true
        }
        return false
    }
}
#endif
