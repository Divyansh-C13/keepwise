import Foundation

/// Keep / junk counts the user has given for one key.
public struct LearnedCount: Sendable, Equatable {
    /// Weighted keeps: verdicts plus the ×3 bonus for each file put back from the junk folder.
    public var keep: Int
    public var junk: Int
    /// The part of `keep` that came from put-back bonuses rather than verdicts.
    public var restored: Int
    /// Weighted total, used by the keep model.
    public var total: Int { keep + junk }
    /// Keeps you actually chose (no put-back bonus). Use these when telling the user what they did.
    public var chosenKeep: Int { max(0, keep - restored) }
    public var chosenTotal: Int { chosenKeep + junk }
    /// Files put back from the junk folder (each added `restoreWeight` to `keep`).
    public var putBack: Int { restored / Learning.restoreWeight }
    public init(keep: Int, junk: Int, restored: Int = 0) { self.keep = keep; self.junk = junk; self.restored = restored }
}

/// Learns from your own verdicts. Every keep/junk you give is counted under the file's folder (and its parents),
/// its paperwork class / Gemini category, and its source (WhatsApp, download, camera, screenshot, downloading app).
/// The counts become a shrunken log-odds prior added to the keep model, and rule suggestions.
///
/// Table: `priors(key TEXT PRIMARY KEY, keep INTEGER, junk INTEGER)`.
public enum Learning {
    static let minLabels = 3
    /// A file put back from the junk folder counts as this many keeps in the model.
    public static let restoreWeight = 3
    static let folderDepth = 6
    static let home = NSHomeDirectory()

    static func ensureTable(_ db: Database) {
        try? db.exec("CREATE TABLE IF NOT EXISTS priors(key TEXT PRIMARY KEY, keep INTEGER NOT NULL DEFAULT 0, junk INTEGER NOT NULL DEFAULT 0, restored INTEGER NOT NULL DEFAULT 0)")
        let columns = ((try? db.query("PRAGMA table_info(priors)")) ?? []).compactMap { $0["name"] as? String }
        if !columns.contains("restored") {
            // Library from before put-back bonuses were tracked separately.
            try? db.exec("ALTER TABLE priors ADD COLUMN restored INTEGER NOT NULL DEFAULT 0")
            backfillRestored(db)
        }
    }

    /// One-off upgrade: older libraries mixed put-back bonuses into `keep`. The keeps the user actually chose are still
    /// on the files (user_verdict), so whatever `keep` holds beyond them is treated as put-back bonus. Files no longer in
    /// the library make this err towards fewer suggestions, never towards claiming keeps the user didn't give.
    static func backfillRestored(_ db: Database) {
        var chosen: [String: Int] = [:]
        for row in (try? db.query("SELECT record FROM media WHERE user_verdict IN ('keep','document')")) ?? [] {
            guard let json = row["record"] as? String,
                  let r = try? Database.decoder.decode(MediaRecord.self, from: Data(json.utf8)) else { continue }
            for k in keys(r) { chosen[k, default: 0] += 1 }
        }
        let rows = (try? db.query("SELECT key, keep FROM priors WHERE keep > 0")) ?? []
        try? db.transaction {
            for row in rows {
                guard let k = row["key"] as? String else { continue }
                let extra = Int(row["keep"] as? Int64 ?? 0) - chosen[k, default: 0]
                if extra > 0 { try db.run("UPDATE priors SET restored = ? WHERE key = ?", [extra, k]) }
            }
        }
    }

    // MARK: keys

    /// Folder keys, deepest first: "folder:/a/b/c", "folder:/a/b", … (stops at the home folder / volume root).
    public static func folderKeys(_ folder: String) -> [String] {
        var out: [String] = [], p = folder
        for _ in 0..<folderDepth {
            if p.isEmpty || p == "/" || p == home || p == "/Volumes" || p == "/Users" { break }
            out.append("folder:" + p)
            let parent = Scores.parentPath(p)
            if parent == p { break }
            p = parent
        }
        return out
    }

    public static func classKeys(_ r: MediaRecord) -> [String] {
        var out: [String] = []
        if let c = r.docClass { out.append("class:" + c.lowercased()) }
        if let c = r.ai?.decision?.category, c != "other", c.lowercased() != r.docClass?.lowercased() { out.append("class:" + c) }
        return out
    }

    public static func sourceKeys(_ r: MediaRecord) -> [String] {
        var out: [String] = []
        if (r.heuristics?.whatsapp.score ?? 0) >= 0.5 { out.append("source:whatsapp") }
        if (r.heuristics?.screenshot.score ?? 0) >= 0.5 { out.append("source:screenshot") }
        if r.heuristics?.cameraOriginal == true { out.append("source:camera") }
        if Scores.isDownload(r) { out.append("source:download") }
        if let a = r.origin?.quarantineAgent, !a.isEmpty { out.append("source:agent:" + a.lowercased()) }
        return out
    }

    public static func keys(_ r: MediaRecord) -> [String] { folderKeys(r.folder) + classKeys(r) + sourceKeys(r) }

    // MARK: recording

    /// Call whenever the user sets or clears a verdict. Pass the record as it was BEFORE the change, so a changed
    /// mind (junk → keep) moves the count instead of adding a second one. keep/document count as keep, junk as junk;
    /// review/duplicate/nil count as nothing.
    public static func record(db: Database, record r: MediaRecord, verdict: Verdict?) {
        recordBatch(db: db, changes: [(r, verdict)])
    }

    /// Aggregates many verdict changes in memory and commits all prior updates in a single SQLite transaction.
    public static func recordBatch(db: Database, changes: [(MediaRecord, Verdict?)]) {
        guard !changes.isEmpty else { return }
        ensureTable(db)
        func delta(_ v: Verdict?) -> (Int, Int) {
            switch v { case .keep?, .document?: (1, 0); case .junk?: (0, 1); default: (0, 0) }
        }
        var agg: [String: (keep: Int, junk: Int)] = [:]
        for (r, verdict) in changes {
            let old = delta(r.userVerdict), new = delta(verdict)
            let dk = new.0 - old.0, dj = new.1 - old.1
            guard dk != 0 || dj != 0 else { continue }
            for k in keys(r) {
                var cur = agg[k] ?? (0, 0)
                cur.keep += dk; cur.junk += dj
                agg[k] = cur
            }
        }
        guard !agg.isEmpty else { return }
        try? db.transaction {
            for (k, d) in agg where d.keep != 0 || d.junk != 0 {
                try db.run("INSERT OR IGNORE INTO priors(key, keep, junk) VALUES(?, 0, 0)", [k])
                try db.run("UPDATE priors SET keep = MAX(0, keep + ?), junk = MAX(0, junk + ?) WHERE key = ?", [d.keep, d.junk, k])
            }
        }
    }

    /// The user brought a file back from the junk folder (undo / restore): a strong "keep", counted ×3 in the model,
    /// but tracked in `restored` so suggestions never describe it as files you kept.
    public static func recordRestore(db: Database, record r: MediaRecord) {
        recordRestoreBatch(db: db, records: [r])
    }

    /// Batched version of `recordRestore` for undoing a move batch in a single SQLite transaction.
    public static func recordRestoreBatch(db: Database, records: [MediaRecord]) {
        guard !records.isEmpty else { return }
        ensureTable(db)
        var agg: [String: Int] = [:]
        for r in records {
            for k in keys(r) { agg[k, default: 0] += restoreWeight }
        }
        guard !agg.isEmpty else { return }
        try? db.transaction {
            for (k, dk) in agg {
                try db.run("INSERT OR IGNORE INTO priors(key, keep, junk) VALUES(?, 0, 0)", [k])
                try db.run("UPDATE priors SET keep = MAX(0, keep + ?), restored = restored + ? WHERE key = ?", [dk, dk, k])
            }
        }
    }

    /// Sets the user verdict on `path` and learns from it in one call. Returns false if the path isn't in the library.
    @discardableResult
    public static func setVerdict(db: Database, path: String, verdict: Verdict?) throws -> Bool {
        var before: MediaRecord?
        try db.transaction {
            guard var r = try db.record(path: path) else { return }
            before = r
            try db.logChoice(r, verdict)
            r.userVerdict = verdict
            try db.upsert(r, featurePrint: nil)
        }
        let ok = before != nil
        if ok, let before { record(db: db, record: before, verdict: verdict) }
        return ok
    }

    static func bump(_ db: Database, _ keys: [String], keep: Int, junk: Int) {
        guard keep != 0 || junk != 0 else { return }
        try? db.transaction {
            for k in keys {
                try db.run("INSERT OR IGNORE INTO priors(key, keep, junk) VALUES(?, 0, 0)", [k])
                try db.run("UPDATE priors SET keep = MAX(0, keep + ?), junk = MAX(0, junk + ?) WHERE key = ?", [keep, junk, k])
            }
        }
    }

    // MARK: prior

    public static func loadPriors(db: Database) -> [String: LearnedCount] {
        ensureTable(db)
        var out: [String: LearnedCount] = [:]
        for r in (try? db.query("SELECT key, keep, junk, restored FROM priors WHERE keep + junk > 0")) ?? [] {
            if let k = r["key"] as? String {
                out[k] = LearnedCount(keep: Int(r["keep"] as? Int64 ?? 0), junk: Int(r["junk"] as? Int64 ?? 0),
                                      restored: Int(r["restored"] as? Int64 ?? 0))
            }
        }
        return out
    }

    /// Shrunken log-odds: n/(n+5) · logit((k+1)/(n+2)).
    public static func delta(_ c: LearnedCount) -> Double {
        let n = Double(c.total), k = Double(c.keep)
        let p = (k + 1) / (n + 2)
        return n / (n + 5) * log(p / (1 - p))
    }

    /// Folder keys whose counts came mainly from child folders rather than direct files in that folder:
    /// parent key → dominant child key. Prevents junking a few files in two child folders (e.g. WhatsApp + Screenshots)
    /// from generalising into a suggestion to junk the entire parent subtree (e.g. /Photos/2024).
    public static func dominated(_ priors: [String: LearnedCount]) -> [String: String] {
        var childrenOf: [String: [(String, LearnedCount)]] = [:]
        for (k, c) in priors where k.hasPrefix("folder:") {
            let parent = "folder:" + Scores.parentPath(String(k.dropFirst(7)))
            if parent != k, priors[parent] != nil {
                childrenOf[parent, default: []].append((k, c))
            }
        }
        var out: [String: String] = [:]
        for (parent, kids) in childrenOf {
            guard let pc = priors[parent] else { continue }
            let childKeep = kids.reduce(0) { $0 + $1.1.keep }
            let childJunk = kids.reduce(0) { $0 + $1.1.junk }
            let directTotal = max(0, pc.total - (childKeep + childJunk))
            if directTotal < minLabels, let biggest = kids.max(by: { $0.1.total < $1.1.total }) {
                out[parent] = biggest.0
            }
        }
        return out
    }

    /// Learned adjustment to z for this file: the deepest folder with ≥3 labels (halved per level above the file's
    /// own folder, skipped if all its labels came from a sibling subtree), plus half-weight class and source keys.
    public static func prior(for r: MediaRecord, priors: [String: LearnedCount], dominated: [String: String] = [:]) -> (Double, String?) {
        guard !priors.isEmpty else { return (0, nil) }
        var total = 0.0, best: (Double, String)?
        func note(_ d: Double, _ what: String, _ c: LearnedCount) {
            guard abs(d) > abs(best?.0 ?? 0) else { return }
            // Describe what the user actually did: chosen verdicts, and put-backs separately (never as "kept").
            var said: [String] = []
            if c.chosenTotal > 0 {
                said.append(d > 0
                    ? "you kept \(c.chosenKeep) of \(c.chosenTotal) \(what)"
                    : "you marked \(c.junk) of \(c.chosenTotal) \(what) for cleanup")
            }
            if d > 0, c.putBack > 0 {
                // Folder phrases start with "in …/X", so name the files: "you put back 2 files in …/Camera".
                let n = what.hasPrefix("in ") ? "\(c.putBack.formatted()) \(c.putBack == 1 ? "file" : "files") \(what)" : "\(c.putBack) \(what)"
                said.append(said.isEmpty ? "you put back \(n)" : "put back \(c.putBack)")
            }
            if !said.isEmpty { best = (d, said.joined(separator: " and ")) }
        }
        let chain = folderKeys(r.folder)
        for (level, k) in chain.enumerated() {
            guard let c = priors[k], c.total >= minLabels else { continue }
            if var child = dominated[k] {
                while let deeper = dominated[child] { child = deeper }
                if !chain.contains(child) { continue }
            }
            let d = delta(c) * pow(0.5, Double(level)); total += d
            note(d, "in …/" + ((String(k.dropFirst(7)) as NSString).lastPathComponent), c)
            break
        }
        for k in classKeys(r) + sourceKeys(r) {
            if let c = priors[k], c.total >= minLabels {
                let d = 0.5 * delta(c); total += d
                note(d, label(k), c)
            }
        }
        return (min(3, max(-3, total)), best?.1)
    }

    static func label(_ key: String) -> String {
        if key.hasPrefix("source:agent:") { return "files downloaded with \(key.dropFirst(13))" }
        switch key {
        case "source:whatsapp": return "WhatsApp files"
        case "source:screenshot": return "screenshots"
        case "source:camera": return "camera photos"
        case "source:download": return "downloads"
        default: break
        }
        if key.hasPrefix("class:") { return (Scores.docName(String(key.dropFirst(6))) ?? "") + " files" }
        if key.hasPrefix("folder:") { return "files in …/" + (String(key.dropFirst(7)) as NSString).lastPathComponent }
        return key
    }

    // MARK: suggestions

    public struct Suggestion: Sendable, CustomStringConvertible {
        public var key: String
        public var verdict: Verdict
        /// Files you labelled under this key, and how many of them got `verdict`.
        public var labelled: Int
        public var agreeing: Int
        /// Other files the rule would apply to (no verdict of yours, not protected, not already `verdict`).
        public var count: Int
        public var bytes: Int64

        public init(key: String, verdict: Verdict, labelled: Int, agreeing: Int, count: Int, bytes: Int64) {
            self.key = key
            self.verdict = verdict
            self.labelled = labelled
            self.agreeing = agreeing
            self.count = count
            self.bytes = bytes
        }

        public var description: String {
            let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            if verdict == .junk {
                return "You marked \(agreeing) of \(labelled) \(Learning.label(key)) for cleanup. Mark the other \(count) too (\(size))?"
            }
            return "You kept \(agreeing) of \(labelled) \(Learning.label(key)). Keep the other \(count) too (\(size))?"
        }
    }

    /// Rule suggestions, e.g. "You marked 14 of 14 files in …/Sent for cleanup. Mark the other 212 too (1.2 GB)?"
    public static func suggestions(db: Database) -> [String] { suggestionDetails(db: db).map(\.description) }

    public static func suggestionDetails(db: Database, minLabels: Int = 5, agreement: Double = 0.9) -> [Suggestion] {
        let priors = loadPriors(db: db)
        // A parent folder whose labels all came from one child folder would generalise from that child alone.
        let dom = dominated(priors)
        Scores.ensureIndexes(db: db)
        var out: [Suggestion] = []
        // Suggestions speak for the user ("You kept 6 of 6…"), so they need that many verdicts the user actually gave;
        // put-back bonuses only shape the keep model.
        for (key, c) in priors where c.chosenTotal >= minLabels && dom[key] == nil {
            let v: Verdict, agree: Int
            if Double(c.junk) >= agreement * Double(c.chosenTotal) { (v, agree) = (.junk, c.junk) }
            else if Double(c.chosenKeep) >= agreement * Double(c.chosenTotal) { (v, agree) = (.keep, c.chosenKeep) }
            else { continue }
            guard let (clause, args) = scope(key) else { continue }
            guard let row = try? db.query("""
                SELECT COUNT(*) n, COALESCE(SUM(size_bytes), 0) b FROM media WHERE \(clause) AND \(open(v))
                """, args).first else { continue }
            let n = Int(row["n"] as? Int64 ?? 0)
            guard n > 0 else { continue }
            out.append(Suggestion(key: key, verdict: v, labelled: c.chosenTotal, agreeing: agree, count: n, bytes: row["b"] as? Int64 ?? 0))
        }
        // Two rules can point at the very same files (all WhatsApp files, all in one folder): say it once, by folder.
        var said: Set<String> = []
        func byFolder(_ s: Suggestion) -> Int { s.key.hasPrefix("folder:") ? 1 : 0 }
        return out.sorted { ($0.bytes, $0.count, byFolder($0), $0.key) > ($1.bytes, $1.count, byFolder($1), $1.key) }
            .filter { said.insert("\($0.verdict.rawValue) \($0.count) \($0.bytes)").inserted }
    }

    /// Paths a suggestion would apply to (to show or to act on).
    public static func paths(for s: Suggestion, db: Database, limit: Int = 100_000) -> [String] {
        guard let (clause, args) = scope(s.key) else { return [] }
        return ((try? db.query("SELECT path FROM media WHERE \(clause) AND \(open(s.verdict)) LIMIT ?", args + [limit])) ?? [])
            .compactMap { $0["path"] as? String }
    }

    /// Files a rule may still change: no verdict of yours, present, not already `v`; never protected/sensitive/documents/user units for junk.
    static func open(_ v: Verdict) -> String {
        "+user_verdict IS NULL AND \(ScoreSQL.live) AND "
            + (v == .junk
               ? "COALESCE(verdict,'') NOT IN ('junk','duplicate','document') AND +protected IS NULL AND +sensitive IS NULL AND +doc_class IS NULL AND COALESCE(unit,'') NOT IN ('project','git','photoslibrary','media_library','takeout','ios_backup','package')"
               : "COALESCE(verdict,'') NOT IN ('keep','document')")
    }

    /// For `score-plan`.
    public static var plannedQueries: [(String, String)] {
        ["folder:/a/b", "class:ticket", "source:whatsapp"].compactMap { k in
            scope(k).map { ("suggest \(k.split(separator: ":")[0])", "SELECT COUNT(*) n, COALESCE(SUM(size_bytes), 0) b FROM media WHERE \($0.0) AND \(open(.junk))") }
        }
    }

    /// SQL for the files a key covers. Folder keys cover the subtree (range scan on the folder index).
    static func scope(_ key: String) -> (String, [Any?])? {
        if key.hasPrefix("folder:") {
            let f = String(key.dropFirst(7))
            return ("(folder = ? OR (folder >= ? AND folder < ?))", [f, f + "/", f + "0"])
        }
        if key.hasPrefix("class:") {
            let c = String(key.dropFirst(6))
            return ("(doc_class = ? OR ai_category = ?)", [c, c])
        }
        switch key {
        case "source:whatsapp": return ("whatsapp >= 0.5", [])
        case "source:screenshot": return ("screenshot >= 0.5", [])
        case "source:camera": return ("camera_original = 1", [])
        default: return nil   // downloads / agents live only inside the record JSON
        }
    }
}
