import AppKit

/// Breathy menü çubuğu uygulaması: Dock simgesi yok, Cmd+Tab listesinde görünmez. Bu yüzden Detaylar gibi
/// bir pencere başka bir pencerenin arkasında kalınca geri bulunamıyordu. Breathy'nin bir penceresi açıkken
/// uygulama Dock'ta ve Cmd+Tab'da görünür; son pencere kapanınca yeniden yalnızca menü çubuğunda kalır.
@MainActor
enum AppWindows {
    private static var windows: [NSWindow] = []
    private static var observers: [ObjectIdentifier: NSObjectProtocol] = [:]

    /// Pencereyi öne getirir ve açık kaldığı sürece Breathy'yi Dock'ta/Cmd+Tab'da tutar.
    static func present(_ window: NSWindow?) {
        guard let window else { return }
        track(window)
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private static func track(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard observers[id] == nil else { return }
        windows.append(window)
        observers[id] = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            // Pencere kapanırken hâlâ görünür sayılır: bir sonraki turda bakılır.
            DispatchQueue.main.async { MainActor.assumeIsolated { hideFromDockIfNoWindows(closing: id) } }
        }
    }

    /// Açık (ya da Dock'a küçültülmüş) bir Breathy penceresi kalmadıysa Dock'tan ve Cmd+Tab'dan çıkar.
    static func hideFromDockIfNoWindows(closing: ObjectIdentifier? = nil) {
        let open = windows.contains { window in
            ObjectIdentifier(window) != closing && (window.isVisible || window.isMiniaturized)
        }
        if !open, NSApp.activationPolicy() == .regular {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
