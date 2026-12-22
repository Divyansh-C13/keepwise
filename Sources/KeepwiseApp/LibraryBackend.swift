import Foundation
import KeepwiseCore

// Everything the UI reads or writes in bulk goes through here, on SQLite connections of its own, so the main
// thread never waits on a query or on another process's write lock. Results come back as plain values.

/// What the grid is showing: a filter, an optional search, a sort, and (for bulk actions) extra conditions.
struct ItemQuery: Codable, @unchecked Sendable, Equatable {
    var filter: LibraryFilter
    var search: String = ""
    var sort: LibrarySort = .newest
    /// Extra SQL condition (e.g. "moved_to IS NULL" for move lists).
    var extra: String? = nil
    var refinements: SearchFilters? = nil

    static func == (a: ItemQuery, b: ItemQuery) -> Bool {
        a.filter == b.filter && a.search == b.search && a.sort == b.sort && a.extra == b.extra && a.refinements == b.refinements
    }

    /// Everything here is in the list index, so a list is put in order without reading the files' records.
    /// (Folder then name rather than path: the same order, but already in the index.)
    var orderBy: String {
        (filter.groupColumn.map { "\($0), " } ?? "") + sort.sql + ", folder, filename"
    }

    var groupingMode: DaySection.Mode {
        if let c = filter.groupColumn { return c == "unit" ? .unit : .docClass }
        return sort.isDate ? .day : .none
    }
}

struct ItemPage: Sendable {
    var items: [MediaItem]
    var sections: [DaySection]
    var indexByPath: [String: Int]
    var sectionStarts: [Int]
    /// Everything matching, even past the page limit.
    var total: Int
    /// PRAGMA data_version when this page was read.
    var version: Int64
}

struct QuotaRow: Sendable, Equatable {
    let account: String
    let model: String
    let requests: Int
    let tokens: Int
    let errors: Int
    let exhausted: Bool
}

/// Counts and sizes for the sidebar, the sorting bar, smart views and the cleanup deck.
struct LibraryFacets: Sendable {
    var counts: [LibraryFilter: Int] = [:]
    var bytes: [LibraryFilter: Int64] = [:]
    var kinds: [(MediaKind, Int)] = []
    var issues: [IssueKind: Int] = [:]
    /// Issues on files still in place (not moved out by Keepwise, not missing): count and bytes.
    var openIssues: [IssueKind: (Int, Int64)] = [:]
    var toReview = 0
    var freedBytes: Int64 = 0
    var total = 0
    var version: Int64 = 0
}

/// Longer lists behind the sidebar (top categories, places, folders, people, tags) and the people graph.
struct LibraryLists: Sendable {
    var categories: [(String, Int)] = []
    var places: [(String, Int)] = []
    var folders: [(String, Int)] = []
    var people: [(String, Int)] = []
    var suggested: [String: Int] = [:]
    var tags: [(String, Int)] = []
    var persons: [Person] = []
    var edges: [PersonEdge] = []
    /// Folder-as-one types still in place: type, count, bytes.
    var units: [(String, Int, Int64)] = []
    var docClasses: [(String, Int)] = []
}

/// One card on the Overview cleanup deck.
struct CleanupCard: Identifiable, Sendable {
    enum Source: Hashable, Sendable { case issue(IssueKind), unit(String), duplicates, safeToClear }
    var id: Source { source }
    let source: Source
    let title: String
    let detail: String
    let symbol: String
    let count: Int
    let bytes: Int64
    let samples: [MediaItem]
    /// The list "Review" opens.
    let filter: LibraryFilter
}

/// A batch Keepwise moved out, read from its `keepwise-moves-*.json` undo log.
struct MoveBatch: Identifiable, Sendable {
    var id: String { log.path }
    let log: URL
    let date: Date
    let manifest: LibraryActions.MoveManifest
    var count: Int { manifest.count }
    var unavailable: Int { manifest.issues.count }
    var stillMoved: Int { manifest.ready.count }
    var trashCount: Int { manifest.trashable.count }
    var summary: String {
        var parts: [String] = []
        if stillMoved > 0 { parts.append("\(stillMoved.formatted()) in Cleanup folder") }
        if manifest.returned > 0 { parts.append("\(manifest.returned.formatted()) put back") }
        if manifest.trashed > 0 { parts.append("\(manifest.trashed.formatted()) sent to Trash") }
        if unavailable > 0 { parts.append("\(unavailable.formatted()) need attention") }
        return parts.joined(separator: " · ")
    }
    var sidecarCount: Int { manifest.trashable.lazy.compactMap(\.sidecarTo).count }
    let destination: URL
}

actor LibraryReader {
    let db: Database
    /// KEEPWISE_TIMING=1 logs each UI query's time to stderr.
    private let timing = ProcessInfo.processInfo.environment["KEEPWISE_TIMING"] == "1"

    init(url: URL = Keepwise.defaultDatabaseURL) throws {
        db = try Database(url: url)
        // Reads come through the memory-mapped file; a big private page cache per connection is wasted memory.
        try db.exec("PRAGMA cache_size=-8192")
    }

    private func timed<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        guard timing else { return try body() }
        let t = Date()
        defer { FileHandle.standardError.write("[timing] \(name): \(Int(Date().timeIntervalSince(t) * 1000)) ms\n".data(using: .utf8)!) }
        return try body()
    }

    func dataVersion() -> Int64 { (try? db.query("PRAGMA data_version").first?.values.first as? Int64) ?? 0 }

    // MARK: folder scope

    /// The folder (with its subfolders) everything is narrowed to, or nil for the whole library.
    private(set) var scope: String?
    /// Unticked folders (and offline drives) left out of everything.
    private(set) var hiding: [String] = []

    /// Narrows every list, count, card and the Overview to one folder, minus unticked folders. Temporary views named
    /// `listing` (lists and counts) and `media` (the full records) on this connection do the narrowing, so the queries
    /// themselves don't change; the folder tree reads `main.media` directly and always sees everything.
    func setScope(_ folder: String?, hiding: [String] = []) throws {
        guard folder != scope || hiding != self.hiding else { return }
        try db.exec("DROP VIEW IF EXISTS temp.media")
        let cond = FolderScope.literalCondition(folder: folder, hiding: hiding)
        if let cond { try db.exec("CREATE TEMP VIEW media AS SELECT rowid AS rowid, * FROM main.media WHERE \(cond)") }
        try db.setListing(cond)
        scope = folder
        self.hiding = hiding
    }

    /// The list index has just been built (by the writer): switch this connection over to it.
    func useListIndex() throws { try db.setListing(FolderScope.literalCondition(folder: scope, hiding: hiding)) }

    /// Folder tree numbers (whole library) and which folders you've reviewed.
    func folderState() throws -> ([FolderStat], [String: FolderReview], FolderNotes) {
        (try db.folderStats(), try db.folderReviews(), try db.folderNotes())
    }

    func fileTypes(in folder: String) throws -> [String: Int] { try db.fileTypes(in: folder) }

    /// Undecided "review" files under a folder (for "mark reviewed and keep the rest").
    func undecidedReview(in folder: String, excluding hidden: [String]) throws -> [String] {
        guard let c = FolderScope.literalCondition(folder: folder, hiding: hidden) else { return [] }
        return try db.query("""
            SELECT \(Database.listedPath) AS path FROM \(db.wholeListing) WHERE \(c) AND \(ScoreSQL.keepRest)
            """).compactMap { $0["path"] as? String }
    }

    // MARK: grid

    private func whereClause(_ q: ItemQuery) throws -> (String, [Any?])? {
        var (clause, args) = q.filter.sql
        if let e = q.extra { clause = "(\(clause)) AND \(e)" }
        for (part, value) in q.refinements?.conditions ?? [] {
            clause = "(\(clause)) AND (\(part))"
            args.append(value)
        }
        let s = q.search.trimmingCharacters(in: .whitespaces)
        if !s.isEmpty {
            guard let expression = Database.searchExpression(s) else { return nil }
            clause = "(\(clause)) AND " + Database.searchPredicate
            args.append(expression)
        }
        return (clause, args)
    }

    /// `countAll: false` skips counting past the limit (the quick first screenful).
    func items(_ q: ItemQuery, limit: Int, countAll: Bool = true) throws -> ItemPage {
        try timed("items \(q.filter.title) / \(q.sort.short) ≤\(limit)") {
            try db.stoppingWhenCancelled { try loadItems(q, limit: limit, countAll: countAll) }
        }
    }

    /// The photos read most recently, to show a first scan at work.
    func latestPhotos(_ n: Int) -> [MediaItem] {
        ((try? db.query("SELECT \(Self.itemColumns) FROM listing AS media WHERE kind='photo' AND sensitive IS NULL AND missing IS NULL ORDER BY rowid DESC LIMIT \(n)")) ?? [])
            .map(MediaItem.init(row:))
    }

    /// A list, straight from the list index: the rows' records are never read.
    private func list(_ columns: String, where clause: String, _ args: [Any?], orderBy: String, limit: Int? = nil) throws -> [[String: Any]] {
        try db.query("SELECT \(columns) FROM listing AS media WHERE \(clause) ORDER BY \(orderBy)" + (limit.map { " LIMIT \($0)" } ?? ""), args)
    }

    private static let itemColumns = """
        path, filename, kind, verdict, title, best_date, place, ai_keep, ai_category, whatsapp, screenshot, near_dup_group, sha256,
        exact_dup_of, protected, issues, best_of_group, size_bytes, unit, sensitive, doc_class, missing, moved_to, keep_p,
        relevance, priority, expires
        """

    /// Exact copies borrow their original's title (the original may be outside the folder you're looking at).
    private func titles(for shas: [String]) throws -> [String: String] {
        guard !shas.isEmpty, let json = String(data: try JSONEncoder().encode(shas), encoding: .utf8) else { return [:] }
        let rows = try db.query("""
            SELECT sha256, title FROM \(db.wholeListing) WHERE title IS NOT NULL AND exact_dup_of IS NULL
            AND sha256 IN (SELECT value FROM json_each(?))
            """, [json])
        return Dictionary(rows.compactMap { r in (r["sha256"] as? String).flatMap { s in (r["title"] as? String).map { (s, $0) } } },
                          uniquingKeysWith: { a, _ in a })
    }

    /// How many files each folder unit holds (only in its record, so just for the units on this page).
    private func unitFiles(_ paths: [String]) throws -> [String: Int] {
        var out: [String: Int] = [:]
        for p in paths.prefix(2_000) {
            if let n = try db.query("SELECT json_extract(record, '$.unitFiles') n FROM main.media WHERE path=?", [p]).first?["n"] as? Int64 { out[p] = Int(n) }
        }
        return out
    }

    private func loadItems(_ q: ItemQuery, limit: Int, countAll: Bool) throws -> ItemPage {
        try Task.checkCancellation()
        let version = dataVersion()
        guard let (clause, args) = try whereClause(q) else {
            return ItemPage(items: [], sections: [], indexByPath: [:], sectionStarts: [], total: 0, version: version)
        }
        var items = try list(Self.itemColumns, where: clause, args, orderBy: q.orderBy, limit: limit).map(MediaItem.init(row:))
        try Task.checkCancellation()
        let borrowed = try titles(for: items.filter { $0.title == nil && $0.exactCopy }.map(\.sha))
        let units = try unitFiles(items.filter { $0.unit != nil }.map(\.path))
        if !borrowed.isEmpty || !units.isEmpty {
            for i in items.indices {
                if items[i].title == nil, items[i].exactCopy { items[i].title = borrowed[items[i].sha] }
                if items[i].unit != nil { items[i].unitFiles = units[items[i].path] }
            }
        }
        var total = items.count
        if items.count >= limit && countAll {
            total = Int((try db.query("SELECT COUNT(*) n FROM listing AS media WHERE \(clause)", args).first?["n"] as? Int64) ?? Int64(items.count))
        }
        try Task.checkCancellation()
        let sections = DaySection.group(items, mode: q.groupingMode)
        let indexByPath = Dictionary(items.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { a, _ in a })
        var sectionStarts: [Int] = []
        sectionStarts.reserveCapacity(sections.count)
        var at = 0
        for s in sections { sectionStarts.append(at); at += s.items.count }
        return ItemPage(items: items, sections: sections, indexByPath: indexByPath, sectionStarts: sectionStarts, total: total, version: version)
    }

    /// Every path matching (no page limit) — for Move list / Export / bulk verdicts.
    func paths(_ q: ItemQuery) throws -> [String] {
        guard let (clause, args) = try whereClause(q) else { return [] }
        return try list("path", where: clause, args, orderBy: q.orderBy).compactMap { $0["path"] as? String }
    }

    /// The next files to review: `batch` of them (nil = all) from where you left off, and the one after.
    func reviewQueue(_ q: ItemQuery, saved: String?, batch: Int?) throws -> (paths: [String], start: Int, following: String?) {
        guard let (clause, args) = try whereClause(q) else { return ([], 0, nil) }
        let all = try list("path", where: clause, args, orderBy: q.orderBy).compactMap { $0["path"] as? String }
        guard let batch else { return (all, ReviewPosition.start(all, saved: saved), nil) }
        return ReviewPosition.batch(all, saved: saved, size: batch)
    }

    /// The given paths that are still in place (not moved out by Keepwise, not missing).
    /// Unindexed paths are excluded (matching LibraryActions.partition safety).
    func inPlace(_ paths: [String]) -> [String] {
        var out: [String] = []
        for chunk in stride(from: 0, to: paths.count, by: 500).map({ Array(paths[$0..<min($0 + 500, paths.count)]) }) {
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            let rows = (try? db.query("SELECT path, moved_to, missing FROM main.media WHERE path IN (\(placeholders))", chunk)) ?? []
            var inPlaceSet = Set<String>()
            for r in rows {
                guard let p = r["path"] as? String else { continue }
                if r["moved_to"] == nil && (r["missing"] as? Int64 ?? 0) == 0 { inPlaceSet.insert(p) }
            }
            out += chunk.filter { inPlaceSet.contains($0) }
        }
        return out
    }

    func aiSelection(query: ItemQuery, folder: String?, selected: [String]?, whole: Bool, hidden: [String]) throws -> ([String], Int) {
        let eligSQL = AIPipeline.eligibleSQL(recheck: selected != nil)
        if let selected {
            var eligible: [String] = []
            for start in stride(from: 0, to: selected.count, by: 400) {
                try Task.checkCancellation()
                let chunk = Array(selected[start..<min(start + 400, selected.count)])
                let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
                let ok = Set(try db.query("SELECT path FROM media WHERE path IN (\(placeholders)) AND \(eligSQL)", chunk)
                    .compactMap { $0["path"] as? String })
                eligible += chunk.filter { ok.contains($0) }
            }
            return (eligible, max(0, selected.count - eligible.count))
        }
        if whole {
            let visible = FolderScope.literalCondition(folder: nil, hiding: hidden) ?? "1=1"
            let total = Int(try db.query("SELECT COUNT(*) n FROM \(db.wholeListing) WHERE \(visible)").first?["n"] as? Int64 ?? 0)
            let eligible = try db.query("SELECT path FROM main.media WHERE \(visible) AND \(eligSQL) ORDER BY best_date DESC, path")
                .compactMap { $0["path"] as? String }
            return (eligible, max(0, total - eligible.count))
        }
        guard folder == scope else { throw CancellationError() }
        guard let (clause, args) = try whereClause(query) else { return ([], 0) }
        let total = Int(try db.query("SELECT COUNT(*) n FROM listing AS media WHERE \(clause)", args).first?["n"] as? Int64 ?? 0)
        // Who may be sent is decided from the full record, so only the rows this list matches are read.
        let ok = Set(try db.query("SELECT path FROM main.media WHERE rowid IN (SELECT rowid FROM listing AS media WHERE \(clause)) AND \(eligSQL)", args)
            .compactMap { $0["path"] as? String })
        let eligible = try list("path", where: clause, args, orderBy: query.orderBy).compactMap { $0["path"] as? String }.filter(ok.contains)
        return (eligible, max(0, total - eligible.count))
    }

    /// Reads one record directly from `main.media` (bypasses any active folder-scope temp view, with NFC/NFD fallback).
    func record(path: String) -> MediaRecord? {
        var row = (try? db.query("SELECT record FROM main.media WHERE path=?", [path]))?.first
        if row == nil {
            for alt in [path.precomposedStringWithCanonicalMapping, path.decomposedStringWithCanonicalMapping] where alt != path {
                if let r = (try? db.query("SELECT record FROM main.media WHERE path=?", [alt]))?.first { row = r; break }
            }
        }
        guard let s = row?["record"] as? String else { return nil }
        return try? Database.decoder.decode(MediaRecord.self, from: Data(s.utf8))
    }

    func comparisonRecords(_ request: ComparisonRequest) throws -> [MediaRecord] {
        // The original may be outside the currently scoped folder, so query main.media directly.
        var paths = request.paths
        if let group = request.group, let anchor = paths.first,
           record(path: anchor)?.nearDuplicateGroup == group {
            paths += try db.query("""
                SELECT path FROM media WHERE near_dup_group=? AND path<>? AND missing IS NULL AND moved_to IS NULL
                ORDER BY best_of_group DESC, path
                """, [group, anchor]).compactMap { $0["path"] as? String }
        }
        return paths.compactMap { record(path: $0) }
    }

    func records(_ paths: [String]) -> [MediaRecord] { paths.compactMap { record(path: $0) } }

    /// Paths among `paths` that currently have a manual Keep choice (`user_verdict = 'keep'`).
    func manuallyKeptPaths(in paths: [String]) -> [String] {
        var out: [String] = []
        for start in stride(from: 0, to: paths.count, by: 500) {
            let chunk = Array(paths[start..<min(start + 500, paths.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            let rows = (try? db.query("SELECT path FROM main.media WHERE user_verdict='keep' AND path IN (\(placeholders))", chunk)) ?? []
            out += rows.compactMap { $0["path"] as? String }
        }
        return out
    }

    func reviewedToday() -> Int { (try? db.reviewedToday()) ?? 0 }

    func hasFiles(under folder: String) -> Bool {
        let (c, a) = FolderScope.condition(folder)
        return ((try? db.query("SELECT 1 FROM main.media WHERE \(c) LIMIT 1", a)) ?? []).isEmpty == false
    }

    func faces(sha: String) -> [Database.FaceRow] {
        ((try? db.faces(sha: sha)) ?? []).filter { $0.info.pixels >= 24 }.sorted { $0.info.x < $1.info.x }
    }

    func faceLocation(id: Int64) -> (path: String, sha: String, box: FaceInfo)? {
        guard let f = (try? db.query("SELECT sha256, x, y, w, h FROM main.faces WHERE id=?", [id]))?.first,
              let sha = f["sha256"] as? String,
              let path = (try? db.query("SELECT path FROM main.media WHERE sha256=?", [sha]))?
                  .compactMap({ $0["path"] as? String })
                  .first(where: { FileManager.default.fileExists(atPath: $0) }) else { return nil }
        return (path, sha, FaceInfo(x: f["x"] as? Double ?? 0, y: f["y"] as? Double ?? 0, w: f["w"] as? Double ?? 0,
                                    h: f["h"] as? Double ?? 0, quality: nil, pixels: 0))
    }

    func faceIds(person id: Int64, limit: Int = 24) -> [Int64] {
        ((try? db.faceIds(person: id, limit: limit)) ?? []).map(\.id)
    }

    func quotaRows(day: String) -> [QuotaRow] {
        ((try? db.quotaRows(day: day)) ?? []).compactMap { r in
            guard let a = r["account"] as? String, let m = r["model"] as? String else { return nil }
            return QuotaRow(account: a, model: m,
                            requests: Int(r["requests"] as? Int64 ?? 0),
                            tokens: Int(r["tokens"] as? Int64 ?? 0),
                            errors: Int(r["errors"] as? Int64 ?? 0),
                            exhausted: (r["exhausted"] as? Int64 ?? 0) != 0)
        }
    }

    func spendUSD(day: String, provider: String) -> Double {
        (try? db.spendUSD(day: day, provider: provider)) ?? 0
    }

    func claudeUsage() -> [ClaudeUsageLine] { (try? db.claudeUsage()) ?? [] }
    func claudeSpentToday() -> [String: Double] { (try? db.claudeSpentToday()) ?? [:] }
    func geminiUsage(since day: String?) -> [GeminiUsageLine] { (try? db.geminiUsage(since: day)) ?? [] }
    func aiDailyLog(provider: String) -> [Database.AIDailyLine] { (try? db.aiDailyLog(provider: provider)) ?? [] }
    func recentAIChecks(provider: String) -> [Database.AICheckLine] { (try? db.recentAIChecks(provider: provider)) ?? [] }

    /// Volumes referenced by any file in the library (including missing files on unplugged drives), plus which ones have missing rows.
    func volumeStatus() -> (all: Set<String>, missing: Set<String>) {
        var all = Set<String>(), miss = Set<String>()
        for r in (try? db.query("SELECT DISTINCT folder, COALESCE(missing, 0) AS miss FROM \(db.wholeListing) WHERE folder >= '/Volumes/' AND folder < '/Volumes0' AND moved_to IS NULL")) ?? [] {
            guard let f = r["folder"] as? String, let vol = DriveRecovery.volume(f) else { continue }
            all.insert(vol)
            if (r["miss"] as? Int64 ?? 0) != 0 { miss.insert(vol) }
        }
        return (all, miss)
    }

    // MARK: counts (a handful of grouped passes over the list index)

    func facets() throws -> LibraryFacets { try timed("facets (all counts)") { try db.stoppingWhenCancelled { try loadFacets() } } }

    private func loadFacets() throws -> LibraryFacets {
        var f = LibraryFacets()
        f.version = dataVersion()
        func i(_ r: [String: Any], _ k: String) -> Int { Int(r[k] as? Int64 ?? 0) }
        // Kinds: count-only, straight off media_kind. Their sum gives the 1% offset for "big".
        let kc = Dictionary(uniqueKeysWithValues: try timed("  kinds") { try db.query("SELECT kind, COUNT(*) n FROM listing AS media GROUP BY kind") }.compactMap { r in
            (r["kind"] as? String).flatMap(MediaKind.init).map { ($0, i(r, "n")) }
        })
        let big = try timed("  big threshold") { try bigThreshold(total: kc.values.reduce(0, +)) }
        f.counts[.newFiles] = Int(try db.query("SELECT COUNT(*) n FROM listing AS media WHERE " + FolderScope.fresh("media")).first?["n"] as? Int64 ?? 0)
        let safe = ScoreSQL.cleanupEligibility
        let stale = "size_bytes>=\(big) AND (relevance<0.2 OR relevance IS NULL) AND moved_to IS NULL AND missing IS NULL"
        let rows = try timed("  facet pass") { try db.query("""
            SELECT verdict, COUNT(*) n, SUM(size_bytes) b,
              SUM(\(ScoreSQL.homeReview)) waiting, SUM(iif(\(ScoreSQL.homeReview), size_bytes, 0)) waitingb,
              SUM(\(ScoreSQL.postponed)) later, SUM(iif(\(ScoreSQL.postponed), size_bytes, 0)) laterb,
              SUM(analyzed_at IS NULL AND exact_dup_of IS NULL) un, SUM(iif(analyzed_at IS NULL AND exact_dup_of IS NULL, size_bytes, 0)) unb,
              SUM(exact_dup_of IS NOT NULL AND moved_to IS NULL AND missing IS NULL) dup,
              SUM(iif(exact_dup_of IS NOT NULL AND moved_to IS NULL AND missing IS NULL, size_bytes, 0)) dupb,
              SUM(whatsapp>=0.5) wa, SUM(screenshot>=0.5 OR ai_category='screenshot_screen') ss, SUM(faces>0) ppl,
              SUM(lat IS NOT NULL) loc, SUM(near_dup_group IS NOT NULL) near, SUM(protected IS NOT NULL) prot,
              SUM(people_suggested IS NOT NULL) conf,
              SUM(sensitive IS NOT NULL) sens, SUM(iif(sensitive IS NOT NULL, size_bytes, 0)) sensb,
              SUM(missing IS NOT NULL) miss, SUM(iif(missing IS NOT NULL, size_bytes, 0)) missb,
              SUM(iif(moved_to IS NOT NULL, size_bytes, 0)) movedb,
              SUM(unit IS NOT NULL) units, SUM(iif(unit IS NOT NULL, size_bytes, 0)) unitb,
              SUM(doc_class IS NOT NULL) docs, SUM(iif(doc_class IS NOT NULL, size_bytes, 0)) docb,
              SUM(\(LibraryFilter.expiredSQL)) exp, SUM(iif(\(LibraryFilter.expiredSQL), size_bytes, 0)) expb,
              SUM(iif(\(safe), 1, 0)) safe, SUM(iif(\(safe), size_bytes, 0)) safeb,
              SUM(iif(\(stale), 1, 0)) big, SUM(iif(\(stale), size_bytes, 0)) bigb,
              SUM(missing IS NULL AND moved_to IS NULL) open, SUM(iif(missing IS NULL AND moved_to IS NULL, size_bytes, 0)) openb
            FROM listing AS media GROUP BY verdict
            """) }
        func b(_ r: [String: Any], _ k: String) -> Int64 { (r[k] as? Int64) ?? Int64(r[k] as? Double ?? 0) }
        func add(_ filter: LibraryFilter, _ n: Int, _ bytes: Int64 = 0) {
            f.counts[filter, default: 0] += n
            f.bytes[filter, default: 0] += bytes
        }
        for r in rows {
            let v = (r["verdict"] as? String).flatMap(Verdict.init(rawValue:))
            add(.all, i(r, "n"), b(r, "b"))
            f.toReview += i(r, "waiting")
            add(.needsEyes, i(r, "waiting"), b(r, "waitingb"))
            add(.postponed, i(r, "later"), b(r, "laterb"))
            if let v {
                // Junk and copies count only files still in place (moved-out and missing ones aren't offered again).
                if v == .junk || v == .duplicate { add(.verdict(v), i(r, "open"), b(r, "openb")) } else { add(.verdict(v), i(r, "n"), b(r, "b")) }
                if v != .duplicate { add(.verdict(.duplicate), i(r, "dup"), b(r, "dupb")) }
                if v == .junk { add(.safeToClear, i(r, "safe"), b(r, "safeb")) }
            } else {
                add(.unanalysed, i(r, "un"), b(r, "unb"))
                add(.verdict(.duplicate), i(r, "dup"), b(r, "dupb"))
            }
            add(.whatsapp, i(r, "wa")); add(.screenshots, i(r, "ss")); add(.people, i(r, "ppl")); add(.located, i(r, "loc"))
            add(.nearDuplicates, i(r, "near")); add(.protected, i(r, "prot")); add(.toConfirm, i(r, "conf"))
            add(.sensitive, i(r, "sens"), b(r, "sensb")); add(.missing, i(r, "miss"), b(r, "missb"))
            add(.units, i(r, "units"), b(r, "unitb")); add(.paperwork, i(r, "docs"), b(r, "docb"))
            add(.expiring, i(r, "exp"), b(r, "expb")); add(.bigStale, i(r, "big"), b(r, "bigb"))
            f.freedBytes += b(r, "movedb")
        }
        f.total = f.counts[.all] ?? 0
        f.kinds = MediaKind.allCases.compactMap { k in kc[k].map { (k, $0) } }
        f.counts[.videos] = kc[.video] ?? 0
        // Issues: one row per distinct combination, split here.
        for r in try db.query("""
            SELECT issues, (\(ScoreSQL.openIssue)) open, COUNT(*) n, SUM(size_bytes) b
            FROM listing AS media WHERE issues IS NOT NULL GROUP BY issues, open
            """) {
            let open = i(r, "open") != 0
            for s in (r["issues"] as? String ?? "").split(separator: ",") {
                guard let k = IssueKind(rawValue: String(s)) else { continue }
                if open {
                    f.issues[k, default: 0] += i(r, "n")
                    let cur = f.openIssues[k] ?? (0, 0)
                    f.openIssues[k] = (cur.0 + i(r, "n"), cur.1 + b(r, "b"))
                }
            }
        }
        return f
    }

    /// "Big": over 100 MB, or in the top 1% by size (at least 10 MB) for libraries of small files.
    private func bigThreshold(total: Int) throws -> Int64 {
        let p99 = try db.query("SELECT size_bytes s FROM listing AS media ORDER BY size_bytes DESC LIMIT 1 OFFSET \(total / 100)")
            .first?["s"] as? Int64 ?? 104_857_600
        return min(104_857_600, max(10_485_760, p99))
    }

    func lists() throws -> LibraryLists { try timed("lists (sidebar)") { try db.stoppingWhenCancelled { try loadLists() } } }

    private func loadLists() throws -> LibraryLists {
        var l = LibraryLists()
        func pairs(_ sql: String) throws -> [(String, Int)] {
            try timed("  " + sql.prefix(40)) { try db.query(sql) }.compactMap { r in (r["k"] as? String).map { ($0, Int(r["n"] as? Int64 ?? 0)) } }
        }
        l.categories = try pairs("SELECT ai_category k, COUNT(*) n FROM listing AS media WHERE ai_category IS NOT NULL GROUP BY k ORDER BY n DESC LIMIT 60")
        l.places = try pairs("SELECT place k, COUNT(*) n FROM listing AS media WHERE place IS NOT NULL GROUP BY k ORDER BY n DESC LIMIT 200")
        l.folders = try pairs("SELECT folder k, COUNT(*) n FROM listing AS media WHERE folder IS NOT NULL GROUP BY k ORDER BY n DESC LIMIT 100")
        l.docClasses = try pairs("SELECT doc_class k, COUNT(*) n FROM listing AS media WHERE doc_class IS NOT NULL GROUP BY k ORDER BY n DESC")
        /// Comma-joined name lists, grouped first so Swift only splits each distinct combination once.
        func split(_ col: String) throws -> [String: Int] {
            var out: [String: Int] = [:]
            for (s, n) in try pairs("SELECT \(col) k, COUNT(*) n FROM listing AS media WHERE \(col) IS NOT NULL GROUP BY k") {
                for name in s.split(separator: ",") { out[name.trimmingCharacters(in: .whitespaces).lowercased(), default: 0] += n }
            }
            return out
        }
        var ppl = try split("people")
        let sug = try split("people_suggested")
        l.suggested = sug
        for (k, _) in sug where ppl[k] == nil { ppl[k] = 0 }
        l.people = ppl.sorted { ($0.value, sug[$0.key] ?? 0) > ($1.value, sug[$1.key] ?? 0) }.prefix(200).map { ($0.key, $0.value) }
        l.tags = try split("tags").sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
        l.units = try db.query("""
            SELECT unit, COUNT(*) n, SUM(size_bytes) b FROM listing AS media WHERE unit IS NOT NULL AND \(LibraryFilter.inPlace)
            GROUP BY unit ORDER BY b DESC
            """).compactMap { r in (r["unit"] as? String).map { ($0, Int(r["n"] as? Int64 ?? 0), r["b"] as? Int64 ?? 0) } }
        l.persons = timed("  persons") { (try? db.persons()) ?? [] }
        l.edges = timed("  edges") { (try? db.edges()) ?? [] }
        return l
    }

    // MARK: overview

    func overview() -> OverviewData { timed("overview") { db.stoppingWhenCancelled { OverviewData.load(db, scope: scope) } } }

    /// Which cameras took them (sampled; only asked for when Library details is open).
    func cameras() -> (list: [(String, Int)], sampled: Bool) {
        timed("cameras") { db.stoppingWhenCancelled { (try? db.cameraCounts(limit: 6)) ?? ([], false) } }
    }

    func cleanupCards(_ facets: LibraryFacets, units: [(String, Int, Int64)]) -> [CleanupCard] {
        timed("cleanup deck") { db.stoppingWhenCancelled { loadCleanupCards(facets, units: units) } }
    }

    private func loadCleanupCards(_ facets: LibraryFacets, units: [(String, Int, Int64)]) -> [CleanupCard] {
        var cards: [CleanupCard] = []
        /// A few examples of each kind, ones with something to see first.
        func samples(_ clause: String, _ args: [Any?] = []) -> [MediaItem] {
            ((try? list(Self.itemColumns, where: "\(clause) AND \(LibraryFilter.inPlace)", args,
                        orderBy: "CASE kind WHEN 'photo' THEN 0 WHEN 'video' THEN 1 WHEN 'document' THEN 2 ELSE 3 END, size_bytes DESC", limit: 6)) ?? [])
                .map(MediaItem.init(row:))
        }
        if let n = facets.counts[.safeToClear], n > 0 {
            let (c, a) = LibraryFilter.safeToClear.sql
            cards.append(CleanupCard(source: .safeToClear, title: "Suggested cleanup", detail: "Review these suggestions before deciding what to move.",
                                     symbol: "sparkles", count: n, bytes: facets.bytes[.safeToClear] ?? 0, samples: samples(c, a), filter: .safeToClear))
        }
        // Only copies that may go: one you kept, or one in a project folder, is no cleanup suggestion.
        let copies = (try? db.query("SELECT COUNT(*) n, SUM(size_bytes) b FROM listing WHERE verdict='duplicate' AND \(LibraryFilter.inPlace)"))?.first
        if let n = (copies?["n"] as? Int64).map(Int.init), n > 0 {
            cards.append(CleanupCard(source: .duplicates, title: "Exact copies", detail: "Keepwise verifies each original again before moving a copy.",
                                     symbol: "square.on.square", count: n, bytes: copies?["b"] as? Int64 ?? 0,
                                     samples: samples("verdict='duplicate'"), filter: .verdict(.duplicate)))
        }
        for (k, v) in facets.openIssues.sorted(by: { $0.value.1 > $1.value.1 }) where v.0 > 0 && k != .whatsapp && k != .screenshot && k != .duplicate {
            cards.append(CleanupCard(source: .issue(k), title: k.title, detail: k.cleanupDetail, symbol: k.symbol, count: v.0, bytes: v.1,
                                     samples: samples("(','||issues||',') LIKE ? AND \(ScoreSQL.openIssue)", ["%,\(k.rawValue),%"]), filter: .issue(k)))
        }
        // Never offer user-valued folder units (code projects, Photos libraries, iWork packages, backups) in the Clean up deck.
        let keepUnits: Set<String> = ["project", "git", "photoslibrary", "media_library", "package", "ios_backup", "vm", "takeout"]
        for (u, n, bytes) in units where !keepUnits.contains(u) {
            cards.append(CleanupCard(source: .unit(u), title: u.unitTitle, detail: "Whole folders judged as one item.", symbol: u.unitSymbol,
                                     count: n, bytes: bytes, samples: samples("unit=?", [u]), filter: .unitKind(u)))
        }
        return cards
    }

    // MARK: learning

    /// "You junked 14 of 14 files in …/Sent — junk the other 212?" rules learned from your own verdicts.
    func suggestions() -> [Learning.Suggestion] { timed("learning suggestions") { Array(Learning.suggestionDetails(db: db).prefix(3)) } }
    func paths(for s: Learning.Suggestion) -> [String] { Learning.paths(for: s, db: db) }

    // MARK: move history

    /// Batches from the undo logs in past move destinations (remembered by the app, plus any found via moved files).
    func moveBatches(destinations: [String]) -> [MoveBatch] {
        // The same folder can be reached by different spellings (/tmp vs /private/tmp, a symlinked drive):
        // compare real paths so one move log is listed once.
        func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
        var roots: [String] = []
        var seenRoots = Set<String>()
        func addRoot(_ path: String) { if seenRoots.insert(real(path)).inserted { roots.append(path) } }
        destinations.forEach(addRoot)
        for r in (try? db.query("SELECT DISTINCT folder FROM \(db.wholeListing) WHERE moved_to IS NOT NULL")) ?? [] {
            if let f = r["folder"] as? String { addRoot((f as NSString).deletingLastPathComponent) }
        }
        let fm = FileManager.default
        var out: [MoveBatch] = []
        var seenLogs = Set<String>()
        for root in roots {
            let dir = URL(fileURLWithPath: root, isDirectory: true)
            for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where Keepwise.ownFiles.contains(where: { u.lastPathComponent.hasPrefix($0) }) && (u.pathExtension == "json" || u.pathExtension == "jsonl") {
                if Task.isCancelled { return [] }
                guard seenLogs.insert(real(u.path)).inserted else { continue }
                guard let manifest = try? LibraryActions.manifest(log: u, db: db, verify: false), manifest.count > 0 else { continue }
                let stamp = manifest.date ?? (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                out.append(MoveBatch(log: u, date: stamp, manifest: manifest, destination: dir))
            }
        }
        return out.sorted { $0.date > $1.date }
    }
}

/// UI writes (verdicts, tags) on their own connection: a scan holding the write lock delays them, not the main thread.
actor LibraryWriter {
    let db: Database
    init(url: URL = Keepwise.defaultDatabaseURL) throws { db = try Database(url: url) }

    /// One time, for libraries made before the list index existed.
    func buildListIndex() throws { try db.buildListIndex() }

    func undoChoice(_ change: DecisionChange) throws { try db.undoChoice(change) }

    func libraryFiles(in folder: String) throws -> (files: Int, movedAside: Int) { try db.libraryFiles(in: folder) }

    /// Folders you added (with their hidden marker) and the ones keeping a journal on the drive.
    func addedFolders() throws -> (added: Set<String>, journal: Set<String>) {
        let rows = try db.query("SELECT path, journal FROM roots")
        return (Set(rows.compactMap { $0["path"] as? String }),
                Set(rows.compactMap { ($0["journal"] as? Int64) == 1 ? $0["path"] as? String : nil }))
    }
    func setJournal(_ on: Bool, root: String) throws -> Int {
        try DriveJournal.setEnabled(on, db: db, root: root)
        return on ? try DriveJournal.sync(db: db) : 0
    }
    private var journalFingerprint = ""
    /// Writes what changed to the drive journals, when anything in the library changed since last time.
    func syncJournals(force: Bool = false) {
        guard let roots = try? DriveJournal.enabledRoots(db: db), !roots.isEmpty else { return }
        let f = (try? db.query("SELECT (SELECT MAX(id) FROM decision_history) AS h, (SELECT MAX(analyzed_at) FROM analysis) AS a, (SELECT COUNT(*) FROM media) AS n").first)
            .map { "\($0["h"] ?? "-")|\($0["a"] ?? "-")|\($0["n"] ?? "-")" } ?? ""
        guard force || f != journalFingerprint else { return }
        if (try? DriveJournal.sync(db: db)) != nil { journalFingerprint = f }
    }

    /// Forgets a folder (a backup is taken first). Files on disk are not touched.
    func removeFromLibrary(_ folder: String) throws -> (removed: Int, keptMovedAside: Int) {
        try db.backup(reason: "before-remove")
        return try db.removeFromLibrary(folder)
    }
    func history() throws -> [DecisionChange] { try db.recentChoices() }
    /// Added folders renamed next to where they were (found by their hidden marker): their rows follow them.
    func findRenamedFolders() throws -> [(from: String, to: String, files: Int)] { try FolderMarker.findRenamed(db: db) }

    /// Sets your verdict on many files in one transaction. Returns each file's previous manual verdict, for undo.
    func setVerdict(_ v: Verdict?, paths: [String], progress: (@Sendable (Int, Int) -> Void)? = nil) throws -> [String: Verdict?] {
        try restore(Dictionary(paths.map { ($0, v) }, uniquingKeysWith: { a, _ in a }), progress: progress)
    }

    /// Sets each path's manual verdict to the given value (nil clears it) and lets Learning count the change.
    /// Returns the previous values (for undo).
    @discardableResult
    func restore(_ verdicts: [String: Verdict?], preservingChoices: Bool = false, comparison: (winner: MediaRecord, records: [MediaRecord])? = nil, progress: (@Sendable (Int, Int) -> Void)? = nil) throws -> [String: Verdict?] {
        // One file (the triage case): write verdict and record learning.
        if !preservingChoices && comparison == nil, verdicts.count == 1, let (p, v) = verdicts.first {
            var before: MediaRecord?
            try db.transaction {
                guard var r = try db.record(path: p) else { return }
                before = r
                try db.logChoice(r, v)
                r.userVerdict = v
                try db.upsert(r, featurePrint: nil)
            }
            guard let before else { return [:] }
            Learning.record(db: db, record: before, verdict: v)
            return [p: before.userVerdict]
        }
        // Cancellation rolls back the whole batch. Only publish Undo and learning after commit.
        var befores: [(MediaRecord, Verdict?)] = []
        // Read large files before taking the write lock, then compare the rows again under it.
        let originals = Dictionary((comparison?.records ?? []).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let checked = comparison.map { Set(verdicts.keys).union([$0.winner.path]) } ?? []
        let stale = NSError(domain: "Keepwise", code: 1, userInfo: [NSLocalizedDescriptionKey:
            "A file or decision changed during comparison. Reopen Compare to see the latest versions. Nothing changed."])
        for path in checked {
            try Task.checkCancellation()
            guard let original = originals[path], original.unit == nil else { throw stale }
            let url = URL(fileURLWithPath: path)
            guard !CloudPlaceholder.isDataless(url) else { throw stale }
            let hash = original.sha256.hasPrefix("q:") ? try? Hashing.sha256(of: url) : Hashing.fullSHA256(url)
            guard hash == original.sha256 else { throw stale }
        }
        try db.transaction {
            for path in checked {
                guard let original = originals[path], let latest = try db.record(path: path),
                      latest.availableForReview, latest.sha256 == original.sha256,
                      latest.userVerdict == original.userVerdict,
                      latest.sensitive == original.sensitive,
                      latest.protectedBy == original.protectedBy,
                      !CloudPlaceholder.isDataless(URL(fileURLWithPath: path)),
                      FileManager.default.fileExists(atPath: path) else { throw stale }
            }
            for (index, entry) in verdicts.enumerated() {
                try Task.checkCancellation()
                let (p, v) = entry
                guard var r = try db.record(path: p) else { continue }
                if preservingChoices && !r.isUndecided { continue }
                if comparison != nil {
                    guard r.movedTo == nil, r.missing != true else { continue }
                    if v == .junk && (r.userVerdict != nil || r.sensitive == true || !(r.protectedBy ?? []).isEmpty) { continue }
                }
                try db.logChoice(r, v)
                befores.append((r, v))
                r.userVerdict = v
                try db.upsert(r, featurePrint: nil)
                if index % 100 == 0 || index + 1 == verdicts.count { progress?(index + 1, verdicts.count) }
            }
            try Task.checkCancellation()
        }
        Learning.recordBatch(db: db, changes: befores)
        return Dictionary(befores.map { ($0.0.path, $0.0.userVerdict) }, uniquingKeysWith: { a, _ in a })
    }

    func setTag(_ t: String, on: Bool, paths: [String], config: AppConfig) throws {
        try db.transaction {
            for p in paths {
                guard var r = try db.record(path: p) else { continue }
                var tags = (r.userTags ?? []).filter { $0.lowercased() != t.lowercased() }
                if on { tags.append(t) }
                r.userTags = tags.isEmpty ? nil : tags
                try db.upsert(r, featurePrint: nil)
            }
        }
        _ = try Rules.reapply(db: db, config: config, paths: paths)
    }

    func markFolderReviewed(_ folder: String, hiding: [String]) throws -> (count: Int, reviews: [String: FolderReview], before: [FolderMark]) {
        let before = try db.folderMarks(folder)
        let n = try db.markFolderReviewed(folder, hiding: hiding)
        return (n, try db.folderReviews(), before)
    }

    func putBack(_ marks: [FolderMark], in folder: String) throws -> [String: FolderReview] {
        try db.putBack(marks, in: folder)
        return try db.folderReviews()
    }

    func unmarkFolderReviewed(_ folder: String) throws -> [String: FolderReview] {
        try db.unmarkFolderReviewed(folder)
        return try db.folderReviews()
    }

    func savePerson(_ p: Person) throws { try db.savePerson(p) }
    func renamePerson(_ id: Int64, to name: String) throws { try PeopleEngine.rename(person: id, to: name, db: db) }
    func mergePerson(_ from: Int64, into: Int64) throws { try PeopleEngine.merge(from, into: into, db: db) }
    func removeAlias(_ alias: String, from id: Int64) throws { try PeopleEngine.removeAlias(alias, from: id, db: db) }
    func addAlias(_ alias: String, to id: Int64) throws { try PeopleEngine.addAlias(alias, to: id, db: db) }
    func nameFace(_ id: Int64, as name: String) throws { try PeopleEngine.name(face: id, as: name, db: db) }
    func rejectFace(_ id: Int64) throws { try PeopleEngine.reject(face: id, db: db) }
}

// MARK: move / undo (Core calls kept in one place: LibraryActions.move is gaining a log URL and per-file failures)

struct MoveOutcome: Sendable {
    var moved: Int
    var log: URL?
    /// "file — reason" for files that couldn't be moved.
    var failures: [String] = []
    /// Already moved, missing, or already in the destination.
    var skipped = 0
}

enum MoveService {
    /// Remembered destinations, so Activity can list their undo logs.
    static func remember(_ destination: URL) {
        var list = UserDefaults.standard.stringArray(forKey: "moveDestinations") ?? []
        list.removeAll { $0 == destination.path }
        list.insert(destination.path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(30)), forKey: "moveDestinations")
    }
    static var destinations: [String] { UserDefaults.standard.stringArray(forKey: "moveDestinations") ?? [] }

    /// The one place the app calls Core's move: one undo log per batch, per-file failures, skips listed.
    static func move(_ paths: [String], to url: URL, includeProtected: Bool, fingerprints: [String: String]) throws -> MoveOutcome {
        let db = try Database()
        let r = try LibraryActions.moveFiles(paths: paths, to: url, db: db, includeProtected: includeProtected,
                                             approvedFingerprints: fingerprints)
        return MoveOutcome(moved: r.moves.count, log: r.log,
                           failures: r.failures.map { "\(($0.path as NSString).lastPathComponent) — \($0.reason)" },
                           skipped: r.skipped.count)
    }

    static func partition(_ paths: [String], wholeGroup: Bool) throws -> LibraryActions.Partition {
        try LibraryActions.partition(paths, db: try Database(), destination: nil, captureFingerprints: true, wholeGroup: wholeGroup)
    }

    /// Puts a batch back, and tells Learning each returned file was wanted after all (a strong "keep").
    static func undo(_ log: URL) throws -> LibraryActions.UndoResult {
        let db = try Database()
        let result = try LibraryActions.undoMoves(log: log, db: db)
        let restored = result.restoredPaths.compactMap { try? db.record(path: $0) }
        Learning.recordRestoreBatch(db: db, records: restored)
        return result
    }
}

// MARK: row → item

extension MediaItem {
    init(row r: [String: Any]) {
        let dup = r["exact_dup_of"] != nil
        let iso = FastISODate.self
        self.init(
            path: r["path"] as? String ?? "", filename: r["filename"] as? String ?? "",
            kind: MediaKind(rawValue: r["kind"] as? String ?? "photo") ?? .photo,
            // The verdict column is "duplicate" for exact copies unless you chose otherwise.
            verdict: (r["verdict"] as? String).flatMap(Verdict.init(rawValue:)) ?? (dup ? .duplicate : nil),
            title: r["title"] as? String,
            date: (r["best_date"] as? String).flatMap { iso.date(from: $0) },
            place: r["place"] as? String, keep: r["ai_keep"] as? Double, category: r["ai_category"] as? String,
            whatsapp: r["whatsapp"] as? Double ?? 0, screenshot: r["screenshot"] as? Double ?? 0,
            nearGroup: (r["near_dup_group"] as? Int64).map(Int.init), sha: r["sha256"] as? String ?? "")
        exactCopy = dup
        isProtected = (r["protected"] as? Int64 ?? 0) != 0
        issues = (r["issues"] as? String ?? "").split(separator: ",").compactMap { IssueKind(rawValue: String($0)) }
        bestOfGroup = (r["best_of_group"] as? Int64).map { $0 != 0 }
        sizeBytes = r["size_bytes"] as? Int64 ?? 0
        unit = r["unit"] as? String
        unitFiles = (r["unit_files"] as? Int64).map(Int.init)
        sensitive = (r["sensitive"] as? Int64 ?? 0) != 0
        docClass = r["doc_class"] as? String
        missing = (r["missing"] as? Int64 ?? 0) != 0
        moved = r["moved_to"] != nil
        keepP = r["keep_p"] as? Double
        relevance = r["relevance"] as? Double
        priority = r["priority"] as? Double
        expires = (r["expires"] as? String).flatMap { iso.date(from: $0) }
    }
}

/// The database stores dates as "yyyy-MM-ddTHH:mm:ssZ". Parsing 20,000 of them with ISO8601DateFormatter costs
/// more than the query; this reads the digits directly and falls back to the formatter for anything else.
enum FastISODate {
    private static let lock = NSLock()
    private static let fallback: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let fallbackBasic = ISO8601DateFormatter()

    private static func fallbackDate(_ s: String) -> Date? {
        lock.lock(); defer { lock.unlock() }
        return fallbackBasic.date(from: s) ?? fallback.date(from: s)
    }

    static func date(from s: String) -> Date? {
        guard s.utf8.count == 20 else { return fallbackDate(s) }
        var u = s.utf8.makeIterator()
        var d = [Int](repeating: 0, count: 6)
        var i = 0
        let seps: [UInt8] = [45, 45, 84, 58, 58, 90]   // - - T : : Z
        while let c = u.next() {
            if c >= 48 && c <= 57 {
                guard i < 6 else { return fallbackDate(s) }
                d[i] = d[i] * 10 + Int(c - 48)
            } else if i < 6 && c == seps[i] {
                i += 1
            } else {
                return fallbackDate(s)
            }
        }
        guard i == 6,
              (1...9999).contains(d[0]), (1...12).contains(d[1]), (1...31).contains(d[2]),
              (0...23).contains(d[3]), (0...59).contains(d[4]), (0...60).contains(d[5])
        else { return fallbackDate(s) }
        // Days from civil (Howard Hinnant).
        let y = d[0] - (d[1] <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (d[1] + 9) % 12
        let doy = (153 * mp + 2) / 5 + d[2] - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146097 + doe - 719468
        return Date(timeIntervalSince1970: TimeInterval(days * 86400 + d[3] * 3600 + d[4] * 60 + d[5]))
    }
}
