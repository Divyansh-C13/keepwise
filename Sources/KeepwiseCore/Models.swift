import Foundation

public enum MediaKind: String, Codable, Sendable, CaseIterable {
    case photo, video, document, spreadsheet, presentation, text, audio, archive, installer, other
}

public struct GPSInfo: Codable, Sendable, Equatable {
    public var latitude: Double
    public var longitude: Double
    public var altitude: Double?
    /// Where the coordinates came from: "exif", "quicktime", "takeout".
    public var source: String

    public init(latitude: Double, longitude: Double, altitude: Double? = nil, source: String) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.source = source
    }
}

public struct PlaceInfo: Codable, Sendable {
    public var name: String?
    public var locality: String?
    public var subLocality: String?
    public var adminArea: String?
    public var country: String?
    public var formatted: String
    public init(name: String? = nil, locality: String? = nil, subLocality: String? = nil,
                adminArea: String? = nil, country: String? = nil, formatted: String) {
        self.name = name; self.locality = locality; self.subLocality = subLocality
        self.adminArea = adminArea; self.country = country; self.formatted = formatted
    }
}

public struct CameraInfo: Codable, Sendable {
    public var hasExif = false
    public var dateTaken: Date?
    public var make: String?
    public var model: String?
    public var lens: String?
    public var software: String?
    public var iso: Int?
    public var fNumber: Double?
    public var exposureTime: Double?
    public var focalLength: Double?
    public var orientation: Int?
    public var userComment: String?
    public var colorProfile: String?
}

/// Fields from a Google Photos Takeout `.supplemental-metadata.json` sidecar.
public struct TakeoutInfo: Codable, Sendable {
    public var title: String?
    public var description: String?
    public var photoTaken: Date?
    public var people: [String] = []
    public var deviceFolder: String?
    public var deviceType: String?
    public var url: String?

    public init(title: String? = nil, description: String? = nil, photoTaken: Date? = nil, people: [String] = [],
                deviceFolder: String? = nil, deviceType: String? = nil, url: String? = nil) {
        self.title = title
        self.description = description
        self.photoTaken = photoTaken
        self.people = people
        self.deviceFolder = deviceFolder
        self.deviceType = deviceType
        self.url = url
    }
}

public struct VisionLabel: Codable, Sendable {
    public var label: String
    public var confidence: Float
}

public struct VisionInfo: Codable, Sendable {
    /// Apple aesthetics score, -1 (poor) … 1 (pleasing).
    public var aesthetic: Float?
    /// Apple's "utility" flag: screenshots, receipts, documents — not necessarily bad, just not memorable.
    public var isUtility: Bool?
    public var faceCount = 0
    public var humanCount = 0
    public var textLineCount = 0
    public var text = ""
    public var labels: [VisionLabel] = []
    /// Sharpest-tile Laplacian deviation (see QualityAnalyzer). Nil for records scanned before engine 2.
    public var sharpness: Float?
    public var brightness: Float?
    public var darkShare: Float?
    public var brightShare: Float?
    /// Best Apple face-capture quality (0…1) among detected faces.
    public var faceQuality: Float?
}

/// One detected face. Box is normalised, origin top-left. Stored in the `faces` table keyed by the file's sha256,
/// so names survive moves, renames and exact copies.
public struct FaceInfo: Codable, Sendable {
    public var x: Double, y: Double, w: Double, h: Double
    public var quality: Float?
    /// Width of the face in source pixels (small faces match badly).
    public var pixels: Int
    public init(x: Double, y: Double, w: Double, h: Double, quality: Float?, pixels: Int) {
        self.x = x; self.y = y; self.w = w; self.h = h; self.quality = quality; self.pixels = pixels
    }
}

public struct Signal: Codable, Sendable {
    public var score: Double
    public var reasons: [String]
}

public struct Heuristics: Codable, Sendable {
    public var whatsapp: Signal
    public var screenshot: Signal
    public var documentLikely: Bool
    public var cameraOriginal: Bool
}

public struct FileOrigin: Codable, Sendable {
    public var created: Date?
    public var lastUsed: Date?
    public var useCount: Int?
    public var downloaded: Date?
    /// URLs the file was downloaded from (kMDItemWhereFroms).
    public var whereFrom: [String]?
    /// App that downloaded it (com.apple.quarantine), e.g. "Safari", "WhatsApp".
    public var quarantineAgent: String?
    public var finderTags: [String]?
    public init() {}
}

/// 0…1 scores. keep is the combined probability the file is worth keeping; priority orders the review queue.
public struct FileScores: Codable, Sendable {
    public var use: Double?
    public var relevance: Double?
    public var value: Double?
    public var importance: Double?
    public var expiry: Double?
    public var junk: Double?
    public var keep: Double?
    public var priority: Double?
    public var reasons: [String]?
    public init() {}
}

public struct MediaRecord: Codable, Sendable {
    public var path: String
    public var filename: String
    public var folder: String
    public var kind: MediaKind
    public var ext: String
    public var sha256: String
    public var sizeBytes: Int64
    public var fileModified: Date?
    public var width: Int?
    public var height: Int?
    public var durationSeconds: Double?
    public var camera = CameraInfo()
    public var gps: GPSInfo?
    public var place: PlaceInfo?
    public var takeout: TakeoutInfo?
    public var vision = VisionInfo()
    public var heuristics: Heuristics?
    /// Best date we have: EXIF/QuickTime capture date, then Takeout, then file date.
    public var bestDate: Date?
    public var bestDateSource: String?
    public var exactDuplicateOf: String?
    public var nearDuplicateGroup: Int?
    /// Cloud analysis (Decisions + description). Nil until `analyze` has run on this file.
    public var ai: AIResult?
    /// Manual override from the review screen; wins over the AI verdict.
    public var userVerdict: Verdict?
    public var userNote: String?
    /// Your own tags on this photo ("family", "keep", …). Protected tags stop it being junked.
    public var userTags: [String]?
    /// People you named on this photo (directly or by confirming a face suggestion).
    public var userPeople: [String]?
    /// People you said are NOT in this photo (rejected suggestions / wrong Takeout names).
    public var rejectedPeople: [String]?
    /// Face-match suggestions: name → closeness 0…1. Written by PeopleEngine.
    public var suggestedPeople: [String: Double]?
    /// True when this is the best shot of its near-duplicate group; false for the weaker ones.
    public var bestOfGroup: Bool?
    /// Protected people/tags found on this photo (set by Rules.reapply). Protected photos are never junked or moved without asking.
    public var protectedBy: [String]?
    /// Everyone known to be in this photo, by their main name (Google Photos names and aliases resolved,
    /// faces recognised by ArcFace, people you added, minus rejected). Written by PeopleEngine.
    public var recognizedPeople: [String]?
    /// How much the people in this photo matter to your core family, 0…1 (nil: no people). Written by PeopleEngine.
    public var importance: Double?
    /// Non-photo files: text, pages, author… read on this Mac.
    public var content: FileContent?
    /// A newer version of this file in the same folder ("report (1).docx" → "report.docx").
    public var newerVersion: String?
    /// Verdict from on-device rules for files Gemini doesn't read (archives, installers, temp files…).
    public var autoVerdict: Verdict?
    public var autoReasons: [String]?
    /// When Keepwise first saw this file, if it came back after Remove from Library (nil: the scan time).
    public var firstSeen: Date?
    /// The file is no longer at `path` (deleted or renamed outside Keepwise). Kept so AI results can be carried over.
    public var missing: Bool?
    /// Where Keepwise moved this file (junk folder). Moved files are never offered for moving again.
    public var movedTo: String?
    /// Set when this record stands for a whole folder judged as one item: "git", "project", "node_modules",
    /// "build", "venv", "app", "photoslibrary", "package", "takeout", "ios_backup"…
    public var unit: String?
    public var unitFiles: Int?
    /// Secrets and other people's personal data (keys, password exports, contacts, chat databases…):
    /// never sent to Gemini and never junked automatically.
    public var sensitive: Bool?
    /// Recognised paperwork class ("aadhaar", "pan", "itr", "bank_statement", "ticket"…), on-device or from Gemini.
    public var docClass: String?
    /// When the file stops being useful (travel date passed, offer expired, retention period over). Nil: never.
    public var expires: Date?
    /// Where it came from and how it's been used (Spotlight, quarantine and download metadata, Finder tags).
    public var origin: FileOrigin?
    /// Time / usefulness / relevance scores and the reasons behind them. Written by Scores.
    public var scores: FileScores?
    /// What you said this file's folder is for, your words about it, and whether it stays away from AI. From the
    /// folder or the ones above it (`FolderNotes`); written by Rules.reapply. Read the type through `folderPurpose`.
    var folderUse: String?
    public var folderAbout: String?
    public var aiOff: Bool?
    public var errors: [String] = []
    public var scannedAt = Date()
    public var engineVersion = Keepwise.engineVersion
}

extension MediaRecord {
    package init(file: URL, kind: MediaKind, digest: String, size: Int64) {
        self.init(path: file.path, filename: file.lastPathComponent, folder: file.deletingLastPathComponent().path,
                  kind: kind, ext: file.pathExtension, sha256: digest, sizeBytes: size)
    }
}

public enum Keepwise {
    public static let engineVersion = 3
    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "jpe", "jfif", "png", "heic", "heif", "heics", "avif", "webp", "gif", "tif", "tiff",
                                                      "dng", "arw", "cr2", "cr3", "nef", "nrw", "orf", "rw2", "raf", "pef", "srw", "raw", "bmp",
                                                      "ico", "icns", "psd", "jp2", "tga"]
    public static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "3gp", "3g2", "mkv", "avi", "wmv", "flv", "f4v", "webm", "mpg", "mpeg",
                                                      "m2ts", "mts", "vob", "ogv", "asf", "divx", "mod", "tod"]
    /// Files Keepwise itself writes into folders (move logs) — never scanned. "photosense-moves-" is the
    /// name used before the app was renamed.
    public static let ownFiles = ["keepwise-moves-", Legacy.movesPrefix]

    /// Names the app used when it was called PhotoSense. Existing libraries, keys and folder markers under these
    /// names keep working: nothing is moved or renamed, the old name is simply used where it already exists.
    public enum Legacy {
        public static let supportFolder = "PhotoSense"
        public static let databaseName = "photosense.sqlite"
        public static let markerFolder = ".photosense"
        public static let keychainPrefix = "PhotoSense."
        public static let movesPrefix = "photosense-moves-"
        public static let nightlyPrefix = "photosense-nightly-"
        public static let bundleID = "com.divyansh.photosense"
        /// `KEEPWISE_X`, or else the old `PHOTOSENSE_X`.
        public static func environment(_ name: String) -> String? {
            let env = ProcessInfo.processInfo.environment
            if let v = env["KEEPWISE_" + name], !v.isEmpty { return v }
            if let v = env["PHOTOSENSE_" + name], !v.isEmpty { return v }
            return nil
        }
    }

    /// Application Support/Keepwise, or the existing Application Support/PhotoSense from before the rename.
    public static var supportDirectory: URL {
        supportDirectory(in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
    }

    /// The library folder under `base`. A PhotoSense library wins until a Keepwise library exists (an empty
    /// Keepwise folder doesn't count), so upgrading never opens an empty library.
    public static func supportDirectory(in base: URL, create: Bool = true) -> URL {
        let fm = FileManager.default
        let dir = base.appendingPathComponent("Keepwise", isDirectory: true)
        let legacy = base.appendingPathComponent(Legacy.supportFolder, isDirectory: true)
        if !fm.fileExists(atPath: dir.appendingPathComponent("keepwise.sqlite").path),
           fm.fileExists(atPath: legacy.appendingPathComponent(Legacy.databaseName).path) {
            return legacy
        }
        if create { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        return dir
    }
    /// Canonical POSIX path matching `LocalPipeline.scan` (`realpath` on the deepest existing ancestor).
    /// Unlike `URL.standardizedFileURL` on macOS, this preserves `/private/tmp` and `/private/var` so lookups match scanned rows.
    public static func canonicalPath(_ raw: String) -> String {
        let expanded = (raw as NSString).expandingTildeInPath
        let std = URL(fileURLWithPath: expanded).standardizedFileURL.path
        if let c = realpath(std, nil) {
            defer { free(c) }
            return String(cString: c)
        }
        var probe = URL(fileURLWithPath: std)
        var tail: [String] = []
        while probe.path != "/" {
            let last = probe.lastPathComponent
            probe.deleteLastPathComponent()
            tail.append(last)
            if let c = realpath(probe.path, nil) {
                defer { free(c) }
                var resolved = URL(fileURLWithPath: String(cString: c))
                for comp in tail.reversed() { resolved.appendPathComponent(comp) }
                return resolved.path
            }
        }
        return std
    }

    /// The shared library. `KEEPWISE_DB` points the app, CLI and MCP server at another file (testing).
    /// A library created before the rename keeps its name (`photosense.sqlite`).
    public static var defaultDatabaseURL: URL {
        if let p = Legacy.environment("DB") { return URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }
        let dir = supportDirectory
        let legacy = dir.appendingPathComponent(Legacy.databaseName)
        let current = dir.appendingPathComponent("keepwise.sqlite")
        if !FileManager.default.fileExists(atPath: current.path), FileManager.default.fileExists(atPath: legacy.path) { return legacy }
        return current
    }
}
