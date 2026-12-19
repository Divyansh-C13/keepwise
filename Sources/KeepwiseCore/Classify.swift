import Foundation

/// What a single file is, judged from its name and folder alone (no reads): system clutter, shortcuts, build files,
/// crash logs, cloud pointers, secrets… Stored in `FileContent.fileType`; `Rules` turns it into a verdict.
public enum FileClassifier {
    public struct Result: Sendable {
        public var fileType: String?
        /// Why the file is private (secrets, other people's data); nil when it isn't.
        public var sensitive: String?
    }

    static let clutterNames: [String: String] = [
        ".ds_store": "Finder view settings", "thumbs.db": "Windows thumbnail cache", "ehthumbs.db": "Windows Media Center thumbnails",
        "ehthumbs_vista.db": "Windows Media Center thumbnails", "desktop.ini": "Windows folder settings", "iconcache.db": "Windows icon cache",
        ".localized": "macOS folder-name marker", "icon\r": "custom folder icon", ".directory": "KDE folder settings",
        ".nomedia": "Android 'hide from gallery' marker",
    ]
    static let swapNames: Set<String> = ["pagefile.sys", "hiberfil.sys", "swapfile.sys"]
    static let placeholderNames: Set<String> = ["__init__.py", ".gitkeep", ".keep", ".nojekyll", "py.typed", ".gitignore", ".npmignore", "__init__.pyi"]
    static let fontExts: Set<String> = ["ttf", "otf", "woff", "woff2", "ttc", "fon", "eot", "pfb", "pfm", "dfont"]
    static let crashExts: Set<String> = ["dmp", "hdmp", "mdmp", "ips", "crash", "evtx", "etl", "spin", "hang", "diag", "wer"]
    static let cloudPointerExts: Set<String> = ["gdoc", "gsheet", "gslides", "gform", "gmap", "gdraw", "gsite", "gjam", "gnote", "gscript", "gtable"]
    static let buildExts: Set<String> = ["pyc", "pyo", "o", "class", "tsbuildinfo", "pdb", "ilk", "lo", "la", "gch", "pch", "d", "dSYM"]
    static let secretExts: [String: String] = [
        "pem": "private key or certificate", "p12": "certificate with private key", "pfx": "certificate with private key",
        "ppk": "PuTTY private key", "ovpn": "VPN profile with keys", "mobileprovision": "Apple provisioning profile",
        "jks": "Java keystore", "keystore": "Android signing keystore", "kdbx": "KeePass password database",
        "kdb": "KeePass password database", "1pux": "1Password export", "opvault": "1Password vault", "agilekeychain": "1Password vault",
        "psafe3": "Password Safe database", "gpg": "encrypted file / key", "asc": "PGP key", "p8": "private key", "der": "certificate or key",
        "vcf": "contacts (other people's numbers and addresses)", "crypt12": "WhatsApp chat backup", "crypt14": "WhatsApp chat backup",
        "crypt15": "WhatsApp chat backup", "keychain": "macOS keychain", "keychain-db": "macOS keychain",
    ]
    static let secretNames: [String: String] = [
        "id_rsa": "SSH private key", "id_dsa": "SSH private key", "id_ecdsa": "SSH private key", "id_ed25519": "SSH private key",
        "wallet.dat": "crypto wallet", "login data": "saved browser passwords", "login data for account": "saved browser passwords",
        "cookies": "browser cookies (logged-in sessions)", "cookies.sqlite": "browser cookies (logged-in sessions)",
        "key3.db": "Firefox password key", "key4.db": "Firefox password key", "logins.json": "saved Firefox passwords",
        "signons.sqlite": "saved Firefox passwords", "web data": "saved browser cards and addresses", "local state": "browser encryption key",
        ".netrc": "saved logins", ".git-credentials": "saved Git passwords", ".pgpass": "saved database passwords",
        ".htpasswd": "password hashes", "wa.db": "WhatsApp contacts database", "axolotl.db": "WhatsApp encryption keys",
        "chatsettings.db": "WhatsApp chat settings", "known_hosts": "SSH host list", "authorized_keys": "SSH access list",
        "credentials": "saved cloud credentials", ".npmrc": "npm token", ".pypirc": "PyPI token",
    ]

    public static func classify(name: String, path: String) -> Result {
        var out = Result()
        let lower = name.lowercased()
        let ext = (name as NSString).pathExtension.lowercased()
        let pathLower = path.lowercased()

        // System clutter.
        if let _ = clutterNames[lower] { out.fileType = "system_clutter" }
        else if name.hasPrefix("._") { out.fileType = "system_clutter" }
        else if lower.hasPrefix("thumbcache_") && ext == "db" { out.fileType = "system_clutter" }
        else if lower.hasPrefix(".trashed-") { out.fileType = "android_trash" }
        else if swapNames.contains(lower) { out.fileType = "os_swap" }
        else if ["lnk", "url", "webloc", "website", "desktop", "inetloc", "fileloc"].contains(ext) && !lower.hasPrefix("www.") { out.fileType = "shortcut" }
        else if fontExts.contains(ext) { out.fileType = "font" }
        else if crashExts.contains(ext) || lower.hasPrefix("hs_err_pid") || lower.hasSuffix(".crash.log") { out.fileType = "crash_log" }
        else if cloudPointerExts.contains(ext) { out.fileType = "cloud_pointer" }
        else if ext == "ost" { out.fileType = "outlook_cache" }
        else if ext == "torrent" { out.fileType = "torrent" }
        else if ["bak", "old", "orig", "bk", "backup", "sav"].contains(ext) || lower.hasSuffix(".bak.zip") { out.fileType = "backup_copy" }
        else if buildExts.contains(ext) || lower.hasSuffix(".js.map") || lower.hasSuffix(".css.map") || lower.hasSuffix(".mjs.map") {
            out.fileType = "build_file"
        }
        else if placeholderNames.contains(lower) { out.fileType = "placeholder" }
        else if lower.hasPrefix("whatsapp chat with ") || lower.hasPrefix("whatsapp chat - ") { out.fileType = "whatsapp_chat" }
        else if lower.hasPrefix("msgstore") && (lower.contains(".db") || lower.contains(".crypt")) { out.fileType = "whatsapp_backup" }
        if pathLower.contains("/lost.dir/") || pathLower.range(of: #"/found\.\d{3}/"#, options: .regularExpression) != nil || ext == "chk" {
            out.fileType = out.fileType ?? "recovered"
        }

        // Secrets and other people's personal data.
        if let s = secretNames[lower] { out.sensitive = s }
        else if ["key"].contains(ext) { out.sensitive = nil }   // decided by content (Keynote vs private key)
        else if let s = secretExts[ext] { out.sensitive = s }
        if lower == ".env" || (lower.hasPrefix(".env.") && !["example", "sample", "template", "dist", "defaults"].contains(ext)) || lower.hasSuffix(".env") {
            out.sensitive = "environment file with API keys / passwords"
        }
        if ext == "json", lower.hasPrefix("credentials") || lower.hasPrefix("client_secret") || lower.hasPrefix("service-account")
            || lower.hasPrefix("service_account") || lower.contains("serviceaccount") || lower.hasPrefix("google-services") || lower.hasPrefix("token") {
            out.sensitive = "credentials file"
        }
        if lower.hasPrefix("msgstore") || lower.hasPrefix("wa.db") || (lower == "key" && pathLower.contains("whatsapp")) {
            out.sensitive = "WhatsApp chat database / key"
        }
        if ext == "xml", lower.range(of: #"^(sms|calls|call_log|calllog|mms)[-_ ]"#, options: .regularExpression) != nil {
            out.sensitive = "SMS / call-log backup"
        }
        if isCallRecording(pathLower) { out.sensitive = "call recording" }
        if out.sensitive == nil, let s = privateByName(lower: lower, ext: ext, pathLower: pathLower) { out.sensitive = s }
        return out
    }

    static let historyNames: Set<String> = [".bash_history", ".zsh_history", ".python_history", ".rediscli_history", ".mysql_history",
                                            ".psql_history", ".node_repl_history", ".sqlite_history", ".lesshst", ".viminfo", ".histfile",
                                            ".irb_history", ".php_history", ".scala_history", ".dbshell", ".mongosh_history"]
    static let secretWordExts: Set<String> = ["", "txt", "json", "key", "env", "yml", "yaml", "toml", "conf", "cfg", "ini", "dat"]

    /// Private by name alone: shell histories, tokens, VPN keys, saved credentials, recovery codes, password exports,
    /// phone contacts and calendars.
    static func privateByName(lower: String, ext: String, pathLower: String) -> String? {
        if historyNames.contains(lower) || lower.hasSuffix("_history") || lower.hasSuffix("_history.txt") || lower.hasSuffix(".history") {
            return "command history (can hold passwords)"
        }
        let stem = ext.isEmpty ? lower : String(lower.dropLast(ext.count + 1))
        if lower.hasPrefix("privatekey") || lower.hasPrefix("presharedkey") || lower.hasPrefix("private_key") || lower.hasPrefix("private-key") {
            return "private key"
        }
        if lower.hasPrefix("wgcf-account") || lower.hasPrefix("wgcf-profile") { return "VPN account key" }
        if ext == "conf", stem.range(of: #"^(wg\d*|peer\d*|peer_.*)$"#, options: .regularExpression) != nil,
           pathLower.contains("wireguard") || stem.hasPrefix("wg") {
            return "WireGuard key"
        }
        if lower.contains("flows_cred") { return "saved Node-RED passwords" }
        if lower.range(of: #"(recovery|backup)[-_ ]?codes?"#, options: .regularExpression) != nil, ["", "txt", "pdf", "png", "jpg", "md"].contains(ext) {
            return "account recovery codes"
        }
        if lower.hasPrefix("bitwarden") && (lower.contains("export") || ext == "json")
            || lower.contains("lastpass") && lower.contains("export") || lower.hasPrefix("1password") && lower.contains("export")
            || (["csv", "json"].contains(ext) && stem.range(of: #"(^|[-_ ])passwords?([-_ ]|$)"#, options: .regularExpression) != nil) {
            return "exported passwords"
        }
        if secretWordExts.contains(ext),
           stem.range(of: #"(^|[-_. ])(access[-_]?token|personal[-_]access[-_]token|tokens?|api[-_]?keys?|secrets?|credentials?|passwords?)([-_. ]|$)"#,
                      options: .regularExpression) != nil {
            return "saved token or credentials"
        }
        if ["contacts.xml", "events.xml"].contains(lower) || (ext == "xml" && lower.hasPrefix("calendar")) {
            return "contacts or calendar (other people's details)"
        }
        let folders = pathLower.split(separator: "/").dropLast()
        if folders.contains(where: { $0 == "contacts" || $0 == "calendar" }) { return "contacts or calendar (other people's details)" }
        return nil
    }

    static func isCallRecording(_ pathLower: String) -> Bool {
        let comps = pathLower.split(separator: "/").dropLast().map(String.init)
        return comps.contains { c in
            c == "call_rec" || c == "callrec" || c.hasPrefix("call recording") || c == "callrecordings" || c == "call recorder"
                || c == "call_recordings" || c == "callrecorder" || c == "acr" && pathLower.contains("record")
        }
    }

    /// Exported password lists: first line has url/username/password columns.
    public static func isPasswordExport(_ firstLine: String) -> Bool {
        let cols = Set(firstLine.lowercased().replacingOccurrences(of: "\"", with: "")
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\t" }).map { $0.trimmingCharacters(in: .whitespaces) })
        guard cols.contains("password") || cols.contains("login_password") else { return false }
        return !cols.isDisjoint(with: ["url", "username", "login_uri", "login_username", "website", "user", "email", "login", "name", "title"])
    }

    /// Android SMS Backup & Restore and similar.
    public static func isMessageBackup(_ head: String) -> Bool {
        let h = head.prefix(600).lowercased()
        return h.contains("<smses") || h.contains("<calls") || h.contains("<allsms") || h.contains("<call_logs")
    }

    /// WhatsApp's dated local chat backups: msgstore-2024-05-12.1.db.crypt14 → that date.
    public static func whatsappBackupDate(_ name: String) -> Date? {
        guard let r = name.range(of: #"^msgstore-(\d{4})-(\d{2})-(\d{2})"#, options: .regularExpression) else { return nil }
        let s = String(name[r]).dropFirst("msgstore-".count)
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return DateSanity.make(p[0], p[1], p[2])
    }

    /// Plain-language reason for each file type (used by Rules).
    public static func describe(_ type: String, name: String) -> (Verdict, String)? {
        switch type {
        case "system_clutter":
            let what = clutterNames[name.lowercased()] ?? (name.hasPrefix("._") ? "macOS AppleDouble file left on a non-Mac drive" : "Windows thumbnail cache")
            return (.junk, "system clutter (\(what)) — recreated automatically")
        case "os_swap": return (.junk, "Windows swap / hibernation file — recreated automatically")
        case "shortcut": return (.junk, "shortcut — only a link to another file or web page")
        case "android_trash": return (.junk, "already in the phone's trash (.trashed)")
        case "font": return (.review, "font file — can usually be downloaded again")
        case "crash_log": return (.junk, "crash log / memory dump")
        case "build_file": return (.junk, "build file — recreated by compiling")
        case "cloud_pointer": return (.keep, "cloud pointer — the document itself lives in Google Drive")
        case "outlook_cache": return (.junk, "Outlook cache (.ost) — re-downloads from the mail server")
        case "torrent": return (.junk, "torrent file — only a pointer to a download")
        case "backup_copy": return (.review, "backup copy (.bak/.old) — compare with the original")
        case "recovered_fragment": return (.junk, "fragment recovered by chkdsk / Android, not a recognisable file")
        case "placeholder": return (.keep, "placeholder file used by code (__init__.py, .gitkeep…)")
        case "whatsapp_chat": return (.keep, "exported WhatsApp chat")
        case "executable": return (.review, "program file")
        default: return nil
        }
    }
}

/// Date sanity: no 1904/1970 epochs, no far-future clocks, no Feb 30.
public enum DateSanity {
    public static let earliest: Date = {
        var c = DateComponents(); c.year = 1990; c.month = 1; c.day = 1
        return Calendar(identifier: .gregorian).date(from: c)!
    }()
    public static func plausible(_ d: Date?, now: Date = Date()) -> Date? {
        guard let d else { return nil }
        return d >= earliest && d <= now.addingTimeInterval(2 * 86400) ? d : nil
    }
    /// Documents (tickets, bookings, visas, FDs, insurance policies) routinely carry future dates up to ~15 years ahead.
    public static func plausibleDocumentDate(_ d: Date?, now: Date = Date(), maxFutureYears: Int = 15) -> Date? {
        guard let d else { return nil }
        let upper = Calendar(identifier: .gregorian).date(byAdding: .year, value: maxFutureYears, to: now)
            ?? now.addingTimeInterval(Double(maxFutureYears) * 366 * 86400)
        return d >= earliest && d <= upper ? d : nil
    }
    /// A real calendar date (rejects 2024-02-30 instead of rolling over to March 1).
    public static func make(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date? {
        guard (1...12).contains(m), (1...31).contains(d), (1900...2200).contains(y) else { return nil }
        var c = DateComponents(); c.year = y; c.month = m; c.day = d; c.hour = hour
        let cal = Calendar.current
        guard let date = cal.date(from: c) else { return nil }
        let back = cal.dateComponents([.year, .month, .day], from: date)
        return back.year == y && back.month == m && back.day == d ? date : nil
    }
}
