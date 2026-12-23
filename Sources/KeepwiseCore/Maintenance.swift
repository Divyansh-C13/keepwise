import Foundation

/// Keeps the library small and safe, once a day: files gone for months are tidied away (your choices kept for if
/// they come back, AI results kept by content), prints nothing points to are dropped, and a snapshot of the library
/// is kept (only the newest), optionally also copied to a folder you choose, such as one Google Drive syncs.
public enum Maintenance {
    public struct Report: Sendable {
        public var tidied = 0
        public var prints = 0
        public var snapshot: URL?
        public var copied: URL?
        public var copyProblem: String?
    }

    /// Rows for files missing longer than `olderThanDays`, on the Mac or on a drive that is plugged in, whose file is
    /// still not there. Set-aside files are never touched. Returns how many were tidied away.
    @discardableResult
    public static func pruneLongMissing(db: Database, olderThanDays days: Int = 180, now: Date = Date(),
                                        mounted: Set<String>? = nil) throws -> Int {
        let mounted = mounted ?? DriveRecovery.mounted()
        let cutoff = now.timeIntervalSince1970 - Double(days) * 86400
        let rows = try db.query("SELECT path FROM main.media WHERE missing=1 AND moved_to IS NULL AND missing_since < ?", [cutoff])
        let fm = FileManager.default
        var tidied = 0
        try db.transaction {
            for row in rows {
                guard let path = row["path"] as? String, !fm.fileExists(atPath: path) else { continue }
                if let vol = DriveRecovery.volume(path), !mounted.contains(vol) { continue }   // drive not plugged in
                guard let r = try db.record(path: path) else { continue }
                let choices = RemovedChoices(r)
                if choices.hasAny, Database.isContentID(r.sha256) {
                    let text = String(data: try Database.encoder.encode(choices), encoding: .utf8) ?? "{}"
                    let firstSeen = try db.query("SELECT first_seen FROM main.media WHERE path=?", [path]).first?["first_seen"] as? Double
                    try db.run("INSERT OR REPLACE INTO removed_choices(content_id, filename, choices, first_seen, removed_at) VALUES(?,?,?,?,?)",
                               [r.sha256, r.filename, text, firstSeen, now.timeIntervalSince1970])
                }
                try db.deleteRecord(path: path)
                tidied += 1
            }
        }
        return tidied
    }

    /// Prints for content no row points to any more.
    @discardableResult
    public static func pruneOrphanPrints(db: Database) throws -> Int {
        let n = try db.query("SELECT COUNT(*) AS n FROM cache.prints WHERE content_id NOT IN (SELECT sha256 FROM main.media)").first?["n"] as? Int64 ?? 0
        if n > 0 { try db.run("DELETE FROM cache.prints WHERE content_id NOT IN (SELECT sha256 FROM main.media)") }
        return Int(n)
    }

    /// Today's snapshot of the library (the rebuildable cache left out) in `backups/nightly`, newest `keep` kept;
    /// also copied to `copyTo` when given (only Keepwise's own snapshots there are ever removed).
    public static func snapshot(db: Database, copyTo: URL? = nil, keep: Int = 1, now: Date = Date()) throws -> (local: URL, copied: URL?) {
        let fm = FileManager.default
        let dir = db.url.deletingLastPathComponent().appendingPathComponent("backups/nightly", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let name = "keepwise-nightly-\(f.string(from: now)).sqlite"
        let out = dir.appendingPathComponent(name)
        let tmp = dir.appendingPathComponent(".\(UUID().uuidString).sqlite")
        do { try db.run("VACUUM main INTO ?", [tmp.path]) } catch { removePart(tmp); throw error }
        if fm.fileExists(atPath: out.path) { try fm.removeItem(at: out) }
        try fm.moveItem(at: tmp, to: out)
        trim(dir, keep: keep)
        var copied: URL?
        if let copyTo {
            try fm.createDirectory(at: copyTo, withIntermediateDirectories: true)
            let dest = copyTo.appendingPathComponent(name)
            let part = copyTo.appendingPathComponent(".\(name).part")
            try? fm.removeItem(at: part)
            try fm.copyItem(at: out, to: part)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: part, to: dest)
            trim(copyTo, keep: keep)
            copied = dest
        }
        return (out, copied)
    }

    /// The time part of a nightly snapshot's name, whichever name the app had when it wrote it.
    public static func snapshotStamp(_ name: String) -> String {
        for p in ["keepwise-nightly-", Keepwise.Legacy.nightlyPrefix] where name.hasPrefix(p) {
            return String(name.dropFirst(p.count).dropLast(".sqlite".count))
        }
        return name
    }

    /// Keeps the newest `keep` of Keepwise's own copies in `dir`, by the date in their names (not the name itself:
    /// the app was renamed), and clears copies that were cut short more than a day ago. Other files are left alone.
    static func trim(_ dir: URL, prefixes: [String] = ["keepwise-nightly-", Keepwise.Legacy.nightlyPrefix], keep: Int) {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        let ours = names.filter { $0.hasSuffix(".sqlite") }
            .compactMap { n in prefixes.first { n.hasPrefix($0) }.map { (name: n, stamp: String(n.dropFirst($0.count))) } }
            .sorted { $0.stamp > $1.stamp }
        for old in ours.dropFirst(max(1, keep)) { try? fm.removeItem(at: dir.appendingPathComponent(old.name)) }
        for n in names where n.hasPrefix(".") && n.hasSuffix(".sqlite") {
            let u = dir.appendingPathComponent(n)
            if let d = (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date, Date().timeIntervalSince(d) > 86400 {
                removePart(u)
            }
        }
    }

    static func removePart(_ u: URL) {
        for suffix in ["", "-journal", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: u.path + suffix) }
    }

    /// Due when the last run was 20 hours ago or more (or never).
    public static func isDue(db: Database, now: Date = Date()) throws -> Bool {
        guard let s = try db.query("SELECT value FROM meta WHERE key='maintenance_at'").first?["value"] as? String,
              let last = Double(s) else { return true }
        return now.timeIntervalSince1970 - last >= 20 * 3600
    }

    public static func markRun(db: Database, now: Date = Date()) throws {
        try db.run("INSERT OR REPLACE INTO meta(key, value) VALUES('maintenance_at', ?)", [String(now.timeIntervalSince1970)])
    }

    /// The daily pass. A failed copy to your folder is reported, not thrown: the snapshot on the Mac still counts.
    public static func run(db: Database, config: AppConfig = AppConfig.load(), now: Date = Date()) throws -> Report {
        var r = Report()
        r.tidied = try pruneLongMissing(db: db, now: now)
        r.prints = try pruneOrphanPrints(db: db)
        let s = try snapshot(db: db, copyTo: nil, now: now)
        r.snapshot = s.local
        if let folder = config.snapshotCopyFolder {
            do { r.copied = try snapshot(db: db, copyTo: URL(fileURLWithPath: folder), now: now).copied }
            catch { r.copyProblem = "Couldn't copy the snapshot to \(folder): \(error.localizedDescription)" }
        }
        try? db.exec("PRAGMA optimize")
        try markRun(db: db, now: now)
        return r
    }
}
