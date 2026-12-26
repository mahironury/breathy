import AppKit
import SwiftUI

private let turkish = Locale(identifier: "tr_TR")

extension SecuritySeverity {
    var icon: String {
        switch self {
        case .critical: "exclamationmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle"
        }
    }

    var color: Color {
        switch self {
        case .critical: .red
        case .warning: .orange
        case .info: .secondary
        }
    }
}

extension SecurityAction {
    var buttonTitle: String {
        switch self {
        case .revealInFinder: "Finder'da göster"
        case .openSharingSettings: "Paylaşma ayarlarını aç"
        case .openLoginItemsSettings: "Oturum Açma Öğeleri'ni aç"
        case .openPrivacySecuritySettings: "Gizlilik ve Güvenlik'i aç"
        case .renewFullDiskAccess: "İzni yenile…"
        case .openFileVaultSettings: "FileVault ayarını aç"
        case .openFirewallSettings: "Güvenlik duvarı ayarını aç"
        case .openNetworkSettings: "Ağ ayarlarını aç"
        case .openUsersSettings: "Kullanıcılar ve Gruplar'ı aç"
        case .openProfilesSettings: "Aygıt Yönetimi'ni aç"
        case .openSoftwareUpdateSettings: "Yazılım Güncelleme'yi aç"
        }
    }
}

/// Menü panelindeki satır: kalkan simgesi + durum. Basınca Güvenlik penceresi açılır.
struct SecuritySection: View {
    let model: AppModel

    var body: some View {
        Button { model.showSecurity() } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(color)
                    .frame(width: 18)
                Text("Güvenlik").fontWeight(.medium)
                Spacer()
                if model.isCheckingSecurity {
                    ProgressView().controlSize(.small)
                    Text("denetleniyor…").foregroundStyle(.secondary)
                } else {
                    Text(status).foregroundStyle(model.hasSecurityAlert ? Color.red : .secondary)
                        .monospacedDigit()
                }
            }
        }
        .buttonStyle(PanelButtonStyle())
        .help("Güvenlik denetimi: Terminal komutları, açılışta çalışanlar, uygulama imzaları, uzaktan erişim, eklentiler")
    }

    private var status: String {
        guard model.security != nil else { return "henüz denetlenmedi" }
        let critical = model.securityCriticalCount, warning = model.securityWarningCount
        if critical > 0 { return warning > 0 ? "\(critical) ciddi · \(warning) uyarı" : "\(critical) ciddi bulgu" }
        if warning > 0 { return "\(warning) uyarı" }
        return "sorun yok"
    }

    private var icon: String {
        if model.securityCriticalCount > 0 { return "exclamationmark.shield.fill" }
        if model.securityWarningCount > 0 { return "shield.lefthalf.filled" }
        return model.security == nil ? "shield" : "checkmark.shield.fill"
    }

    private var color: Color {
        if model.securityCriticalCount > 0 { return .red }
        if model.securityWarningCount > 0 { return .orange }
        return model.security == nil ? .secondary : .green
    }
}

/// Güvenlik penceresi: bulgular (ağırdan hafife), ne yapılacağı, geçen kontroller, yok sayılanlar.
struct SecurityView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(20)
            Divider()
            if let report = model.security {
                content(report)
            } else {
                ContentUnavailableView {
                    Label("Henüz denetlenmedi", systemImage: "shield")
                } description: {
                    Text("Breathy bu Mac'i zararlı yazılım izleri, şüpheli başlangıç öğeleri, imzası bozuk uygulamalar ve açık uzaktan erişim için denetler.")
                } actions: {
                    Button("Şimdi denetle") { model.runSecurityCheck() }
                        .disabled(model.isCheckingSecurity)
                }
            }
            Divider()
            Text("Breathy hiçbir dosyayı silmez ya da değiştirmez; yalnızca gösterir. Denetim bu Mac'te yapılır, hiçbir bilgi dışarı gönderilmez.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
        }
        .frame(minWidth: 620, minHeight: 460)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Güvenlik denetimi").font(.title2.weight(.semibold))
                Text(summary).foregroundStyle(model.hasSecurityAlert ? Color.red : .secondary)
                if let report = model.security {
                    Text("Son denetim: \(report.date.formatted(.dateTime.day().month(.wide).hour().minute().locale(turkish))) · \(report.checks.count) kontrol · \(Int(report.duration.rounded())) sn · her gün kendiliğinden yenilenir")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.isCheckingSecurity {
                ProgressView().controlSize(.small)
                Text("Denetleniyor…").foregroundStyle(.secondary)
            } else {
                Button("Şimdi denetle") { model.runSecurityCheck() }
            }
        }
    }

    private var summary: String {
        guard model.security != nil else { return "Bu Mac henüz denetlenmedi." }
        let critical = model.securityCriticalCount, warning = model.securityWarningCount
        if critical > 0 { return "\(critical) ciddi bulgu" + (warning > 0 ? ", \(warning) uyarı" : "") + " var. Aşağıdaki önerilere bak." }
        if warning > 0 { return "Ciddi bir sorun yok; \(warning) uyarıya göz at." }
        return "Sorun bulunmadı."
    }

    private func content(_ report: SecurityReport) -> some View {
        let visible = model.securityFindings
        let ignored = report.findings.filter { model.securityIgnored.contains($0.id) }
        return List {
            if visible.isEmpty {
                Label("Bu denetimde dikkat gerektiren bir şey bulunmadı.", systemImage: "checkmark.shield.fill")
                    .foregroundStyle(.green)
                    .padding(.vertical, 4)
            }
            ForEach(SecuritySeverity.allCases.reversed(), id: \.self) { severity in
                let items = visible.filter { $0.severity == severity }
                if !items.isEmpty {
                    Section(severity.title + " (\(items.count))") {
                        ForEach(items) { finding in
                            SecurityFindingRow(finding: finding) { model.ignoreSecurity(finding) }
                        }
                    }
                }
            }
            Section("Yapılan kontroller") {
                ForEach(report.checks, id: \.self) { check in
                    CheckRow(check: check)
                }
            }
            if !ignored.isEmpty {
                Section("Yok sayılanlar (\(ignored.count))") {
                    ForEach(ignored) { finding in
                        HStack {
                            Image(systemName: finding.severity.icon).foregroundStyle(.secondary).frame(width: 18)
                            Text(finding.title).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Button("Geri al") { model.unignoreSecurity(finding.id) }
                                .controlSize(.small)
                        }
                    }
                }
            }
            if !model.discoveries.isEmpty {
                Section {
                    DiscoveriesGroup(discoveries: model.discoveries)
                } header: {
                    HStack {
                        Text("Keşifler (\(model.discoveries.count))")
                        Spacer()
                        Button("Dışa aktar…") { model.exportDiscoveries() }
                            .controlSize(.small)
                            .help("Kullanıcı adı, bilgisayar adı ve komutlardaki şifreler gizlenmiş bir Markdown dosyası kaydeder. Paylaşmadan önce oku.")
                    }
                }
            }
        }
        .listStyle(.inset)
    }
}

/// Breathy'nin bu Mac'te bugüne kadar bulduğu uyarı ve ciddi bulgular; düzelenler de kalır.
private struct DiscoveriesGroup: View {
    let discoveries: [Discovery]
    @State private var expanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ForEach(discoveries) { entry in
                HStack(spacing: 8) {
                    Image(systemName: entry.severity.icon)
                        .foregroundStyle(entry.goneSince == nil ? entry.severity.color : .secondary)
                        .frame(width: 18)
                    Text(entry.title).lineLimit(1)
                        .foregroundStyle(entry.goneSince == nil ? .primary : .secondary)
                    Spacer()
                    Text(entry.firstSeen.formatted(.dateTime.day().month(.abbreviated).year().locale(turkish)))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    if entry.goneSince != nil {
                        Text("görülmüyor").font(.caption).foregroundStyle(.green)
                    }
                }
                .font(.callout)
                .help(entry.goneSince.map { "Son denetimlerde artık görülmüyor (\($0.formatted(.dateTime.day().month(.wide).locale(turkish))) tarihinden beri)." } ?? "Hâlâ sürüyor.")
            }
        } label: {
            Text("Breathy'nin bu Mac'te bulduğu uyarı ve ciddi bulgular, ilk görüldükleri tarihle. Düzelen ya da yok sayılanlar da burada kalır; liste yalnızca bu Mac'te durur.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SecurityFindingRow: View {
    let finding: SecurityFinding
    let ignore: () -> Void
    @State private var expanded: Bool

    init(finding: SecurityFinding, ignore: @escaping () -> Void) {
        self.finding = finding
        self.ignore = ignore
        _expanded = State(initialValue: finding.severity == .critical)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text(finding.detail)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Label {
                    Text(finding.advice).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "lightbulb")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                HStack {
                    if let action = finding.action {
                        Button(action.buttonTitle) { SystemLinks.perform(action, path: finding.path) }
                            .controlSize(.small)
                    }
                    Spacer()
                    Button("Yok say", action: ignore)
                        .controlSize(.small)
                        .help("Bu bulguyu gizler; aynı sorun yeniden bulunursa da gösterilmez. Aşağıdan geri alabilirsin.")
                }
            }
            .padding(.vertical, 4)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: finding.severity.icon)
                    .foregroundStyle(finding.severity.color)
                    .frame(width: 18)
                Text(finding.title).fontWeight(finding.severity == .critical ? .semibold : .regular)
                Spacer()
                Text(finding.area.title).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct CheckRow: View {
    let check: SecurityCheckSummary

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 18)
            Text(check.name)
            Spacer()
            if let note = check.note {
                Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
            }
            if check.passed == nil, check.name == "Oturum açma öğeleri" {
                Button("Aç") { SystemLinks.perform(.openLoginItemsSettings, path: nil) }
                    .controlSize(.small)
            }
        }
        .font(.callout)
    }

    private var icon: String {
        switch check.passed {
        case true: "checkmark.circle.fill"
        case false: "exclamationmark.circle.fill"
        case nil: "questionmark.circle"
        }
    }

    private var color: Color {
        switch check.passed {
        case true: .green
        case false: .orange
        case nil: .secondary
        }
    }
}

@MainActor
final class SecurityWindowController {
    static let shared = SecurityWindowController()
    private var window: NSWindow?

    func show(model: AppModel) {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SecurityView(model: model)))
            window.title = "Breathy — Güvenlik"
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            window.setContentSize(NSSize(width: 700, height: 600))
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        AppWindows.present(window)
    }
}
