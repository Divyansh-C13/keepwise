import Foundation

/// "Not needed" signatures that need no AI: re-downloadable tool folders, old server session files, installers,
/// restored copies of a Mac's apps and Library. Adapted from a review of real restored backups.
/// Only proven signatures: each was checked against the files the AI had already judged (`keepwise rule-gate`).
public enum ScanRules {
    public struct Hit: Sendable, Equatable {
        public var reason: String
        /// The file stays private (never sent to AI) but may still be suggested for cleanup.
        public var allowPrivate: Bool
    }

    /// Folders that download themselves again (editor servers, toolchains, shell plugins, model caches).
    static let toolFolders: Set<String> = [
        ".vscode-server", ".vscode-server-insiders", ".vscode-cli", ".vscode", ".antigravity-server", ".cursor-server",
        ".rustup", ".cargo", ".nvm", ".oh-my-zsh", ".antigen", ".ollama", ".u2net", ".playwright-mcp", ".wdm", ".bun", ".m2",
        ".gradle", ".npm", ".pnpm-store", ".cache", ".dotnet", ".cpan", ".bundle", ".pynse", ".w3m", ".redisinsight-v2",
    ]
    /// Hidden folders in a Linux home that hold keys, mail or settings worth keeping.
    static let homeDotKeep: Set<String> = [".ssh", ".gnupg", ".aws", ".docker", ".cert", ".cloudflared", ".pki", ".kube", ".thunderbird",
                                           ".git", ".password-store", ".config", ".mozilla", ".var", ".local", ".ipython", ".mongodb",
                                           ".anydesk", ".gnome", ".redhat", ".ansible", ".ansible_async", ".tmux", ".dbus"]
    /// Caches with names that are unmistakable wherever they are.
    static let cacheFolders: Set<String> = ["cacheddata", "cachedextensionvsixs", "service worker", "gpucache", "code cache", "shadercache"]
    static let historyFile = try! NSRegularExpression(
        pattern: #"^\.(bash_history|zsh_history|python_history|node_repl_history|lesshst|viminfo|rediscli_history|mysql_history|psql_history|sqlite_history)$"#)
    static let sessionFile = try! NSRegularExpression(
        pattern: #"^\.(wget-hsts|sudo_as_admin_successful|xauthority|iceauthority|xsession-errors(\.old)?|bash_logout|zcompdump.*|zshrc\.zwc|gtkrc.*|selected_editor|motd_shown|cloud-locale-test\.skip)$"#,
        options: .caseInsensitive)
    static let toolDownload = try! NSRegularExpression(
        pattern: #"^(antigen\.zsh|idriveforlinux\.bin|idriveforlinux.*\.zip|influxdb2-client-.*\.tar\.gz|cloudflared\.deb|teleport-v.*-bin\.tar\.gz|chromedriver.*\.zip|vscode-darwin.*\.zip)$"#,
        options: .caseInsensitive)
    static let homeDirJunk = try! NSRegularExpression(pattern: #"^(snap|idriveforlinux|warptmp\..*|influxdb2-client-.*-linux-amd64)$"#, options: .caseInsensitive)
    public static let installerExts: Set<String> = ["dmg", "pkg", "deb", "rpm", "msi", "exe", "appimage", "iso", "crx"]
    static let macLibraryKeep: Set<String> = ["keychains", "mail", "mobile documents", "messages", "notes", "containers", "group containers",
                                              "safari", "calendars", "photos", "cloudstorage"]

    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    /// Index of the user folder in `…/home/<user>/…` (Linux), or nil.
    static func linuxHomeIndex(_ comps: [String]) -> Int? {
        guard let i = comps.lastIndex(of: "home"), i + 1 < comps.count, i > 0 else { return nil }
        return i + 1
    }

    /// A restored Mac backup: never the Mac this app runs on.
    static func isRestored(_ path: String) -> Bool {
        path.hasPrefix("/Volumes/") && !path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/")
    }

    public static func check(_ r: MediaRecord) -> Hit? {
        let path = r.path
        let comps = path.split(separator: "/").map(String.init)
        guard let name = comps.last else { return nil }
        let lower = name.lowercased()
        let restored = isRestored(path)

        // Folders that download themselves again, anywhere (as one folder item).
        if r.unit != nil, toolFolders.contains(lower) {
            return Hit(reason: "tool folder that downloads itself again (\(name)) — not needed", allowPrivate: true)
        }
        if r.unit != nil, cacheFolders.contains(lower) { return Hit(reason: "app cache — rebuilt automatically", allowPrivate: false) }

        // Old Linux server homes.
        if restored, let u = linuxHomeIndex(comps), u < comps.count - 1 {
            let top = comps[u + 1]
            let topLower = top.lowercased()
            if comps.count == u + 2 {   // directly in the home folder
                if matches(historyFile, topLower) {
                    return Hit(reason: "old command history from a server — not needed (private, never sent to AI)", allowPrivate: true)
                }
                if matches(sessionFile, top) { return Hit(reason: "server session leftover (\(top)) — not needed", allowPrivate: false) }
                if r.unit != nil, top.hasPrefix("."), !homeDotKeep.contains(topLower) {
                    return Hit(reason: "hidden app/tool folder from an old server home — not needed", allowPrivate: false)
                }
            }
            if matches(homeDirJunk, top) { return Hit(reason: "downloaded tool from a server home — can be downloaded again", allowPrivate: false) }
        }

        // Restored Mac: Applications and Library (apps download again; personal folders are left alone).
        if restored, let mac = restoredMacIndex(comps) {
            let rest = Array(comps[(mac + 1)...])
            if rest.first == "Applications" || rest.first == "Library" {
                return Hit(reason: "restored copy of a Mac's \(rest[0]) folder — reinstall apps instead", allowPrivate: false)
            }
            if rest.count >= 4, rest[0] == "Users" {
                if rest[2] == "Applications" { return Hit(reason: "restored copy of a Mac's Applications folder — reinstall apps instead", allowPrivate: false) }
                if rest[2] == "Library", !macLibraryKeep.contains(rest[3].lowercased()), rest.count >= 4 {
                    return Hit(reason: "restored app support files from a Mac's Library — not needed", allowPrivate: false)
                }
            }
        }

        // Single files.
        if r.unit == nil {
            if matches(toolDownload, lower) { return Hit(reason: "downloaded tool installer — can be downloaded again", allowPrivate: false) }
            if installerExts.contains(r.ext.lowercased()) { return Hit(reason: "installer (.\(r.ext)) — can be downloaded again", allowPrivate: false) }
        }
        return nil
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var macRoots: [String: Bool] = [:]

    /// The folder is the root of a restored Mac backup (holds Users plus Applications or Library).
    public static func isMacRoot(_ root: String) -> Bool {
        lock.lock(); let known = macRoots[root]; lock.unlock()
        if let known { return known }
        let fm = FileManager.default
        let v = isRestored(root + "/x") && fm.fileExists(atPath: root + "/Users")
            && (fm.fileExists(atPath: root + "/Applications") || fm.fileExists(atPath: root + "/Library"))
        lock.lock(); macRoots[root] = v; lock.unlock()
        return v
    }

    /// Scan-time folding: restored Mac apps / Library folders become one item each.
    public static func macUnit(_ dir: URL) -> String? {
        let p = dir.standardizedFileURL
        guard isRestored(p.path) else { return nil }
        let name = p.lastPathComponent, parent = p.deletingLastPathComponent()
        if ["Applications", "Library"].contains(name), isMacRoot(parent.path) { return "mac_apps" }
        let gp = parent.deletingLastPathComponent()
        if name == "Applications", gp.lastPathComponent == "Users", isMacRoot(gp.deletingLastPathComponent().path) { return "mac_apps" }
        if parent.lastPathComponent == "Library", gp.deletingLastPathComponent().lastPathComponent == "Users",
           isMacRoot(gp.deletingLastPathComponent().deletingLastPathComponent().path), !macLibraryKeep.contains(name.lowercased()) {
            return "mac_library"
        }
        return nil
    }

    /// Index of a restored Mac's root folder (one holding both `Users` and `Applications` or `Library`).
    static func restoredMacIndex(_ comps: [String]) -> Int? {
        for i in 1..<max(comps.count, 1) where comps[i] == "Applications" || comps[i] == "Library" || comps[i] == "Users" {
            if isMacRoot("/" + comps[..<i].joined(separator: "/")) { return i - 1 }
        }
        return nil
    }
}
