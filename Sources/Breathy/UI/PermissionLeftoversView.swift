import AppKit
import SwiftUI

/// Panelde, kaldırılan uygulamaların izinleri bulunduysa görünen satır.
struct PermissionLeftoversRow: View {
    let model: AppModel

    var body: some View {
        if !model.permissionLeftovers.isEmpty {
            Button { model.showPermissionLeftovers() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "hand.raised.slash").foregroundStyle(.orange).frame(width: 18)
                    Text("Silinen uygulamaların izinleri").fontWeight(.medium)
                    Spacer()
                    Text("\(model.permissionLeftovers.count) uygulama").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .buttonStyle(PanelButtonStyle())
            .help("Silinmiş uygulamalar Gizlilik ve Güvenlik listelerinde hâlâ duruyor")
        }
    }
}

/// Kaldırılan uygulamaların Gizlilik ve Güvenlik'te kalan izinleri ve kaldırma düğmeleri.
struct PermissionLeftoversView: View {
    let model: AppModel

    var body: some View {
        let items = model.permissionLeftovers
        let removable = items.filter(\.removable)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Silinen uygulamaların izinleri").font(.title2.weight(.semibold))
                    Text("Bu uygulamalar silinmiş ama Sistem Ayarları → Gizlilik ve Güvenlik listelerinde izinleri duruyor. Kaldırmak başka hiçbir şeyi etkilemez; uygulamayı yeniden kurarsan izni yeniden ister.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 16)
                if model.isRemovingPermissions {
                    ProgressView().controlSize(.small)
                } else if !removable.isEmpty {
                    Button("Hepsini kaldır") { model.removePermissions(removable) }
                        .controlSize(.large)
                }
            }
            .padding(20)
            if let message = model.permissionMessage {
                Text(message)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(message.hasPrefix("✓") ? .green : .orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 14)
            }
            Divider()
            if !model.permissionsReadable {
                ContentUnavailableView("İzinler okunamadı", systemImage: "lock",
                                       description: Text("Breathy'ye Tam Disk Erişimi ver: Sistem Ayarları → Gizlilik ve Güvenlik → Tam Disk Erişimi."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                ContentUnavailableView("Kalıntı yok", systemImage: "checkmark.circle",
                                       description: Text("Silinmiş uygulamalardan kalan bir izin bulunmadı."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(items) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "app.dashed").font(.title2).foregroundStyle(.secondary).frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).fontWeight(.medium)
                            Text(item.client).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                .lineLimit(1).truncationMode(.middle)
                            Text(item.serviceTitles.joined(separator: " · ")).font(.callout)
                            if !item.removable {
                                Text("Program yoluyla kaydedilmiş; Sistem Ayarları'nda listeden seçip \"−\" ile kaldırabilirsin.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if item.removable {
                            Button("Kaldır") { model.removePermissions([item]) }
                                .disabled(model.isRemovingPermissions)
                        } else {
                            Button("Ayarları aç") { SystemLinks.perform(.openPrivacySecuritySettings, path: nil) }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
            if model.permissionsReadable && !model.perUserPermissionsVisible {
                Divider()
                Text("Kamera, mikrofon ve otomasyon gibi kullanıcıya özel izinler burada görünmez: macOS 27'den beri bunları yalnızca macOS okuyabiliyor. Sistem Ayarları → Gizlilik ve Güvenlik'ten bakabilirsin.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
            }
        }
        .frame(minWidth: 560, minHeight: 380)
    }
}

@MainActor
final class PermissionLeftoversWindowController {
    static let shared = PermissionLeftoversWindowController()
    private var window: NSWindow?

    func show(model: AppModel) {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: PermissionLeftoversView(model: model)))
            window.title = "Breathy — Silinen uygulamaların izinleri"
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            window.setContentSize(NSSize(width: 640, height: 480))
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        AppWindows.present(window)
    }
}
