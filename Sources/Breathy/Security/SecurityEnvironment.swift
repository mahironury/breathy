import Foundation
import Security

/// Güvenlik denetiminin dış dünyayla temas noktaları. Testlerde sahte klasör ve sahte komut
/// çıktılarıyla değiştirilir; uygulamada `.live` kullanılır. Denetim hiçbir dosyayı değiştirmez,
/// hiçbir programı çalıştırmaz (yalnızca macOS'un kendi bilgi komutlarını) ve ağa çıkmaz.
struct SecurityEnvironment: Sendable {
    /// Kullanıcının ev klasörü.
    var home: URL
    /// Sistem klasörlerinin kökü ("/"). Testlerde sahte kök.
    var root: URL
    var currentUser: String
    /// Breathy'nin kendi paket kimliği (kendini uyarmasın).
    var ownBundleID: String?
    /// Sabit yoldaki bir macOS komutunu çalıştırıp çıktısını verir; çalışmazsa nil.
    var run: @Sendable (_ tool: String, _ arguments: [String]) -> String?
    var signature: @Sendable (URL) -> CodeSignature
    /// Çalışan süreçlerin program yolları.
    var processes: @Sendable () -> [String]
    var now: @Sendable () -> Date

    func system(_ path: String) -> URL { root.appending(path: path) }
    func inHome(_ path: String) -> URL { home.appending(path: path) }

    static var live: SecurityEnvironment {
        SecurityEnvironment(
            home: FileManager.default.homeDirectoryForCurrentUser,
            root: URL(fileURLWithPath: "/"),
            currentUser: NSUserName(),
            ownBundleID: Bundle.main.bundleIdentifier,
            run: { CommandRunner.output($0, $1) },
            signature: { CodeSignatureReader.read($0) },
            processes: { ProcessList.executablePaths() },
            now: { Date() }
        )
    }
}

/// macOS'un kendi araçlarını kısa süreli çalıştırır (spctl, csrutil, netstat…).
enum CommandRunner {
    static func output(_ tool: String, _ arguments: [String], timeout: TimeInterval = 15) -> String? {
        guard FileManager.default.isExecutableFile(atPath: tool) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // Takılan bir komut denetimi durdurmasın: süre dolunca sonlandırılır (çıkış da kapanır).
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        guard process.terminationReason == .exit else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Çalışan süreçlerin program yolları (`ps`; yönetici izni gerekmez).
enum ProcessList {
    static func executablePaths() -> [String] {
        guard let text = CommandRunner.output("/bin/ps", ["-axo", "comm="]) else { return [] }
        return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("/") }
    }
}

/// Kod imzasını Security çerçevesiyle okur. Kaynak dosyaların tamamını özetlemez (büyük uygulamalarda
/// saniyeler sürerdi); ana programın imzasını, kimliğini ve sertifika türünü denetler.
enum CodeSignatureReader {
    // SecRequirement değişmez bir nesne; birden çok iş parçacığından okunması güvenli.
    nonisolated(unsafe) private static let appleRequirement = requirement("anchor apple")
    nonisolated(unsafe) private static let appStoreRequirement = requirement(
        "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9]")
    nonisolated(unsafe) private static let developerIDRequirement = requirement(
        "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]")

    private static func requirement(_ text: String) -> SecRequirement? {
        var requirement: SecRequirement?
        SecRequirementCreateWithString(text as CFString, [], &requirement)
        return requirement
    }

    static func read(_ url: URL) -> CodeSignature {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let code = staticCode else {
            return .notCode
        }
        let quick = SecCSFlags(rawValue: kSecCSDoNotValidateResources)
        let status = SecStaticCodeCheckValidity(code, quick, nil)
        if status == errSecCSUnsigned { return isMachO(url) || url.pathExtension == "app" ? .unsigned : .notCode }

        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        let dict = (info as? [String: Any]) ?? [:]
        let team = dict[kSecCodeInfoTeamIdentifier as String] as? String
        let identifier = dict[kSecCodeInfoIdentifier as String] as? String
        let flags = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0

        guard status == errSecSuccess else {
            return CodeSignature(kind: .invalid, teamID: team, identifier: identifier)
        }
        if flags & 0x2 != 0 {  // kSecCodeSignatureAdhoc
            return CodeSignature(kind: .adHoc, teamID: team, identifier: identifier)
        }
        let requirementOnly = SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSDoNotValidateExecutable)
        func satisfies(_ requirement: SecRequirement?) -> Bool {
            guard let requirement else { return false }
            return SecStaticCodeCheckValidity(code, requirementOnly, requirement) == errSecSuccess
        }
        let kind: CodeSignature.Kind = if satisfies(appleRequirement) { .apple }
            else if satisfies(appStoreRequirement) { .appStore }
            else if satisfies(developerIDRequirement) { .developerID }
            else { .otherCertificate }
        return CodeSignature(kind: kind, teamID: team, identifier: identifier)
    }

    /// Dosyanın ilk baytları bir Mach-O programı gösteriyor mu.
    static func isMachO(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }
        let magic = head.withUnsafeBytes { $0.load(as: UInt32.self) }
        return [0xfeedfacf, 0xcffaedfe, 0xfeedface, 0xcefaedfe, 0xcafebabe, 0xbebafeca].contains(magic)
    }
}
