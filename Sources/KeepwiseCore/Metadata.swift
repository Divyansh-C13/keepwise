import Foundation
import ImageIO
import AVFoundation
import CryptoKit

public enum Hashing {
    /// Files up to this size get a full SHA-256 (the same ids older libraries have).
    public static let fullHashLimit: Int64 = 8 << 20
    /// Head/tail sample size for the quick content id of larger files.
    static let sample = 4 << 20

    /// Content id used to spot exact copies.
    /// - ≤ 8 MB: hex SHA-256 of the whole file (unchanged from earlier versions).
    /// - larger: "q:" + hex SHA-256(size as 8-byte little-endian ‖ first 4 MB ‖ last 4 MB). Reads 8 MB instead of the
    ///   whole file, which matters for big videos over SMB. Two "q:" ids can match for files that differ only in
    ///   the middle, so call `fullSHA256` before acting on such a match (LibraryActions does before moving).
    public static func sha256(of url: URL) throws -> String {
        let size = ((try FileManager.default.attributesOfItem(atPath: url.path))[.size] as? NSNumber)?.int64Value ?? 0
        if size <= fullHashLimit { return try full(url) }
        let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
        var hasher = SHA256()
        var le = UInt64(size).littleEndian
        withUnsafeBytes(of: &le) { hasher.update(bufferPointer: $0) }
        try autoreleasepool {
            guard let head = try h.read(upToCount: sample) else { return }
            hasher.update(data: head)
        }
        try h.seek(toOffset: UInt64(size) - UInt64(sample))
        try autoreleasepool {
            guard let tail = try h.read(upToCount: sample) else { return }
            hasher.update(data: tail)
        }
        return "q:" + hex(hasher.finalize())
    }

    /// Streaming SHA-256 of the whole file (never fully loaded into memory). Nil if it can't be read.
    public static func fullSHA256(_ url: URL) -> String? { try? full(url) }

    static func full(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
        var hasher = SHA256()
        while true {
            let more: Bool = try autoreleasepool {
                guard let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
                hasher.update(data: chunk); return true
            }
            if !more { break }
        }
        return hex(hasher.finalize())
    }

    static func hex(_ d: SHA256.Digest) -> String { d.map { String(format: "%02x", $0) }.joined() }
}

enum ExifDate {
    private static let lock = NSLock()
    static let formatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"; f.timeZone = .current; return f
    }()
    /// EXIF dates have no zone unless OffsetTimeOriginal is present.
    static func parse(_ s: String?, offset: String?) -> Date? {
        guard let s = s?.trimmed, !s.hasPrefix("0000") else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let offset = offset?.trimmed, let tz = TimeZone(iso8601Offset: offset) {
            let prev = formatter.timeZone
            formatter.timeZone = tz
            defer { formatter.timeZone = prev }
            return formatter.date(from: s)
        }
        return formatter.date(from: s)
    }
}

extension TimeZone {
    init?(iso8601Offset raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s == "Z" || s == "z" { self.init(secondsFromGMT: 0); return }
        let sign: Int = s.hasPrefix("-") ? -1 : 1
        let body = s.trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
        let h: Int, m: Int
        if body.contains(":") {
            let parts = body.split(separator: ":")
            guard parts.count == 2, let hh = Int(parts[0]), let mm = Int(parts[1]) else { return nil }
            (h, m) = (hh, mm)
        } else if body.count == 4, let hh = Int(body.prefix(2)), let mm = Int(body.suffix(2)) {
            (h, m) = (hh, mm)
        } else { return nil }
        self.init(secondsFromGMT: sign * (h * 3600 + m * 60))
    }
}

public enum ImageMetadata {
    public struct Result {
        public var width: Int?
        public var height: Int?
        public var camera = CameraInfo()
        public var gps: GPSInfo?
    }

    private static let rawExtensions: Set<String> = ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef", "srw"]

    public static func read(_ url: URL) -> Result {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return Result() }
        return readProperties(from: src)
    }

    /// Reads image metadata and builds a downscaled thumbnail from a single CGImageSource handle.
    public static func readAndThumbnail(_ url: URL, maxPixel: Int) -> (Result, CGImage?) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return (Result(), nil)
        }
        let meta = readProperties(from: src)
        let thumb = makeThumbnail(from: src, ext: url.pathExtension.lowercased(), maxPixel: maxPixel)
        return (meta, thumb)
    }

    private static func readProperties(from src: CGImageSource) -> Result {
        var r = Result()
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return r }
        r.width = props[kCGImagePropertyPixelWidth] as? Int
        r.height = props[kCGImagePropertyPixelHeight] as? Int
        r.camera.orientation = props[kCGImagePropertyOrientation] as? Int
        r.camera.colorProfile = props[kCGImagePropertyProfileName] as? String
        // Orientations 5-8 rotate 90°, so swap to displayed size.
        if let o = r.camera.orientation, (5...8).contains(o) { swap(&r.width, &r.height) }

        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exifAux = props[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
        r.camera.make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmed
        r.camera.model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmed
        r.camera.software = (tiff[kCGImagePropertyTIFFSoftware] as? String)?.trimmed
        r.camera.lens = ((exif[kCGImagePropertyExifLensModel] ?? exifAux[kCGImagePropertyExifAuxLensModel]) as? String)?.trimmed
        r.camera.iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first
        r.camera.fNumber = exif[kCGImagePropertyExifFNumber] as? Double
        r.camera.exposureTime = exif[kCGImagePropertyExifExposureTime] as? Double
        r.camera.focalLength = exif[kCGImagePropertyExifFocalLength] as? Double
        r.camera.userComment = (exif[kCGImagePropertyExifUserComment] as? String)?.trimmed
        r.camera.dateTaken = ExifDate.parse(
            (exif[kCGImagePropertyExifDateTimeOriginal] ?? exif[kCGImagePropertyExifDateTimeDigitized]) as? String,
            offset: (exif[kCGImagePropertyExifOffsetTimeOriginal] ?? exif[kCGImagePropertyExifOffsetTime]) as? String)
        r.camera.hasExif = r.camera.make != nil || r.camera.model != nil || r.camera.dateTaken != nil || r.camera.fNumber != nil

        if let g = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           var lat = g[kCGImagePropertyGPSLatitude] as? Double,
           var lon = g[kCGImagePropertyGPSLongitude] as? Double,
           lat.isFinite, lon.isFinite {
            if (g[kCGImagePropertyGPSLatitudeRef] as? String)?.uppercased() == "S" { lat = -abs(lat) }
            if (g[kCGImagePropertyGPSLongitudeRef] as? String)?.uppercased() == "W" { lon = -abs(lon) }
            var alt = g[kCGImagePropertyGPSAltitude] as? Double
            if let a = alt, (g[kCGImagePropertyGPSAltitudeRef] as? Int) == 1 { alt = -abs(a) }
            if (-90...90).contains(lat), (-180...180).contains(lon), !(lat == 0 && lon == 0) {
                r.gps = GPSInfo(latitude: lat, longitude: lon, altitude: alt, source: "exif")
            }
        }
        return r
    }

    /// Downscaled, orientation-corrected CGImage for Vision (fast even for 24 MP camera files).
    public static func thumbnail(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return makeThumbnail(from: src, ext: url.pathExtension.lowercased(), maxPixel: maxPixel)
    }

    private static func makeThumbnail(from src: CGImageSource, ext: String, maxPixel: Int) -> CGImage? {
        // RAW files usually embed a large JPEG preview; using it avoids slow full RAW demosaicing when large enough.
        if rawExtensions.contains(ext) {
            let fastOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let embedded = CGImageSourceCreateThumbnailAtIndex(src, 0, fastOpts as CFDictionary),
               max(embedded.width, embedded.height) >= min(maxPixel, 800) {
                return embedded
            }
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

public enum VideoMetadata {
    public struct Result {
        public var width: Int?
        public var height: Int?
        public var duration: Double?
        public var camera = CameraInfo()
        public var gps: GPSInfo?
        public var keyframe: CGImage?
    }

    public static func read(_ url: URL, keyframeMaxPixel: Int = 1024) async -> Result {
        var r = Result()
        let asset = AVURLAsset(url: url)
        if let d = try? await asset.load(.duration), d.isNumeric { r.duration = d.seconds }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (size, t) = try? await track.load(.naturalSize, .preferredTransform) {
            let s = size.applying(t)
            r.width = Int(abs(s.width).rounded()); r.height = Int(abs(s.height).rounded())
        }
        var items: [AVMetadataItem] = []
        if let common = try? await asset.load(.commonMetadata) { items += common }
        if let all = try? await asset.load(.metadata) { items += all }
        for item in items {
            let key = (item.identifier?.rawValue ?? "").lowercased()
            let str = try? await item.load(.stringValue)
            if key.contains("iso6709") || item.commonKey == .commonKeyLocation, let s = str, r.gps == nil {
                r.gps = parseISO6709(s)
            } else if key.contains("creationdate") || item.commonKey == .commonKeyCreationDate, r.camera.dateTaken == nil {
                if let d = try? await item.load(.dateValue) { r.camera.dateTaken = d }
                else if let s = str { r.camera.dateTaken = ISO8601DateFormatter().date(from: s) }
            } else if key.hasSuffix("make") || item.commonKey == .commonKeyMake { r.camera.make = r.camera.make ?? str?.trimmed }
            else if key.hasSuffix("model") || item.commonKey == .commonKeyModel { r.camera.model = r.camera.model ?? str?.trimmed }
            else if key.hasSuffix("software") || item.commonKey == .commonKeySoftware { r.camera.software = r.camera.software ?? str?.trimmed }
        }
        r.camera.hasExif = r.camera.make != nil || r.camera.dateTaken != nil
        // Keyframe: 1 s in (or the middle of very short clips) so we skip black first frames.
        guard !Task.isCancelled else { return r }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: keyframeMaxPixel, height: keyframeMaxPixel)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 1.0, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 1.0, preferredTimescale: 600)
        let targetSec = (r.duration.flatMap { $0.isFinite && $0 > 0 ? min(1.0, $0 / 2) : nil }) ?? 1.0
        let at = CMTime(seconds: targetSec, preferredTimescale: 600)
        r.keyframe = await withTaskCancellationHandler {
            try? await gen.image(at: at).image
        } onCancel: {
            gen.cancelAllCGImageGeneration()
        }
        return r
    }

    /// "+26.2389+073.0243+225.000/" (decimal degrees) or "+261420+0730127/" (DMS) → GPS.
    static func parseISO6709(_ s: String) -> GPSInfo? {
        let scanner = Scanner(string: s)
        guard var lat = scanner.scanDouble(), var lon = scanner.scanDouble(), lat.isFinite, lon.isFinite else { return nil }
        let alt = scanner.scanDouble()
        // Detect compact ISO 6709 DDMM.m / DDMMSS formats when values exceed degree ranges.
        func decodeDMS(_ v: Double, isLon: Bool) -> Double {
            let a = abs(v), sign = v < 0 ? -1.0 : 1.0
            let limit = isLon ? 180.0 : 90.0
            if a <= limit { return v }
            if a >= 10_000 { // DDMMSS(.s) or DDDMMSS(.s)
                let deg = floor(a / 10_000)
                let min = floor((a - deg * 10_000) / 100)
                let sec = a - deg * 10_000 - min * 100
                return sign * (deg + min / 60 + sec / 3600)
            } else { // DDMM(.m) or DDDMM(.m)
                let deg = floor(a / 100)
                let min = a - deg * 100
                return sign * (deg + min / 60)
            }
        }
        lat = decodeDMS(lat, isLon: false)
        lon = decodeDMS(lon, isLon: true)
        guard (-90...90).contains(lat), (-180...180).contains(lon), !(lat == 0 && lon == 0) else { return nil }
        return GPSInfo(latitude: lat, longitude: lon, altitude: alt, source: "quicktime")
    }
}

public enum TakeoutSidecar {
    /// Google Takeout's own JSON (photo sidecars, album metadata.json): metadata, not a file of yours.
    public static func isSidecar(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name.contains(".supplemental-metadata") || name == "metadata.json" || name == "print-subscriptions.json"
            || name == "shared_album_comments.json" || name == "user-generated-memory-titles.json" { return true }
        if CloudPlaceholder.isDataless(url) { return false }
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let head = String(data: (try? h.read(upToCount: 4096)) ?? Data(), encoding: .utf8) ?? ""
        return head.contains("\"photoTakenTime\"") || head.contains("\"googlePhotosOrigin\"") || head.contains("\"albumData\"")
    }

    /// Finds the Google Takeout sidecar of a photo or video:
    /// `name.ext.supplemental-metadata.json`, legacy `name.ext.json`, Google's truncated forms (it cuts the sidecar's
    /// name at ~46-51 characters: `long_name.jpg.supplemen.json`, `long_name.jp.json`), numbered copies
    /// (`name(1).ext` ↔ `name.ext.supplemental-metadata(1).json` / `name.ext(1).json`) and `name-edited.ext`.
    /// As a last resort a sidecar of another file with the same stem (live-photo `IMG_1.MOV` ↔ `IMG_1.HEIC…json`)
    /// is used, but only when exactly one such sidecar exists. Directory listings are cached per folder.
    public static func find(for url: URL) -> URL? {
        find(for: url, allowBorrowedCompanion: true)
    }

    /// Finds only a sidecar directly owned by `url` (never borrows a Live Photo companion's sidecar,
    /// so moving IMG_1.MOV alone won't steal IMG_1.HEIC's metadata).
    public static func findOwned(for url: URL) -> URL? {
        find(for: url, allowBorrowedCompanion: false)
    }

    private static func find(for url: URL, allowBorrowedCompanion: Bool) -> URL? {
        let dir = url.deletingLastPathComponent(), name = url.lastPathComponent
        let listing = DirectoryListingCache.shared.names(in: dir)
        func has(_ n: String) -> Bool { listing?.contains(n) ?? FileManager.default.fileExists(atPath: dir.appendingPathComponent(n).path) }
        if has("\(name).supplemental-metadata.json") { return dir.appendingPathComponent("\(name).supplemental-metadata.json") }
        let ext = url.pathExtension.lowercased()
        guard Keepwise.imageExtensions.contains(ext) || Keepwise.videoExtensions.contains(ext) else { return nil }
        if has("\(name).json") { return dir.appendingPathComponent("\(name).json") }
        guard let listing else { return nil }
        return match(name: name, in: listing, allowBorrowedCompanion: allowBorrowedCompanion).map { dir.appendingPathComponent($0) }
    }

    static let notSidecars: Set<String> = ["metadata.json", "print-subscriptions.json", "shared_album_comments.json",
                                           "user-generated-memory-titles.json"]
    static let fullSuffix = ".supplemental-metadata"

    /// Pure matching on a folder listing (testable without files).
    static func match(name: String, in listing: Set<String>, allowBorrowedCompanion: Bool = true) -> String? {
        // Split a trailing "(n)" off the media stem: "IMG_1(1).jpg" → ("IMG_1.jpg", 1).
        let normName = name.precomposedStringWithCanonicalMapping
        let ns = normName as NSString
        let ext = ns.pathExtension, stem = ns.deletingPathExtension
        var bases: [(orig: String, n: Int?)] = []
        func numbered(_ s: String) -> (String, Int?) {
            guard s.hasSuffix(")"), let open = s.lastIndex(of: "("), let n = Int(s[s.index(after: open)..<s.index(before: s.endIndex)])
            else { return (s, nil) }
            return (String(s[..<open]), n)
        }
        let (plainStem, n) = numbered(stem)
        let dotExt = ext.isEmpty ? "" : "." + ext
        bases.append((plainStem + dotExt, n))
        // When finding an owned sidecar to move, never fall back from `-edited` to the unedited file's sidecar.
        if allowBorrowedCompanion {
            for edited in ["-edited", "-bearbeitet", "-modifié", "-editado"] where plainStem.lowercased().hasSuffix(edited) {
                let unedited = String(plainStem.dropLast(edited.count))
                bases.append((unedited + dotExt, n))
                // Also handle "IMG_1(1)-edited.jpg" where (1) precedes "-edited".
                let (base2, n2) = numbered(unedited)
                if n == nil, let n2 { bases.append((base2 + dotExt, n2)) }
            }
        }
        // Candidate sidecars with their own "(k)" split off.
        let jsons: [(file: String, base: String, lowerBase: String, k: Int?)] = listing.compactMap { f in
            let nf = f.precomposedStringWithCanonicalMapping
            guard nf.lowercased().hasSuffix(".json"), !notSidecars.contains(nf.lowercased()), nf != normName else { return nil }
            let (b, k) = numbered(String(nf.dropLast(5)))
            // "x.jpg.supplemental-metadata(1)" carries the number before .json; "x.jpg(1)" inside the base.
            return (f, b, b.lowercased(), k)
        }
        for (orig, n) in bases {
            let target = orig + fullSuffix
            let lowerOrig = orig.lowercased(), lowerTarget = target.lowercased()
            let same = jsons.filter { $0.k == n }
            if let j = same.first(where: { $0.lowerBase == lowerTarget }) { return j.file }
            if let j = same.first(where: { $0.lowerBase == lowerOrig }) { return j.file }
            // Truncated by Google: the sidecar base is a long prefix of the full name.
            let cut = same.filter { $0.lowerBase.count >= 40 && $0.lowerBase.count < lowerTarget.count && lowerTarget.hasPrefix($0.lowerBase) }
            if cut.count == 1 { return cut[0].file }
        }
        guard allowBorrowedCompanion else { return nil }
        // Last resort: exactly one sidecar of a same-stem file (live photo pairs), shaped like "<stem>.<ext><suffix>"
        // where <suffix> is empty or a prefix of ".supplemental-metadata". Never for numbered copies.
        // A sidecar of another file of the same kind (IMG_1.png's for IMG_1.jpg) is never borrowed.
        guard n == nil, !plainStem.isEmpty else { return nil }
        func isVideo(_ e: String) -> Bool { Keepwise.videoExtensions.contains(e.lowercased()) }
        let lowerPrefix = plainStem.lowercased() + "."
        let other = jsons.filter { j in
            guard j.k == nil, j.lowerBase.hasPrefix(lowerPrefix) else { return false }
            let rest = j.base.dropFirst(plainStem.count + 1)          // "<ext><suffix>"
            let dot = rest.firstIndex(of: ".") ?? rest.endIndex
            let e = String(rest[..<dot]), suffix = String(rest[dot...])
            guard (1...5).contains(e.count), e.allSatisfy({ $0.isLetter || $0.isNumber }),
                  suffix.isEmpty || (suffix.count >= 4 && fullSuffix.hasPrefix(suffix)) else { return false }
            let referenced = (plainStem + "." + e).lowercased()
            if listing.contains(where: { $0.precomposedStringWithCanonicalMapping.lowercased() == referenced }), isVideo(e) == isVideo(ext) { return false }
            return true
        }
        return other.count == 1 ? other[0].file : nil
    }

    public static func read(_ url: URL) -> (TakeoutInfo, GPSInfo?)? {
        if CloudPlaceholder.isDataless(url) { return nil }
        guard let data = try? Data(contentsOf: url),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var t = TakeoutInfo()
        t.title = j["title"] as? String
        t.description = (j["description"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        t.url = j["url"] as? String
        if let ts = (j["photoTakenTime"] as? [String: Any])?["timestamp"] as? String, let n = Double(ts), n > 0 {
            t.photoTaken = Date(timeIntervalSince1970: n)
        }
        t.people = (j["people"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        if let origin = j["googlePhotosOrigin"] as? [String: Any], let mobile = origin["mobileUpload"] as? [String: Any] {
            t.deviceFolder = (mobile["deviceFolder"] as? [String: Any])?["localFolderName"] as? String
            t.deviceType = mobile["deviceType"] as? String
        }
        var gps: GPSInfo?
        for key in ["geoDataExif", "geoData"] {
            if let g = j[key] as? [String: Any], let lat = g["latitude"] as? Double, let lon = g["longitude"] as? Double,
               !(lat == 0 && lon == 0) {
                gps = GPSInfo(latitude: lat, longitude: lon, altitude: g["altitude"] as? Double, source: "takeout")
                break
            }
        }
        return (t, gps)
    }
}

/// Small thread-safe LRU of folder listings, so sidecar lookup doesn't list a folder once per file
/// (8,000 files in one folder used to take a minute). Entries expire after 2 minutes; moves invalidate.
public final class DirectoryListingCache: @unchecked Sendable {
    public static let shared = DirectoryListingCache()
    private let lock = NSLock()
    private var entries: [String: (names: Set<String>, at: Date)] = [:]
    private var order: [String] = []
    private let capacity = 64, ttl: TimeInterval = 120

    public func names(in dir: URL) -> Set<String>? {
        let key = dir.standardizedFileURL.path
        lock.lock()
        if let e = entries[key], Date().timeIntervalSince(e.at) < ttl {
            order.removeAll { $0 == key }; order.append(key); lock.unlock(); return e.names
        }
        lock.unlock()
        guard let list = try? FileManager.default.contentsOfDirectory(atPath: key) else { return nil }
        let names = Set(list)
        lock.lock(); defer { lock.unlock() }
        entries[key] = (names, Date())
        order.removeAll { $0 == key }; order.append(key)
        while order.count > capacity { entries[order.removeFirst()] = nil }
        return names
    }

    public func invalidate(_ dir: URL) {
        let key = dir.standardizedFileURL.path
        lock.lock(); entries[key] = nil; order.removeAll { $0 == key }; lock.unlock()
    }
}

extension String {
    var trimmed: String? {
        let s = trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        return s.isEmpty ? nil : s
    }
}
