import Foundation
import Vision

/// Exact duplicates by SHA-256; near-duplicates (bursts, re-saves, WhatsApp re-sends of the same shot)
/// by Apple Vision feature-print distance.
public enum DuplicateFinder {
    public struct Summary {
        public var exactDuplicateFiles = 0
        public var nearGroups = 0
        public var filesInNearGroups = 0
    }

    /// Largest group of photos compared all-against-all. Bigger day buckets are split by folder, then by hour,
    /// then into time-ordered slices, so a bulk-copied folder can't trigger hundreds of millions of comparisons.
    static let bucketCap = 400

    public static func run(db: Database, threshold: Float = 0.4, log: (String) -> Void = { _ in }) throws -> Summary {
        var summary = Summary()
        // Narrow columns only: decoding every record inside one write transaction blocked the app for minutes.
        struct Row { let path: String; let sha: String; let kind: String; let date: String?; let size: Int64; let gone: Bool
                     let dup: String?; let group: Int?; let best: Bool? }
        let rows: [Row] = try db.query("""
            SELECT path, sha256, kind, best_date, size_bytes, missing, moved_to, exact_dup_of, near_dup_group, best_of_group
            FROM media ORDER BY best_date IS NULL, best_date, path
            """).map { r in
            Row(path: r["path"] as! String, sha: r["sha256"] as? String ?? "", kind: r["kind"] as? String ?? "",
                date: r["best_date"] as? String, size: r["size_bytes"] as? Int64 ?? 0,
                gone: (r["missing"] as? Int64 ?? 0) != 0 || r["moved_to"] != nil,
                dup: r["exact_dup_of"] as? String, group: (r["near_dup_group"] as? Int64).map(Int.init),
                best: (r["best_of_group"] as? Int64).map { $0 != 0 })
        }
        let fm = FileManager.default
        let notes = try db.folderNotes()

        // Exact: among files still on disk, the first (by date, then name) of each content id is the original.
        // Never grouped: empty hashes (unreadable), empty files (every 0-byte file has the same hash), missing or
        // moved rows, and hard links of the original (deleting one frees nothing).
        var bySha: [String: [Row]] = [:]
        // Folder units ("unit:") and online-only placeholders ("cloud:") have ids that don't prove equal content.
        for r in rows where !r.sha.isEmpty && r.size > 0 && !r.gone && !r.sha.hasPrefix("unit:") && !r.sha.hasPrefix("cloud:") {
            bySha[r.sha, default: []].append(r)
        }
        var exactOf: [String: String] = [:]
        func inode(_ p: String) -> (UInt64, Int32)? {
            var st = stat()
            return lstat(p, &st) == 0 ? (UInt64(st.st_ino), Int32(st.st_dev)) : nil
        }
        for (_, group) in bySha where group.count > 1 {
            // Prefer curated folders over Downloads/WhatsApp/Sent when picking the surviving original.
            let found = group.filter { fm.fileExists(atPath: $0.path) && !CloudPlaceholder.isDataless(URL(fileURLWithPath: $0.path)) }
            // A project's copy never outranks the family's own photo, but does outrank a stray download.
            func rank(_ r: Row) -> Int {
                switch notes.isEmpty ? nil : notes.purpose(of: (r.path as NSString).deletingLastPathComponent) {
                case .personal: return 0
                case .project, .samples, .papers: return 2
                case .downloads: return 3
                case nil: break
                }
                let p = r.path.lowercased()
                if p.contains("/sent/") { return 4 }
                if p.contains("/downloads/") { return 3 }
                if p.contains("whatsapp") { return 1 }
                return 0
            }
            let present = found.sorted { rank($0) < rank($1) }
            // A sampled ID only narrows the candidates. Different middles
            // can produce several independent groups within one bucket.
            var originals: [String: Row] = [:]
            for r in present {
                try Task.checkCancellation()
                // Files <= 8 MB already store full SHA-256; only re-hash quick-sampled ("q:") candidates from disk.
                let digest: String
                if !r.sha.hasPrefix("q:"), r.sha.count == 64 {
                    digest = r.sha
                } else {
                    guard let full = Hashing.fullSHA256(URL(fileURLWithPath: r.path)) else { continue }
                    digest = full
                }
                guard let orig = originals[digest] else { originals[digest] = r; continue }
                if let o = inode(orig.path), let n = inode(r.path), o == n { continue }
                exactOf[r.path] = orig.path
            }
        }
        // Preserve existing exact_dup_of links when either the file or its original lives on an unmounted volume.
        let mountedVolumes = DriveRecovery.mounted()
        func isOffline(_ path: String) -> Bool {
            guard let vol = DriveRecovery.volume(path) else { return false }
            return !mountedVolumes.contains(vol)
        }
        for r in rows where !r.gone {
            if let existingDup = r.dup, exactOf[r.path] == nil,
               isOffline(r.path) || isOffline(existingDup) {
                exactOf[r.path] = existingDup
            }
        }
        summary.exactDuplicateFiles = exactOf.count

        // Near: compare photos captured within ±1 day of each other (undated ones by folder).
        struct Item { let path: String; let folder: String; let world: String; let time: Double?; let fp: VNFeaturePrintObservation }
        let iso = ISO8601DateFormatter()
        let photoDates = Dictionary(rows.filter { $0.kind == "photo" && !$0.gone && exactOf[$0.path] == nil }.map { ($0.path, $0.date) },
                                    uniquingKeysWith: { a, _ in a })
        var items: [Item] = []
        for r in try db.query("SELECT m.path, m.folder, p.featureprint FROM media m JOIN cache.prints p ON p.content_id = m.sha256 WHERE m.kind='photo' AND (m.missing IS NULL OR m.missing=0) AND m.moved_to IS NULL") {
            guard let p = r["path"] as? String, let date = photoDates[p],
                  let d = r["featureprint"] as? Data, !d.isEmpty, let fp = VisionAnalyzer.unarchiveFeaturePrint(d) else { continue }
            let folder = r["folder"] as? String ?? ""
            items.append(Item(path: p, folder: folder, world: notes.world(folder), time: date.flatMap { iso.date(from: $0) }?.timeIntervalSince1970, fp: fp))
        }
        items.sort { ($0.time ?? 0, $0.path) < ($1.time ?? 0, $1.path) }
        var parent = Array(0..<items.count)
        func find(_ x: Int) -> Int { var x = x; while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }; return x }
        var comparisons = 0
        func compare(_ a: [Int], _ b: [Int], same: Bool) throws {
            if same {
                for x in 0..<a.count {
                    if x % 32 == 0 { try Task.checkCancellation() }
                    let i = a[x]
                    for y in (x + 1)..<a.count {
                        let j = a[y]
                        comparisons += 1
                        if items[i].world == items[j].world, let dist = VisionAnalyzer.distance(items[i].fp, items[j].fp), dist < threshold {
                            let ri = find(i), rj = find(j); if ri != rj { parent[rj] = ri }
                        }
                    }
                }
            } else {
                for (x, i) in a.enumerated() {
                    if x % 32 == 0 { try Task.checkCancellation() }
                    for j in b {
                        comparisons += 1
                        if items[i].world == items[j].world, let dist = VisionAnalyzer.distance(items[i].fp, items[j].fp), dist < threshold {
                            let ri = find(i), rj = find(j); if ri != rj { parent[rj] = ri }
                        }
                    }
                }
            }
        }
        /// Splits an oversized bucket: by folder, then by hour, then into time-ordered slices of `bucketCap`.
        func split(_ idx: [Int], level: Int = 0) -> [[Int]] {
            guard idx.count > bucketCap else { return [idx] }
            switch level {
            case 0: return Dictionary(grouping: idx) { items[$0].folder }.values.flatMap { split($0, level: 1) }
            case 1: return Dictionary(grouping: idx) { Int((items[$0].time ?? 0) / 3600) }.values.flatMap { split($0, level: 2) }
            default: return stride(from: 0, to: idx.count, by: bucketCap).map { Array(idx[$0..<min($0 + bucketCap, idx.count)]) }
            }
        }
        var byDay: [Int: [Int]] = [:]; var undated: [Int] = []
        for (i, it) in items.enumerated() {
            if let t = it.time { byDay[Int(t / 86400), default: []].append(i) } else { undated.append(i) }
        }
        for (day, idx) in byDay {
            try Task.checkCancellation()
            for b in split(idx) { try compare(b, [], same: true) }
            // Across midnight: whole days when small, otherwise only the last/first shots of each day.
            if let next = byDay[day + 1] {
                let half = bucketCap / 2
                try compare(idx.count > bucketCap ? Array(idx.suffix(half)) : idx, next.count > bucketCap ? Array(next.prefix(half)) : next, same: false)
            }
        }
        for b in split(undated) { try compare(b, [], same: true) }
        log("near-duplicate check: \(items.count) photos, \(comparisons) comparisons")

        var groups: [Int: [Int]] = [:]
        for i in items.indices { groups[find(i), default: []].append(i) }
        let sortedClusters = groups.values.map({ $0.sorted() }).filter({ $0.count > 1 }).sorted(by: { $0[0] < $1[0] })
        // Preserve existing near_dup_group IDs where possible so adding one burst doesn't renumber every cluster.
        let existingGroupByPath = Dictionary(rows.compactMap { r in r.group.map { (r.path, $0) } }, uniquingKeysWith: { a, _ in a })
        var claimedIDs = Set<Int>()
        var assigned: [Int: Int] = [:]   // cluster index -> group id
        for (idx, members) in sortedClusters.enumerated() {
            var votes: [Int: Int] = [:]
            for m in members {
                if let g = existingGroupByPath[items[m].path] { votes[g, default: 0] += 1 }
            }
            if let best = votes.filter({ !claimedIDs.contains($0.key) }).max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) }),
               best.value * 2 >= members.count {
                claimedIDs.insert(best.key)
                assigned[idx] = best.key
            }
        }
        var nextID = 1
        var groupOf: [String: Int] = [:]
        for (idx, members) in sortedClusters.enumerated() {
            let gid: Int
            if let existing = assigned[idx] {
                gid = existing
            } else {
                while claimedIDs.contains(nextID) { nextID += 1 }
                gid = nextID
                claimedIDs.insert(gid)
                nextID += 1
            }
            for m in members { groupOf[items[m].path] = gid }
            summary.filesInNearGroups += members.count
        }
        summary.nearGroups = sortedClusters.count

        // Best shot of each similar group: your Keep wins, then sharpness, face quality, aesthetics, Gemini quality, size.
        var bestPath: [Int: String] = [:]
        var members: [Int: [MediaRecord]] = [:]
        for (p, g) in groupOf { if let rec = try db.record(path: p) { members[g, default: []].append(rec) } }
        for (g, recs) in members {
            bestPath[g] = recs.max { (shotScore($0), $1.path) < (shotScore($1), $0.path) }?.path
        }

        // Write back only rows whose links changed, in short transactions, re-reading each record under the
        // write lock so fields written meanwhile by others (AI results, verdicts) are never clobbered.
        let changed = rows.filter { r in
            let best: Bool? = groupOf[r.path].map { bestPath[$0] == r.path }
            return r.dup != exactOf[r.path] || r.group != groupOf[r.path] || r.best != best
        }.map(\.path)
        for start in stride(from: 0, to: changed.count, by: 500) {
            try db.transaction {
                for p in changed[start..<min(start + 500, changed.count)] {
                    guard var rec = try db.record(path: p) else { continue }
                    let best: Bool? = groupOf[p].map { bestPath[$0] == p }
                    if rec.exactDuplicateOf == exactOf[p], rec.nearDuplicateGroup == groupOf[p], rec.bestOfGroup == best { continue }
                    rec.exactDuplicateOf = exactOf[p]
                    rec.nearDuplicateGroup = groupOf[p]
                    rec.bestOfGroup = best
                    try db.upsert(rec, featurePrint: nil)
                }
            }
        }
        return summary
    }

    /// Higher is better. Used to pick which of several similar shots to keep.
    public static func shotScore(_ r: MediaRecord) -> Double {
        var s = 0.0
        if r.userVerdict == .keep { s += 1000 }
        if r.userVerdict == .junk { s -= 1000 }
        s += Double(min(r.vision.sharpness ?? 10, 40))
        s += Double(r.vision.faceQuality ?? 0) * 25
        s += Double((r.vision.aesthetic ?? 0) + 1) * 10
        s += (r.ai?.decision?.quality ?? 2) * 4
        s += min(12, Double((r.width ?? 0) * (r.height ?? 0)) / 1_000_000)
        if r.heuristics?.cameraOriginal == true { s += 5 }
        if (r.heuristics?.whatsapp.score ?? 0) >= 0.5 { s -= 5 }
        return s
    }
}

/// "report (1).docx", "report copy.docx", "report_v2.docx", "report final.docx" are versions of one file.
/// In each folder the most recently modified version is the one to keep; the others point at it.
public enum VersionFinder {
    /// Suffix words only count as whole words after a separator: "Overdraft" is not a "draft", "Household" not "old".
    /// "(n)" may follow the name directly ("report(1)").
    static let suffix = try! NSRegularExpression(
        pattern: #"(?:[\s_.-]*\(\d+\)|[\s_.-]+(?:copy(?:\s*\d+)?|copia|kopie|v\d+|ver\s?\d+|version\s?\d+|rev\s?\d*|final|draft|old|new|latest|edited|updated|backup))+$"#,
        options: [.caseInsensitive])

    public static func stem(_ filename: String) -> String {
        let base = ((filename as NSString).deletingPathExtension).trimmingCharacters(in: .whitespaces)
        let r = NSRange(base.startIndex..., in: base)
        let s = suffix.stringByReplacingMatches(in: base, range: r, withTemplate: "")
        return (s.isEmpty ? base : s).lowercased().trimmingCharacters(in: .whitespaces)
    }

    /// Files that can take part: present, not moved, not an exact copy, not recognised paperwork
    /// ("Statement (1).pdf" is next month's statement, not a version) and not sensitive.
    static func eligible(_ r: MediaRecord) -> Bool {
        r.sizeBytes > 0 && r.missing != true && r.movedTo == nil && r.exactDuplicateOf == nil
            && r.docClass == nil && r.sensitive != true && !r.kind.isVisualMedia
    }

    /// Documents whose titles or opening lines differ are different documents, whatever their names say.
    static func sameDocument(_ a: MediaRecord, _ b: MediaRecord) -> Bool {
        guard a.kind == .document || b.kind == .document else { return true }
        func norm(_ s: String?) -> String? {
            let t = (s ?? "").lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
            return t.isEmpty ? nil : String(t.prefix(80))
        }
        func firstLine(_ r: MediaRecord) -> String? {
            norm((r.content?.excerpt ?? r.vision.text).split(whereSeparator: \.isNewline)
                .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init))
        }
        if let ta = norm(a.content?.title), let tb = norm(b.content?.title), ta != tb { return false }
        if let la = firstLine(a), let lb = firstLine(b), la != lb { return false }
        return true
    }

    @discardableResult
    public static func run(db: Database) throws -> Int {
        let recs = try db.allRecords(where: "kind NOT IN ('photo','video')")
        var groups: [String: [MediaRecord]] = [:]
        for r in recs where eligible(r) { groups["\(r.folder)|\(r.ext.lowercased())|\(stem(r.filename))", default: []].append(r) }
        var newer: [String: String] = [:]
        for (_, g) in groups where g.count > 1 && Set(g.map(\.sha256)).count > 1 {
            // A file with no suffix at all only counts if some other name in the group has one.
            guard g.contains(where: { stem($0.filename) != (($0.filename as NSString).deletingPathExtension).lowercased() }) else { continue }
            let latest = g.max { ($0.fileModified ?? .distantPast, $0.filename) < ($1.fileModified ?? .distantPast, $1.filename) }!
            for r in g where r.path != latest.path && r.sha256 != latest.sha256 && sameDocument(r, latest) { newer[r.path] = latest.path }
        }
        let changedPaths = recs.filter { $0.newerVersion != newer[$0.path] }.map(\.path)
        for start in stride(from: 0, to: changedPaths.count, by: 200) {
            let chunk = changedPaths[start..<min(start + 200, changedPaths.count)]
            try db.transaction {
                for p in chunk {
                    guard var rec = try db.record(path: p) else { continue }
                    rec.newerVersion = newer[p]
                    try db.upsert(rec, featurePrint: nil)
                }
            }
        }
        return changedPaths.count
    }
}
