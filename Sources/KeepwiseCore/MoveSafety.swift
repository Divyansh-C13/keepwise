import Foundation
import CryptoKit

extension LibraryActions {
    /// Bind confirmation to the bytes, metadata companion and protection state the user reviewed.
    /// The caller reuses the full digest it already obtained for the write-ahead log.
    static func approvalFingerprint(_ r: MediaRecord, digest: String, sidecar: String?,
                                    sidecarDigest: String?, protected: Bool) -> String {
        var fields = [digest, r.sha256, String(r.sizeBytes), r.unit ?? "", r.exactDuplicateOf ?? ""]
        fields += [r.userVerdict?.rawValue ?? "", r.effectiveVerdict?.rawValue ?? "",
                   protected ? "protected" : "", r.sensitive == true ? "private" : ""]
        fields += [sidecar ?? "", sidecarDigest ?? ""]
        fields += (r.protectedBy ?? []).sorted()
        let bytes = Data(fields.joined(separator: "\u{0}").utf8)
        return Data(SHA256.hash(data: bytes)).base64EncodedString()
    }

    /// A folder unit may have individually indexed children from an earlier scan.
    /// Respect their current protections both when setting aside and when trashing.
    static func nestedProtection(_ path: String, db: Database) throws -> (kept: Bool, protected: Bool) {
        let row = try db.query("""
            SELECT MAX(user_verdict='keep') kept,
                   MAX(sensitive=1 OR protected=1) guarded
            FROM main.media WHERE path >= ? AND path < ?
            """, [path + "/", path + "0"]).first
        return (row?["kept"] as? Int64 == 1, row?["guarded"] as? Int64 == 1)
    }

    /// Build this once per folder in a move preview. A same-stem companion
    /// could be unindexed, hidden by a filter, or independently marked Keep.
    /// Leave ambiguous pairs together until the user can review them in Finder.
    struct Companions {
        private static let stills: Set<String> = ["heic", "heif", "jpg", "jpeg", "jpe", "tiff", "tif"]
        private static let livePhotoStills: Set<String> = stills.union(["dng"])
        private static let raw: Set<String> = ["dng", "arw", "cr2", "cr3", "nef", "nrw", "orf", "rw2", "raf", "pef", "srw", "raw"]
        private static let motion: Set<String> = ["mov", "mp4", "m4v"]
        private static let editableImages: Set<String> = ["png", "webp", "avif", "psd"]
        private static let edits: Set<String> = ["xmp", "aae"]
        private static let media = stills.union(raw).union(motion).union(editableImages)
        private static let iosStemRegex = try! NSRegularExpression(pattern: #"^([a-z]+_)(?:[eo])?(\d+)$"#)
        private var folders: [String: [String: Set<String>]] = [:]

        private static func iosRelatedStems(_ stem: String) -> [String] {
            let ns = stem as NSString
            guard let m = iosStemRegex.firstMatch(in: stem, range: NSRange(location: 0, length: ns.length)) else {
                return [stem]
            }
            let prefix = ns.substring(with: m.range(at: 1))
            let digits = ns.substring(with: m.range(at: 2))
            return Array(Set([stem, prefix + digits, prefix + "e" + digits, prefix + "o" + digits]))
        }

        mutating func reason(_ url: URL) -> String? {
            let ext = url.pathExtension.lowercased()
            guard Self.media.contains(ext) || Self.edits.contains(ext) else { return nil }
            let folder = url.deletingLastPathComponent()
            let folderKey = folder.path.precomposedStringWithCanonicalMapping
            if folders[folderKey] == nil {
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
                    return "Couldn’t check for companion files. Check folder access."
                }
                var index: [String: Set<String>] = [:]
                for name in names {
                    let norm = name.precomposedStringWithCanonicalMapping.lowercased() as NSString
                    let e = norm.pathExtension
                    if Self.media.contains(e) || Self.edits.contains(e) {
                        index[norm.deletingPathExtension, default: []].insert(e)
                    }
                }
                folders[folderKey] = index
            }
            let folderIndex = folders[folderKey] ?? [:]
            let filename = url.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
            let stem = (filename as NSString).deletingPathExtension
            let siblings = folderIndex[stem] ?? []
            let relatedStems = Self.iosRelatedStems(stem)
            let hasRelatedEdit = relatedStems.contains { !(folderIndex[$0] ?? []).isDisjoint(with: Self.edits) }
            if Self.edits.contains(ext) || hasRelatedEdit || !(folderIndex[filename] ?? []).isDisjoint(with: Self.edits) {
                return "May belong to a photo with separate edits. Review the pair in Finder."
            }
            let isLivePhotoPair = !siblings.isDisjoint(with: Self.livePhotoStills) && !siblings.isDisjoint(with: Self.motion)
            let isRawStillPair = !siblings.isDisjoint(with: Self.stills) && !siblings.isDisjoint(with: Self.raw)
            if isLivePhotoPair || isRawStillPair {
                return "Possible Live Photo or RAW pair. Both files will stay together."
            }
            return nil
        }
    }

    /// Entire file, not the large-file sample used when indexing. For folder
    /// units also bind every relative name, file type and child digest.
    static func moveDigest(_ file: URL) throws -> String {
        try moveDigest(file, allowSymlink: false)
    }

    private static func moveDigest(_ file: URL, allowSymlink: Bool) throws -> String {
        try Task.checkCancellation()
        if isSymlink(file) {
            guard allowSymlink else { throw LibraryRecovery.problem("A symbolic link needs manual review.") }
            let dest = try FileManager.default.destinationOfSymbolicLink(atPath: file.path)
            return "symlink:" + dest.precomposedStringWithCanonicalMapping
        }
        guard !CloudPlaceholder.isDataless(file) else {
            throw LibraryRecovery.problem("Online-only cloud file — not downloaded.")
        }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true else {
            guard allowSymlink else { throw LibraryRecovery.problem("A symbolic link needs manual review.") }
            let dest = try FileManager.default.destinationOfSymbolicLink(atPath: file.path)
            return "symlink:" + dest.precomposedStringWithCanonicalMapping
        }
        if values.isRegularFile == true, let digest = Hashing.fullSHA256(file) { return digest }
        guard values.isDirectory == true else { throw LibraryRecovery.problem("Couldn’t verify the file contents.") }
        var h = SHA256()
        let names = try FileManager.default.contentsOfDirectory(atPath: file.path)
            .filter { $0 != ".DS_Store" && !$0.hasPrefix("._") }
            .sorted { $0.precomposedStringWithCanonicalMapping < $1.precomposedStringWithCanonicalMapping }
        for name in names {
            let digest = try moveDigest(file.appendingPathComponent(name), allowSymlink: true)
            h.update(data: Data((name.precomposedStringWithCanonicalMapping + "\u{0}" + digest + "\u{0}").utf8))
        }
        return "folder:" + h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public struct MoveManifest: Sendable {
        public var ready: [Move] = []
        public var issues: [Failure] = []
        public var returned = 0
        public var trashed = 0
        public var date: Date?
        public var count: Int { ready.count + issues.count + returned + trashed }
        /// Interrupted moves and legacy receipts can be put back when verified,
        /// but are never eligible for automatic Trash.
        public var trashable: [Move] { ready.filter { $0.committed == true } }
    }

    /// Resolve write-ahead records and subsequent failures or completions by
    /// identity, never by "file exists" alone. Listing history uses metadata.
    /// Every actual operation additionally reads and verifies the file bytes.
    public static func manifest(log: URL, db: Database, verify: Bool = true) throws -> MoveManifest {
        let entries = try MoveLog.read(log)
        let fm = FileManager.default
        let root = Keepwise.canonicalPath(log.deletingLastPathComponent().path)
        var result = MoveManifest()
        result.date = entries.first?.at
        var seen = Set<String>()
        for original in entries.reversed() {
            try Task.checkCancellation()
            var m = original
            guard seen.insert("\(m.from)\u{0}\(m.to)").inserted else { continue }
            func issue(_ why: String) { result.issues.append(.init(path: m.to, reason: why)) }
            if m.trashedAt != nil { result.trashed += 1; continue }
            // Logs from older versions recorded a companion-only failure after the photo itself
            // moved. Offer Put Back for the photo; it is never trashable (committed stays nil).
            if m.committed == nil, let failed = m.failed, failed.hasPrefix("sidecar:") {
                m.failed = nil; m.sidecarTo = nil; m.sidecarFrom = nil; m.sidecarDigest = nil
            }
            if let failed = m.failed { issue("Incomplete move. Check both locations. " + failed); continue }
            let moved = URL(fileURLWithPath: m.to)
            guard Keepwise.canonicalPath(m.to).hasPrefix(root + "/") else {
                issue("The item is outside this set-aside folder."); continue
            }
            if !fm.fileExists(atPath: m.to) {
                guard fm.fileExists(atPath: m.from) else {
                    issue("File unavailable. Reconnect the drive or check Finder’s Trash."); continue
                }
                if let original = m.sidecarFrom, !fm.fileExists(atPath: original) {
                    issue("The photo is back, but its companion metadata still needs attention."); continue
                }
                result.returned += 1
                continue
            }
            guard !fm.fileExists(atPath: m.from) else { issue("Something is already at the original location."); continue }
            let indexed = try db.record(path: m.to)
            let legacy = indexed.flatMap { $0.movedTo == m.to && $0.sha256.count == 64 ? $0.sha256 : nil }
            guard let digest = m.digest ?? legacy else { issue("No verified copy on record. Review in Finder."); continue }
            var item = m
            if let side = m.sidecarTo {
                guard let back = m.sidecarFrom,
                      Keepwise.canonicalPath(side).hasPrefix(root + "/"),
                      (side as NSString).deletingLastPathComponent == (m.to as NSString).deletingLastPathComponent,
                      (back as NSString).deletingLastPathComponent == (m.from as NSString).deletingLastPathComponent,
                      let sideDigest = m.sidecarDigest else {
                    issue("Companion metadata can’t be verified. Review both locations."); continue
                }
                // A crash after the photo moved may leave its metadata at home.
                // Verify it there, then offer to put just the photo back.
                let companionStayed = m.committed == false && fm.fileExists(atPath: back) && !fm.fileExists(atPath: side)
                let location = companionStayed ? back : side
                guard companionStayed || (fm.fileExists(atPath: side) && !fm.fileExists(atPath: back)),
                      !verify || (try? moveDigest(URL(fileURLWithPath: location))) == sideDigest else {
                    issue("Companion metadata is missing, changed or in both locations."); continue
                }
                if companionStayed { item.sidecarTo = nil }
            }
            guard !verify || (try? moveDigest(moved)) == digest else {
                issue("The set-aside copy changed or could not be verified. Check it in Finder."); continue
            }
            if indexed?.movedTo != m.to || indexed?.userVerdict == .keep || indexed?.sensitive == true
                || !(indexed?.protectedBy ?? []).isEmpty { item.committed = false }
            if item.committed == true, item.isDirectory == true {
                let child = try nestedProtection(m.to, db: db)
                if child.kept || child.protected { item.committed = false }
            }
            // An exact copy may have become the only remaining copy since cleanup.
            if verify, item.committed == true, let indexed, indexed.exactDuplicateOf != nil,
               !(try verifiedCopy(indexed, notIn: [], db: db)) {
                item.committed = false
            }
            result.ready.append(item)
        }
        return result
    }
}
