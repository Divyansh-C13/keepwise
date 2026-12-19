import Foundation

/// Finds secrets in text before it is stored or sent anywhere. Returns a plain reason, never the matched value.
public enum SecretScan {
    /// Text kinds that may go to the AI: prose only. Code, config, logs, data and unknown text stay on this Mac.
    public static let proseTextExts: Set<String> = ["txt", "md", "markdown", "rst", "adoc", "org", "tex"]

    // MARK: whole-text checks

    /// Checks for text files and spreadsheets: every rule. `strong` (documents/presentations): only unmistakable shapes.
    public static func reason(in text: String, strong: Bool = false) -> String? {
        if text.isEmpty { return nil }
        if let r = keyBlock(text) { return r }
        if let r = tokenShape(text) { return r }
        if let r = passwordVault(text) { return r }
        if strong { return nil }
        if let r = wireguardOrVPN(text) { return r }
        if assignedSecret(text) { return "file with a saved password or key" }
        if singleKeyLine(text) { return "raw key file" }
        return nil
    }

    /// Checks for text read from a photo or screenshot (on-device OCR).
    public static func photoReason(ocr text: String) -> String? {
        if text.isEmpty { return nil }
        if assignedSecret(text) { return "photo showing a password" }
        let lower = text.lowercased()
        if (lower.contains("recovery code") || lower.contains("backup code")),
           text.range(of: #"\b[a-z0-9]{4,5}-?[a-z0-9]{4,5}\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return "photo of recovery codes"
        }
        if hasCardNumber(text) { return "photo showing a card number" }
        if keyBlock(text) != nil || tokenShape(text) != nil { return "photo showing a key or token" }
        return nil
    }

    // MARK: rules

    static func keyBlock(_ t: String) -> String? {
        if t.range(of: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----"#, options: .regularExpression) != nil { return "private key" }
        if t.contains("PuTTY-User-Key-File") { return "PuTTY private key" }
        return nil
    }

    static let tokenPatterns: [String] = [
        #"\bgh[pousr]_[A-Za-z0-9]{30,}"#, #"\bgithub_pat_[A-Za-z0-9_]{40,}"#, #"\bsk-ant-[A-Za-z0-9_\-]{20,}"#,
        #"\bsk-[A-Za-z0-9]{40,}"#, #"\bAKIA[0-9A-Z]{16}\b"#, #"\bAIza[0-9A-Za-z_\-]{35}\b"#, #"\bxox[abpr]-[A-Za-z0-9\-]{10,}"#,
        #"\bglpat-[A-Za-z0-9_\-]{20}"#, #"\beyJ[A-Za-z0-9_\-]{10,}\.eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}"#,
    ]
    static func tokenShape(_ t: String) -> String? {
        for p in tokenPatterns where t.range(of: p, options: .regularExpression) != nil { return "access token" }
        return nil
    }

    static func wireguardOrVPN(_ t: String) -> String? {
        if t.range(of: #"(?im)^\s*(PrivateKey|PresharedKey)\s*=\s*\S{20,}"#, options: .regularExpression) != nil { return "WireGuard key" }
        if t.range(of: #"<(key|tls-auth|tls-crypt|secret)>"#, options: .regularExpression) != nil { return "VPN profile with keys" }
        return nil
    }

    /// Bitwarden / 1Password / LastPass style exports in JSON.
    static func passwordVault(_ t: String) -> String? {
        let head = String(t.prefix(20000))
        guard head.contains("{") else { return nil }
        if head.contains("\"encrypted\""), head.contains("\"items\"") || head.contains("\"passwordHash\"") || head.contains("\"encKeyValidation") {
            return "exported passwords"
        }
        if head.contains("\"login\""), head.contains("\"password\""), head.contains("\"username\"") { return "exported passwords" }
        if head.range(of: #""password"\s*:\s*"[^"]{4,}""#, options: .regularExpression) != nil,
           head.range(of: #""(username|login|url|uri|email)"\s*:"#, options: .regularExpression) != nil {
            return "exported passwords"
        }
        return nil
    }

    static let assignRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(password|passwd|passwort|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|client[_-]?secret|auth[_-]?token)\b["']?\s*[:=]\s*["']?([^\s"'#,;]{4,})"#)
    static let placeholders = ["changeme", "change_me", "example", "your", "null", "none", "true", "false", "required", "optional",
                               "password", "secret", "string", "redacted", "xxxx", "****", "....", "env", "undefined", "dummy", "placeholder"]

    /// `password: value`, `api_key = value`… with a real-looking value (placeholders and variables ignored).
    static func assignedSecret(_ t: String) -> Bool {
        let s = t as NSString
        for m in assignRegex.matches(in: t, range: NSRange(location: 0, length: min(s.length, 400_000))) {
            let v = s.substring(with: m.range(at: 2))
            let lv = v.lowercased()
            if v.hasPrefix("$") || v.hasPrefix("<") || v.hasPrefix("{") || v.hasPrefix("%") || v.hasPrefix("(") || v.hasPrefix("[") { continue }
            if placeholders.contains(where: { lv.hasPrefix($0) }) { continue }
            if Set(v).count <= 2 { continue }                     // "xxxx", "----"
            if v.allSatisfy({ $0 == "*" || $0 == "•" || $0 == "x" }) { continue }
            if v.hasSuffix("(") || v.contains("()") || v.hasPrefix("self.") || v.hasPrefix("this.") { continue }   // code, not a value
            if lv.hasPrefix("os.") || lv.hasPrefix("process.") || lv.hasPrefix("getenv") || lv.hasPrefix("config.") { continue }
            return true
        }
        return false
    }

    /// A short file that is one long random-looking line (a raw key).
    static func singleKeyLine(_ t: String) -> Bool {
        guard t.utf8.count < 4096 else { return false }
        let lines = t.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.count == 1, let l = lines.first, l.count >= 32, !l.contains(" ") else { return false }
        let b64 = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=_-")
        guard l.unicodeScalars.allSatisfy(b64.contains) else { return false }
        let hex = l.allSatisfy(\.isHexDigit)
        return entropy(l) >= (hex ? 3.5 : 4.0)
    }

    static func entropy(_ s: String) -> Double {
        var counts: [Character: Int] = [:]
        for c in s { counts[c, default: 0] += 1 }
        let n = Double(s.count)
        return counts.values.reduce(0) { acc, c in let p = Double(c) / n; return acc - p * log2(p) }
    }

    static func hasCardNumber(_ t: String) -> Bool {
        let re = try! NSRegularExpression(pattern: #"\b(?:\d[ -]?){12,18}\d\b"#)
        let s = t as NSString
        for m in re.matches(in: t, range: NSRange(location: 0, length: s.length)) {
            let digits = s.substring(with: m.range).filter(\.isNumber)
            guard (13...19).contains(digits.count), let f = digits.first, "3456".contains(f) else { continue }
            if luhn(digits) { return true }
        }
        return false
    }

    public static func luhnForTests(_ digits: String) -> Bool { luhn(digits) }

    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        for (i, c) in digits.reversed().enumerated() {
            var d = Int(String(c))!
            if i % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }

    // MARK: whole record (send-time gate and library recheck)

    /// Why a stored record must be private under today's rules, using only what the library already holds.
    public static func reason(for r: MediaRecord) -> String? {
        if let s = FileClassifier.classify(name: r.filename, path: r.path).sensitive { return s }
        if r.ext == "key", r.kind != .presentation, r.unit == nil { return "key file" }
        if let ex = r.content?.excerpt, !ex.isEmpty {
            let strong = [.document, .presentation].contains(r.kind)
            if let s = reason(in: ex, strong: strong) { return s }
        }
        if r.docClass == "otp" { return "one-time code" }
        if !r.vision.text.isEmpty, let s = photoReason(ocr: r.vision.text) { return s }
        return nil
    }

}
