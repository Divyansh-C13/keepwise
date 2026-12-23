import Foundation
import SQLite3
import Darwin

/// Separate from SQLite's own locks. A restore can start only before the app
/// opens its readers and after other Keepwise processes release this library.
final class LibraryLease {
    private var fds: [Int32] = []

    init(url: URL, readOnly: Bool = false, exclusive: Bool = false) throws {
        let canonical = Keepwise.canonicalPath(url.path)
        let accessFile = canonical + ".access"
        var acquired: [Int32] = []
        func cleanup() {
            for fd in acquired where fd >= 0 { close(fd) }
            acquired.removeAll()
        }
        func lockPath(_ path: String, create: Bool) throws -> Bool {
            let flags = O_RDONLY | O_CLOEXEC | (create ? O_CREAT : 0)
            let fd = open(path, flags, 0o600)
            if fd < 0 {
                if !create && errno == ENOENT { return false }
                let err = errno
                cleanup()
                throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
            }
            acquired.append(fd)
            if flock(fd, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) != 0 {
                let err = errno
                cleanup()
                if err == EWOULDBLOCK || err == EAGAIN {
                    throw DBError.locked("The library is busy. Close other Keepwise windows, CLI commands and MCP clients, then try again.")
                }
                throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
            }
            return true
        }

        // Never flock the SQLite file itself: on macOS flock and SQLite's fcntl locks interact,
        // so a lease on the database would make SQLite report "database is locked".
        if readOnly {
            // A pre-upgrade library may lack `.access`; read-only mode never creates files.
            _ = try lockPath(accessFile, create: false)
        } else {
            _ = try lockPath(accessFile, create: true)
        }
        self.fds = acquired
    }

    deinit {
        for fd in fds where fd >= 0 { close(fd) }
    }
}

public enum LibraryRecovery {
    static func problem(_ message: String) -> NSError {
        NSError(domain: "Keepwise.Recovery", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// Check a snapshot without migrating it, attaching a cache or creating a missing database.
    public static func validate(_ snapshot: URL) throws {
        try withReadOnlyHandle(snapshot) { try check($0) }
    }

    private static func readOnlyImmutableURI(for url: URL) -> String {
        let escaped = url.path
            .replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "?", with: "%3F")
            .replacingOccurrences(of: "#", with: "%23")
        return "file:\(escaped)?mode=ro&immutable=1"
    }

    private static func withHandle<T>(_ url: URL, flags: Int32, pathOverride: String? = nil, _ work: (OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        defer { if let h = handle { sqlite3_close(h) } }
        let targetPath = pathOverride ?? url.path
        let rc = sqlite3_open_v2(targetPath, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? String(cString: sqlite3_errstr(rc))
            throw DBError.classify(code: rc, message: msg, context: "Couldn’t open \(url.lastPathComponent)")
        }
        sqlite3_busy_timeout(handle, 5000)
        return try work(handle)
    }

    /// Opens a library read-only, falling back to SQLite URI `immutable=1` when validating a WAL-mode
    /// backup on a read-only location where `-shm` cannot be created (and no `-wal` journal is present).
    private static func withReadOnlyHandle<T>(_ url: URL, _ work: (OpaquePointer) throws -> T) throws -> T {
        do {
            return try withHandle(url, flags: SQLITE_OPEN_READONLY, work)
        } catch let err as DBError {
            if case .unavailable = err,
               FileManager.default.isReadableFile(atPath: url.path),
               !FileManager.default.fileExists(atPath: url.path + "-wal") {
                return try withHandle(url, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI,
                                      pathOverride: readOnlyImmutableURI(for: url), work)
            }
            throw err
        }
    }

    private static func check(_ handle: OpaquePointer) throws {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let prc = sqlite3_prepare_v2(handle, "PRAGMA integrity_check", -1, &stmt, nil)
        guard prc == SQLITE_OK else {
            throw DBError.classify(code: prc, message: String(cString: sqlite3_errmsg(handle)),
                                   context: "Library integrity check failed")
        }
        let src = sqlite3_step(stmt)
        guard src == SQLITE_ROW else {
            throw DBError.classify(code: src, message: String(cString: sqlite3_errmsg(handle)),
                                   context: "Library integrity check failed")
        }
        guard let result = sqlite3_column_text(stmt, 0) else {
            throw DBError.corrupt("This file didn’t pass Keepwise’s integrity check. Choose a different safety copy.")
        }
        let text = String(cString: result)
        let done = sqlite3_step(stmt)
        if text != "ok" || done != SQLITE_DONE {
            if done != SQLITE_DONE && done != SQLITE_ROW {
                throw DBError.classify(code: done, message: String(cString: sqlite3_errmsg(handle)),
                                       context: "Library integrity check failed")
            }
            throw DBError.corrupt("This file failed Keepwise’s integrity check (\(text)). Choose a different safety copy.")
        }
        var err: UnsafeMutablePointer<CChar>?
        let qrc = sqlite3_exec(handle, "SELECT path, sha256, record FROM media LIMIT 0", nil, nil, &err)
        if qrc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            sqlite3_free(err)
            let base = qrc & 0xFF
            if [SQLITE_BUSY, SQLITE_LOCKED, SQLITE_CORRUPT, SQLITE_NOTADB,
                SQLITE_CANTOPEN, SQLITE_PERM, SQLITE_IOERR, SQLITE_READONLY].contains(base) {
                throw DBError.classify(code: qrc, message: msg, context: "Library schema check failed")
            }
            throw problem("This file didn’t pass Keepwise’s library check (\(msg)). Choose a different safety copy.")
        }
    }

    private static func copy(_ source: OpaquePointer, to destination: OpaquePointer) throws {
        guard let task = sqlite3_backup_init(destination, "main", source, "main") else {
            throw DBError.classify(code: sqlite3_errcode(destination),
                                   message: String(cString: sqlite3_errmsg(destination)),
                                   context: "Couldn’t copy the library")
        }
        let status = sqlite3_backup_step(task, -1)
        let finished = sqlite3_backup_finish(task)
        guard status == SQLITE_DONE, finished == SQLITE_OK else {
            let code = finished != SQLITE_OK ? finished : status
            throw DBError.classify(code: code,
                                   message: String(cString: sqlite3_errmsg(destination)),
                                   context: "Couldn’t copy the library")
        }
    }

    private static func fsyncFile(_ url: URL) {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        if fd >= 0 {
            _ = fsync(fd)
            close(fd)
        }
    }

    private static func rawVerifiedCopy(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let srcHash = try Hashing.full(source)
        let srcSize = ((try fm.attributesOfItem(atPath: source.path))[.size] as? NSNumber)?.int64Value
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.copyItem(at: source, to: destination)
        fsyncFile(destination)
        let dstHash = try Hashing.full(destination)
        let dstSize = ((try fm.attributesOfItem(atPath: destination.path))[.size] as? NSNumber)?.int64Value
        guard srcHash == dstHash && srcSize == dstSize else {
            try? fm.removeItem(at: destination)
            throw problem("Precautionary backup verification failed.")
        }
    }

    /// Restores `snapshot` onto `target` safely even if `target` is corrupt or missing.
    /// Takes an exclusive `LibraryLease`, preserves a verified precautionary backup of any existing `target`
    /// (falling back to a raw byte-verified copy when `target` is corrupt), copies `snapshot` to a verified
    /// staging DB in `target`'s directory, and atomically replaces `target`.
    @discardableResult
    public static func restore(_ snapshot: URL, to target: URL) throws -> URL {
        let fm = FileManager.default
        guard Keepwise.canonicalPath(target.path) != Keepwise.canonicalPath(snapshot.path) else {
            throw problem("Choose a safety copy, not the current library.")
        }
        let targetDir = target.deletingLastPathComponent()
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let lease = try LibraryLease(url: target, exclusive: true)
        defer { withExtendedLifetime(lease) {} }
        guard Keepwise.canonicalPath(target.path) != Keepwise.canonicalPath(snapshot.path) else {
            throw problem("Choose a safety copy, not the current library.")
        }

        // Validate the safety copy before creating any backup or touching target.
        try validate(snapshot)

        // A separate folder: Database.backup keeps only the newest in `backups/`, and the copy of a
        // replaced library must survive however many routine backups follow.
        let dir = targetDir.appendingPathComponent("backups", isDirectory: true)
            .appendingPathComponent("before-restore", isDirectory: true)
        // Preserve Database.backup's sortable name and retention grouping.
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let backup = dir.appendingPathComponent("keepwise-\(stamp.string(from: Date()))-\(UUID().uuidString.prefix(8))-before-restore.sqlite")

        if fm.fileExists(atPath: target.path) {
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                throw problem("Your current library couldn’t be backed up. Nothing was restored. \(error.localizedDescription)")
            }
            // Take raw byte-verified copies first: opening a damaged library through SQLite can
            // rewrite its -shm (and checkpoint its -wal) before failing, destroying the evidence.
            let rawPrefix = dir.appendingPathComponent(".raw-\(UUID().uuidString.prefix(8))")
            let rawMain = URL(fileURLWithPath: rawPrefix.path + ".sqlite")
            func removeRaw() {
                try? fm.removeItem(at: rawMain)
                for suffix in ["-wal", "-shm"] { try? fm.removeItem(atPath: rawMain.path + suffix) }
            }
            do {
                try rawVerifiedCopy(from: target, to: rawMain)
                for suffix in ["-wal", "-shm"] {
                    let sideSrc = URL(fileURLWithPath: target.path + suffix)
                    if fm.fileExists(atPath: sideSrc.path) {
                        try rawVerifiedCopy(from: sideSrc, to: URL(fileURLWithPath: rawMain.path + suffix))
                    }
                }
            } catch {
                removeRaw()
                throw problem("Your current library couldn’t be backed up. Nothing was restored. \(error.localizedDescription)")
            }

            var backedUp = false
            do {
                // The exclusive lease rules out other Keepwise connections, so open read-write
                // (never create): a read-only handle can't recover a WAL library whose -shm is gone.
                try withHandle(target, flags: SQLITE_OPEN_READWRITE) { current in
                    try withHandle(backup, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) { saved in
                        try copy(current, to: saved)
                        _ = sqlite3_exec(saved, "PRAGMA journal_mode=DELETE", nil, nil, nil)
                        try check(saved)
                    }
                }
                for suffix in ["-wal", "-shm", "-journal"] { try? fm.removeItem(atPath: backup.path + suffix) }
                fsyncFile(backup)
                backedUp = true
            } catch {
                try? fm.removeItem(at: backup)
                for suffix in ["-wal", "-shm", "-journal"] { try? fm.removeItem(atPath: backup.path + suffix) }
                if let err = error as? DBError, case .locked = err {
                    removeRaw()
                    throw err
                }
            }

            if backedUp {
                removeRaw()
            } else {
                // Target is corrupt or unopenable as SQLite: keep the untouched raw copies as the backup.
                do {
                    try fm.moveItem(at: rawMain, to: backup)
                    for suffix in ["-wal", "-shm"] {
                        let side = URL(fileURLWithPath: rawMain.path + suffix)
                        if fm.fileExists(atPath: side.path) {
                            try fm.moveItem(at: side, to: URL(fileURLWithPath: backup.path + suffix))
                        }
                    }
                } catch {
                    removeRaw()
                    try? fm.removeItem(at: backup)
                    for suffix in ["-wal", "-shm"] { try? fm.removeItem(atPath: backup.path + suffix) }
                    throw problem("Your current library couldn’t be backed up. Nothing was restored. \(error.localizedDescription)")
                }
            }
        }

        let staging = targetDir.appendingPathComponent(".keepwise-restore-\(UUID().uuidString.prefix(8)).sqlite")
        defer {
            try? fm.removeItem(at: staging)
            for suffix in ["-wal", "-shm", "-journal"] { try? fm.removeItem(atPath: staging.path + suffix) }
        }
        try withReadOnlyHandle(snapshot) { source in
            try check(source)
            try withHandle(staging, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) { staged in
                try copy(source, to: staged)
                _ = sqlite3_exec(staged, "PRAGMA journal_mode=DELETE", nil, nil, nil)
                try check(staged)
            }
        }
        for suffix in ["-wal", "-shm", "-journal"] { try? fm.removeItem(atPath: staging.path + suffix) }
        fsyncFile(staging)

        // The old library's journal must go before the swap: SQLite would replay a leftover
        // -wal onto the restored file. The verified backup above already holds a copy.
        for suffix in ["-wal", "-shm", "-journal"] where fm.fileExists(atPath: target.path + suffix) {
            do { try fm.removeItem(atPath: target.path + suffix) } catch {
                throw problem("Couldn’t clear the old library’s journal. Nothing was restored. \(error.localizedDescription)")
            }
        }
        guard rename(staging.path, target.path) == 0 else {
            let err = String(cString: strerror(errno))
            throw problem("Couldn’t replace \(target.lastPathComponent). \(err)")
        }
        return backup
    }
}
