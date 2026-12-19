import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum DBError: Error, LocalizedError, CustomStringConvertible {
    case sqlite(String)
    case locked(String)
    case unavailable(String)
    case corrupt(String)

    public var description: String {
        switch self {
        case .sqlite(let m), .locked(let m), .unavailable(let m), .corrupt(let m): return m
        }
    }

    public var errorDescription: String? { description }

    public static func classify(code: Int32, message: String, context: String? = nil) -> DBError {
        let base = code & 0xFF
        let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = context.map { "\($0): " } ?? ""
        switch base {
        case SQLITE_BUSY, SQLITE_LOCKED:
            let msg = detail.isEmpty ? "database is locked" : detail
            return .locked("\(prefix)Library is busy or locked (\(msg)). Close other Keepwise windows, CLI commands and MCP clients, then try again.")
        case SQLITE_CORRUPT, SQLITE_NOTADB:
            let msg = detail.isEmpty ? "file is damaged or not a SQLite database" : detail
            return .corrupt("\(prefix)Library appears damaged or corrupt (\(msg)). Restore from a safety copy in Settings.")
        case SQLITE_CANTOPEN, SQLITE_PERM, SQLITE_IOERR, SQLITE_READONLY:
            let msg = detail.isEmpty ? "unable to access library file" : detail
            return .unavailable("\(prefix)Library is unavailable (\(msg)). Check file access, permissions and disk space.")
        default:
            return .sqlite(detail.isEmpty ? "\(prefix)SQLite error \(code)" : "\(prefix)\(detail)")
        }
    }
}

/// Small SQLite store. Full records are kept as JSON; hot fields are mirrored into columns for filtering.
/// Not thread-safe: use from one task/queue at a time.
public final class Database {
    private var db: OpaquePointer?
    private var accessLease: LibraryLease?
    public let url: URL

    public static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }()
    public static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()

    /// The rebuildable cache next to a library (duplicate-finding prints): `keepwise.sqlite` → `keepwise-cache.db`.
    /// Backups and snapshots leave it out, so they stay small.
    public static func cacheURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(url.deletingPathExtension().lastPathComponent + "-cache.db")
    }

    /// Inspection only. Never creates a library, migrates a schema or attaches the writable feature cache.
    public init(readOnly url: URL) throws {
        self.url = url
        do {
            accessLease = try LibraryLease(url: url, readOnly: true)
        } catch let err as DBError {
            throw err
        } catch {
            throw DBError.unavailable("Cannot open \(url.lastPathComponent) for reading (\(error.localizedDescription)). Check file access and permissions.")
        }
        let rc = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? String(cString: sqlite3_errstr(rc))
            sqlite3_close(db); db = nil
            if (rc & 0xFF) == SQLITE_CANTOPEN && !FileManager.default.fileExists(atPath: url.path) {
                throw DBError.unavailable("Cannot open library for reading (\(url.lastPathComponent) not found). Open it in Keepwise first.")
            }
            throw DBError.classify(code: rc, message: msg, context: "Cannot open \(url.lastPathComponent)")
        }
        // Detect non-SQLite/corrupt headers immediately without triggering SQLite journal creation.
        if let fh = try? FileHandle(forReadingFrom: url) {
            defer { try? fh.close() }
            if let head = try? fh.read(upToCount: 16), !head.isEmpty, head != Data("SQLite format 3\0".utf8) {
                sqlite3_close(db); db = nil
                throw DBError.corrupt("Cannot open \(url.lastPathComponent): Library appears damaged or corrupt (file is not a database). Restore from a safety copy in Settings.")
            }
        }
        sqlite3_busy_timeout(db, 15_000)
        try exec("PRAGMA query_only=ON; PRAGMA temp_store=MEMORY;")
    }

    /// `cache: false` opens another library (a backup, for importing people) without creating a cache next to it.
    public init(url: URL = Keepwise.defaultDatabaseURL, cache: Bool = true) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            accessLease = try LibraryLease(url: url)
        } catch let err as DBError {
            throw err
        } catch {
            throw DBError.unavailable("Cannot open \(url.lastPathComponent) (\(error.localizedDescription)). Check file access and permissions.")
        }
        let rc = sqlite3_open(url.path, &db)
        guard rc == SQLITE_OK else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? String(cString: sqlite3_errstr(rc))
            sqlite3_close(db); db = nil
            throw DBError.classify(code: rc, message: msg, context: "Cannot open \(url.lastPathComponent)")
        }
        sqlite3_busy_timeout(db, 15_000)   // the app, CLI and MCP server may all have it open
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON; PRAGMA temp_store=MEMORY; PRAGMA cache_size=-65536; PRAGMA mmap_size=2147483648;")
        try migrate()
        try attachCache(cache ? Self.cacheURL(for: url) : nil)
    }

    /// Attaches the cache as `cache` and keeps it right: prints still in an older library move over; if the cache
    /// was lost, photos are marked for a fresh local look on their next scan, which rebuilds the prints.
    private func attachCache(_ file: URL?) throws {
        let existed = file.map { FileManager.default.fileExists(atPath: $0.path) } ?? true
        try run("ATTACH DATABASE ? AS cache", [file?.path ?? ":memory:"])
        if file != nil { try exec("PRAGMA cache.journal_mode=WAL; PRAGMA cache.synchronous=NORMAL;") }
        try exec("CREATE TABLE IF NOT EXISTS cache.prints(content_id TEXT PRIMARY KEY, featureprint BLOB NOT NULL);")
        guard file != nil else { return }
        if try query("SELECT 1 FROM meta WHERE key='prints_moved'").isEmpty {
            try transaction {
                try run("INSERT OR IGNORE INTO cache.prints(content_id, featureprint) SELECT sha256, featureprint FROM main.media WHERE featureprint IS NOT NULL AND \(Self.cacheableSQL("sha256"))")
                try run("UPDATE main.media SET featureprint=NULL WHERE featureprint IS NOT NULL")
                try run("INSERT OR REPLACE INTO meta(key, value) VALUES('prints_moved', ?)", [Self.isoString(Date())])
            }
        } else if !existed {
            try run("UPDATE main.media SET engine_version=0 WHERE kind='photo' AND moved_to IS NULL")
        }
    }

    /// The duplicate-finding print for this file's content, if one was made.
    public func featurePrint(path: String) throws -> Data? {
        try query("SELECT p.featureprint FROM main.media m JOIN cache.prints p ON p.content_id = m.sha256 WHERE m.path=?", [path])
            .first?["featureprint"] as? Data
    }
    deinit { sqlite3_close(db) }

    private func migrate() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS media(
            path TEXT PRIMARY KEY,
            sha256 TEXT NOT NULL,
            kind TEXT NOT NULL,
            folder TEXT,
            filename TEXT,
            size_bytes INTEGER,
            best_date TEXT,
            lat REAL, lon REAL,
            place TEXT,
            whatsapp REAL, screenshot REAL,
            utility INTEGER, aesthetic REAL, faces INTEGER,
            camera_original INTEGER, document_likely INTEGER,
            exact_dup_of TEXT, near_dup_group INTEGER,
            record TEXT NOT NULL,
            featureprint BLOB,
            scanned_at TEXT,
            engine_version INTEGER
        );
        CREATE INDEX IF NOT EXISTS media_sha ON media(sha256);
        CREATE INDEX IF NOT EXISTS media_date ON media(best_date);
        CREATE INDEX IF NOT EXISTS media_folder ON media(folder);
        CREATE TABLE IF NOT EXISTS geocache(key TEXT PRIMARY KEY, place TEXT NOT NULL, fetched_at TEXT);
        CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE IF NOT EXISTS folder_reviews(
            path TEXT PRIMARY KEY,      -- a folder you went through and were happy with
            reviewed_at TEXT NOT NULL,  -- ISO 8601, same format as media.scanned_at
            files INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS spend(
            day TEXT NOT NULL, provider TEXT NOT NULL, model TEXT NOT NULL,
            requests INTEGER NOT NULL DEFAULT 0, input_tokens INTEGER NOT NULL DEFAULT 0,
            output_tokens INTEGER NOT NULL DEFAULT 0, cache_read INTEGER NOT NULL DEFAULT 0,
            cache_write INTEGER NOT NULL DEFAULT 0, usd REAL NOT NULL DEFAULT 0,
            PRIMARY KEY(day, provider, model));
        CREATE TABLE IF NOT EXISTS quota(
            day TEXT NOT NULL, account TEXT NOT NULL, model TEXT NOT NULL,
            requests INTEGER NOT NULL DEFAULT 0, tokens INTEGER NOT NULL DEFAULT 0,
            errors INTEGER NOT NULL DEFAULT 0, exhausted INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY(day, account, model));
        CREATE TABLE IF NOT EXISTS embeddings(path TEXT PRIMARY KEY, model TEXT, dims INTEGER, vector BLOB);
        CREATE TABLE IF NOT EXISTS faces(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            sha256 TEXT NOT NULL,
            x REAL, y REAL, w REAL, h REAL, quality REAL, pixels INTEGER,
            print BLOB,
            person TEXT,            -- name, when known
            status TEXT,            -- confirmed | takeout | suggested | rejected
            distance REAL);
        CREATE INDEX IF NOT EXISTS faces_sha ON faces(sha256);
        CREATE INDEX IF NOT EXISTS faces_person ON faces(person);
        CREATE TABLE IF NOT EXISTS face_scanned(sha256 TEXT PRIMARY KEY, n INTEGER);
        CREATE VIRTUAL TABLE IF NOT EXISTS media_fts USING fts5(body, tokenize='porter unicode61', prefix='2 3');
        """)
        if try !query("PRAGMA table_info(folder_reviews)").contains(where: { $0["name"] as? String == "review_time" }) {
            try exec("ALTER TABLE folder_reviews ADD COLUMN review_time REAL")
        }
        // Columns added after v1: add if missing.
        let have = Set(try query("PRAGMA table_info(media)").compactMap { $0["name"] as? String })
        for (col, type) in [("ai_verdict", "TEXT"), ("user_verdict", "TEXT"), ("verdict", "TEXT"), ("ai_keep", "REAL"),
                            ("ai_category", "TEXT"), ("ai_quality", "REAL"), ("title", "TEXT"), ("analyzed_at", "TEXT"),
                            ("people", "TEXT"), ("people_suggested", "TEXT"), ("tags", "TEXT"), ("issues", "TEXT"),
                            ("protected", "INTEGER"), ("best_of_group", "INTEGER"),
                            ("mtime", "REAL"), ("missing", "INTEGER"), ("moved_to", "TEXT"), ("unit", "TEXT"),
                            ("sensitive", "INTEGER"), ("doc_class", "TEXT"), ("expires", "TEXT"), ("keep_p", "REAL"),
                            ("relevance", "REAL"), ("priority", "REAL"), ("last_used", "TEXT"), ("first_seen", "REAL"),
                            ("missing_since", "REAL")] where !have.contains(col) {
            try exec("ALTER TABLE media ADD COLUMN \(col) \(type)")
        }
        try exec("""
        CREATE TABLE IF NOT EXISTS decision_history(
            id INTEGER PRIMARY KEY AUTOINCREMENT, path TEXT NOT NULL, digest TEXT NOT NULL,
            previous TEXT, choice TEXT, changed REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS decision_path ON decision_history(path, id);
        CREATE TABLE IF NOT EXISTS daily_reviews(day TEXT, path TEXT, PRIMARY KEY(day, path));
        CREATE TRIGGER IF NOT EXISTS daily_review AFTER UPDATE OF user_verdict ON media
        WHEN NEW.user_verdict IS NOT OLD.user_verdict AND NEW.moved_to IS NULL
        BEGIN
            DELETE FROM daily_reviews WHERE day=date('now','localtime') AND path=NEW.path;
            INSERT INTO daily_reviews(day,path) SELECT date('now','localtime'),NEW.path WHERE NEW.user_verdict IS NOT NULL;
        END;
        CREATE INDEX IF NOT EXISTS media_verdict ON media(verdict, best_date);
        CREATE INDEX IF NOT EXISTS media_kind ON media(kind);
        CREATE INDEX IF NOT EXISTS media_dup ON media(exact_dup_of);
        CREATE INDEX IF NOT EXISTS media_near ON media(near_dup_group);
        CREATE INDEX IF NOT EXISTS media_missing ON media(missing, moved_to);
        CREATE INDEX IF NOT EXISTS media_docclass ON media(doc_class);
        CREATE INDEX IF NOT EXISTS media_analyzed ON media(analyzed_at);
        CREATE INDEX IF NOT EXISTS media_priority ON media(priority);
        CREATE INDEX IF NOT EXISTS media_size ON media(size_bytes);
        -- Covering index for the app's sidebar/overview counts (one pass instead of a scan over multi-KB rows).
        CREATE INDEX IF NOT EXISTS app_facets ON media(verdict, size_bytes, exact_dup_of, analyzed_at, moved_to, missing,
            protected, sensitive, keep_p, relevance, unit, doc_class, expires, whatsapp, screenshot, faces, lat,
            near_dup_group, people_suggested, ai_category, issues, place);
        CREATE INDEX IF NOT EXISTS app_people ON media(people) WHERE people IS NOT NULL;
        CREATE INDEX IF NOT EXISTS app_people_suggested ON media(people_suggested) WHERE people_suggested IS NOT NULL;
        CREATE INDEX IF NOT EXISTS app_tags ON media(tags) WHERE tags IS NOT NULL;
        CREATE INDEX IF NOT EXISTS app_unit ON media(unit) WHERE unit IS NOT NULL;
        CREATE INDEX IF NOT EXISTS app_sensitive ON media(sensitive) WHERE sensitive IS NOT NULL;
        CREATE INDEX IF NOT EXISTS app_expires ON media(expires) WHERE expires IS NOT NULL;
        """)
        // Search index v2: keyed by media.rowid (v1 keyed by an unindexed path column, so every write scanned it).
        let ftsCols = Set(try query("PRAGMA table_info(media_fts)").compactMap { $0["name"] as? String })
        if ftsCols.contains("path") {
            try exec("DROP TABLE media_fts; CREATE VIRTUAL TABLE media_fts USING fts5(body, tokenize='porter unicode61', prefix='2 3');")
            try rebuildSearchIndex()
        }
        let faceCols = Set(try query("PRAGMA table_info(faces)").compactMap { $0["name"] as? String })
        for (col, type) in [("embedding", "BLOB"), ("emb_model", "TEXT"), ("person_id", "INTEGER"), ("rejected_ids", "TEXT")]
            where !faceCols.contains(col) {
            try exec("ALTER TABLE faces ADD COLUMN \(col) \(type)")
        }
        try exec("""
        CREATE TABLE IF NOT EXISTS persons(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT,                 -- nil for an unnamed group of faces
            aliases TEXT,              -- JSON list of other spellings (Google Photos names, nicknames)
            core INTEGER DEFAULT 0,    -- core family member
            policy TEXT,               -- protect | ask | none | auto
            hidden INTEGER DEFAULT 0,
            merged_into INTEGER,
            created_at TEXT);
        CREATE INDEX IF NOT EXISTS faces_person_id ON faces(person_id);
        CREATE TABLE IF NOT EXISTS person_edges(
            a INTEGER NOT NULL, b INTEGER NOT NULL,   -- person ids, a < b
            weight REAL NOT NULL, photos INTEGER NOT NULL, beside INTEGER NOT NULL,
            PRIMARY KEY(a, b));
        """)
        let personCols = Set(try query("PRAGMA table_info(persons)").compactMap { $0["name"] as? String })
        for (col, type) in [("score", "REAL"), ("closeness", "REAL"), ("tier", "TEXT"), ("photo_count", "INTEGER"),
                            ("best_face_id", "INTEGER")] where !personCols.contains(col) {
            try exec("ALTER TABLE persons ADD COLUMN \(col) \(type)")
        }
        // AI results by file content, so a rename, a move, a drive mounted under another name or a folder removed and
        // added again never pays for the same analysis twice. `volumes` remembers where each drive was last mounted.
        try exec("""
        CREATE TABLE IF NOT EXISTS analysis(
            content_id TEXT PRIMARY KEY,   -- media.sha256 (full SHA-256 or "q:" quick id)
            ai TEXT NOT NULL,              -- the AIResult as JSON
            analyzed_at TEXT NOT NULL);    -- same format as media.analyzed_at; the newest result wins
        CREATE TABLE IF NOT EXISTS volumes(
            id TEXT PRIMARY KEY,           -- the volume's UUID
            mount TEXT NOT NULL,           -- where it was last mounted, e.g. /Volumes/Seagate
            seen REAL);
        CREATE TABLE IF NOT EXISTS roots(
            id TEXT PRIMARY KEY,           -- the id in the folder's .keepwise/root.json
            path TEXT NOT NULL,            -- where the folder was last seen
            seen REAL);
        CREATE TABLE IF NOT EXISTS journal_state(
            root_id TEXT NOT NULL, content_id TEXT NOT NULL, filename TEXT NOT NULL,
            digest TEXT NOT NULL,          -- what the drive's journal last got for this file
            PRIMARY KEY(root_id, content_id, filename));
        CREATE TABLE IF NOT EXISTS removed_choices(
            content_id TEXT NOT NULL,      -- media.sha256 of a file taken out with Remove from Library
            filename TEXT NOT NULL,        -- with its name, so only the same file coming back gets them
            choices TEXT NOT NULL,         -- your verdict, note, tags and people, as JSON
            first_seen REAL, removed_at REAL,
            PRIMARY KEY(content_id, filename));
        """)
        // Files already missing before dates were kept: count from now.
        try exec("UPDATE media SET missing_since=CAST(strftime('%s','now') AS REAL) WHERE missing=1 AND missing_since IS NULL")
        // The drive journal (step 4): on/off per added folder, and how long the file was after the last write.
        let rootCols = Set(try query("PRAGMA table_info(roots)").compactMap { $0["name"] as? String })
        for (col, type) in [("journal", "INTEGER"), ("journal_size", "INTEGER")] where !rootCols.contains(col) {
            try exec("ALTER TABLE roots ADD COLUMN \(col) \(type)")
        }
        if try query("SELECT 1 FROM meta WHERE key='analysis_backfill'").isEmpty {
            try exec("""
            INSERT INTO analysis(content_id, ai, analyzed_at)
                SELECT sha256, json_extract(record, '$.ai'), analyzed_at FROM media
                WHERE analyzed_at IS NOT NULL AND \(Self.cacheableSQL("sha256"))
                  AND (json_extract(record, '$.ai.decision') IS NOT NULL OR json_extract(record, '$.ai.description') IS NOT NULL)
                ORDER BY analyzed_at
            ON CONFLICT(content_id) DO UPDATE SET ai=excluded.ai, analyzed_at=excluded.analyzed_at
                WHERE excluded.analyzed_at > analysis.analyzed_at;
            INSERT OR REPLACE INTO meta(key, value) VALUES('analysis_backfill', '1');
            """)
        }

    }

    // MARK: low level

    public func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let m = err.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(err)
            throw DBError.classify(code: rc, message: m)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var st: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &st, nil)
        guard rc == SQLITE_OK else {
            throw DBError.classify(code: rc, message: String(cString: sqlite3_errmsg(db)))
        }
        return st
    }

    private func bind(_ st: OpaquePointer?, _ i: Int32, _ v: Any?) {
        switch v {
        case nil: sqlite3_bind_null(st, i)
        case let s as String: sqlite3_bind_text(st, i, s, -1, SQLITE_TRANSIENT)
        case let d as Double: sqlite3_bind_double(st, i, d)
        case let f as Float: sqlite3_bind_double(st, i, Double(f))
        case let n as Int: sqlite3_bind_int64(st, i, Int64(n))
        case let n as Int64: sqlite3_bind_int64(st, i, n)
        case let b as Bool: sqlite3_bind_int(st, i, b ? 1 : 0)
        case let data as Data:
            _ = data.withUnsafeBytes { sqlite3_bind_blob(st, i, $0.baseAddress, Int32(data.count), SQLITE_TRANSIENT) }
        default: sqlite3_bind_null(st, i)
        }
    }

    @discardableResult
    public func run(_ sql: String, _ args: [Any?] = []) throws -> Int {
        let st = try prepare(sql); defer { sqlite3_finalize(st) }
        for (i, a) in args.enumerated() { bind(st, Int32(i + 1), a) }
        let rc = sqlite3_step(st)
        guard rc == SQLITE_DONE else { throw DBError.classify(code: rc, message: String(cString: sqlite3_errmsg(db))) }
        return Int(sqlite3_changes(db))
    }

    /// Runs a query and returns rows as [column: value] (String, Double, Int64, Data or nil).
    public func query(_ sql: String, _ args: [Any?] = []) throws -> [[String: Any]] {
        let st = try prepare(sql); defer { sqlite3_finalize(st) }
        for (i, a) in args.enumerated() { bind(st, Int32(i + 1), a) }
        var rows: [[String: Any]] = []
        var rc = sqlite3_step(st)
        while rc == SQLITE_ROW {
            defer { rc = sqlite3_step(st) }
            var row: [String: Any] = [:]
            for c in 0..<sqlite3_column_count(st) {
                let name = String(cString: sqlite3_column_name(st, c))
                switch sqlite3_column_type(st, c) {
                case SQLITE_INTEGER: row[name] = sqlite3_column_int64(st, c)
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(st, c)
                case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(st, c))
                case SQLITE_BLOB:
                    let n = Int(sqlite3_column_bytes(st, c))
                    row[name] = n > 0 ? Data(bytes: sqlite3_column_blob(st, c), count: n) : Data()
                default: break
                }
            }
            rows.append(row)
        }
        // Stopping early on BUSY/CORRUPT used to return a silently partial result.
        guard rc == SQLITE_DONE else { throw DBError.classify(code: rc, message: String(cString: sqlite3_errmsg(db))) }
        return rows
    }

    /// IMMEDIATE takes the write lock up front, so a read-modify-write inside can't lose another process's update.
    public func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do { try body(); try exec("COMMIT") } catch { try? exec("ROLLBACK"); throw error }
    }

    // MARK: media

    /// The only safe way to change part of an existing record: re-reads the current version under the write lock,
    /// applies `change`, and writes it back. Returns false if the path isn't in the library.
    @discardableResult
    public func modify(_ path: String, featurePrint: Data? = nil, _ change: (inout MediaRecord) -> Void) throws -> Bool {
        var found = false
        try transaction {
            guard var r = try record(path: path) else { return }
            change(&r)
            try upsert(r, featurePrint: featurePrint)
            found = true
        }
        return found
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        return f
    }()
    private static let isoLock = NSLock()

    package static func isoString(_ date: Date) -> String {
        isoLock.lock(); defer { isoLock.unlock() }
        return isoFormatter.string(from: date)
    }

    public func upsert(_ r: MediaRecord, featurePrint: Data?) throws {
        let json = String(data: try Database.encoder.encode(r), encoding: .utf8)!
        let people = r.people.joined(separator: ", ")
        let suggested = r.openSuggestions.joined(separator: ", ")
        let tags = (r.userTags ?? []).joined(separator: ", ")
        let issues = r.issues.map(\.kind.rawValue).joined(separator: ",")
        let isProtected: Int? = (r.protectedBy?.isEmpty == false || r.sensitive == true) ? 1 : nil
        // Single statement avoids writing all indexes twice and avoids firing the daily_review UPDATE trigger on INSERT.
        try run("""
        INSERT INTO media(path, sha256, kind, folder, filename, size_bytes, best_date, lat, lon, place,
            whatsapp, screenshot, utility, aesthetic, faces, camera_original, document_likely,
            exact_dup_of, near_dup_group, record, featureprint, scanned_at, engine_version, first_seen,
            ai_verdict, user_verdict, verdict, ai_keep, ai_category, ai_quality, title,
            analyzed_at, people, people_suggested, tags, issues, protected, best_of_group,
            mtime, missing, moved_to, unit, sensitive, doc_class, expires, keep_p, relevance, priority, last_used, missing_since)
        VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(path) DO UPDATE SET sha256=excluded.sha256, kind=excluded.kind, folder=excluded.folder,
            filename=excluded.filename, size_bytes=excluded.size_bytes, best_date=excluded.best_date,
            lat=excluded.lat, lon=excluded.lon, place=excluded.place, whatsapp=excluded.whatsapp,
            screenshot=excluded.screenshot, utility=excluded.utility, aesthetic=excluded.aesthetic,
            faces=excluded.faces, camera_original=excluded.camera_original, document_likely=excluded.document_likely,
            exact_dup_of=excluded.exact_dup_of, near_dup_group=excluded.near_dup_group, record=excluded.record,
            featureprint=NULL, scanned_at=excluded.scanned_at,
            missing_since=CASE WHEN excluded.missing=1 THEN COALESCE(media.missing_since, excluded.missing_since) END,
            first_seen=COALESCE(media.first_seen, CAST(strftime('%s',media.scanned_at) AS REAL), excluded.first_seen),
            engine_version=excluded.engine_version,
            ai_verdict=excluded.ai_verdict, user_verdict=excluded.user_verdict, verdict=excluded.verdict,
            ai_keep=excluded.ai_keep, ai_category=excluded.ai_category, ai_quality=excluded.ai_quality,
            title=excluded.title, analyzed_at=excluded.analyzed_at, people=excluded.people,
            people_suggested=excluded.people_suggested, tags=excluded.tags, issues=excluded.issues,
            protected=excluded.protected, best_of_group=excluded.best_of_group, mtime=excluded.mtime,
            missing=excluded.missing, moved_to=excluded.moved_to, unit=excluded.unit, sensitive=excluded.sensitive,
            doc_class=excluded.doc_class, expires=excluded.expires, keep_p=excluded.keep_p,
            relevance=excluded.relevance, priority=excluded.priority, last_used=excluded.last_used
        """, [r.path, r.sha256, r.kind.rawValue, r.folder, r.filename, r.sizeBytes,
              r.bestDate.map(Self.isoString), r.gps?.latitude, r.gps?.longitude, r.place?.formatted,
              r.heuristics?.whatsapp.score, r.heuristics?.screenshot.score, r.vision.isUtility, r.vision.aesthetic,
              r.vision.faceCount, r.heuristics?.cameraOriginal, r.heuristics?.documentLikely,
              r.exactDuplicateOf, r.nearDuplicateGroup, json, nil as Data?, Self.isoString(r.scannedAt),
              r.engineVersion, (r.firstSeen ?? r.scannedAt).timeIntervalSince1970,
              r.ai?.verdict.rawValue, r.userVerdict?.rawValue, r.effectiveVerdict?.rawValue, r.ai?.decision?.keep,
              r.ai?.decision?.category, r.ai?.decision?.quality, r.ai?.description?.title,
              r.ai.map { Self.isoString($0.analyzedAt) }, people.isEmpty ? nil : people,
              suggested.isEmpty ? nil : suggested, tags.isEmpty ? nil : tags, issues.isEmpty ? nil : issues,
              isProtected, r.bestOfGroup, r.fileModified?.timeIntervalSince1970, r.missing == true ? 1 : nil,
              r.movedTo, r.unit, r.sensitive == true ? 1 : nil, r.docClass, r.expires.map(Self.isoString),
              r.scores?.keep, r.scores?.relevance, r.scores?.priority, r.origin?.lastUsed.map(Self.isoString),
              r.missing == true ? Date().timeIntervalSince1970 : nil])
        if let featurePrint, !featurePrint.isEmpty, Self.isContentID(r.sha256) {
            try run("INSERT OR REPLACE INTO cache.prints(content_id, featureprint) VALUES(?,?)", [r.sha256, featurePrint])
        }
        if let ai = r.ai, Self.isContentID(r.sha256), r.sensitive != true, ai.decision != nil || ai.description != nil {
            try run("""
            INSERT INTO analysis(content_id, ai, analyzed_at) SELECT ?, json_extract(?, '$.ai'), ? WHERE true
            ON CONFLICT(content_id) DO UPDATE SET ai=excluded.ai, analyzed_at=excluded.analyzed_at
                WHERE excluded.analyzed_at > analysis.analyzed_at
            """, [r.sha256, json, Self.isoString(ai.analyzedAt)])
        }
        if let rowid = try query("SELECT rowid FROM media WHERE path=?", [r.path]).first?["rowid"] as? Int64 {
            let body = r.searchText
            let existing = try query("SELECT body FROM media_fts WHERE rowid=?", [rowid]).first?["body"] as? String
            if existing != body {
                if existing != nil { try run("DELETE FROM media_fts WHERE rowid=?", [rowid]) }
                try run("INSERT INTO media_fts(rowid, body) VALUES(?,?)", [rowid, body])
            }
        }
    }

    /// Removes one file's row, search entry, and embedding (trying NFC/NFD forms on macOS).
    public func deleteRecord(path: String) throws {
        var matched = path
        var row = try query("SELECT rowid, path FROM media WHERE path=?", [path]).first
        if row == nil {
            for alt in [path.precomposedStringWithCanonicalMapping, path.decomposedStringWithCanonicalMapping] where alt != path {
                if let r = try query("SELECT rowid, path FROM media WHERE path=?", [alt]).first {
                    row = r; matched = alt; break
                }
            }
        }
        if let rowid = row?["rowid"] as? Int64 {
            try run("DELETE FROM media_fts WHERE rowid=?", [rowid])
        }
        try run("DELETE FROM embeddings WHERE path=?", [matched])
        try run("DELETE FROM media WHERE path=?", [matched])
    }

    /// Rebuilds the search index from every record by streaming rows one by one (low peak RAM).
    public func rebuildSearchIndex() throws {
        try transaction {
            try exec("DELETE FROM media_fts")
            let sel = try prepare("SELECT rowid, record FROM media")
            defer { sqlite3_finalize(sel) }
            let ins = try prepare("INSERT INTO media_fts(rowid, body) VALUES(?,?)")
            defer { sqlite3_finalize(ins) }
            var rc = sqlite3_step(sel)
            while rc == SQLITE_ROW {
                autoreleasepool {
                    let id = sqlite3_column_int64(sel, 0)
                    if let cstr = sqlite3_column_text(sel, 1) {
                        let json = String(cString: cstr)
                        if let r = try? Database.decoder.decode(MediaRecord.self, from: Data(json.utf8)) {
                            sqlite3_reset(ins)
                            sqlite3_clear_bindings(ins)
                            sqlite3_bind_int64(ins, 1, id)
                            sqlite3_bind_text(ins, 2, r.searchText, -1, SQLITE_TRANSIENT)
                            _ = sqlite3_step(ins)
                        }
                    }
                }
                rc = sqlite3_step(sel)
            }
            guard rc == SQLITE_DONE else { throw DBError.classify(code: rc, message: String(cString: sqlite3_errmsg(db))) }
        }
    }

    /// Full-text search over titles, descriptions, tags, OCR text, places, people, camera and file names.
    public func reviewedToday() throws -> Int {
        Int(try query("SELECT COUNT(*) AS n FROM daily_reviews WHERE day=date('now','localtime')").first?["n"] as? Int64 ?? 0)
    }

    public static func searchExpression(_ text: String) -> String? {
        let terms = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { "\"\($0)\"*" }
        return terms.isEmpty ? nil : terms.joined(separator: " AND ")
    }

    public static let searchPredicate = "media.rowid IN (SELECT rowid FROM media_fts WHERE media_fts MATCH ?)"

    public func search(_ text: String, limit: Int = 200) throws -> [String] {
        guard let expression = Self.searchExpression(text) else { return [] }
        return try query("SELECT m.path FROM media_fts JOIN media m ON m.rowid = media_fts.rowid WHERE media_fts MATCH ? ORDER BY rank LIMIT ?",
                         [expression, limit]).compactMap { $0["path"] as? String }
    }

    // MARK: quota log

    public func quotaRows(day: String) throws -> [[String: Any]] {
        try query("SELECT * FROM quota WHERE day=? ORDER BY account, model", [day])
    }

    public func addUsage(day: String, account: String, model: String, requests: Int, tokens: Int, error: Bool, exhausted: Bool) throws {
        try run("""
        INSERT INTO quota(day, account, model, requests, tokens, errors, exhausted) VALUES(?,?,?,?,?,?,?)
        ON CONFLICT(day, account, model) DO UPDATE SET requests=requests+excluded.requests, tokens=tokens+excluded.tokens,
            errors=errors+excluded.errors, exhausted=MAX(exhausted, excluded.exhausted)
        """, [day, account, model, requests, tokens, error ? 1 : 0, exhausted ? 1 : 0])
    }

    /// Paid API spend (Claude). Kept per day and model so the app, CLI and MCP share one daily budget.
    public func addSpend(day: String, provider: String, model: String, input: Int, output: Int,
                         cacheRead: Int, cacheWrite: Int, usd: Double) throws {
        try run("""
        INSERT INTO spend(day, provider, model, requests, input_tokens, output_tokens, cache_read, cache_write, usd)
        VALUES(?,?,?,1,?,?,?,?,?)
        ON CONFLICT(day, provider, model) DO UPDATE SET requests=requests+1, input_tokens=input_tokens+excluded.input_tokens,
            output_tokens=output_tokens+excluded.output_tokens, cache_read=cache_read+excluded.cache_read,
            cache_write=cache_write+excluded.cache_write, usd=usd+excluded.usd
        """, [day, provider, model, input, output, cacheRead, cacheWrite, usd])
    }

    public func spendUSD(day: String, provider: String) throws -> Double {
        (try query("SELECT COALESCE(SUM(usd),0) AS u FROM spend WHERE day=? AND provider=?", [day, provider]).first?["u"] as? Double) ?? 0
    }

    /// One line of the per-provider AI log: a day's use of one model (and, for Gemini, one account).
    public struct AIDailyLine: Sendable, Equatable {
        public var day: String, model: String, account: String?, requests: Int, tokens: Int, errors: Int, usd: Double?
    }
    /// One file checked by AI: when, which steps went to which model, and the verdict.
    public struct AICheckLine: Sendable, Equatable {
        public var at: String, filename: String, folder: String, steps: [String], verdict: String?
    }

    /// Per-day, per-model AI use for "claude" or "gemini", newest day first.
    public func aiDailyLog(provider: String, days: Int = 14) throws -> [AIDailyLine] {
        func int(_ v: Any?) -> Int { (v as? Int64).map(Int.init) ?? 0 }
        if provider == "claude" {
            return try query("""
                SELECT day, model, requests, input_tokens + output_tokens AS tokens, usd FROM main.spend
                WHERE provider='claude' AND day IN (SELECT DISTINCT day FROM main.spend WHERE provider='claude' ORDER BY day DESC LIMIT ?)
                ORDER BY day DESC, usd DESC
                """, [days]).map {
                AIDailyLine(day: $0["day"] as? String ?? "", model: $0["model"] as? String ?? "", account: nil,
                            requests: int($0["requests"]), tokens: int($0["tokens"]), errors: 0, usd: $0["usd"] as? Double ?? 0)
            }
        }
        return try query("""
            SELECT day, model, account, requests, tokens, errors FROM main.quota
            WHERE account != 'claude' AND model NOT LIKE 'claude-%'
              AND day IN (SELECT DISTINCT day FROM main.quota WHERE account != 'claude' ORDER BY day DESC LIMIT ?)
            ORDER BY day DESC, requests DESC
            """, [days]).map {
            AIDailyLine(day: $0["day"] as? String ?? "", model: $0["model"] as? String ?? "", account: $0["account"] as? String,
                        requests: int($0["requests"]), tokens: int($0["tokens"]), errors: int($0["errors"]), usd: nil)
        }
    }

    /// The latest files a provider checked ("claude" or "gemini"), newest first. Names only, never contents.
    public func recentAIChecks(provider: String, limit: Int = 100) throws -> [AICheckLine] {
        let filter = provider == "claude"
            ? "json_extract(record, '$.ai.provenance') LIKE '%@claude%'"
            : "(json_extract(record, '$.ai.provenance') LIKE '%: gemini-%' OR json_extract(record, '$.ai.provenance') LIKE '%: gemma-%')"
        return try query("""
            SELECT analyzed_at, filename, folder, verdict, json_extract(record, '$.ai.provenance') AS prov FROM main.media
            WHERE analyzed_at IS NOT NULL AND \(filter) ORDER BY analyzed_at DESC LIMIT ?
            """, [limit]).map { r in
            let prov = (r["prov"] as? String).flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
            return AICheckLine(at: r["analyzed_at"] as? String ?? "", filename: r["filename"] as? String ?? "",
                               folder: r["folder"] as? String ?? "", steps: prov, verdict: r["verdict"] as? String)
        }
    }

    /// AI use per day for both providers, newest first.
    public func usageHistory(days: Int = 14) throws
        -> [(day: String, geminiRequests: Int, geminiTokens: Int, claudeRequests: Int, claudeUSD: Double)] {
        let rows = try query("""
            SELECT day, SUM(gr) AS gr, SUM(gt) AS gt, SUM(cr) AS cr, SUM(cu) AS cu FROM (
              SELECT day, requests AS gr, tokens AS gt, 0 AS cr, 0.0 AS cu FROM main.quota WHERE account != 'claude' AND model NOT LIKE 'claude-%'
              UNION ALL SELECT day, 0, 0, requests, usd FROM main.spend WHERE provider='claude')
            GROUP BY day ORDER BY day DESC LIMIT ?
            """, [days])
        func int(_ v: Any?) -> Int { (v as? Int64).map(Int.init) ?? (v as? Double).map(Int.init) ?? 0 }
        return rows.compactMap { r in
            guard let d = r["day"] as? String else { return nil }
            return (d, int(r["gr"]), int(r["gt"]), int(r["cr"]), (r["cu"] as? Double) ?? Double(int(r["cu"])))
        }
    }

    public func spendRows(since day: String) throws -> [[String: Any]] {
        try query("SELECT * FROM spend WHERE day>=? ORDER BY day DESC, provider, model", [day])
    }

    public func saveEmbedding(path: String, model: String, vector: [Float]) throws {
        let data = vector.withUnsafeBufferPointer { Data(buffer: $0) }
        try run("INSERT OR REPLACE INTO embeddings(path, model, dims, vector) VALUES(?,?,?,?)", [path, model, vector.count, data])
    }

    public func allEmbeddings() throws -> [(String, [Float])] {
        try query("SELECT path, vector FROM embeddings").compactMap { row in
            guard let p = row["path"] as? String, let d = row["vector"] as? Data else { return nil }
            let vec = FaceEmbedder.decode(d)
            return vec.isEmpty ? nil : (p, vec)
        }
    }

    /// True for ids that stand for a file's content: not online-only placeholders ("cloud:") or folder units ("unit:").
    public static func isContentID(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix("cloud:") && !id.hasPrefix("unit:")
    }
    static func cacheableSQL(_ column: String) -> String {
        "\(column) <> '' AND \(column) NOT LIKE 'cloud:%' AND \(column) NOT LIKE 'unit:%'"
    }

    /// The newest AI result for this content, whichever path it was made under.
    public func cachedAnalysis(_ contentID: String) throws -> AIResult? {
        guard Self.isContentID(contentID),
              let s = try query("SELECT ai FROM analysis WHERE content_id=?", [contentID]).first?["ai"] as? String else { return nil }
        return try? Database.decoder.decode(AIResult.self, from: Data(s.utf8))
    }

    public func record(path: String) throws -> MediaRecord? {
        // macOS paths can arrive precomposed (NFC, typed/pasted) or decomposed (NFD, from URL APIs): try both.
        var row = try query("SELECT record FROM media WHERE path=?", [path]).first
        if row == nil {
            for alt in [path.precomposedStringWithCanonicalMapping, path.decomposedStringWithCanonicalMapping] where alt != path {
                if let r = try query("SELECT record FROM media WHERE path=?", [alt]).first { row = r; break }
            }
        }
        guard let s = row?["record"] as? String else { return nil }
        return try Database.decoder.decode(MediaRecord.self, from: Data(s.utf8))
    }

    public func allRecords(where clause: String = "1=1", _ args: [Any?] = []) throws -> [MediaRecord] {
        try query("SELECT record FROM media WHERE \(clause) ORDER BY best_date", args).compactMap {
            ($0["record"] as? String).flatMap { try? Database.decoder.decode(MediaRecord.self, from: Data($0.utf8)) }
        }
    }

    /// Existing scan fingerprint for skip-if-unchanged: (size, mtime) stored inside the record.
    /// Consistent snapshot of the whole database (safe while other connections are writing).
    /// Keeps the newest `keep` backups in Application Support/Keepwise/backups.
    @discardableResult
    public func backup(reason: String, keep: Int = 3) throws -> URL {
        let dir = url.deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        // Unique even when two processes back up in the same millisecond.
        let tag = UUID().uuidString.prefix(4)
        let out = dir.appendingPathComponent("keepwise-\(f.string(from: Date()))-\(tag)-\(reason).sqlite")
        try run("VACUUM INTO ?", [out.path])
        // Keep the newest `keep` per reason (a burst of scans must not push out the before-move backup), 12 overall.
        let old = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "sqlite" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        var perReason: [String: Int] = [:], total = 0
        for u in old {
            let parts = u.deletingPathExtension().lastPathComponent.components(separatedBy: "-")
            let r = parts.count > 5 ? parts.dropFirst(5).joined(separator: "-") : (parts.last ?? "")
            perReason[r, default: 0] += 1; total += 1
            if perReason[r]! > keep || total > 12 { try? FileManager.default.removeItem(at: u) }
        }
        return out
    }

    public func scannedSignature(path: String) throws -> (size: Int64, modified: Date?, version: Int)? {
        guard let row = try query("SELECT size_bytes, mtime, engine_version FROM media WHERE path=?", [path]).first,
              let size = row["size_bytes"] as? Int64, let ver = row["engine_version"] as? Int64 else { return nil }
        return (size, (row["mtime"] as? Double).map(Date.init(timeIntervalSince1970:)), Int(ver))
    }

    // MARK: faces

    public struct FaceRow: Sendable, Identifiable {
        public var id: Int64
        public var sha256: String
        public var info: FaceInfo
        public var person: String?
        public var status: String?
        public var distance: Double?
        public var print: Data?
    }

    /// Stores the faces found in a file once per content hash. Returns false if this content was already indexed.
    @discardableResult
    public func saveFaces(sha: String, _ faces: [(FaceInfo, Data?)]) throws -> Bool {
        guard !sha.isEmpty else { return false }
        if try query("SELECT 1 FROM face_scanned WHERE sha256=?", [sha]).first != nil { return false }
        for (f, print) in faces {
            try run("INSERT INTO faces(sha256, x, y, w, h, quality, pixels, print) VALUES(?,?,?,?,?,?,?,?)",
                    [sha, f.x, f.y, f.w, f.h, f.quality, f.pixels, print])
        }
        try run("INSERT INTO face_scanned(sha256, n) VALUES(?,?)", [sha, faces.count])
        return true
    }

    public func faces(sha: String? = nil, person: String? = nil, withPrints: Bool = false) throws -> [FaceRow] {
        var clauses: [String] = [], args: [Any?] = []
        if let sha { clauses.append("sha256=?"); args.append(sha) }
        if let person { clauses.append("LOWER(person)=LOWER(?)"); args.append(person) }
        let cols = "id, sha256, x, y, w, h, quality, pixels, person, status, distance" + (withPrints ? ", print" : "")
        let sql = "SELECT \(cols) FROM faces" + (clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")) + " ORDER BY id"
        return try query(sql, args).map { r in
            FaceRow(id: r["id"] as? Int64 ?? 0, sha256: r["sha256"] as? String ?? "",
                    info: FaceInfo(x: r["x"] as? Double ?? 0, y: r["y"] as? Double ?? 0, w: r["w"] as? Double ?? 0,
                                   h: r["h"] as? Double ?? 0, quality: (r["quality"] as? Double).map(Float.init),
                                   pixels: Int(r["pixels"] as? Int64 ?? 0)),
                    person: r["person"] as? String, status: r["status"] as? String,
                    distance: r["distance"] as? Double, print: r["print"] as? Data)
        }
    }

    public func setFace(_ id: Int64, person: String?, status: String?, distance: Double? = nil) throws {
        try run("UPDATE faces SET person=?, status=?, distance=? WHERE id=?", [person, status, distance, id])
    }

    public func saveEmbedding(face id: Int64, vector: [Float]?, model: String) throws {
        try run("UPDATE faces SET embedding=?, emb_model=? WHERE id=?", [vector.map(FaceEmbedder.encode), model, id])
    }

    /// Every file path whose content hash is `sha` (an original and its exact copies).
    public func paths(sha: String) throws -> [String] {
        try query("SELECT path FROM media WHERE sha256=?", [sha]).compactMap { $0["path"] as? String }
    }

    // MARK: geocache

    public enum PlaceCacheLookup: Sendable {
        case hit(PlaceInfo)
        case none
        case miss
    }

    private static let negativePlaceSentinel = "__none__"

    public func cachedPlaceLookup(key: String) throws -> PlaceCacheLookup {
        guard let s = try query("SELECT place FROM geocache WHERE key=?", [key]).first?["place"] as? String else { return .miss }
        if s == Self.negativePlaceSentinel { return .none }
        guard let p = try? Database.decoder.decode(PlaceInfo.self, from: Data(s.utf8)) else { return .miss }
        return .hit(p)
    }

    public func cachedPlace(key: String) throws -> PlaceInfo? {
        if case .hit(let p) = try cachedPlaceLookup(key: key) { return p }
        return nil
    }

    public func cachePlace(key: String, _ p: PlaceInfo) throws {
        let s = String(data: try Database.encoder.encode(p), encoding: .utf8)!
        try run("INSERT OR REPLACE INTO geocache(key, place, fetched_at) VALUES(?,?,?)",
                [key, s, Self.isoString(Date())])
    }

    public func cacheNoPlace(key: String) throws {
        try run("INSERT OR REPLACE INTO geocache(key, place, fetched_at) VALUES(?,?,?)",
                [key, Self.negativePlaceSentinel, Self.isoString(Date())])
    }
}
