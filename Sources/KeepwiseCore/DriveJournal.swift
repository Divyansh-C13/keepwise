import Foundation

/// An optional copy of AI results and your Keep/Junk choices kept on the drive, in the folder's hidden
/// `.keepwise/journal.jsonl`, so a lost library can be rebuilt from the drive without paying for AI again.
/// Off unless you turn it on for a folder. Each line is `crc32 json`; damaged lines are skipped. Lines are only ever
/// added, and synced to the disk before Keepwise counts them as written.
/// Never written: files marked private, names of people, text read from photos, faces, keys or spend.
package enum DriveJournal {
    static let fileName = "journal.jsonl"

    package struct Entry: Codable, Equatable {
        package var id: String          // content id
        package var name: String        // file name
        package var rel: String         // path inside the added folder
        package var ai: AIResult?
        package var verdict: Verdict?

        package static func == (a: Entry, b: Entry) -> Bool {
            a.id == b.id && a.name == b.name && a.rel == b.rel && a.verdict == b.verdict
                && a.ai?.analyzedAt == b.ai?.analyzedAt
        }
    }

    package static func url(_ root: String) -> URL {
        FolderMarker.folderURL(root).appendingPathComponent(fileName)
    }

    // MARK: on / off

    /// Turns the journal on or off for a folder you added (it needs its hidden marker).
    package static func setEnabled(_ on: Bool, db: Database, root rawRoot: String) throws {
        let root = VolumeMap.trimmed(rawRoot)
        guard !on || FolderMarker.mayWrite(at: root, enabled: true) else {
            throw DBError.sqlite("This drive can't hold the copy (it is a FAT drive, as TVs and cameras use, or it is locked).")
        }
        guard let marker = FolderMarker.read(root), try FolderMarker.knownPath(db: db, id: marker.rootId) == root else {
            throw DBError.sqlite("Add this folder again first: Keepwise needs to recognise it before it can keep a copy on the drive.")
        }
        try db.run("UPDATE roots SET journal=? WHERE id=?", [on ? 1 : nil, marker.rootId])
    }

    package static func enabledRoots(db: Database) throws -> [String] {
        try db.query("SELECT path FROM roots WHERE journal=1 ORDER BY path").compactMap { $0["path"] as? String }
    }

    // MARK: writing

    /// What a file's journal line says, or nil when there is nothing worth keeping (or it must not leave the Mac).
    static func entry(_ r: MediaRecord, root: String) -> Entry? {
        guard Database.isContentID(r.sha256), r.sensitive != true, r.movedTo == nil, r.missing != true else { return nil }
        var ai = r.ai.flatMap { $0.decision != nil || $0.description != nil ? $0 : nil }
        ai?.description?.people = nil
        ai?.description?.visibleText = nil
        ai?.errors = []
        guard ai != nil || r.userVerdict != nil else { return nil }
        let rel = String(r.path.dropFirst(root.count + 1))
        return Entry(id: r.sha256, name: r.filename, rel: rel, ai: ai, verdict: r.userVerdict)
    }

    static func digest(_ e: Entry) -> String {
        "\(e.rel)|\(e.verdict?.rawValue ?? "-")|\(e.ai.map { Database.isoString($0.analyzedAt) } ?? "-")"
    }

    static func line(_ e: Entry) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        let json = try enc.encode(e)
        var out = Data(String(format: "%08x ", crc32(json)).utf8)
        out.append(json)
        out.append(0x0A)
        return out
    }

    /// Brings every switched-on, reachable folder's journal up to date. Returns how many lines were written.
    @discardableResult
    package static func sync(db: Database) throws -> Int {
        var written = 0
        for row in try db.query("SELECT id, path, journal_size FROM roots WHERE journal=1") {
            guard let id = row["id"] as? String, let root = row["path"] as? String,
                  FolderMarker.read(root)?.rootId == id, FolderMarker.mayWrite(at: root, enabled: true) else { continue }
            written += try sync(db: db, rootID: id, root: root, lastSize: row["journal_size"] as? Int64)
        }
        return written
    }

    static func sync(db: Database, rootID: String, root: String, lastSize: Int64?) throws -> Int {
        let file = url(root)
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? nil
        // Missing, or shorter than we left it (deleted, replaced, restored from elsewhere): write everything again.
        if size == nil || size! < (lastSize ?? 0) {
            try db.run("DELETE FROM journal_state WHERE root_id=?", [rootID])
        }
        var known: [String: String] = [:]
        for row in try db.query("SELECT content_id, filename, digest FROM journal_state WHERE root_id=?", [rootID]) {
            if let c = row["content_id"] as? String, let f = row["filename"] as? String { known[c + "\n" + f] = row["digest"] as? String }
        }
        let (scope, args) = FolderScope.condition(root)
        var lines = Data()
        var changed: [(Entry, String)] = []
        for row in try db.query("SELECT record FROM main.media WHERE \(scope) AND moved_to IS NULL", args) {
            guard let json = row["record"] as? String,
                  let r = try? Database.decoder.decode(MediaRecord.self, from: Data(json.utf8)),
                  let e = entry(r, root: root) else { continue }
            let d = digest(e)
            guard known[e.id + "\n" + e.name] != d else { continue }
            lines.append(try line(e))
            changed.append((e, d))
        }
        guard !changed.isEmpty else { return 0 }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        try handle.write(contentsOf: lines)
        try handle.synchronize()                               // on the disk before we count it as written
        try db.transaction {
            for (e, d) in changed {
                try db.run("INSERT OR REPLACE INTO journal_state(root_id, content_id, filename, digest) VALUES(?,?,?,?)",
                           [rootID, e.id, e.name, d])
            }
            try db.run("UPDATE roots SET journal_size=? WHERE id=?", [Int64(end) + Int64(lines.count), rootID])
        }
        return changed.count
    }

    // MARK: reading

    /// The journal's entries, newest per file, skipping lines that are damaged.
    package static func read(_ root: String) -> [Entry] {
        guard let data = try? Data(contentsOf: url(root)) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        var latest: [String: Entry] = [:], order: [String] = []
        for raw in data.split(separator: 0x0A) {
            guard raw.count > 9, raw[raw.startIndex + 8] == 0x20,
                  let want = UInt32(String(decoding: raw.prefix(8), as: UTF8.self), radix: 16) else { continue }
            let json = Data(raw.dropFirst(9))
            guard crc32(json) == want, let e = try? dec.decode(Entry.self, from: json) else { continue }
            let key = e.id + "\n" + e.name
            if latest[key] == nil { order.append(key) }
            latest[key] = e
        }
        return order.compactMap { latest[$0] }
    }

    /// Before scanning a folder with a journal: AI results this library doesn't have yet go into the content cache,
    /// and choices for files this library doesn't list yet wait for the same file (content and name) to be scanned.
    /// The library on the Mac always wins when it has its own.
    @discardableResult
    package static func importEntries(db: Database, root rawRoot: String) throws -> (ai: Int, choices: Int) {
        let root = VolumeMap.trimmed(rawRoot)
        let entries = read(root)
        guard !entries.isEmpty else { return (0, 0) }
        var ai = 0, choices = 0
        try db.transaction {
            for e in entries where Database.isContentID(e.id) {
                if let result = e.ai, try db.query("SELECT 1 FROM analysis WHERE content_id=?", [e.id]).isEmpty,
                   let json = String(data: try Database.encoder.encode(result), encoding: .utf8) {
                    try db.run("INSERT INTO analysis(content_id, ai, analyzed_at) VALUES(?,?,?)",
                               [e.id, json, Database.isoString(result.analyzedAt)])
                    ai += 1
                }
                if let v = e.verdict,
                   try db.query("SELECT 1 FROM media WHERE sha256=? AND filename=?", [e.id, e.name]).isEmpty,
                   try db.query("SELECT 1 FROM removed_choices WHERE content_id=? AND filename=?", [e.id, e.name]).isEmpty {
                    var c = RemovedChoices(MediaRecord(file: URL(fileURLWithPath: root).appendingPathComponent(e.rel),
                                                       kind: .photo, digest: e.id, size: 0))
                    c.userVerdict = v
                    let text = String(data: try Database.encoder.encode(c), encoding: .utf8) ?? "{}"
                    try db.run("INSERT INTO removed_choices(content_id, filename, choices, first_seen, removed_at) VALUES(?,?,?,?,?)",
                               [e.id, e.name, text, nil, Date().timeIntervalSince1970])
                    choices += 1
                }
            }
        }
        return (ai, choices)
    }

    // MARK: CRC-32 (IEEE), so a half-written or edited line is never trusted

    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    package static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}
