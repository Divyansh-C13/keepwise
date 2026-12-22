import Foundation

/// Folder-by-folder review: which folders you've been through, and a folder "scope" that narrows what you see.
///
/// Marking a folder reviewed records it and every subfolder that has files, so a parent is reviewed exactly when
/// all of its subfolders are. Files scanned into a folder after you reviewed it show up as "new since review".
public struct FolderReview: Sendable, Equatable {
    public var path: String
    public var reviewedAt: String
    public var files: Int
}

/// Per-folder numbers (direct files only; the UI adds them up the tree).
public struct FolderStat: Sendable, Equatable {
    public var path: String
    public var files: Int
    public var bytes: Int64
    /// Files in this folder that To Review lists.
    public var toDecide: Int
    /// Scanned after this folder was marked reviewed.
    public var newSinceReview: Int
}

public enum FolderScope {
    public static func fresh(_ alias: String) -> String {
        let m = alias + "."
        // Only folders you reviewed can have anything new, so start from those.
        return """
        \(m)folder IN (SELECT path FROM folder_reviews) AND \(m)missing IS NULL AND \(m)moved_to IS NULL AND
        \(m)first_seen >
        (SELECT COALESCE(review_time, CAST(strftime('%s',reviewed_at) AS REAL))
         FROM folder_reviews WHERE path=\(m)folder)
        """
    }

    /// SQL condition for "this folder and everything under it" using indexable range bounds ('/' < '0' in ASCII).
    /// One range over the index, then the exact test ("/Photos-old" sorts between "/Photos" and "/Photos/"): a plain
    /// `= OR >=` makes SQLite look up every matching row in the table itself, which is many times slower.
    public static func condition(_ folder: String, column: String = "folder") -> (String, [Any?]) {
        let f = folder.hasSuffix("/") && folder.count > 1 ? String(folder.dropLast()) : folder
        if f == "/" { return ("(\(column) >= '/' AND \(column) < '0')", []) }
        return ("(\(column) >= ? AND \(column) < ? AND (+\(column) = ? OR +\(column) >= ?))", [f, f + "0", f, f + "/"])
    }

    /// Same, with the folder written into the SQL (for a view, which can't take parameters).
    public static func literalCondition(_ folder: String, column: String = "folder") -> String {
        let f = folder.hasSuffix("/") && folder.count > 1 ? String(folder.dropLast()) : folder
        if f == "/" { return "(\(column) >= '/' AND \(column) < '0')" }
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
        let lo = q(f + "/"), hi = q(f + "0"), eq = q(f)
        return "(\(column) >= \(eq) AND \(column) < \(hi) AND (+\(column) = \(eq) OR +\(column) >= \(lo)))"
    }

    /// The app's view: inside `folder` (nil = everywhere) and not inside any of `hiding`. Nil when nothing narrows it.
    public static func literalCondition(folder: String?, hiding: [String]) -> String? {
        var parts: [String] = []
        if let folder { parts.append(literalCondition(folder)) }
        if !hiding.isEmpty { parts.append("NOT (" + hiding.map { literalCondition($0) }.joined(separator: " OR ") + ")") }
        return parts.isEmpty ? nil : parts.joined(separator: " AND ")
    }

    public static func isInside(_ folder: String, _ root: String) -> Bool {
        let f = folder.hasSuffix("/") && folder.count > 1 ? String(folder.dropLast()) : folder
        let r = root.hasSuffix("/") && root.count > 1 ? String(root.dropLast()) : root
        if r == "/" { return f.hasPrefix("/") }
        return f == r || f.hasPrefix(r + "/")
    }
}

/// One saved review mark, as it is in the library.
package struct FolderMark: Sendable { let path: String, reviewedAt: String, files: Int64, time: Double? }

extension Database {
    public func folderReviews() throws -> [String: FolderReview] {
        var out: [String: FolderReview] = [:]
        for r in try query("SELECT path, reviewed_at, files FROM folder_reviews") {
            guard let p = r["path"] as? String else { continue }
            out[p] = FolderReview(path: p, reviewedAt: r["reviewed_at"] as? String ?? "", files: Int(r["files"] as? Int64 ?? 0))
        }
        return out
    }

    /// Per-folder counts for the folder tree (always active in-place files across the whole library).
    public func folderStats() throws -> [FolderStat] {
        // New files only where you've reviewed the folder (usually a few folders, so this touches few rows).
        let fresh = Dictionary(try query("""
            SELECT media.folder AS path, COUNT(*) AS n FROM \(wholeListing.replacingOccurrences(of: "main.media", with: "main.media AS media")) WHERE \(FolderScope.fresh("media")) GROUP BY media.folder
            """).compactMap { r in (r["path"] as? String).map { ($0, Int(r["n"] as? Int64 ?? 0)) } }, uniquingKeysWith: { a, _ in a })
        return try query("""
            SELECT folder AS path, COUNT(*) AS n, SUM(size_bytes) AS b,
                   SUM(\(ScoreSQL.homeReview)) AS todo
            FROM \(wholeListing) WHERE folder IS NOT NULL AND (missing IS NULL OR missing = 0) AND moved_to IS NULL
            GROUP BY folder ORDER BY folder
            """).compactMap { r in
            guard let p = r["path"] as? String else { return nil }
            return FolderStat(path: p, files: Int(r["n"] as? Int64 ?? 0), bytes: r["b"] as? Int64 ?? 0,
                              toDecide: Int(r["todo"] as? Int64 ?? 0), newSinceReview: fresh[p] ?? 0)
        }
    }

    /// Marks `folder` and every subfolder with files as reviewed now. Returns how many folders were marked.
    @discardableResult
    public func markFolderReviewed(_ folder: String, hiding: [String] = []) throws -> Int {
        guard let c = FolderScope.literalCondition(folder: folder, hiding: hiding) else { return 0 }
        let time = Date()
        let now = ISO8601DateFormatter().string(from: time)
        let rows = try query("SELECT folder, COUNT(*) n FROM main.media WHERE \(c) AND (missing IS NULL OR missing=0) AND moved_to IS NULL GROUP BY folder")
        try transaction {
            for r in rows {
                guard let p = r["folder"] as? String else { continue }
                try run("INSERT OR REPLACE INTO folder_reviews(path, reviewed_at, files, review_time) VALUES(?,?,?,?)", [p, now, r["n"] as? Int64 ?? 0, time.timeIntervalSince1970])
            }
        }
        return rows.count
    }

    /// The review marks of `folder` and its subfolders, so that Undo can put them back exactly.
    package func folderMarks(_ folder: String) throws -> [FolderMark] {
        let (c, a) = FolderScope.condition(folder, column: "path")
        return try query("SELECT path, reviewed_at, files, review_time FROM folder_reviews WHERE \(c)", a).compactMap { r in
            guard let p = r["path"] as? String else { return nil }
            return FolderMark(path: p, reviewedAt: r["reviewed_at"] as? String ?? "", files: r["files"] as? Int64 ?? 0, time: r["review_time"] as? Double)
        }
    }

    package func putBack(_ marks: [FolderMark], in folder: String) throws {
        let (c, a) = FolderScope.condition(folder, column: "path")
        try transaction {
            try run("DELETE FROM folder_reviews WHERE \(c)", a)
            for m in marks {
                try run("INSERT OR REPLACE INTO folder_reviews(path, reviewed_at, files, review_time) VALUES(?,?,?,?)", [m.path, m.reviewedAt, m.files, m.time])
            }
        }
    }

    /// Un-marks `folder`, its subfolders, and the folders above it (they're no longer fully reviewed).
    public func unmarkFolderReviewed(_ folder: String) throws {
        let (c, a) = FolderScope.condition(folder, column: "path")
        try transaction {
            try run("DELETE FROM folder_reviews WHERE \(c)", a)
            var up = (folder as NSString).deletingLastPathComponent
            while up.count > 1 {
                try run("DELETE FROM folder_reviews WHERE path=?", [up])
                up = (up as NSString).deletingLastPathComponent
            }
        }
    }
}

/// The folder tick boxes in the sidebar. Only unticked folders are stored, so everything starts ticked and folders
/// added later are ticked without doing anything. Drives that aren't plugged in count as unticked until they come
/// back, unless you tick one to look at what it had.
public struct FolderSelection: Codable, Equatable, Sendable {
    public enum State: Sendable { case on, off, mixed }
    /// Folders you unticked (with everything inside them).
    public var hidden: Set<String> = []
    /// Offline drives you ticked anyway. Forgotten once the drive is back, so it hides again next time it's unplugged.
    public var shownOffline: Set<String> = []
    public init() {}

    /// Everything that's unticked right now, without folders already inside another one.
    func hiders(offline: Set<String>) -> [String] {
        let all = hidden.union(offline.subtracting(shownOffline))
        return all.filter { p in !all.contains { $0 != p && FolderScope.isInside(p, $0) } }.sorted()
    }

    /// Unticked folders to leave out of the view. With "show only this folder", ticks above it don't count, but
    /// folders unticked inside it stay hidden.
    public func hiddenFolders(offline: Set<String>, within scope: String? = nil) -> [String] {
        let h = hiders(offline: offline)
        guard let scope else { return h }
        return h.filter { $0 != scope && FolderScope.isInside($0, scope) }
    }

    public func state(_ path: String, offline: Set<String>) -> State {
        let h = hiders(offline: offline)
        if h.contains(where: { FolderScope.isInside(path, $0) }) { return .off }
        if h.contains(where: { FolderScope.isInside($0, path) }) { return .mixed }
        return .on
    }

    /// Clicking a tick box: a ticked or partly ticked folder becomes unticked; an unticked one comes back, and if it
    /// was hidden by a folder above it, only it returns (its neighbours stay unticked).
    public mutating func toggle(_ path: String, offline: Set<String>, children: (String) -> [String]) {
        if state(path, offline: offline) != .off {
            hidden = hidden.filter { !FolderScope.isInside($0, path) }
            shownOffline = shownOffline.filter { !FolderScope.isInside($0, path) }
            hidden.insert(path)
            return
        }
        hidden = hidden.filter { !FolderScope.isInside($0, path) }
        var guardCount = 0
        while state(path, offline: offline) == .off, guardCount < 64,
              let above = hiders(offline: offline).first(where: { FolderScope.isInside(path, $0) }) {
            guardCount += 1
            hidden.remove(above)
            if offline.contains(above) { shownOffline.insert(above) }
            var node = above
            while node != path, let next = children(node).first(where: { FolderScope.isInside(path, $0) }) {
                for c in children(node) where c != next { hidden.insert(c) }
                node = next
            }
        }
    }

    /// Drops "show anyway" choices for drives that are back.
    public mutating func prune(offline: Set<String>) { shownOffline.formIntersection(offline) }

    public mutating func showAll(offline: Set<String>) {
        hidden = []
        shownOffline.formUnion(offline)
    }
}

extension Database {
    /// Files in the library under `folder`, and how many of them Keepwise moved aside there.
    public func libraryFiles(in folder: String) throws -> (files: Int, movedAside: Int) {
        let (c, a) = FolderScope.condition(folder)
        let r = try query("SELECT SUM(moved_to IS NULL) AS n, SUM(moved_to IS NOT NULL) AS m FROM main.media WHERE \(c)", a).first
        return (Int(r?["n"] as? Int64 ?? 0), Int(r?["m"] as? Int64 ?? 0))
    }

    /// Takes a folder out of the library: its files leave every list. Files on disk are not touched. Everything you
    /// and the AI said about them is kept (AI results by content; your choices, note, tags and first-seen time by
    /// content and name; reviewed marks, history and folder rules by path), so adding the folder again brings it all
    /// back. Files Keepwise moved aside stay listed, so you can still put them back.
    @discardableResult
    public func removeFromLibrary(_ folder: String) throws -> (removed: Int, keptMovedAside: Int) {
        let f = folder.count > 1 && folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        let (c, a) = FolderScope.condition(f)
        let rows = try query("SELECT rowid, record, first_seen FROM main.media WHERE \(c) AND moved_to IS NULL", a)
        let kept = try libraryFiles(in: f).movedAside
        let now = Date().timeIntervalSince1970
        try transaction {
            for row in rows {
                guard let rowid = row["rowid"] as? Int64, let json = row["record"] as? String,
                      let r = try? Database.decoder.decode(MediaRecord.self, from: Data(json.utf8)) else { continue }
                if Self.isContentID(r.sha256) {
                    let choices = RemovedChoices(r)
                    let text = String(data: try Database.encoder.encode(choices), encoding: .utf8) ?? "{}"
                    try run("INSERT OR REPLACE INTO removed_choices(content_id, filename, choices, first_seen, removed_at) VALUES(?,?,?,?,?)",
                            [r.sha256, r.filename, text, row["first_seen"] as? Double, now])
                }
                try run("DELETE FROM media_fts WHERE rowid=?", [rowid])
                try run("DELETE FROM media WHERE rowid=?", [rowid])
            }
        }
        try noteRemoved(f)
        return (rows.count, kept)
    }

    // MARK: the folders you added

    /// You added this folder: "Check for New Files" looks here from now on, also in any part of it you once took out.
    public func noteAdded(_ folder: String) throws {
        let (c, a) = Self.atOrInside(folder)
        try run("DELETE FROM added_folders WHERE left_out=1 AND \(c)", a)
        try run("INSERT INTO added_folders(path) VALUES(?) ON CONFLICT(path) DO UPDATE SET left_out=0", [folder])
    }

    /// You took this folder out: it is no longer looked at, and if it sits inside an added folder it stays out of that one.
    private func noteRemoved(_ folder: String) throws {
        let (c, a) = Self.atOrInside(folder)
        try run("DELETE FROM added_folders WHERE \(c)", a)
        if try addedFolders().contains(where: { folder.hasPrefix($0 + "/") }) {
            try run("INSERT INTO added_folders(path, left_out) VALUES(?,1)", [folder])
        }
    }

    /// The folders you added, without any that sit inside another one of them.
    public func addedFolders() throws -> [String] {
        var out: [String] = []
        for row in try query("SELECT path FROM added_folders WHERE left_out=0 ORDER BY path || '/'") {
            guard let p = row["path"] as? String else { continue }
            if let last = out.last, p.hasPrefix(last + "/") { continue }
            out.append(p)
        }
        return out
    }

    /// Folders taken out of the library: looking for new files skips them.
    func leftOutFolders() throws -> Set<String> {
        Set(try query("SELECT path FROM added_folders WHERE left_out=1").compactMap { $0["path"] as? String })
    }

    private static func atOrInside(_ folder: String) -> (String, [Any?]) {
        ("(path = ? OR substr(path, 1, length(?)) = ?)", [folder, folder + "/", folder + "/"])
    }

    /// Your choices for a file taken out with Remove from Library, if this content came back under the same name.
    /// Handed out once.
    func takeRemovedChoices(contentID: String, filename: String) throws -> (RemovedChoices, Date?)? {
        guard Self.isContentID(contentID),
              let row = try query("SELECT choices, first_seen FROM removed_choices WHERE content_id=? AND filename=?",
                                  [contentID, filename]).first,
              let text = row["choices"] as? String,
              let choices = try? Database.decoder.decode(RemovedChoices.self, from: Data(text.utf8)) else { return nil }
        try run("DELETE FROM removed_choices WHERE content_id=? AND filename=?", [contentID, filename])
        return (choices, (row["first_seen"] as? Double).map(Date.init(timeIntervalSince1970:)))
    }
}

/// What you said about a file, kept when its folder is taken out of the library.
struct RemovedChoices: Codable {
    var userVerdict: Verdict?
    var userNote: String?
    var userTags: [String]?
    var userPeople: [String]?
    var rejectedPeople: [String]?
    var protectedBy: [String]?

    init(_ r: MediaRecord) {
        userVerdict = r.userVerdict; userNote = r.userNote; userTags = r.userTags
        userPeople = r.userPeople; rejectedPeople = r.rejectedPeople; protectedBy = r.protectedBy
    }

    var hasAny: Bool {
        userVerdict != nil || userNote != nil || !(userTags ?? []).isEmpty || !(userPeople ?? []).isEmpty
            || !(rejectedPeople ?? []).isEmpty || !(protectedBy ?? []).isEmpty
    }

    func apply(to r: inout MediaRecord) {
        r.userVerdict = userVerdict; r.userNote = userNote; r.userTags = userTags
        r.userPeople = userPeople; r.rejectedPeople = rejectedPeople; r.protectedBy = protectedBy
    }
}
