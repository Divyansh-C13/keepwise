import Foundation

/// File operations. Keepwise never deletes: "junk" is moved to a folder you choose, and can be moved back.
public enum LibraryActions {
    /// One entry of a move log. Older logs (a JSON array of {from,to}) still decode.
    public struct Move: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var sidecarFrom: String?
        public var sidecarTo: String?
        public var isDirectory: Bool?
        /// Set on a follow-up line when the move written ahead of time did not happen.
        public var failed: String?
        public var digest: String?
        public var sidecarDigest: String?
        public var committed: Bool?
        public var trashedAt: Date?
        public var at: Date?
        public init(from: String, to: String) { self.from = from; self.to = to }
    }

    public struct Failure: Codable, Sendable { public var path: String; public var reason: String }

    public struct MoveResult: Sendable {
        public var moves: [Move] = []
        public var failures: [Failure] = []
        /// Not attempted: already moved, missing, already in the destination, protected.
        public var skipped: [Failure] = []
        /// Count of protected/sensitive files kept in place because `includeProtected` was false.
        public var protectedKept = 0
        /// The undo log written for THIS batch (nil when nothing was attempted).
        public var log: URL?
    }

    /// Rejects dangerous system or user-root destinations (e.g., `/`, `~`, `~/.Trash`, `/System`, `~/Library`).
    public static let cleanupFolderName = "Keepwise Cleanup"

    /// Where to offer to move these files: the folder used last time if it is on the same drive as they are, else a
    /// "Keepwise Cleanup" folder at the top of that drive (your home folder on the Mac's own disk). Staying on the
    /// drive makes a move instant, and never fills the Mac with files from a bigger disk.
    public static func suggestedCleanupFolder(for paths: [String], used: [String],
                                              exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL {
        let drive = paths.first.flatMap(DriveRecovery.volume)
        if let last = used.first(where: { DriveRecovery.volume($0) == drive && exists($0) }) { return URL(fileURLWithPath: last, isDirectory: true) }
        return URL(fileURLWithPath: drive ?? NSHomeDirectory(), isDirectory: true).appendingPathComponent(cleanupFolderName, isDirectory: true)
    }

    public static func destinationRejectionReason(_ destination: URL) -> String? {
        let std = destination.standardizedFileURL.path
        let resolved = destination.resolvingSymlinksInPath().standardizedFileURL.path
        let canonical = Keepwise.canonicalPath(destination.path)
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        let resolvedHome = Keepwise.canonicalPath(NSHomeDirectory())
        let support = Keepwise.supportDirectory.standardizedFileURL.path
        let resolvedSupport = Keepwise.canonicalPath(Keepwise.supportDirectory.path)

        func norm(_ p: String) -> String { p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p }
        func isOrInside(_ path: String, _ root: String) -> Bool {
            let p = norm(path), r = norm(root)
            return p == r || p.hasPrefix(r + "/")
        }

        let exactBlocked: Set<String> = ["/", "/Users", "/Volumes", norm(home), norm(resolvedHome)]
        let subtreeBlocked: [String] = [
            "/System", "/Applications", "/Library", "/usr", "/bin", "/sbin", "/etc", "/private/etc",
            "/var/db", "/private/var/db",
            norm(home) + "/.Trash", norm(resolvedHome) + "/.Trash",
            norm(home) + "/Library", norm(resolvedHome) + "/Library",
            norm(support), norm(resolvedSupport),
        ]

        for candidate in [norm(std), norm(resolved), norm(canonical)] {
            if exactBlocked.contains(candidate) {
                return "Choose a dedicated subfolder instead of \(candidate)."
            }
            for blocked in subtreeBlocked where isOrInside(candidate, blocked) {
                return "Cannot move files into protected system or library location (\(blocked)). Choose a normal folder instead."
            }
        }
        return nil
    }

    /// Single-use, time-bounded server-side approval tokens binding a dry-run preview to a confirmed move.
    public final class MoveApprovalStore: @unchecked Sendable {
        private struct Entry {
            let approvedPaths: [String]
            let fingerprints: [String: String]
            let approvedPathSet: Set<String>
            let requestedPathSet: Set<String>
            let verdict: String?
            let destination: String
            let includeProtected: Bool
            let expiresAt: Date
        }

        private let lock = NSLock()
        private let ttl: TimeInterval
        private var entries: [String: Entry] = [:]

        public init(ttl: TimeInterval = 600) {
            self.ttl = ttl
        }

        /// Records a previewed move and returns an opaque one-time approval token.
        public func issue(paths: [String], requestedPaths: [String]? = nil, verdict: String? = nil,
                          destination: URL, includeProtected: Bool, fingerprints: [String: String] = [:], now: Date = Date()) -> String {
            let approved = Array(Set(paths.map(Keepwise.canonicalPath))).sorted()
            let reqSet = Set((requestedPaths ?? paths).map(Keepwise.canonicalPath))
            let canonicalFingerprints = Dictionary(fingerprints.map { (Keepwise.canonicalPath($0.key), $0.value) },
                                                   uniquingKeysWith: { _, latest in latest })
            let destPath = Keepwise.canonicalPath(destination.path)
            let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            lock.lock(); defer { lock.unlock() }
            pruneLocked(now: now)
            entries[token] = Entry(approvedPaths: approved, fingerprints: canonicalFingerprints, approvedPathSet: Set(approved),
                                   requestedPathSet: reqSet, verdict: verdict,
                                   destination: destPath, includeProtected: includeProtected,
                                   expiresAt: now.addingTimeInterval(ttl))
            return token
        }

        /// Validates and consumes a dry-run token, returning the exact previewed paths if everything matches.
        public func consume(token: String, destination: URL, includeProtected: Bool,
                            requestedPaths: [String]? = nil, verdict: String? = nil, now: Date = Date()) -> [String]? {
            consumePreview(token: token, destination: destination, includeProtected: includeProtected,
                           requestedPaths: requestedPaths, verdict: verdict, now: now)?.paths
        }

        public func consumePreview(token: String, destination: URL, includeProtected: Bool,
                                   requestedPaths: [String]? = nil, verdict: String? = nil,
                                   now: Date = Date()) -> (paths: [String], fingerprints: [String: String])? {
            let destPath = Keepwise.canonicalPath(destination.path)
            lock.lock(); defer { lock.unlock() }
            pruneLocked(now: now)
            // Burn the single-use token immediately upon lookup so tampered/mismatched confirm attempts cannot retry it.
            guard let entry = entries.removeValue(forKey: token),
                  entry.expiresAt > now,
                  entry.destination == destPath,
                  entry.includeProtected == includeProtected else {
                return nil
            }
            let reqList = requestedPaths ?? []
            if !reqList.isEmpty || verdict != nil {
                let reqSet = Set(reqList.map(Keepwise.canonicalPath))
                let matchesExactRequest = (reqSet == entry.requestedPathSet && verdict == entry.verdict)
                let matchesPreviewSet = (verdict == nil && reqSet == entry.approvedPathSet)
                guard matchesExactRequest || matchesPreviewSet else { return nil }
            }
            return (entry.approvedPaths, entry.fingerprints)
        }

        private func pruneLocked(now: Date) {
            entries = entries.filter { $0.value.expiresAt > now }
            if entries.count > 64 {
                let keep = entries.sorted { $0.value.expiresAt > $1.value.expiresAt }.prefix(64)
                entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
            }
        }
    }

    public struct UndoResult: Sendable {
        public var restored = 0
        public var restoredPaths: [String] = []
        public var skipped: [Failure] = []
        public var failures: [Failure] = []
    }

    public struct Partition: Sendable {
        public var movable: [String] = []
        public var movableBytes: Int64 = 0
        public var sizes: [String: Int64] = [:]
        public var fingerprints: [String: String] = [:]
        public var protectedBytes: Int64 = 0
        public func targets(includeProtected: Bool) -> [String] {
            includeProtected ? movable + protected : movable
        }
        public var protected: [String] = []
        public var skipped: [Failure] = []
    }

    // MARK: choosing what may move

    /// Splits a move list into files that may go and protected ones that must stay unless you say so.
    /// Protected and sensitive items require a separate opt-in even if previously marked Junk.
    /// An exact copy may go only if its original stays: still on disk, not missing or moved, not in this
    /// batch, and verified byte-identical with a full SHA-256.
    /// Never offered: files Keepwise already moved, files missing from disk, files already inside `destination`.
    /// `wholeGroup`: the files come from a list as a whole, not picked one by one, so any that Keepwise itself
    /// suggests keeping stay (a copy may still go: its original is what stays).
    public static func partition(_ paths: [String], db: Database, destination: URL? = nil,
                                 captureFingerprints: Bool = false, wholeGroup: Bool = false) throws -> Partition {
        let normalizedBatch = Set(paths.flatMap { [URL(fileURLWithPath: $0).standardizedFileURL.path, Keepwise.canonicalPath($0)] })
        let fm = FileManager.default
        let dest = destination.map { Keepwise.canonicalPath($0.path) + "/" }
        var out = Partition()
        var companions = Companions()
        var seen = Set<String>()
        var inspected = Set<String>()
        for rawPath in paths {
            let p = Keepwise.canonicalPath(rawPath)
            guard seen.insert(p).inserted else { continue }
            try Task.checkCancellation()
            if let dest, (p + "/").hasPrefix(dest) { out.skipped.append(.init(path: rawPath, reason: "Already in that folder.")); continue }
            let std = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            guard let r = try db.record(path: rawPath) ?? db.record(path: p) ?? db.record(path: std) else {
                out.skipped.append(.init(path: rawPath, reason: "Not in your Keepwise library."))
                continue
            }
            if r.movedTo != nil { out.skipped.append(.init(path: r.path, reason: "Keepwise already moved it.")); continue }
            if r.missing == true || !fm.fileExists(atPath: r.path) { out.skipped.append(.init(path: r.path, reason: "Not found. It may have been moved or deleted, or its drive isn’t connected.")); continue }
            let fileURL = URL(fileURLWithPath: r.path)
            if isSymlink(fileURL) { out.skipped.append(.init(path: r.path, reason: "It only points to another file (a symbolic link). Look at it in Finder.")); continue }
            if isCloudPlaceholder(r, at: fileURL) { out.skipped.append(.init(path: r.path, reason: "It is only online. Download it first.")); continue }
            if let dest, (r.path + "/").hasPrefix(dest) { out.skipped.append(.init(path: r.path, reason: "Already in that folder.")); continue }
            if r.userVerdict == .keep {
                out.skipped.append(.init(path: r.path, reason: "You marked it Keep. Change your choice first.")); continue
            }
            if wholeGroup, r.userVerdict == nil, r.autoVerdict == .keep, r.exactDuplicateOf == nil {
                out.skipped.append(.init(path: r.path, reason: "Keepwise suggests keeping it. Select the file itself to move it.")); continue
            }
            if let dest, dest.hasPrefix(Keepwise.canonicalPath(r.path) + "/") {
                out.skipped.append(.init(path: r.path, reason: "The destination is inside this folder.")); continue
            }
            if let reason = companions.reason(fileURL) {
                out.skipped.append(.init(path: r.path, reason: reason)); continue
            }
            var isProtected = !(r.protectedBy ?? []).isEmpty || r.sensitive == true
            if r.unit != nil {
                let child = try nestedProtection(r.path, db: db)
                if child.kept { out.skipped.append(.init(path: r.path, reason: "Contains a file marked Keep.")); continue }
                isProtected = isProtected || child.protected
            }
            out.sizes[r.path] = r.sizeBytes
            defer {
                if out.movable.last == r.path { out.movableBytes += r.sizeBytes }
                if out.protected.last == r.path { out.protectedBytes += r.sizeBytes }
            }
            if r.exactDuplicateOf != nil {
                guard try verifiedCopy(r, notIn: normalizedBatch, db: db) else {
                    out.skipped.append(.init(path: r.path, reason: "It is a copy, and no original would stay. Leave one out of this list first.")); continue
                }
            }
            if captureFingerprints {
                do {
                    if inspected.insert(r.folder).inserted {
                        DirectoryListingCache.shared.invalidate(fileURL.deletingLastPathComponent())
                    }
                    // Always verify on-disk bytes rather than trusting the indexed digest blindly.
                    let digest = try moveDigest(fileURL)
                    if r.unit == nil {
                        let actualSize = fileSize(fileURL)
                        let digestMatches = r.sha256 == digest || (r.sha256.hasPrefix("q:") && (try? Hashing.sha256(of: fileURL)) == r.sha256)
                        guard actualSize == r.sizeBytes, digestMatches else {
                            out.skipped.append(.init(path: r.path, reason: "The file changed since the last scan. Scan again.")); continue
                        }
                    }
                    let side = r.unit == nil ? TakeoutSidecar.findOwned(for: fileURL) : nil
                    if let side {
                        guard !isSymlink(side), !CloudPlaceholder.isDataless(side), TakeoutSidecar.isSidecar(side) else {
                            out.skipped.append(.init(path: r.path, reason: "Another file seems to belong to it. Look at them in Finder.")); continue
                        }
                    }
                    let sideDigest = try side.map { try moveDigest($0) }
                    out.fingerprints[Keepwise.canonicalPath(r.path)] = approvalFingerprint(
                        r, digest: digest, sidecar: side?.path, sidecarDigest: sideDigest, protected: isProtected
                    )
                } catch is CancellationError { throw CancellationError() }
                catch {
                    out.skipped.append(.init(path: r.path, reason: "Couldn’t verify contents. \(describe(error))")); continue
                }
            }
            if isProtected { out.protected.append(r.path) } else { out.movable.append(r.path) }
        }
        return out
    }

    static func isSymlink(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    static func isCloudPlaceholder(_ r: MediaRecord, at url: URL) -> Bool {
        r.sha256.hasPrefix("cloud:") || r.content?.dataless == true || CloudPlaceholder.isDataless(url)
    }

    /// Kept for callers that only want the two lists.
    public static func partition(_ paths: [String], db: Database) throws -> (movable: [String], protected: [String]) {
        let p: Partition = try partition(paths, db: db, destination: nil)
        return (p.movable, p.protected)
    }

    /// True when `r` is an exact copy whose original stays in place and really has the same bytes.
    static func verifiedCopy(_ r: MediaRecord, notIn batch: Set<String>, db: Database) throws -> Bool {
        guard r.sensitive != true, !r.sha256.isEmpty, !r.sha256.hasPrefix("cloud:"), let o = r.exactDuplicateOf else { return false }
        let normOrig = Keepwise.canonicalPath(o)
        guard !batch.contains(normOrig), !batch.contains(URL(fileURLWithPath: o).standardizedFileURL.path),
              let orig = try db.record(path: o), orig.missing != true, orig.movedTo == nil, orig.sha256 == r.sha256,
              !orig.sha256.hasPrefix("cloud:"), orig.content?.dataless != true,
              FileManager.default.fileExists(atPath: orig.path) else { return false }
        let copyURL = URL(fileURLWithPath: r.path), origURL = URL(fileURLWithPath: orig.path)
        guard !isSymlink(copyURL), !isSymlink(origURL),
              !CloudPlaceholder.isDataless(copyURL), !CloudPlaceholder.isDataless(origURL) else { return false }
        var parent = (normOrig as NSString).deletingLastPathComponent
        while parent.count > 1 {
            guard !batch.contains(parent) else { return false }
            parent = (parent as NSString).deletingLastPathComponent
        }
        guard let a = Hashing.fullSHA256(copyURL), let b = Hashing.fullSHA256(origURL)
        else { return false }
        return a == b
    }

    // MARK: moving

    /// Moves files (and their Takeout sidecars) into `destination/<original parent folder>/`, keeping names unique,
    /// and updates the database to the new paths. Kept for callers that only want the list; see `moveFiles`.
    public static func move(paths: [String], to destination: URL, db: Database, includeProtected: Bool = false) throws -> [Move] {
        try moveFiles(paths: paths, to: destination, db: db, includeProtected: includeProtected).moves
    }

    /// Moves files or whole folders (folder units) into `destination/<original parent folder>/`.
    /// - The undo log (`keepwise-moves-<time>-<uuid>.jsonl` in `destination`) is created before anything moves and
    ///   every entry is written and fsync'ed BEFORE its file moves, so a crash never leaves a moved file unlogged.
    /// - One file failing (too big for FAT32, permissions, …) never stops the batch: failures are returned.
    /// - Moves across volumes verify the copy's size and full contents before removing the original.
    /// - The record keeps its AI results; its path becomes the new place and `movedTo` is set, so it is never
    ///   offered for moving again.
    public static func moveFiles(paths: [String], to destination: URL, db: Database, includeProtected: Bool = false,
                                 approvedFingerprints: [String: String]? = nil) throws -> MoveResult {
        let fm = FileManager.default
        var result = MoveResult()
        let destination = destination.standardizedFileURL
        if let why = destinationRejectionReason(destination) {
            throw NSError(domain: "Keepwise", code: 4, userInfo: [NSLocalizedDescriptionKey: why])
        }
        let mounted = DriveRecovery.mounted()
        for cand in [destination.path, Keepwise.canonicalPath(destination.path)] {
            if let vol = DriveRecovery.volume(cand), !mounted.contains(vol) {
                throw NSError(domain: "Keepwise", code: 5, userInfo: [NSLocalizedDescriptionKey:
                    "Destination drive \(vol) is not connected. Reconnect it and try again."])
            }
        }
        let split = try partition(paths, db: db, destination: destination)
        result.skipped = split.skipped
        let todo = includeProtected ? split.movable + split.protected : split.movable
        if !includeProtected {
            result.protectedKept = split.protected.count
            result.skipped += split.protected.map { Failure(path: $0, reason: "Protected.") }
        }
        guard !todo.isEmpty else { return result }

        let canonicalApproved: [String: String]? = approvedFingerprints.map { raw in
            Dictionary(raw.map { (Keepwise.canonicalPath($0.key), $0.value) }, uniquingKeysWith: { _, latest in latest })
        }
        var activeLog: MoveLog?
        defer { activeLog?.close() }
        func ensureBatchReady() throws -> MoveLog {
            if let existing = activeLog { return existing }
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            try db.backup(reason: "before-move")
            let created = try MoveLog(in: destination)
            activeLog = created
            result.log = created.url
            return created
        }

        let volume = VolumeInfo(destination)
        var inspected = Set<String>()

        for path in todo {
            if Task.isCancelled { break }
            let src = URL(fileURLWithPath: path)
            do {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: src.path, isDirectory: &isDir) else {
                    result.skipped.append(.init(path: path, reason: "Not found. It may have been moved or deleted, or its drive isn’t connected.")); continue
                }
                if isSymlink(src) {
                    result.skipped.append(.init(path: path, reason: "It only points to another file (a symbolic link). Look at it in Finder.")); continue
                }
                if CloudPlaceholder.isDataless(src) {
                    result.skipped.append(.init(path: path, reason: "It is only online. Download it first.")); continue
                }
                let size = isDir.boolValue ? treeSize(src) : fileSize(src)
                if let why = volume.refusal(size: size, isDirectory: isDir.boolValue, at: src, destination: destination) {
                    result.failures.append(.init(path: path, reason: why)); continue
                }
                let digest = try moveDigest(src)
                guard let current = try db.record(path: path), current.userVerdict != .keep, current.movedTo == nil,
                      current.missing != true, !isCloudPlaceholder(current, at: src),
                      includeProtected || ((current.protectedBy ?? []).isEmpty && current.sensitive != true),
                      !isDir.boolValue || current.unit != nil,
                      isDir.boolValue || (size == current.sizeBytes &&
                        (current.sha256 == digest || (current.sha256.hasPrefix("q:") && (try? Hashing.sha256(of: src)) == current.sha256))) else {
                    result.skipped.append(.init(path: path, reason: "The file or your choice changed. Scan again.")); continue
                }
                if current.exactDuplicateOf != nil, !(try verifiedCopy(current, notIn: [], db: db)) {
                    result.skipped.append(.init(path: path, reason: "The original changed. Scan again.")); continue
                }
                var isProtected = !(current.protectedBy ?? []).isEmpty || current.sensitive == true
                if isDir.boolValue {
                    let child = try nestedProtection(path, db: db)
                    if child.kept || (child.protected && !includeProtected) {
                        result.skipped.append(.init(path: path, reason: "Contains a kept or protected file.")); continue
                    }
                    isProtected = isProtected || child.protected
                }
                // Only move a Takeout sidecar owned specifically by this file (never steal a Live Photo companion's sidecar).
                if inspected.insert(current.folder).inserted {
                    DirectoryListingCache.shared.invalidate(src.deletingLastPathComponent())
                }
                let side = isDir.boolValue ? nil : TakeoutSidecar.findOwned(for: src)
                var sideDigest: String?
                if let side {
                    guard !isSymlink(side), !CloudPlaceholder.isDataless(side), TakeoutSidecar.isSidecar(side) else {
                        result.skipped.append(.init(path: path, reason: "Another file seems to belong to it. Look at them in Finder.")); continue
                    }
                    sideDigest = try moveDigest(side)
                }
                if let approvedFingerprints {
                    let fingerprint = approvalFingerprint(current, digest: digest, sidecar: side?.path,
                                                          sidecarDigest: sideDigest, protected: isProtected)
                    let expected = approvedFingerprints[path] ?? canonicalApproved?[Keepwise.canonicalPath(path)]
                    guard expected == fingerprint else {
                        result.skipped.append(.init(path: path, reason: "Changed since preview. Review again.")); continue
                    }
                }
                // Lazily create destination, safety backup and undo log only once the first file passes all checks.
                let log = try ensureBatchReady()
                let dir = destination.appendingPathComponent(volume.safeName(src.deletingLastPathComponent().lastPathComponent), isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let dst = uniqueURL(in: dir, for: volume.safeName(src.lastPathComponent))
                var m = Move(from: src.path, to: dst.path)
                m.isDirectory = isDir.boolValue ? true : nil
                m.at = Date()
                m.digest = digest
                m.committed = false
                if let side, let sideDigest {
                    m.sidecarDigest = sideDigest
                    m.sidecarFrom = side.path
                    let sideName = volume.safeSidecarName(for: dst.lastPathComponent, suffix: ".supplemental-metadata.json")
                    m.sidecarTo = uniqueURL(in: dir, for: sideName).path
                }
                try log.append(m)                          // write-ahead: logged before the file moves
                do { try safeMove(src, to: dst, expectedSize: size, expectedDigest: digest) } catch {
                    var f = m; f.failed = "\(error.localizedDescription)"; try? log.append(f)
                    result.failures.append(.init(path: path, reason: describe(error))); continue
                }
                var metadataComplete = side == nil
                if let side, let st = m.sidecarTo {
                    do {
                        try safeMove(side, to: URL(fileURLWithPath: st), expectedSize: fileSize(side), expectedDigest: sideDigest)
                        metadataComplete = true
                    }
                    catch {
                        result.failures.append(.init(path: side.path, reason: describe(error)))
                    }
                }
                DirectoryListingCache.shared.invalidate(src.deletingLastPathComponent())
                do {
                    try repoint(from: src.path, to: dst.path, moved: true, db: db)
                    // Keep both paths on an incomplete receipt to allow recovery after interruption.
                    m.committed = metadataComplete
                } catch {
                    result.failures.append(.init(path: path, reason: "Moved, but the library could not be updated. Use Put Back in Activity. \(error)"))
                }
                result.moves.append(m)
                try log.append(m)
            } catch {
                result.failures.append(.init(path: path, reason: describe(error)))
            }
        }
        return result
    }

    /// Reverse a move log written by `move`. Old-style logs (one JSON array) are read too.
    public static func undo(log: URL, db: Database) throws -> Int { try undoMoves(log: log, db: db).restored }

    /// Puts every file from a move log back exactly where it was (same name), with its Takeout sidecar,
    /// and points the library at the original path again. Files already back, or missing, are skipped;
    /// one failure never stops the rest.
    public static func undoMoves(log: URL, db: Database) throws -> UndoResult {
        let fm = FileManager.default
        var out = UndoResult()
        let batch = try manifest(log: log, db: db)
        out.skipped = batch.issues
        for m in batch.ready {
            if Task.isCancelled { break }
            let from = URL(fileURLWithPath: m.to), back = URL(fileURLWithPath: m.from)
            guard !fm.fileExists(atPath: back.path) else { out.skipped.append(.init(path: m.from, reason: "something is already at the original path")); continue }
            if let vol = DriveRecovery.volume(back.path), !DriveRecovery.mounted().contains(vol) {
                out.failures.append(.init(path: m.from, reason: "original drive \(vol) is not connected")); continue
            }
            do {
                try fm.createDirectory(at: back.deletingLastPathComponent(), withIntermediateDirectories: true)
                var actualDir: ObjCBool = false
                _ = fm.fileExists(atPath: from.path, isDirectory: &actualDir)
                let isDir = m.isDirectory == true || actualDir.boolValue
                try safeMove(from, to: back, expectedSize: isDir ? treeSize(from) : fileSize(from), expectedDigest: m.digest)
            } catch {
                out.failures.append(.init(path: m.from, reason: describe(error))); continue
            }
            if let side = m.sidecarTo, let original = m.sidecarFrom {
                let sideNow = URL(fileURLWithPath: side), sideBack = URL(fileURLWithPath: original)
                do { try safeMove(sideNow, to: sideBack, expectedSize: fileSize(sideNow), expectedDigest: m.sidecarDigest) }
                catch { out.failures.append(.init(path: side, reason: describe(error))) }
            }
            DirectoryListingCache.shared.invalidate(back.deletingLastPathComponent())
            do { try repoint(from: m.to, to: m.from, moved: false, db: db) }
            catch { out.failures.append(.init(path: m.from, reason: "put back, but the library could not be updated: \(error)")) }
            out.restored += 1
            out.restoredPaths.append(m.from)
        }
        return out
    }

    // MARK: helpers

    /// Points the library row (and, for a folder, every row inside it) at its new place, keeping everything else.
    static func repoint(from old: String, to new: String, moved: Bool, db: Database) throws {
        try db.transaction {
            var pairs: [(String, String)] = [(old, new)]
            // Rows inside a moved folder: path between "old/" and "old0" ('0' sorts right after '/').
            let inside = try db.query("SELECT path FROM media WHERE path >= ? AND path < ?", [old + "/", old + "0"])
                .compactMap { $0["path"] as? String }
            pairs += inside.map { ($0, new + String($0.utf8.dropFirst(old.utf8.count))!) }
            for (o, n) in pairs {
                guard var rec = try db.record(path: o) ?? (moved ? nil : db.record(path: n)) else { continue }
                let fp = try db.featurePrint(path: rec.path)
                let was = rec.path
                rec.path = n
                rec.folder = (n as NSString).deletingLastPathComponent
                rec.filename = (n as NSString).lastPathComponent
                rec.movedTo = moved ? n : nil
                if !moved { rec.missing = nil }
                if was != n {
                    let savedEmb = try db.query("SELECT model, dims, vector FROM embeddings WHERE path=?", [was]).first
                    try db.deleteRecord(path: n)          // clears stale row, FTS entry and stale embedding
                    try db.deleteRecord(path: was)
                    if let emb = savedEmb, let model = emb["model"] as? String, let dims = emb["dims"] as? Int64, let vec = emb["vector"] as? Data {
                        try db.run("INSERT OR REPLACE INTO embeddings(path, model, dims, vector) VALUES(?,?,?,?)", [n, model, dims, vec])
                    }
                    // If this was the original for any exact copies, promote another live copy or clear dangling refs.
                    if moved {
                        let dependents = try db.query("SELECT path FROM media WHERE exact_dup_of=? AND missing IS NULL AND moved_to IS NULL ORDER BY best_date IS NULL, best_date, path", [was])
                            .compactMap { $0["path"] as? String }
                        if let replacement = dependents.first {
                            for dep in dependents {
                                if var dr = try db.record(path: dep) {
                                    dr.exactDuplicateOf = dep == replacement ? nil : replacement
                                    try db.upsert(dr, featurePrint: nil)
                                }
                            }
                        }
                    }
                }
                try db.upsert(rec, featurePrint: fp)
            }
        }
    }

    /// Rename on one volume; across volumes copy to a hidden temporary name, verify the contents, rename, then remove
    /// the original — so the original only disappears once a complete copy exists.
    static func safeMove(_ src: URL, to dst: URL, expectedSize: Int64, expectedDigest: String? = nil) throws {
        let fm = FileManager.default
        if VolumeInfo.sameVolume(src, dst.deletingLastPathComponent()) {
            try fm.moveItem(at: src, to: dst); return
        }
        try copyAcrossVolumes(src, to: dst, expectedSize: expectedSize, expectedDigest: expectedDigest, removeSource: fm.removeItem(at:))
    }

    package static func copyAcrossVolumes(_ src: URL, to dst: URL, expectedSize: Int64,
                                          expectedDigest: String? = nil,
                                          removeSource: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".keepwise-partial-\(UUID().uuidString.prefix(8))-\(dst.lastPathComponent)")
        do {
            try fm.copyItem(at: src, to: tmp)
            var isDir: ObjCBool = false
            _ = fm.fileExists(atPath: tmp.path, isDirectory: &isDir)
            let got = isDir.boolValue ? treeSize(tmp) : fileSize(tmp)
            guard got == expectedSize else {
                throw NSError(domain: "Keepwise", code: 2, userInfo: [NSLocalizedDescriptionKey:
                    "copy is \(got) bytes, original \(expectedSize) — original left in place"])
            }
            let copiedDigest = try moveDigest(tmp)
            guard try moveDigest(src) == copiedDigest else {
                throw LibraryRecovery.problem("The copied contents didn’t match. The original was left in place.")
            }
            if let expectedDigest, copiedDigest != expectedDigest {
                throw LibraryRecovery.problem("The file changed while being copied. The original was left in place.")
            }
            try fm.moveItem(at: tmp, to: dst)
        } catch { try? fm.removeItem(at: tmp); throw error }
        // Recursive removal can fail after deleting some children. The published
        // copy may now be the only complete one, including during Put Back.
        do { try removeSource(src) } catch {
            throw NSError(domain: "Keepwise", code: 3, userInfo: [
                NSUnderlyingErrorKey: error,
                NSLocalizedDescriptionKey: "Copy kept at \(dst.path). Cleanup of \(src.path) was incomplete. Check both locations before retrying. \(error.localizedDescription)"
            ])
        }
    }

    /// "name.ext", "name (1).ext", "name (2).ext"…; for names without an extension "name (1)".
    static func uniqueURL(in dir: URL, for name: String) -> URL {
        var dst = dir.appendingPathComponent(name)
        let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
        var n = 1
        func pathExists(_ path: String) -> Bool {
            var st = stat()
            return lstat(path, &st) == 0
        }
        while pathExists(dst.path) {
            dst = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"); n += 1
        }
        return dst
    }

    static func fileSize(_ u: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Total bytes of regular files under a folder (symlinks, `.DS_Store`, and macOS AppleDouble `._*` sidecars excluded).
    static func treeSize(_ u: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e {
            let name = f.lastPathComponent
            if name == ".DS_Store" || name.hasPrefix("._") { continue }
            let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            if v?.isSymbolicLink != true, v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
        }
        return total
    }

    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if (ns.domain == NSCocoaErrorDomain && (ns.code == NSFileWriteNoPermissionError || ns.code == NSFileReadNoPermissionError))
            || (ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EACCES) || ns.code == Int(EPERM) || ns.code == Int(EROFS))) {
            return "permission denied: \(ns.localizedDescription)"
        }
        if (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
            || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC)) {
            return "destination is full"
        }
        return ns.localizedDescription
    }

    /// Append-only JSON-lines log, fsync'ed after every line.
    public final class MoveLog {
        let url: URL
        private let handle: FileHandle
        private let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e }()

        init(in dir: URL) throws {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
            url = dir.appendingPathComponent("keepwise-moves-\(f.string(from: Date()))-\(UUID().uuidString.prefix(8).lowercased()).jsonl")
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw NSError(domain: "Keepwise", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot write the undo log in \(dir.path); nothing was moved"])
            }
            handle = try FileHandle(forWritingTo: url)
        }

        private init(existing url: URL) throws {
            self.url = url
            handle = try FileHandle(forUpdating: url)
        }

        private func ensureTrailingNewline() throws {
            let end = try handle.seekToEnd()
            guard end > 0 else { return }
            try handle.seek(toOffset: end - 1)
            if let last = try handle.read(upToCount: 1), last.first != 0x0A {
                try handle.seekToEnd()
                try handle.write(contentsOf: Data([0x0A]))
                try handle.synchronize()
            }
        }

        /// Only newly committed JSONL moves can be sent to Finder’s Trash.
        public static func noteTrashed(_ moves: [Move], in url: URL) throws {
            guard !moves.isEmpty else { return }
            let log = try MoveLog(existing: url)
            defer { log.close() }
            try log.ensureTrailingNewline()
            let now = Date()
            for var move in moves {
                move.trashedAt = now
                try log.append(move)
            }
        }

        func append(_ m: Move) throws {
            var line = try encoder.encode(m); line.append(0x0A)
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
            try handle.synchronize()
        }

        func close() { try? handle.close() }
        deinit { try? handle.close() }

        public static func read(_ url: URL) throws -> [Move] {
            let data = try Data(contentsOf: url)
            let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
            if let all = try? d.decode([Move].self, from: data) { return all }        // old format
            // JSON lines; a torn last line (crash mid-write) is ignored.
            return data.split(separator: 0x0A).compactMap { try? d.decode(Move.self, from: Data($0)) }
        }
    }

    /// What the destination file system accepts.
    struct VolumeInfo {
        let type: String          // "apfs", "hfs", "msdos", "exfat", "smbfs", …
        init(_ dir: URL) {
            let probe = Self.existingAncestor(dir)
            type = ((try? probe.resourceValues(forKeys: [.volumeTypeNameKey]))?.volumeTypeName ?? "").lowercased()
        }
        static func existingAncestor(_ url: URL) -> URL {
            var cur = url.standardizedFileURL
            while !FileManager.default.fileExists(atPath: cur.path), cur.path != "/" {
                cur.deleteLastPathComponent()
            }
            return cur
        }
        var isFAT: Bool { type == "msdos" || type == "exfat" }
        var restrictsNames: Bool { isFAT || type == "smbfs" || type == "ntfs" }

        private static let windowsReserved: Set<String> = [
            "CON", "PRN", "AUX", "NUL",
            "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
            "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
        ]

        /// Characters FAT, exFAT and Windows shares reject are replaced (the log keeps the real name for undo).
        func safeName(_ name: String) -> String {
            var s = name
            if restrictsNames {
                let bad = CharacterSet(charactersIn: "\\:*?\"<>|").union(.controlCharacters)
                s = String(s.unicodeScalars.map { bad.contains($0) ? "_" : Character($0) })
                while s.hasSuffix(".") || s.hasSuffix(" ") { s.removeLast() }
                let stem = (s as NSString).deletingPathExtension.uppercased()
                if Self.windowsReserved.contains(stem) { s = "_" + s }
            }
            if s.utf8.count > 240 {
                let ext = (s as NSString).pathExtension
                let suffix = ext.isEmpty ? "" : "." + ext
                let maxBase = max(16, 240 - suffix.utf8.count)
                let base = (s as NSString).deletingPathExtension
                var trimmed = ""
                for ch in base {
                    if (trimmed + String(ch)).utf8.count > maxBase { break }
                    trimmed.append(ch)
                }
                s = trimmed + suffix
            }
            return s.isEmpty ? "_" : s
        }

        func safeSidecarName(for filename: String, suffix: String) -> String {
            let maxName = max(16, 250 - suffix.utf8.count)
            var base = filename
            if base.utf8.count > maxName {
                var trimmed = ""
                for ch in base {
                    if (trimmed + String(ch)).utf8.count > maxName { break }
                    trimmed.append(ch)
                }
                base = trimmed
            }
            return safeName(base + suffix)
        }

        func refusal(size: Int64, isDirectory: Bool, at src: URL, destination: URL? = nil) -> String? {
            if type == "msdos" {
                if !isDirectory, size >= 4 << 30 { return "too large for the FAT32 destination (4 GB limit per file)" }
                if isDirectory, let big = Self.largestFile(src), big >= 4 << 30 { return "folder holds a file over 4 GB; FAT32 destination can't store it" }
            }
            if let destination, !Self.sameVolume(src, destination),
               let avail = (try? Self.existingAncestor(destination).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])),
               let free = avail.volumeAvailableCapacityForImportantUsage ?? avail.volumeAvailableCapacity.map(Int64.init),
               free < size + (64 << 20) {
                return "not enough free space on destination (\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free)"
            }
            return nil
        }

        static func largestFile(_ u: URL) -> Int64? {
            guard let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey]) else { return nil }
            var m: Int64 = 0
            for case let f as URL in e { m = max(m, Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)) }
            return m
        }

        static func sameVolume(_ a: URL, _ b: URL) -> Bool {
            func vol(_ u: URL) -> NSObject? {
                (try? existingAncestor(u).resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
            }
            guard let x = vol(a), let y = vol(b) else { return false }
            return x.isEqual(y)
        }
    }

    /// CSV with the main columns, for spreadsheets.
    /// Excludes private/sensitive files unless `includePrivate` is true, exports confirmed `people`,
    /// and escapes leading formula triggers (`=`, `+`, `-`, `@`) to prevent spreadsheet formula injection.
    public static func csv(_ records: [MediaRecord], includePrivate: Bool = false) -> String {
        func q(_ raw: String?) -> String {
            var s = raw ?? ""
            let trimmed = s.drop(while: { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" })
            if let first = s.first, ["=", "+", "-", "@", "\t", "\r"].contains(first) {
                s = "'" + s
            } else if let lead = trimmed.first, ["=", "+", "-", "@"].contains(lead) {
                s = "'" + s
            }
            return "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        func qNum(_ raw: String?) -> String {
            "\"\((raw ?? "").replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        let iso = ISO8601DateFormatter()
        var out = "path,verdict,keep,category,title,description,date,place,lat,lon,camera,whatsapp,screenshot,people,tags\n"
        for r in records where includePrivate || r.sensitive != true {
            out += [q(r.path), q(r.effectiveVerdict?.rawValue), qNum(r.ai?.decision?.keep.map { String(format: "%.2f", $0) }),
                    q(r.ai?.decision?.category), q(r.ai?.description?.title), q(r.ai?.description?.description),
                    q(r.bestDate.map { iso.string(from: $0) }), q(r.place?.formatted),
                    qNum(r.gps.map { String($0.latitude) }), qNum(r.gps.map { String($0.longitude) }),
                    q([r.camera.make, r.camera.model].compactMap { $0 }.joined(separator: " ")),
                    qNum(String(format: "%.2f", r.heuristics?.whatsapp.score ?? 0)),
                    qNum(String(format: "%.2f", r.heuristics?.screenshot.score ?? 0)),
                    q(r.people.joined(separator: "; ")), q(r.ai?.description?.tags?.joined(separator: "; "))]
                .joined(separator: ",") + "\n"
        }
        return out
    }
}
