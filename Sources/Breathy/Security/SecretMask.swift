import Foundation

/// Komut satırlarındaki şifre, jeton ve anahtarları gizler. Bulgularda komutun kendisi gösterilir; içindeki gizli
/// bilgi ise ne rapora yazılmalı ne de dışa aktarılan dosyaya geçmelidir. Emin olunamayan uzun, rastgele
/// görünen diziler de gizlenir: fazla gizlemek, sızdırmaktan iyidir.
enum SecretMask {
    static let mark = "[gizlendi]"

    /// Değerin kendisi: tırnaklıysa tırnağın sonuna, değilse boşluğa ya da komut ayracına kadar.
    private static let value = #"(?:\[gizlendi\]|"[^"\n]*"?|'[^'\n]*'?|[^\s"';|]+)"#
    /// Gizli bir değerin adı. Kısa olanların ardından harf gelmemeli ("auth" evet, "author" hayır).
    private static let secretName = #"(?:(?:password|passwd|passphrase|passcode|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|auth[_-]?key|credential|session[_-]?id|signature)[A-Za-z0-9_]{0,32}|(?:pass|pwd|auth|sig|jwt|otp)(?![A-Za-z]))"#

    private static let rules: [(regex: NSRegularExpression, template: String)] = [
        // Özel anahtar bloğu
        (#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|$)"#, mark),
        // Üst bilgi: Authorization: Bearer …, Cookie: a=b; c=d, X-Api-Key: …
        (#"\b((?:proxy-)?authorization|(?:set-)?cookie|x-[a-z-]*(?:key|token|auth|secret)[a-z-]*|(?:private|job|deploy)-token|api-?key)(\s*:\s*)(?:(bearer|basic|token|digest)\s+)?[^"'\n]+"#, "$1$2\(mark)"),
        (#"\b(bearer|basic)\s+[A-Za-z0-9._~+/=-]{8,}"#, "$1 \(mark)"),
        // Adresteki kullanıcı adı ve şifre: https://ad:sifre@site
        (#"([a-z][a-z0-9+.-]{0,20}://)[^/\s"'@]+@"#, "$1\(mark)@"),
        // Adresteki sorgu değerleri: ?anahtar=değer&…
        (#"([?&][^=&\s"'#?]{1,64}=)[^&\s"'#;|]+"#, "$1\(mark)"),
        // curl -u ad:sifre, --user, --proxy-user
        (#"((?:^|\s)(?:-u|-U|--user|--proxy-user)(?:\s+|=)?)(?:"[^"\n]*:[^"\n]*"?|'[^'\n]*:[^'\n]*'?|[^\s"':]+:[^\s"';|]+)"#, "$1\(mark)"),
        // Şifreyi doğrudan alan komutlar: echo sifre | sudo -S, sshpass -p, security … -p, mysql -psifre, dscl -authonly ad sifre
        (#"(\b(?:echo|printf)\s+(?:-[a-z]+\s+)?)\#(value)(?=\s*\|\s*(?:/usr/bin/)?sudo\b)"#, "$1\(mark)"),
        (#"(\b(?:sshpass|security)\b[^\n;|]{0,200}?\s-p\s*)\#(value)"#, "$1\(mark)"),
        (#"(\b(?:mysql|mysqldump|mariadb)\b[^\n;|]{0,200}?\s-p)(?=\S)\#(value)"#, "$1\(mark)"),
        (#"(-authonly\s+\S+\s+)\#(value)"#, "$1\(mark)"),
        (#"(\bopenssl\b[^\n;|]{0,200}?\s-k\s+)\#(value)"#, "$1\(mark)"),
        // --password …, --token=…, -pass …
        (#"((?:^|\s)--?(?:[a-z0-9]+[_-])*\#(secretName)(?:\s+|=))\#(value)"#, "$1\(mark)"),
        // DB_PASSWORD=…, token: …, "apiKey": "…"
        (#"((?<![A-Za-z0-9])[A-Za-z0-9_.-]{0,64}\#(secretName)["']?\s{0,4}[=:]\s{0,4})\#(value)"#, "$1\(mark)"),
        // Bilinen jeton biçimleri
        (#"(?<![A-Za-z0-9])(?:gh[pousr]_|github_pat_|glpat-|sk-|sk_live_|sk_test_|rk_live_|pk_live_|xox[a-z]-|xapp-|AKIA|ASIA|AIza|ya29\.|npm_|pypi-|dop_v1_|hf_|shpat_|SG\.|eyJ)[A-Za-z0-9_.-]{8,}"#, mark),
        // "/" de içeren uzun base64 (küçük, büyük harf ve rakam birlikte); yol gibi "/" ya da "~" ile başlayanlar değil
        (#"(?-i:(?<![A-Za-z0-9+/=_.~-])(?=[A-Za-z0-9+]{1,100}/)(?=[A-Za-z+/]{0,200}[0-9])(?=[a-z0-9+/]{0,200}[A-Z])(?=[A-Z0-9+/]{0,200}[a-z])[A-Za-z0-9+/]{36,}={0,2})"#, mark),
        // Uzun, içinde hem harf hem rakam olan dizi
        (#"(?<![A-Za-z0-9+_=-])(?=[A-Za-z+_=-]{0,200}[0-9])(?=[0-9+_=-]{0,200}[A-Za-z])[A-Za-z0-9+_=-]{20,}"#, mark),
    ].map { (try! NSRegularExpression(pattern: $0.0, options: [.caseInsensitive]), $0.1) }

    static func mask(_ text: String) -> String {
        rules.reduce(text) { result, rule in
            rule.regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                withTemplate: rule.template)
        }
    }

    /// Bulguda gösterilecek komut: önce gizlenir, sonra kısaltılır (kısaltma bir jetonu ortadan bölmesin).
    static func command(_ text: String, _ limit: Int = 180) -> String {
        let window = 2_000
        guard text.count > window else { return shorten(mask(text), limit) }
        // Çok uzun satır: yalnızca başı işlenir, yarım kalan son sözcük atılır.
        let head = text.prefix(window)
        let whole = head.lastIndex(where: \.isWhitespace).map { String(head[..<$0]) } ?? mark
        return mask(whole).prefix(limit) + "…"
    }
}
