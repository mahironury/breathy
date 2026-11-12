import AppKit
import SwiftUI

/// Panelin penceresini içeriğin yüksekliğine getirir. Bazı macOS sürümlerinde (26) menü çubuğu
/// paneli içerik kısalınca küçülmüyor: içerik eski, büyük çerçevenin ortasında kalıyor. Yükseklik
/// her değiştiğinde kısa bir süre sonra pencereye bakılır; sistem zaten doğru boyuttaysa hiçbir şey
/// yapılmaz. Düzeltirken üst kenar yerinde kalır (panel menü çubuğunun hemen altında durur).
struct PanelWindowFitter: NSViewRepresentable {
    let height: CGFloat
    /// Son istenen içerik yüksekliği (duman testi pencereyle karşılaştırır).
    static var lastTarget: CGFloat = 0

    final class Coordinator {
        var target: CGFloat = 0
        var pending: Task<Void, Never>?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        guard height > 0, abs(coordinator.target - height) > 0.5 else { return }
        coordinator.target = height
        Self.lastTarget = height
        coordinator.pending?.cancel()
        coordinator.pending = Task { @MainActor [weak view] in
            // Önce sistemin kendi boyutlandırması ve animasyonlar bitsin.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            Self.fit(view?.window, contentHeight: coordinator.target)
        }
    }

    @MainActor
    static func fit(_ window: NSWindow?, contentHeight: CGFloat) {
        guard let window, window.isVisible, contentHeight > 0 else { return }
        let current = window.contentRect(forFrameRect: window.frame)
        guard abs(current.height - contentHeight) > 1 else { return }
        let wanted = window.frameRect(forContentRect: NSRect(x: current.minX, y: current.minY,
                                                             width: current.width, height: contentHeight))
        var frame = window.frame
        frame.origin.y = frame.maxY - wanted.height  // üst kenar yerinde kalsın
        frame.size.height = wanted.height
        window.setFrame(frame, display: true)
    }
}
