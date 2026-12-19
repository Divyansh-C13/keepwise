import Foundation

/// What a file's first bytes say it is, regardless of its name.
public struct Sniffed: Sendable, Equatable {
    /// Short format id: "jpeg", "png", "pdf", "zip", "docx", "cfb", "pe", "pem-private", "text"…
    public var format: String
    /// The extension a file of this format normally has.
    public var ext: String
    public var kind: MediaKind
    /// Container family used to compare with the extension ("zip", "cfb", "ftyp", "riff", "text"…), or the format itself.
    public var family: String
    /// Secrets recognisable from content alone (private keys, password databases, contact cards).
    public var sensitive = false
}

/// Content sniffing from the first bytes (no external tools except `unzip -Z1` to tell OOXML/ODF/EPUB/iWork zips apart).
public enum Sniffer {
    /// Reads up to `count` bytes. Never follows into a download: callers must check `CloudPlaceholder` first.
    public static func header(_ url: URL, count: Int = 512) -> Data? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        return try? h.read(upToCount: count)
    }

    /// Extensions whose content is a ZIP container (a ZIP signature is expected, not a contradiction).
    static let zipExts: Set<String> = ["zip", "docx", "docm", "dotx", "xlsx", "xlsm", "xltx", "pptx", "ppsx", "potx", "odt", "ods", "odp",
                                       "odg", "epub", "jar", "apk", "xapk", "apks", "aab", "ipa", "cbz", "kmz", "xpi", "crx", "pages",
                                       "numbers", "key", "vsdx", "nupkg", "whl", "war", "ear", "3mf", "sketch", "xd", "mtz", "zipx", "oxps", "xps"]
    static let cfbExts: Set<String> = ["doc", "dot", "xls", "xlt", "ppt", "pps", "pot", "msg", "msi", "msp", "vsd", "pub", "db", "wps", "mpp", "max"]
    static let ftypExts: Set<String> = ["mp4", "m4v", "mov", "3gp", "3g2", "heic", "heif", "heics", "avif", "m4a", "m4b", "m4p", "m4r", "cr3", "qt", "f4v", "mj2", "jp2", "jxl"]

    /// Family an extension implies, when it implies a binary signature we can check.
    static func expectedFamily(_ ext: String) -> String? {
        if zipExts.contains(ext) { return "zip" }
        if cfbExts.contains(ext) { return "cfb" }
        if ftypExts.contains(ext) { return "ftyp" }
        switch ext {
        case "jpg", "jpeg", "jpe", "jfif": return "jpeg"
        case "png": return "png"
        case "gif": return "gif"
        case "webp", "wav", "avi": return "riff"
        case "pdf": return "pdf"
        case "rtf": return "rtf"
        case "mp3": return "mp3"
        case "ogg", "opus", "oga", "ogv": return "ogg"
        case "flac": return "flac"
        case "amr": return "amr"
        case "mkv", "webm", "mka": return "ebml"
        case "7z": return "7z"
        case "rar": return "rar"
        case "gz", "tgz": return "gzip"
        case "xz", "txz": return "xz"
        case "bz2", "tbz", "tbz2": return "bzip2"
        case "exe", "dll", "scr", "sys": return "pe"
        case "sqlite", "sqlite3": return "sqlite"
        case "kdbx": return "keepass"
        case "ppk": return "putty"
        case "tif", "tiff", "dng", "nef", "arw", "cr2", "orf", "rw2", "pef", "srw", "nrw": return "tiff"
        case "psd": return "psd"
        case "txt", "csv", "tsv", "md", "json", "xml", "html", "htm", "log", "srt", "vtt", "yaml", "yml": return "text"
        default: return nil
        }
    }

    /// Recognises the format from the header bytes (`data` should be the first ≥512 bytes when available).
    public static func sniff(_ data: Data, url: URL? = nil) -> Sniffed? {
        let b = [UInt8](data.prefix(1024))
        guard b.count >= 2 else { return nil }
        func at(_ off: Int, _ s: [UInt8]) -> Bool { b.count >= off + s.count && Array(b[off..<off + s.count]) == s }
        func str(_ off: Int, _ s: String) -> Bool { at(off, Array(s.utf8)) }
        func S(_ f: String, _ e: String, _ k: MediaKind, family: String? = nil, sensitive: Bool = false) -> Sniffed {
            Sniffed(format: f, ext: e, kind: k, family: family ?? f, sensitive: sensitive)
        }

        if at(0, [0xFF, 0xD8, 0xFF]) { return S("jpeg", "jpg", .photo) }
        if at(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return S("png", "png", .photo) }
        if str(0, "GIF87a") || str(0, "GIF89a") { return S("gif", "gif", .photo) }
        if str(0, "RIFF"), b.count >= 12 {
            if str(8, "WEBP") { return S("webp", "webp", .photo, family: "riff") }
            if str(8, "WAVE") { return S("wav", "wav", .audio, family: "riff") }
            if str(8, "AVI ") { return S("avi", "avi", .video, family: "riff") }
        }
        if b.count >= 12, str(4, "ftyp") {
            let brand = String(bytes: b[8..<12], encoding: .ascii) ?? ""
            switch brand {
            case "heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs", "mif1", "msf1": return S("heic", "heic", .photo, family: "ftyp")
            case "avif", "avis": return S("avif", "avif", .photo, family: "ftyp")
            case "crx ": return S("cr3", "cr3", .photo, family: "ftyp")
            case "M4A ", "M4B ", "M4P ", "F4A ": return S("m4a", "m4a", .audio, family: "ftyp")
            case "qt  ": return S("mov", "mov", .video, family: "ftyp")
            case "jp2 ", "jpx ": return S("jp2", "jp2", .photo, family: "ftyp")
            default:
                if brand.hasPrefix("3gp") || brand.hasPrefix("3g2") { return S("3gp", "3gp", .video, family: "ftyp") }
                return S("mp4", "mp4", .video, family: "ftyp")
            }
        }
        if at(0, [0x00, 0x00, 0x00, 0x0C, 0x4A, 0x58, 0x4C, 0x20]) || at(0, [0xFF, 0x0A]) && (url?.pathExtension.lowercased() == "jxl") {
            return S("jxl", "jxl", .photo)
        }
        if let pdf = "%PDF-".data(using: .ascii), data.prefix(16).range(of: pdf) != nil { return S("pdf", "pdf", .document) }
        if str(0, "{\\rtf") { return S("rtf", "rtf", .document) }
        if str(0, "%!PS") { return S("ps", "ps", .document) }
        if str(0, "AT&TFORM") { return S("djvu", "djvu", .document) }
        if str(0, "ITSF") { return S("chm", "chm", .document) }
        if str(0, "!BDN") { return S("pst", "pst", .document) }
        if at(0, [0x50, 0x4B, 0x03, 0x04]) || at(0, [0x50, 0x4B, 0x05, 0x06]) || at(0, [0x50, 0x4B, 0x07, 0x08]) {
            return S("zip", "zip", .archive, family: "zip")
        }
        if at(0, [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) { return S("cfb", "doc", .document, family: "cfb") }
        // UTF-16 BOMs (FF FE / FE FF) must be handled as text before checking MP3 frame sync (0xFF 0xE0...).
        let isUTF16BOM = (b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF)
        if !isUTF16BOM, str(0, "ID3"), b.count >= 10, b[3] <= 4, b[4] == 0,
           b[6] < 0x80, b[7] < 0x80, b[8] < 0x80, b[9] < 0x80 { return S("mp3", "mp3", .audio) }
        if !isUTF16BOM, b[0] == 0xFF, (b[1] & 0xE0) == 0xE0, b[1] != 0xFF, (b[1] & 0x06) != 0, b.count > 2, (b[2] & 0xF0) != 0xF0 {
            // MPEG audio frame sync with a valid layer and bitrate.
            return S("mp3", "mp3", .audio)
        }
        if str(0, "OggS") {
            if data.range(of: Data("OpusHead".utf8)) != nil { return S("opus", "opus", .audio, family: "ogg") }
            if data.range(of: Data("theora".utf8)) != nil { return S("ogv", "ogv", .video, family: "ogg") }
            return S("ogg", "ogg", .audio, family: "ogg")
        }
        if str(0, "#!AMR") { return S("amr", "amr", .audio) }
        if str(0, "fLaC") { return S("flac", "flac", .audio) }
        if str(0, "FORM"), b.count >= 12, str(8, "AIFF") || str(8, "AIFC") { return S("aiff", "aiff", .audio) }
        if at(0, [0x1A, 0x45, 0xDF, 0xA3]) {
            if data.range(of: Data("webm".utf8)) != nil { return S("webm", "webm", .video, family: "ebml") }
            return S("mkv", "mkv", .video, family: "ebml")
        }
        if at(0, [0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11]) { return S("asf", "wmv", .video) }
        if str(0, "FLV"), b.count >= 9, b[3] == 1, (b[4] & 0xFA) == 0, b[5] == 0, b[6] == 0, b[7] == 0, b[8] == 9 { return S("flv", "flv", .video) }
        if at(0, [0x00, 0x00, 0x01, 0xBA]) || at(0, [0x00, 0x00, 0x01, 0xB3]) { return S("mpeg", "mpg", .video) }
        if at(0, [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return S("7z", "7z", .archive) }
        if str(0, "Rar!\u{1A}\u{07}") { return S("rar", "rar", .archive) }
        if at(0, [0x1F, 0x8B]) { return S("gzip", "gz", .archive) }
        if at(0, [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return S("xz", "xz", .archive) }
        if str(0, "BZh"), b.count > 3, (0x31...0x39).contains(b[3]) { return S("bzip2", "bz2", .archive) }
        if at(0, [0x28, 0xB5, 0x2F, 0xFD]) { return S("zstd", "zst", .archive) }
        if str(0, "MSCF"), b.count >= 8, b[4] == 0, b[5] == 0, b[6] == 0, b[7] == 0 { return S("cab", "cab", .archive) }
        if b.count >= 262, str(257, "ustar") { return S("tar", "tar", .archive) }
        if str(0, "xar!") { return S("xar", "pkg", .installer) }
        if str(0, "MZ"), b.count >= 64 {
            let peOff = Int(b[60]) | (Int(b[61]) << 8) | (Int(b[62]) << 16) | (Int(b[63]) << 24)
            let hasPE = peOff >= 64 && peOff + 4 <= b.count && str(peOff, "PE\u{0}\u{0}")
            if hasPE || (b.prefix(64).contains(0) && peOff >= 64 && peOff < 4096) { return S("pe", "exe", .installer) }
        }
        if at(0, [0x7F, 0x45, 0x4C, 0x46]) { return S("elf", "", .other) }
        if at(0, [0xCA, 0xFE, 0xBA, 0xBE]), b.count >= 8 {
            // Java class files share Mach-O fat magic; class major version ≥ 45, fat arch counts are tiny.
            let n = Int(b[4]) << 24 | Int(b[5]) << 16 | Int(b[6]) << 8 | Int(b[7])
            return n < 30 ? S("macho", "", .other) : S("class", "class", .other)
        }
        if at(0, [0xFE, 0xED, 0xFA, 0xCE]) || at(0, [0xFE, 0xED, 0xFA, 0xCF]) || at(0, [0xCE, 0xFA, 0xED, 0xFE]) || at(0, [0xCF, 0xFA, 0xED, 0xFE]) {
            return S("macho", "", .other)
        }
        if str(0, "dex\n") { return S("dex", "dex", .other) }
        if str(0, "SQLite format 3\u{0}") { return S("sqlite", "sqlite", .other) }
        if at(0, [0x03, 0xD9, 0xA2, 0x9A]) { return S("keepass", "kdbx", .other, sensitive: true) }
        if str(0, "PuTTY-User-Key-File") { return S("putty", "ppk", .other, sensitive: true) }
        if str(0, "-----BEGIN") {
            var body = String(decoding: data.prefix(65_536), as: UTF8.self)
            if let url, !body.contains("PRIVATE KEY"),
               let h = try? FileHandle(forReadingFrom: url) {
                defer { try? h.close() }
                if let more = try? h.read(upToCount: 65_536) { body = String(decoding: more, as: UTF8.self) }
            }
            if body.contains("PRIVATE KEY") || body.contains("PGP PRIVATE") || body.contains("OPENSSH") || body.contains("ENCRYPTED") {
                return S("pem-private", "pem", .text, family: "pem", sensitive: true)
            }
            return S("pem", "pem", .text, family: "pem")
        }
        if at(0, [0x49, 0x49, 0x2A, 0x00]) || at(0, [0x4D, 0x4D, 0x00, 0x2A]) { return S("tiff", "tif", .photo) }
        if str(0, "8BPS") { return S("psd", "psd", .photo) }
        if str(0, "BM"), b.count >= 26, b[14] >= 12, b[14] <= 124, b[6] == 0, b[7] == 0 { return S("bmp", "bmp", .photo) }
        if str(0, "wOFF") || str(0, "wOF2") || str(0, "ttcf") || (str(0, "OTTO") && b.count >= 12 && b[4] == 0 && b[5] > 0 && b[5] < 64) { return S("font", "ttf", .other) }
        if str(0, "d8:announce") || str(0, "d13:announce") { return S("torrent", "torrent", .other) }
        if str(0, "bplist0") { return S("bplist", "plist", .text, family: "plist") }

        // Text-like formats.
        if let text = TextDecoding.decode(Data(b), allowTruncated: true) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = t.prefix(200).lowercased()
            if lower.hasPrefix("begin:vcard") { return S("vcard", "vcf", .text, family: "text", sensitive: true) }
            if lower.hasPrefix("begin:vcalendar") { return S("ics", "ics", .text, family: "text") }
            if lower.hasPrefix("<!doctype html") || lower.hasPrefix("<html") { return S("html", "html", .text, family: "text") }
            if lower.hasPrefix("<?xml") || lower.hasPrefix("<") && lower.contains(">") { return S("xml", "xml", .text, family: "text") }
            if lower.hasPrefix("{") || lower.hasPrefix("[") { return S("json", "json", .text, family: "text") }
            for h in ["received:", "return-path:", "mime-version:", "delivered-to:", "x-mozilla-status"] where lower.hasPrefix(h) {
                return S("eml", "eml", .document, family: "text")
            }
            if lower.hasPrefix("from ") && lower.contains("\n") && t.range(of: #"^From \S+ .*\d{4}"#, options: .regularExpression) != nil {
                return S("mbox", "mbox", .document, family: "text")
            }
            return S("text", "txt", .text, family: "text")
        }
        return nil
    }

    /// For ZIP files whose extension doesn't say what they are: Office Open XML, OpenDocument, EPUB, iWork, APK, JAR.
    public static func refineZip(_ url: URL) -> Sniffed? {
        let names = FileReader.zipEntries(url)
        guard !names.isEmpty else { return nil }
        let set = Set(names)
        func S(_ f: String, _ e: String, _ k: MediaKind) -> Sniffed { Sniffed(format: f, ext: e, kind: k, family: "zip") }
        if set.contains("[Content_Types].xml") {
            if names.contains(where: { $0.hasPrefix("word/") }) { return S("docx", "docx", .document) }
            if names.contains(where: { $0.hasPrefix("xl/") }) { return S("xlsx", "xlsx", .spreadsheet) }
            if names.contains(where: { $0.hasPrefix("ppt/") }) { return S("pptx", "pptx", .presentation) }
        }
        if set.contains("mimetype"), let d = FileReader.unzip(["-p", url.path, "mimetype"]), let m = String(data: d, encoding: .utf8) {
            if m.contains("epub") { return S("epub", "epub", .document) }
            if m.contains("opendocument.text") { return S("odt", "odt", .document) }
            if m.contains("opendocument.spreadsheet") { return S("ods", "ods", .spreadsheet) }
            if m.contains("opendocument.presentation") { return S("odp", "odp", .presentation) }
        }
        if set.contains("Index/Document.iwa") || names.contains(where: { $0.hasPrefix("Index/") && $0.hasSuffix(".iwa") }) {
            if names.contains(where: { $0.hasPrefix("Index/Slide") }) { return S("key", "key", .presentation) }
            if names.contains(where: { $0.contains("CalculationEngine") }) { return S("numbers", "numbers", .spreadsheet) }
            return S("pages", "pages", .document)
        }
        if set.contains("AndroidManifest.xml") { return S("apk", "apk", .installer) }
        if set.contains("META-INF/MANIFEST.MF") { return S("jar", "jar", .archive) }
        if names.contains(where: { $0.hasPrefix("Payload/") && $0.contains(".app/") }) { return S("ipa", "ipa", .installer) }
        return nil
    }

    /// For OLE2 compound files: which Office (or Outlook) format, from the UTF-16 stream names in the directory.
    public static func refineCFB(_ url: URL) -> Sniffed? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 1 << 20) else { return nil }
        func has(_ s: String) -> Bool { d.range(of: s.data(using: .utf16LittleEndian)!) != nil }
        func S(_ f: String, _ e: String, _ k: MediaKind) -> Sniffed { Sniffed(format: f, ext: e, kind: k, family: "cfb") }
        if has("WordDocument") { return S("doc", "doc", .document) }
        if has("Workbook") || has("Book") { return S("xls", "xls", .spreadsheet) }
        if has("PowerPoint Document") { return S("ppt", "ppt", .presentation) }
        if has("__substg1.0_") { return S("msg", "msg", .document) }
        if has("Thumbnail Cache") || has("Catalog") { return S("thumbsdb", "db", .other) }
        return nil
    }

    public struct Resolution: Sendable {
        public var kind: MediaKind
        /// Extension to read the file as (the sniffed one when the name is wrong or missing).
        public var readExt: String
        public var sniffed: Sniffed?
        /// Set when the name and the content disagree.
        public var mismatch: String?
    }

    /// Kind from the name, corrected by the content when the extension is missing, unknown or wrong.
    public static func resolve(_ url: URL, header: Data?) -> Resolution {
        let ext = url.pathExtension.lowercased()
        let byName = MediaKind.of(url)
        guard let header, !header.isEmpty, var s = sniff(header, url: url) else {
            return Resolution(kind: byName, readExt: ext, sniffed: nil, mismatch: nil)
        }
        if s.family == "zip", !zipExts.contains(ext) || ext == "key", let z = refineZip(url) { s = z }
        if s.family == "cfb", !cfbExts.contains(ext), let c = refineCFB(url) { s = c }
        func keep(_ k: MediaKind, _ e: String, _ m: String? = nil) -> Resolution { Resolution(kind: k, readExt: e, sniffed: s, mismatch: m) }
        // .key: Keynote (zip or package) or a private key / licence text.
        if ext == "key" {
            if s.family == "zip" { return keep(.presentation, "key") }
            return keep(s.kind == .other ? .other : .text, s.ext.isEmpty ? "key" : s.ext)
        }
        let unknownName = ext.isEmpty || (MediaKind.byExtension[ext] == nil && byName == .other)
            || ["chk", "bin", "dat", "tmp", "file", "000", "001", "dms", "unknown"].contains(ext)
        if unknownName { return keep(s.kind, s.ext) }
        guard let expected = expectedFamily(ext), expected != s.family else { return keep(byName, ext) }
        if expected == "text" && ["pem", "plist"].contains(s.family) { return keep(byName, ext) }
        if expected == "cfb", ext == "db", s.family == "sqlite" { return keep(.other, "sqlite") }
        // A JPEG named .png, an MP4 named .3gp and the like: same kind, just another encoding.
        if s.kind == byName { return keep(byName, s.ext) }
        // Generic "text" sniffed under a binary name: only trust it when the bytes really are text.
        return keep(s.kind, s.ext, "content is \(s.format.uppercased()), not .\(ext)")
    }
}

/// Text decoding that copes with what Windows and phones write: UTF-8 (BOM or not, cut mid-character),
/// UTF-16 with or without BOM, Windows-1252.
public enum TextDecoding {
    /// Nil when the bytes look binary.
    public static func decode(_ data: Data, allowTruncated: Bool = true) -> String? {
        if data.isEmpty { return "" }
        let b = [UInt8](data)
        if b.count >= 2, (b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF) {
            let enc: String.Encoding = b[0] == 0xFF ? .utf16LittleEndian : .utf16BigEndian
            var body = Data(b[2...]); if body.count % 2 == 1 { body.removeLast() }
            return String(data: body, encoding: enc)
        }
        // UTF-16 without BOM: NULs in every other byte of mostly-ASCII text.
        let sample = b.prefix(512)
        if sample.count >= 4 {
            var evenZero = 0, oddZero = 0
            for (i, x) in sample.enumerated() where x == 0 { if i % 2 == 0 { evenZero += 1 } else { oddZero += 1 } }
            let half = sample.count / 2
            if oddZero > half * 6 / 10 && evenZero == 0 || evenZero > half * 6 / 10 && oddZero == 0 {
                var body = data; if body.count % 2 == 1 { body.removeLast() }
                return String(data: body, encoding: oddZero > 0 ? .utf16LittleEndian : .utf16BigEndian)
            }
        }
        if b.prefix(4096).contains(0) { return nil }
        let controls = b.prefix(4096).filter { $0 < 0x09 || ($0 > 0x0D && $0 < 0x20 && $0 != 0x1B) || $0 == 0x7F }.count
        if controls * 50 > min(b.count, 4096) { return nil }
        var u = b
        if u.count >= 3, u[0] == 0xEF, u[1] == 0xBB, u[2] == 0xBF { u.removeFirst(3) }
        if let s = String(bytes: u, encoding: .utf8) { return s }
        if allowTruncated {
            // Cut inside a multi-byte character: drop up to 3 trailing bytes.
            for cut in 1...3 where u.count > cut {
                if let s = String(bytes: u.dropLast(cut), encoding: .utf8) { return s }
            }
        }
        // Mostly-valid UTF-8 (a few bad bytes) is still UTF-8; otherwise a Windows code page.
        let lossy = String(decoding: u, as: UTF8.self)
        let bad = lossy.unicodeScalars.filter { $0 == "\u{FFFD}" }.count
        if bad * 50 < max(1, lossy.unicodeScalars.count) && u.contains(where: { $0 >= 0xC2 && $0 <= 0xF4 }) && bad < 8 { return lossy }
        if let s = String(bytes: u, encoding: .windowsCP1252) { return s }
        return String(bytes: u, encoding: .isoLatin1)
    }
}
