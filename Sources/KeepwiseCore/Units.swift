import Foundation
import CryptoKit
import UniformTypeIdentifiers

/// A folder judged as one item: a code project, rebuildable build output, an app bundle or document package,
/// a Photos library, a VM, a copy of installed Windows software, a phone backup, a cache…
public struct UnitInfo: Sendable {
    public var url: URL
    public var unit: String
    public var kind: MediaKind
    public var files = 0
    public var bytes: Int64 = 0
    public var newest: Date?
    public var contentID = ""
    public var topNames: [String] = []
    /// Bytes inside the unit that can be rebuilt (node_modules, build/, .venv… inside a project).
    public var rebuildableBytes: Int64 = 0
    public var sensitive: String?
    public var errors: [String] = []
    /// The walk stopped early (too many files); sizes are lower bounds.
    public var truncated = false
}

public enum UnitDetector {
    public enum Action: Sendable, Equatable {
        /// Internal metadata: not recorded at all.
        case skip
        /// Walk into it as usual; `mark` tags the files inside ("takeout", "recovered").
        case descend(mark: String?)
        case unit(String, MediaKind)
    }

    static let skipNames: Set<String> = [".spotlight-v100", ".fseventsd", ".trashes", ".documentrevisions-v100", ".temporaryitems",
                                         ".trash", ".git", ".hg", ".svn", ".apdisk", ".vol", ".com.apple.timemachine.donotpresent",
                                         ".mobilebackups", ".mobilebackups.trash", ".keepwise", ".photosense"]
    static let projectFiles: Set<String> = ["package.swift", "build.gradle", "build.gradle.kts", "settings.gradle", "cargo.toml", "pom.xml",
                                            "cmakelists.txt", "platformio.ini", "go.mod", "pyproject.toml", "setup.py", "gemfile",
                                            "composer.json", "pubspec.yaml", "angular.json", "mix.exs", "stack.yaml", "build.sbt",
                                            "meson.build", "deno.json", "tsconfig.json", "vite.config.ts", "vite.config.js", "next.config.js",
                                            "next.config.mjs", "podfile", "project.godot", "west.yml", "sconstruct", "makefile.am", "configure.ac"]
    static let projectExts: Set<String> = ["xcodeproj", "xcworkspace", "sln", "csproj", "vcxproj", "uproject", "pro", "ioc", "kicad_pro", "atsln", "cbp"]
    /// Build output / dependency folders that are always rebuildable.
    static let buildNames: Set<String> = ["node_modules", "__pycache__", "deriveddata", ".gradle", ".next", ".nuxt", ".svelte-kit", ".turbo",
                                          ".parcel-cache", ".angular", ".dart_tool", ".pio", ".tox", ".mypy_cache", ".pytest_cache",
                                          ".ruff_cache", "bower_components", ".cxx", ".expo", ".build", ".swiftpm", "jspm_packages", ".terraform"]
    /// Names counted as rebuildable inside a project.
    static let rebuildableInProject: Set<String> = buildNames.union(["build", "dist", "target", "out", "venv", ".venv", "env", "pods", "vendor",
                                                                     "cmake-build-debug", "cmake-build-release", "obj", "bin", ".build"])
    static let cacheNames: Set<String> = [".cache", ".npm", ".pnpm-store", ".yarn", ".bun", ".m2", ".pub-cache", ".nuget", ".gem", ".cocoapods",
                                          "caches", "cache", "code cache", "gpucache", "shadercache", "crashpad", "crashreporter"]
    static let sensitiveDirs: Set<String> = [".ssh", ".gnupg", ".aws", ".kube", ".password-store", ".docker", ".azure", ".gcloud", ".config/gcloud"]
    static let sensitiveInside: [String: String] = [
        "login data": "saved browser passwords", "cookies": "browser cookies", "key4.db": "Firefox passwords", "logins.json": "Firefox passwords",
        "wallet.dat": "crypto wallet", "msgstore.db": "WhatsApp chats", "id_rsa": "SSH private key", "id_ed25519": "SSH private key",
        "id_ecdsa": "SSH private key", "id_dsa": "SSH private key", ".env": "environment secrets", "credentials.json": "cloud credentials",
        "sms.db": "iMessage / SMS history", "chat.db": "iMessage history", "manifest.db": "phone backup",
    ]
    static let sensitiveExts: [String: String] = [
        "kdbx": "KeePass password database", "1pux": "1Password export", "p12": "certificate / private key",
        "pfx": "certificate / private key", "ppk": "PuTTY private key",
    ]

    /// Fast pre-check that does not need the directory's children (skip dirs, bundles, OS system folders).
    public static func preclassify(dir: URL, isPackage: Bool, contentType: UTType?) -> Action? {
        let name = dir.lastPathComponent
        let lower = name.lowercased()
        let ext = dir.pathExtension.lowercased()
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path

        if skipNames.contains(lower) { return .skip }
        if dir.standardizedFileURL.path == home + "/Library" { return .skip }

        let isBundle = isPackage || (contentType.map { $0.conforms(to: .package) || $0.conforms(to: .bundle) } ?? false)
        if ["photoslibrary", "photolibrary", "aplibrary", "migratedphotolibrary", "lrlibrary"].contains(ext) { return .unit("photoslibrary", .other) }
        if ["utm", "vmwarevm", "pvm", "vbox", "parallels"].contains(ext) { return .unit("vm", .other) }
        if ["musiclibrary", "tvlibrary", "fcpbundle", "imovielibrary", "theater", "logicx", "band"].contains(ext) { return .unit("media_library", .other) }
        if isBundle || ["app", "pages", "numbers", "key", "rtfd", "framework", "bundle", "plugin", "kext", "xcarchive", "playground",
                        "sparsebundle", "dsym", "xcodeproj", "xcworkspace"].contains(ext) {
            switch ext {
            case "app": return .unit("app", .installer)
            case "pages", "rtfd": return .unit("package", .document)
            case "numbers": return .unit("package", .spreadsheet)
            case "key": return .unit("package", .presentation)
            case "sparsebundle": return .unit("disk_image", .archive)
            case "xcodeproj", "xcworkspace", "playground": return .unit("project", .other)
            default: if isBundle || !ext.isEmpty { return .unit("package", .other) }
            }
        }

        if ["$recycle.bin", "recycler", "recycled"].contains(lower) { return .unit("recycle_bin", .other) }
        if lower == "system volume information" { return .unit("system_folder", .other) }
        if ["$windows.~bt", "$windows.~ws", "windows.old", "$sysreset", "msocache", "$getcurrent", "$winreagent"].contains(lower) { return .unit("os_files", .other) }
        return nil
    }

    /// Decides what to do with directory `dir` (never the scan root) from its name and its children's names.
    public static func classify(dir: URL, children: [String], isPackage: Bool, contentType: UTType?) -> Action {
        if let early = preclassify(dir: dir, isPackage: isPackage, contentType: contentType) { return early }
        let name = dir.lastPathComponent
        let lower = name.lowercased()
        let kids = Set(children.map { $0.lowercased() })
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        if lower == "windows", kids.contains("system32") || kids.contains("winsxs") { return .unit("os_files", .other) }
        if lower == ".thumbnails" || lower == ".thumbs" || lower == "thumbnails" && kids.contains(where: { $0.hasPrefix(".thumbdata") }) {
            return .unit("thumbnail_cache", .other)
        }
        if lower == ".statuses" { return .unit("whatsapp_statuses", .other) }
        if lower == "lost.dir" || lower.range(of: #"^found\.\d{3}$"#, options: .regularExpression) != nil { return .descend(mark: "recovered") }

        // Phone backups.
        if kids.contains("manifest.db") && kids.contains("info.plist") || kids.contains("manifest.mbdb") { return .unit("ios_backup", .other) }

        // Google Takeout: still walk in, but mark.
        if kids.contains("archive_browser.html") { return .descend(mark: "takeout") }

        // Code projects (a git repo, or any known project marker).
        if kids.contains(".git") || kids.contains(".hg") || kids.contains(".svn") || !kids.isDisjoint(with: projectFiles)
            || projectFileWithSources(kids)
            || kids.contains("package.json") && (kids.contains("src") || kids.contains("node_modules") || kids.contains("index.js"))
            || kids.contains(lower + ".ino") || kids.contains(lower + ".pde") {
            return .unit("project", .other)
        }

        // Rebuildable outputs found outside projects.
        if buildNames.contains(lower) { return .unit("build_output", .other) }
        if kids.contains("pyvenv.cfg") || kids.contains("conda-meta") { return .unit("build_output", .other) }
        if kids.contains("cachedir.tag") { return .unit("build_output", .other) }
        if lower == "pods", kids.contains("manifest.lock") { return .unit("build_output", .other) }
        if ["build", "out", "cmake-build-debug", "cmake-build-release"].contains(lower),
           kids.contains("cmakecache.txt") || kids.contains("build.ninja") || kids.contains("cmakefiles") || kids.contains("intermediates")
            || kids.contains(".ninja_log") || kids.contains("tmp") && kids.contains("generated") { return .unit("build_output", .other) }

        // Copies of installed Windows programs.
        let exes = kids.filter { $0.hasSuffix(".exe") }.count, dlls = kids.filter { $0.hasSuffix(".dll") }.count
        if kids.contains(where: { $0.hasPrefix("unins0") && $0.hasSuffix(".exe") }) || kids.contains("uninstall.exe") && dlls > 0
            || exes >= 1 && dlls >= 5 { return .unit("program_install", .installer) }

        // Restored copies of a Mac's apps and Library, and caches with unmistakable names.
        if let mac = ScanRules.macUnit(dir) { return .unit(mac, .other) }
        if ScanRules.cacheFolders.contains(lower) { return .unit("cache", .other) }
        if lower == "venv" || lower == ".venv" { return .unit("build_output", .other) }
        // Caches and hidden settings folders.
        if cacheNames.contains(lower) && (lower.hasPrefix(".") || dir.deletingLastPathComponent().path == home
                                           || dir.deletingLastPathComponent().lastPathComponent.lowercased() == "library") {
            return .unit("cache", .other)
        }
        if lower == "appdata" || lower == "programdata" || lower == "application data" { return .unit("app_data", .other) }
        if name.hasPrefix(".") { return .unit("app_data", .other) }
        return .descend(mark: nil)
    }

    static let codeExts: Set<String> = ["swift", "m", "mm", "h", "c", "cc", "cpp", "hpp", "cs", "vb", "fs", "java", "kt", "py", "js", "ts",
                                        "go", "rs", "ino", "storyboard", "xib", "plist", "resx", "config"]
    /// An .xcodeproj / .sln / .csproj next to its sources (a lone project file among documents is just a package).
    static func projectFileWithSources(_ kids: Set<String>) -> Bool {
        let projects = kids.filter { projectExts.contains(($0 as NSString).pathExtension) }
        guard !projects.isEmpty else { return false }
        if kids.contains(where: { codeExts.contains(($0 as NSString).pathExtension) }) { return true }
        if !kids.isDisjoint(with: ["src", "sources", "source", "app", "lib", "include", "properties", "assets.xcassets", "tests"]) { return true }
        return projects.contains { kids.contains(($0 as NSString).deletingPathExtension) }
    }

    static let walkKeys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]

    /// Walks the folder once: total size, file count, newest change, a content id from (relative path, size) pairs.
    public static func summarize(_ dir: URL, unit: String, kind: MediaKind, limit: Int = 1_500_000, tick: () -> Void = {}) -> UnitInfo {
        var info = UnitInfo(url: dir, unit: unit, kind: kind)
        var lines: [String] = []
        let base = dir.standardizedFileURL.path
        var errors: [String] = []
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: walkKeys, options: []) { url, err in
            if errors.count < 5 { errors.append("\(url.lastPathComponent): \(err.localizedDescription)") }
            return true
        }
        var n = 0
        let isProject = unit == "project"
        while let obj = e?.nextObject() {
            guard let u = obj as? URL else { continue }
            n += 1
            if n % 2000 == 0 { tick() }
            if n % 2000 == 0, Task.isCancelled { info.errors.append("cancelled while listing"); info.truncated = true; break }
            if n > limit { info.truncated = true; info.errors.append("more than \(limit) entries: size is a lower bound"); break }
            let v = try? u.resourceValues(forKeys: Set(walkKeys))
            if v?.isSymbolicLink == true { continue }
            let uPath = u.standardizedFileURL.path
            let rel: String
            if uPath.hasPrefix(base + "/") { rel = String(uPath.dropFirst(base.count + 1)) }
            else { rel = u.lastPathComponent }
            let comps = rel.split(separator: "/")
            if let first = comps.first, comps.count == 1, info.topNames.count < 40 { info.topNames.append(String(first)) }
            if info.sensitive == nil {
                let low = u.lastPathComponent.lowercased()
                if let s = sensitiveInside[low] ?? sensitiveExts[u.pathExtension.lowercased()] { info.sensitive = s }
            }
            guard v?.isRegularFile == true else { continue }
            let size = Int64(v?.fileSize ?? 0)
            info.files += 1
            info.bytes += size
            lines.append("\(rel)\t\(size)")
            let rebuildable = isProject && comps.dropLast().contains { rebuildableInProject.contains($0.lowercased()) }
            if rebuildable { info.rebuildableBytes += size }
            let inGit = comps.first.map { [".git", ".hg", ".svn"].contains($0.lowercased()) } ?? false
            if let m = DateSanity.plausible(v?.contentModificationDate), !rebuildable, !inGit, m > (info.newest ?? .distantPast) { info.newest = m }
        }
        info.errors += errors
        if info.newest == nil { info.newest = DateSanity.plausible(try? dir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) }
        let lowerPath = base.lowercased()
        if sensitiveDirs.contains(where: { dir.lastPathComponent.lowercased() == $0 || lowerPath.hasSuffix("/" + $0) }) {
            info.sensitive = info.sensitive ?? "keys and cloud credentials"
        }
        if unit == "ios_backup" { info.sensitive = info.sensitive ?? "phone backup (messages, contacts)" }
        lines.sort()
        var h = SHA256()
        for l in lines { h.update(data: Data(l.utf8)); h.update(data: Data([10])) }
        info.contentID = "unit:" + h.finalize().map { String(format: "%02x", $0) }.joined()
        return info
    }

    /// Plain-language verdict for a unit (before protection).
    public static func verdict(_ r: MediaRecord) -> (Verdict, [String])? {
        guard let unit = r.unit else { return nil }
        let size = ByteCountFormatter.string(fromByteCount: r.sizeBytes, countStyle: .file)
        let files = r.unitFiles.map { "\($0) files, \(size)" } ?? size
        let when = r.fileModified.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .none) } ?? "unknown date"
        switch unit {
        case "project":
            var why = ["code project, last changed \(when) (\(files))"]
            if let rb = r.content?.rebuildableBytes, rb > 0 {
                why.append("\(ByteCountFormatter.string(fromByteCount: rb, countStyle: .file)) of it is rebuildable (node_modules, build…)")
            }
            return (.keep, why)
        case "build_output": return (.junk, ["build output / dependencies — can be rebuilt (\(files))"])
        case "program_install": return (.junk, ["backup copy of installed software — reinstall it instead (\(files))"])
        case "os_files": return (.junk, ["copy of Windows system files (\(files))"])
        case "recycle_bin": return (.junk, ["Windows Recycle Bin contents — already deleted (\(files))"])
        case "system_folder": return (.junk, ["Windows system folder (restore points, indexes) (\(files))"])
        case "thumbnail_cache": return (.junk, ["phone thumbnail cache — recreated automatically (\(files))"])
        case "whatsapp_statuses": return (.junk, ["WhatsApp statuses you viewed (\(files))"])
        case "cache": return (.junk, ["cache — re-downloaded when needed (\(files))"])
        case "vm": return (.review, ["virtual machine, last used \(when) (\(size))"])
        case "ios_backup": return (.review, ["iPhone/iPad backup from \(when) (\(size)) — check you have a newer one"])
        case "photoslibrary": return (.keep, ["photo library (\(files))"])
        case "media_library": return (.keep, ["media library (\(files))"])
        case "app_data": return (.keep, ["hidden app settings / data folder (\(files))"])
        case "disk_image": return (.review, ["disk image (\(size))"])
        case "mac_apps": return (.junk, ["restored copy of a Mac's apps / system files — reinstall instead (\(files))"])
        case "mac_library": return (.junk, ["restored app support files from a Mac's Library (\(files))"])
        case "app":
            if r.folder.split(separator: "/").contains(where: { $0.lowercased() == "applications" }) {
                return (.review, ["installed app (\(size))"])
            }
            return (.junk, ["app bundle outside Applications — can be downloaded again (\(size))"])
        case "package": return r.kind == .other ? (.review, ["macOS bundle / plug-in (\(files))"]) : nil   // documents: judged as such
        default: return (.review, ["folder treated as one item (\(unit))"])
        }
    }
}
