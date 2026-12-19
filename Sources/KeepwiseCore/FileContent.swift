import Foundation
import AppKit
import PDFKit
import AVFoundation
@preconcurrency import QuickLookThumbnailing
import UniformTypeIdentifiers

/// What Keepwise reads out of a non-photo file: enough to judge it (and for Gemini to judge it) without
/// keeping a copy of the file.
public struct FileContent: Codable, Sendable {
    public var title: String?
    public var author: String?
    public var created: Date?
    public var pages: Int?
    public var words: Int?
    /// The first ~2,000 characters of text (searchable, and what Gemini reads).
    public var excerpt: String?
    /// A PDF with pages but no text layer: a scan or photo of paper.
    public var scanned: Bool?
    public var encrypted: Bool?
    /// Archives: number of entries and a few names.
    public var entries: Int?
    public var entryNames: [String]?
    /// Audio: artist / album from tags.
    public var artist: String?
    public var album: String?
    public var app: String?
    /// Password-protected (can't be opened without the password): no text, no preview.
    public var locked: Bool?
    /// What the bytes really are when the name says otherwise or nothing ("jpeg", "pdf", "pem-private"…).
    public var sniffed: String?
    /// Name-based file type: "system_clutter", "shortcut", "font", "crash_log", "build_file", "cloud_pointer",
    /// "backup_copy", "whatsapp_backup", "recovered_fragment"… (see FileClassifier).
    public var fileType: String?
    /// Online-only cloud placeholder: never read, hashed or previewed.
    public var dataless: Bool?
    /// Folder units: bytes inside that can be rebuilt (node_modules, build output…).
    public var rebuildableBytes: Int64?
    /// Why the file is treated as private (`MediaRecord.sensitive`): "private key", "exported passwords"…
    public var sensitiveReason: String?
    public init() {}
}

extension MediaKind {
    /// Files Gemini can judge from their content (text and/or a page preview).
    public var aiReadable: Bool { [.photo, .video, .document, .spreadsheet, .presentation, .text].contains(self) }
    public var isVisualMedia: Bool { self == .photo || self == .video }

    public var title: String {
        switch self {
        case .photo: "Photos"
        case .video: "Videos"
        case .document: "Documents & PDFs"
        case .spreadsheet: "Spreadsheets"
        case .presentation: "Presentations"
        case .text: "Text & code"
        case .audio: "Audio & voice notes"
        case .archive: "Archives"
        case .installer: "Installers & apps"
        case .other: "Other files"
        }
    }

    public var detail: String {
        switch self {
        case .photo: "JPEG, HEIC, PNG, RAW…"
        case .video: "MP4, MOV, 3GP…"
        case .document: "PDF, Word, Pages, RTF, OpenDocument, ebooks"
        case .spreadsheet: "Excel, Numbers, CSV"
        case .presentation: "PowerPoint, Keynote"
        case .text: "Plain text, Markdown, JSON, logs, code"
        case .audio: "Music, recordings, WhatsApp voice notes"
        case .archive: "ZIP, RAR, 7z, tar"
        case .installer: "DMG, PKG, EXE, APK — can usually be downloaded again"
        case .other: "Anything else"
        }
    }

    static let byExtension: [String: MediaKind] = {
        var m: [String: MediaKind] = [:]
        for e in Keepwise.imageExtensions { m[e] = .photo }
        for e in Keepwise.videoExtensions { m[e] = .video }
        for e in ["pdf", "doc", "docx", "docm", "dot", "dotx", "rtf", "rtfd", "odt", "pages", "wpd", "wps", "xps", "oxps", "ps",
                  "epub", "mobi", "azw", "azw3", "azw4", "kf8", "fb2", "cbz", "cbr", "djvu", "chm",
                  "eml", "emlx", "msg", "mbox", "pst", "ost"] { m[e] = .document }
        for e in ["xls", "xlsx", "xlsm", "xlsb", "xltx", "ods", "fods", "numbers", "csv", "tsv"] { m[e] = .spreadsheet }
        for e in ["ppt", "pptx", "pps", "ppsx", "pot", "potx", "odp", "key"] { m[e] = .presentation }
        for e in ["txt", "md", "markdown", "log", "json", "jsonl", "ndjson", "xml", "yaml", "yml", "html", "htm", "xhtml", "ini", "cfg", "conf",
                  "srt", "vtt", "ass", "sub", "svg", "map", "lock",
                  "swift", "py", "pyi", "ipynb", "js", "ts", "tsx", "jsx", "mjs", "cjs", "java", "kt", "kts", "scala", "groovy", "gradle",
                  "c", "h", "cpp", "hpp", "hh", "cc", "cxx", "hxx", "m", "mm", "ino", "pde", "cs", "go", "rs", "rb", "php", "pl", "pm",
                  "lua", "r", "dart", "vue", "svelte", "astro", "sql", "css", "scss", "sass", "less",
                  "sh", "bash", "zsh", "fish", "ps1", "psm1", "bat", "cmd", "vbs", "ahk", "applescript",
                  "toml", "properties", "plist", "strings", "xcconfig", "entitlements", "mk", "cmake", "make", "dockerfile",
                  "diff", "patch", "rst", "adoc", "org", "tex", "bib", "sty", "cls", "vcf", "ics", "env", "pem", "crt", "cer", "csr", "pub",
                  "ovpn", "ppk", "reg", "inf", "nfo", "asm", "s", "v", "sv", "vhd", "vhdl", "f90", "jl", "nim", "zig", "hs", "ex", "exs",
                  "erl", "clj", "elm", "graphql", "proto", "tf", "hcl", "nix"] { m[e] = .text }
        for e in ["mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "ogg", "oga", "opus", "amr", "awb", "3ga", "wma", "caf", "m4b", "m4r",
                  "mka", "weba", "mid", "midi", "ape", "wv", "au", "snd", "ac3", "dts"] { m[e] = .audio }
        for e in ["zip", "zipx", "rar", "7z", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "zst", "lz", "lzma", "z", "cab", "iso",
                  "img", "arj", "lzh", "jar", "war"] { m[e] = .archive }
        for e in ["dmg", "pkg", "mpkg", "exe", "msi", "msp", "msix", "msixbundle", "appx", "apk", "xapk", "apks", "aab", "ipa", "deb", "rpm",
                  "appimage", "snap"] { m[e] = .installer }
        for e in ["ttf", "otf", "woff", "woff2", "ttc", "fon", "eot", "bin", "dat", "torrent", "dmp", "hdmp", "mdmp", "ips", "crash", "evtx", "etl",
                  "gdoc", "gsheet", "gslides", "gform", "gmap", "gdraw", "gsite", "gjam", "pyc", "pyo", "o", "obj", "class", "tsbuildinfo", "pdb",
                  "lnk", "url", "webloc", "website", "sys", "db", "sqlite", "sqlite3", "kdbx", "kdb", "1pux", "opvault", "p12", "pfx", "jks",
                  "keystore", "mobileprovision", "crypt12", "crypt14", "crypt15", "dll", "so", "dylib", "a", "lib", "chk", "tmp", "temp",
                  "crdownload", "part", "partial", "download", "opdownload", "swp", "swo", "bak", "old"] { m[e] = .other }
        return m
    }()

    /// File names without a useful extension that are known text.
    static let textNames: Set<String> = ["makefile", "dockerfile", "readme", "license", "licence", "copying", "authors", "changelog",
                                         "podfile", "gemfile", "procfile", "rakefile", "vagrantfile", "brewfile", "jenkinsfile",
                                         ".gitignore", ".gitattributes", ".gitmodules", ".editorconfig", ".npmrc", ".nvmrc", ".prettierrc",
                                         ".eslintrc", ".babelrc", ".bashrc", ".zshrc", ".profile", ".bash_profile", ".zprofile", ".vimrc",
                                         ".env", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa", "known_hosts", "authorized_keys", "config",
                                         "credentials", ".netrc", ".pgpass"]

    /// Kind from the name alone (no reads). `Sniffer.resolve` corrects it from the content during the scan.
    public static func of(_ url: URL) -> MediaKind {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        if name.hasPrefix("._") { return .other }               // AppleDouble metadata, whatever the name says
        if lower.hasPrefix(".env") { return .text }
        if textNames.contains(lower) { return .text }
        let ext = url.pathExtension.lowercased()
        if let k = byExtension[ext] { return k }
        if ext.isEmpty { return .other }
        if let t = UTType(filenameExtension: ext) {
            if t.conforms(to: .image) { return .photo }
            if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
            if t.conforms(to: .audio) { return .audio }
            if t.conforms(to: .pdf) || t.conforms(to: .rtf) { return .document }
            if t.conforms(to: .spreadsheet) { return .spreadsheet }
            if t.conforms(to: .presentation) { return .presentation }
            if t.conforms(to: .text) || t.conforms(to: .sourceCode) { return .text }
            // UTType's "archive" includes MacBinary .bin and other oddities: only well-known archives count (map above).
        }
        return .other
    }

    /// True when the extension is one we know (so enumeration doesn't need to sniff it).
    public static func knows(_ ext: String) -> Bool { byExtension[ext] != nil }
}

public enum FileReader {
    static let excerptLength = 2_000

    /// Reads title, author, page count, text, archive contents or audio tags, depending on the kind.
    public static func read(_ url: URL, kind: MediaKind) async -> (FileContent, Date?, [String]) {
        let r = await readFull(url, kind: kind, ext: url.pathExtension.lowercased())
        return (r.content, r.created, r.errors)
    }

    public struct ReadResult: Sendable {
        public var content = FileContent()
        public var created: Date?
        public var errors: [String] = []
        /// All text read (up to ~60,000 characters), for on-device recognisers; `content.excerpt` keeps only the start.
        public var fullText: String?
    }

    /// `ext` is the format to read the file as (the sniffed one when the name is wrong or missing).
    public static func readFull(_ url: URL, kind: MediaKind, ext: String) async -> ReadResult {
        var res = ReadResult()
        var c = FileContent(), errors: [String] = []
        var date: Date?
        var text: String?
        let zipExts: Set<String> = ["docx", "docm", "dotx", "xlsx", "xlsm", "pptx", "ppsx", "zip", "epub", "odt", "ods", "odp"]
        if zipExts.contains(ext), !isZip(url) { errors.append("damaged or not really a .\(ext) file (not a ZIP container)") }
        else {
            switch kind {
            case .document where ext == "pdf":
                guard let doc = PDFDocument(url: url) else { errors.append("could not open PDF"); break }
                if doc.isLocked {
                    // Password-protected: no text without the password (bank and tax statements, usually).
                    c.locked = true; c.encrypted = true; c.scanned = false; c.pages = doc.pageCount
                    break
                }
                c.pages = doc.pageCount
                c.encrypted = doc.isEncrypted ? true : nil
                let a = doc.documentAttributes ?? [:]
                c.title = (a[PDFDocumentAttribute.titleAttribute] as? String).flatMap(nonEmpty)
                c.author = (a[PDFDocumentAttribute.authorAttribute] as? String).flatMap(nonEmpty)
                c.app = (a[PDFDocumentAttribute.creatorAttribute] as? String).flatMap(nonEmpty)
                date = a[PDFDocumentAttribute.creationDateAttribute] as? Date
                var t = ""
                for i in 0..<min(doc.pageCount, 6) {
                    if Task.isCancelled { break }
                    t += (doc.page(at: i)?.string ?? "") + "\n"; if t.count > 20_000 { break }
                }
                text = t
                c.scanned = doc.pageCount > 0 && t.trimmingCharacters(in: .whitespacesAndNewlines).count < 20
            case .document where ["docx", "docm", "dotx"].contains(ext):
                text = ooxmlText(url, parts: ["word/document.xml"])
                if text == nil { errors.append("could not read Word document text") }
                (c.title, c.author, date) = ooxmlCore(url)
            case .document where ["doc", "rtf", "rtfd", "odt", "wpd"].contains(ext):
                if let s = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) { text = s.string }
                else { errors.append("could not read document text") }
            case .document where ["eml", "emlx", "mbox"].contains(ext):
                text = readText(url)
                if let t = text, let subj = t.range(of: #"(?m)^Subject: *(.+)$"#, options: .regularExpression) {
                    c.title = nonEmpty(String(t[subj]).replacingOccurrences(of: "Subject:", with: ""))
                }
            case .spreadsheet where ["xlsx", "xlsm"].contains(ext):
                text = ooxmlText(url, parts: ["xl/sharedStrings.xml"])
                let entries = zipEntries(url)
                if text == nil {
                    let sheets = entries.filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }
                    if !sheets.isEmpty {
                        // Numeric/formula/inline-string workbook without a sharedStrings table is still a real spreadsheet.
                        let inline = ooxmlText(url, parts: Array(sheets.prefix(3)))
                        text = inline
                        c.pages = sheets.count
                    } else if entries.isEmpty {
                        errors.append("could not read Excel workbook")
                    }
                }
                (c.title, c.author, date) = ooxmlCore(url)
            case .spreadsheet where ["csv", "tsv"].contains(ext):
                text = readText(url)
            case .presentation where ["pptx", "ppsx"].contains(ext):
                let slides = zipEntries(url).filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
                if slides.isEmpty { errors.append("could not read PowerPoint slides") }
                c.pages = slides.count
                text = ooxmlText(url, parts: slides.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.prefix(15).map { $0 })
                (c.title, c.author, date) = ooxmlCore(url)
            case .text:
                text = readText(url)
            case .audio:
                let asset = AVURLAsset(url: url)
                for item in (try? await asset.load(.commonMetadata)) ?? [] {
                    guard let key = item.commonKey, let v = try? await item.load(.stringValue) else { continue }
                    switch key {
                    case .commonKeyTitle: c.title = nonEmpty(v)
                    case .commonKeyArtist: c.artist = nonEmpty(v)
                    case .commonKeyAlbumName: c.album = nonEmpty(v)
                    case .commonKeyCreationDate: date = ISO8601DateFormatter().date(from: v)
                    default: break
                    }
                }
            case .archive where ext == "zip" || ext == "jar":
                if Task.isCancelled { break }
                let names = zipEntries(url).filter { !$0.hasSuffix("/") && !$0.hasPrefix("__MACOSX") }
                if names.isEmpty { errors.append("could not list ZIP contents (damaged or password-protected)") }
                c.entries = names.count
                c.entryNames = Array(names.prefix(12))
            default:
                break
            }
        }
        if let t = text {
            let clean = t.replacingOccurrences(of: "\u{0}", with: "")
                .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            if !clean.isEmpty || (ext != "xlsx" && ext != "xlsm" && ext != "svg") {
                c.words = clean.count
            }
            let joined = clean.joined(separator: " ")
            c.excerpt = joined.isEmpty ? nil : String(joined.prefix(excerptLength))
            if c.title == nil, kind != .text, let first = t.split(separator: "\n").first(where: { $0.trimmingCharacters(in: .whitespaces).count > 3 }) {
                c.title = String(first.trimmingCharacters(in: .whitespaces).prefix(90))
            }
            res.fullText = String(t.prefix(60_000))
        }
        res.content = c; res.created = date; res.errors = errors
        return res
    }

    static func isZip(_ url: URL) -> Bool {
        guard let h = Sniffer.header(url, count: 4), h.count == 4 else { return false }
        return h.starts(with: [0x50, 0x4B, 0x03, 0x04]) || h.starts(with: [0x50, 0x4B, 0x05, 0x06]) || h.starts(with: [0x50, 0x4B, 0x07, 0x08])
    }

    /// Page/first-slide preview from Quick Look (what Finder shows), for Gemini and the app.
    /// Quick Look can hang on some files (malformed or unusual Office documents), so give up after `timeout` seconds.
    public static func preview(_ url: URL, maxPixel: Int, timeout: Double = 8) async -> CGImage? {
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: maxPixel, height: maxPixel), scale: 1,
                                               representationTypes: .thumbnail)
        let once = Once()
        return await withCheckedContinuation { (cont: CheckedContinuation<CGImage?, Never>) in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
                if once.claim() { cont.resume(returning: rep?.cgImage) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.claim() { QLThumbnailGenerator.shared.cancel(req); cont.resume(returning: nil) }
            }
        }
    }

    final class Once: @unchecked Sendable {
        private let lock = NSLock(); private var done = false
        func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    static func nonEmpty(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t
    }

    static func readText(_ url: URL, limit: Int = 64_000) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let d = (try? h.read(upToCount: limit)) ?? Data()
        // UTF-8 cut mid-character, UTF-16 with/without BOM and Windows-1252 are all handled; binary → nil.
        return TextDecoding.decode(d, allowTruncated: true)
    }

    /// Runs /usr/bin/unzip (always present on macOS) and returns stdout, bounded in bytes and wall time
    /// so password-protected or zip-bomb archives can never hang or OOM the process.
    static func unzip(_ args: [String], maxBytes: Int = 8 << 20, timeout: TimeInterval = 15) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        // -P "" avoids prompting on /dev/tty if an archive is encrypted.
        let finalArgs = args.first == "-Z1" ? args : ["-P", ""] + args
        p.arguments = finalArgs
        let out = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { if p.isRunning { p.terminate() } }
        timer.resume()
        defer { timer.cancel() }
        var data = Data()
        let reader = out.fileHandleForReading
        while data.count < maxBytes {
            guard let chunk = try? reader.read(upToCount: min(65_536, maxBytes - data.count)), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        if data.count >= maxBytes, p.isRunning { p.terminate() }
        try? reader.close()
        p.waitUntilExit()
        return p.terminationStatus == 0 || !data.isEmpty ? data : nil
    }

    static func zipEntries(_ url: URL) -> [String] {
        guard let d = unzip(["-Z1", url.path]), let s = String(data: d, encoding: .utf8) else { return [] }
        return s.split(separator: "\n").map(String.init)
    }

    /// Visible text of Office Open XML parts (paragraph breaks kept).
    static func ooxmlText(_ url: URL, parts: [String]) -> String? {
        guard !parts.isEmpty, let d = unzip(["-p", url.path] + parts), var s = String(data: d, encoding: .utf8) else { return nil }
        s = s.replacingOccurrences(of: "</w:p>", with: "\n").replacingOccurrences(of: "</a:p>", with: "\n")
            .replacingOccurrences(of: "</si>", with: "\n")
            .replacingOccurrences(of: "</row>", with: "\n")
            .replacingOccurrences(of: "</c>", with: " ")
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (e, c) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'")] { s = s.replacingOccurrences(of: e, with: c) }
        return s
    }

    /// docProps/core.xml: title, creator, created.
    static func ooxmlCore(_ url: URL) -> (String?, String?, Date?) {
        guard let d = unzip(["-p", url.path, "docProps/core.xml"]), let s = String(data: d, encoding: .utf8) else { return (nil, nil, nil) }
        func tag(_ t: String) -> String? {
            guard let r = s.range(of: "<\(t)[^>]*>([^<]*)</\(t)>", options: .regularExpression) else { return nil }
            return nonEmpty(String(s[r]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
        }
        return (tag("dc:title"), tag("dc:creator"), tag("dcterms:created").flatMap { ISO8601DateFormatter().date(from: $0) })
    }
}
