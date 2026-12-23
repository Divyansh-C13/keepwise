import Foundation
import AVFoundation
import CryptoKit
import UniformTypeIdentifiers

public enum ScanError: Error, LocalizedError, CustomStringConvertible {
    case notFound(String), notAFolder(String), unreadable(String, String), busy(String)
    public var description: String {
        switch self {
        case .notFound(let p): "folder not found: \(p)"
        case .notAFolder(let p): "not a folder: \(p) (scan the folder that contains it)"
        case .unreadable(let p, let why): "cannot read folder \(p): \(why)"
        case .busy(let m): m
        }
    }
    public var errorDescription: String? { description }
}

/// Step-2 pipeline: everything that runs on the Mac before any cloud model.
/// list (folder units, system clutter) → sniff → hash → EXIF/QuickTime/Takeout metadata → Apple Vision →
/// paperwork recogniser → origin metadata → rules → SQLite, then place names, duplicates, people and verdicts.
public final class LocalPipeline {
    public struct Options {
        public var concurrency = max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
        /// Concurrent file reads on network volumes (SMB/AFP/NFS): more just thrashes the link.
        public var networkConcurrency = 3
        public var rescanUnchanged = false
        public var visionMaxPixel = 1600
        public var geocode = false
        /// Looking for new files in folders already added: what you took out of the library stays out.
        public var recheck = false
        public var nearDuplicateThreshold: Float = 0.4
        public init() {}
    }

    public struct Progress {
        public var total = 0
        public var done = 0
        public var skipped = 0
        public var stoppedReason: String?
        public var failed = 0
        public var current = ""
        /// Folders recorded as one item (projects, build output, app bundles…).
        public var units = 0
        /// Library rows whose file is gone (marked `missing`).
        public var missing = 0
        /// Renamed/moved files matched to their old row (AI results and your choices carried over).
        public var relinked = 0
        /// New rows that got an earlier AI result for the same content (no new AI call needed).
        public var reused = 0
        /// Files back after Remove from Library that got your choices back (same content and name).
        public var restoredChoices = 0
        /// A drive that came back under another name, e.g. "/Volumes/Seagate → /Volumes/Seagate 1".
        public var remappedDrive: (from: String, to: String)?
        /// A folder you added that was renamed or moved here (recognised by its `.keepwise` marker).
        public var movedFolder: (from: String, to: String)?
        /// This folder is a copy of one you already added (still at this place): it was treated as new.
        public var copiedFrom: String?
        /// AI results taken back from the folder's journal on the drive (no new AI cost).
        public var journalAI = 0
        /// Folders that could not be listed, and similar problems that didn't stop the scan.
        public var warnings: [String] = []
    }

    /// One file found while listing, with the metadata the listing already fetched.
    public struct FileEntry: Sendable {
        public var url: URL
        public var size: Int64
        public var modified: Date?
        public var created: Date?
        /// "takeout" inside a Google Takeout export, "recovered" inside LOST.DIR / FOUND.000.
        public var mark: String?
    }

    public struct ScanPlan: Sendable {
        public var files: [FileEntry] = []
        public var units: [(info: UnitInfo, mark: String?)] = []
        /// Every unit folder found (also ones filtered out by kind), to recognise rows now inside a unit.
        public var unitPaths: Set<String> = []
        public var unreadableDirs: [String] = []
        public var warnings: [String] = []
        public var untrustedCreation: Set<String> = []
        /// False when listing was cancelled: nothing may be marked missing then.
        public var complete = true
    }

    /// Per-file inputs that come from the listing and the existing library row.
    public struct FileContext: Sendable {
        public var visionMaxPixel = 1600
        public var trustCreated = true
        public var useSpotlight = true
        /// Existing row at this path: its content id is reused when size and mtime are unchanged (no re-hash).
        public var oldSha: String?
        public var oldSize: Int64?
        public var oldModified: Date?
        public init() {}
    }

    public let db: Database
    public var options: Options

    public init(db: Database, options: Options = Options()) {
        self.db = db; self.options = options
    }

    // MARK: listing

    static let listKeys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .fileSizeKey,
                                             .contentModificationDateKey, .creationDateKey, .contentTypeKey, .isHiddenKey]

    /// Files under `root` of the chosen kinds (compatibility wrapper around `plan`).
    public static func enumerate(_ root: URL, kinds: Set<MediaKind> = AppConfig.load().scanKinds) -> [URL] {
        ((try? plan(root, kinds: kinds)) ?? ScanPlan()).files.map(\.url)
    }

    /// Lists `root` without following symlinks: files to scan, folders to record as one item, folders it couldn't read.
    /// Internal metadata (.Spotlight-V100, .fseventsd, ~/Library…) is skipped; everything else, hidden or not, is seen.
    public static func plan(_ root: URL, kinds: Set<MediaKind> = AppConfig.load().scanKinds, leaveOut: Set<String> = [],
                            progress: (String) -> Void = { _ in }) throws -> ScanPlan {
        let fm = FileManager.default
        var plan = ScanPlan()
        var created: [String: [Date]] = [:]
        var stack: [(dir: URL, mark: String?, isPackage: Bool, contentType: UTType?, isRoot: Bool)] = [(root, nil, false, nil, true)]
        var lastTick = Date.distantPast
        while let item = stack.popLast() {
            if Task.isCancelled { plan.complete = false; break }
            let dir = item.dir
            if !item.isRoot, !leaveOut.isEmpty, leaveOut.contains(dir.path) { continue }
            var mark = item.mark
            if !item.isRoot, let early = UnitDetector.preclassify(dir: dir, isPackage: item.isPackage, contentType: item.contentType) {
                switch early {
                case .skip: continue
                case .descend(let m): mark = m ?? mark
                case .unit(let unit, let kind):
                    plan.unitPaths.insert(dir.path)
                    guard kinds.contains(kind) else { continue }
                    do { _ = try fm.contentsOfDirectory(atPath: dir.path) }
                    catch {
                        plan.unreadableDirs.append(dir.path)
                        plan.warnings.append("cannot read folder \(dir.path): \((error as NSError).localizedDescription)")
                        continue
                    }
                    let name = dir.lastPathComponent
                    progress("measuring \(name)")
                    let info = UnitDetector.summarize(dir, unit: unit, kind: kind, tick: { progress("measuring \(name)") })
                    if info.truncated, Task.isCancelled { plan.complete = false }
                    plan.units.append((info, mark))
                    continue
                }
            }
            let children: [URL]
            do { children = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: listKeys, options: []) }
            catch {
                plan.unreadableDirs.append(dir.path)
                plan.warnings.append("cannot read folder \(dir.path): \((error as NSError).localizedDescription)")
                continue
            }
            if !item.isRoot {
                let kids = children.map(\.lastPathComponent)
                // Our own cleanup folder on a scanned drive: what you moved out must not come back as new files.
                if dir.lastPathComponent == LibraryActions.cleanupFolderName,
                   kids.contains(where: { k in Keepwise.ownFiles.contains { k.hasPrefix($0) } }) { continue }
                switch UnitDetector.classify(dir: dir, children: kids, isPackage: item.isPackage, contentType: item.contentType) {
                case .skip: continue
                case .descend(let m): mark = m ?? mark
                case .unit(let unit, let kind):
                    plan.unitPaths.insert(dir.path)
                    guard kinds.contains(kind) else { continue }
                    let name = dir.lastPathComponent
                    progress("measuring \(name)")
                    let info = UnitDetector.summarize(dir, unit: unit, kind: kind, tick: { progress("measuring \(name)") })
                    if info.truncated, Task.isCancelled { plan.complete = false }
                    plan.units.append((info, mark))
                    continue
                }
            }
            if Date().timeIntervalSince(lastTick) > 0.25 { lastTick = Date(); progress("listing \(dir.lastPathComponent)") }
            for child in children.sorted(by: { $0.path < $1.path }) {
                let v = try? child.resourceValues(forKeys: Set(listKeys))
                if v?.isSymbolicLink == true { continue }
                let name = child.lastPathComponent
                if v?.isDirectory == true {
                    stack.append((child, mark, v?.isPackage ?? false, v?.contentType, false))
                    continue
                }
                guard v?.isRegularFile == true else { continue }
                if Keepwise.ownFiles.contains(where: { name.hasPrefix($0) }) { continue }
                let ext = child.pathExtension.lowercased()
                if ext == "json", TakeoutSidecar.isSidecar(child) { continue }
                // Unknown names are always kept: the content decides their kind during the scan.
                if MediaKind.knows(ext), !kinds.contains(MediaKind.of(child)) { continue }
                let entry = FileEntry(url: child, size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate,
                                      created: v?.creationDate, mark: mark)
                if let c = entry.created { created[dir.path, default: []].append(c) }
                plan.files.append(entry)
            }
        }
        plan.untrustedCreation = OriginReader.untrustedCreationFolders(created)
        plan.files.sort { $0.url.path < $1.url.path }
        return plan
    }

    // MARK: scan

    public func scan(_ rootURL: URL, progress: @escaping (Progress) -> Void = { _ in }) async throws -> Progress {
        // realpath, not resolvingSymlinksInPath (which turns /private/tmp into /tmp and so mismatches stored paths).
        let root: URL = {
            let std = rootURL.standardizedFileURL
            guard let c = realpath(std.path, nil) else { return std }
            defer { free(c) }
            return URL(fileURLWithPath: String(cString: c), isDirectory: true)
        }()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir) else { throw ScanError.notFound(root.path) }
        guard isDir.boolValue else { throw ScanError.notAFolder(root.path) }
        do { _ = try FileManager.default.contentsOfDirectory(atPath: root.path) }
        catch { throw ScanError.unreadable(root.path, (error as NSError).localizedDescription) }

        let lock = try ScanLock.claim(db: db, root: root.path)
        defer { lock.release() }
        if !options.recheck { try db.noteAdded(root.path) }

        // At most ~10 progress updates a second; the final state is always delivered.
        var lastEmit = Date.distantPast
        func emit(_ p: Progress, force: Bool = false) {
            let now = Date()
            if force || now.timeIntervalSince(lastEmit) >= 0.1 { lastEmit = now; progress(p) }
            lock.heartbeatIfDue()
        }

        var p = Progress()
        p.current = "listing files"; emit(p, force: true)
        let config = AppConfig.load()
        let plan = try Self.plan(root, kinds: config.scanKinds, leaveOut: options.recheck ? db.leftOutFolders() : []) { p.current = $0; emit(p) }
        p.total = plan.files.count + plan.units.count
        p.warnings = plan.warnings
        if !plan.complete { p.stoppedReason = "cancelled"; emit(p, force: true); return p }

        var thrown: Error?
        do {
            // A drive back under another name ("Seagate 1", or renamed): move its rows over before anything else.
            if let vol = DriveRecovery.volume(root.path), let id = VolumeMap.volumeID(of: vol) {
                if let moved = try VolumeMap.reconcile(db: db, root: vol, volumeID: id) { p.remappedDrive = (moved.from, moved.to) }
                try VolumeMap.remember(db: db, volumeID: id, mount: vol, isMounted: { DriveRecovery.mounted().contains($0) })
            }
            // A folder you added, renamed or moved here (or a copy of one): recognised by its hidden marker.
            switch try FolderMarker.reconcile(db: db, root: root.path,
                                              write: FolderMarker.mayWrite(at: root.path, enabled: config.folderMarkers)) {
            case .moved(let from, let to, _): p.movedFolder = (from, to)
            case .copied(_, let original): p.copiedFrom = original
            default: break
            }
            // A journal on the drive (e.g. this Mac's library was lost): take back what this library doesn't have.
            if FolderMarker.read(root.path) != nil {
                let back = try DriveJournal.importEntries(db: db, root: root.path)
                p.journalAI = back.ai
            }
            p.missing = try markMissing(root: root.path, plan: plan, heartbeat: { lock.heartbeatIfDue() })

            // Batch-load existing signatures under `root` in one SQL pass instead of N+1 full JSON decodes.
            struct ExistingSig {
                let sha256: String
                let sizeBytes: Int64
                let mtime: Date?
                let engineVersion: Int
                let missing: Bool
                let unit: String?
                let errors: [String]
            }
            let existingRows: [[String: Any]]
            if root.path == "/" {
                existingRows = try db.query("SELECT path, sha256, size_bytes, mtime, engine_version, missing, unit, json_extract(record, '$.errors') AS errors FROM media")
            } else {
                let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
                existingRows = try db.query("SELECT path, sha256, size_bytes, mtime, engine_version, missing, unit, json_extract(record, '$.errors') AS errors FROM media WHERE path >= ? AND path < ?",
                                            [prefix, String(prefix.dropLast()) + "0"])
            }
            var existingByPath: [String: ExistingSig] = [:]
            var existingByNFC: [String: ExistingSig] = [:]
            existingByPath.reserveCapacity(existingRows.count)
            for row in existingRows {
                guard let path = row["path"] as? String else { continue }
                let errJSON = row["errors"] as? String
                let errs: [String] = (errJSON != nil && errJSON != "[]" && !errJSON!.isEmpty)
                    ? ((try? JSONDecoder().decode([String].self, from: Data(errJSON!.utf8))) ?? [])
                    : []
                let sig = ExistingSig(
                    sha256: row["sha256"] as? String ?? "",
                    sizeBytes: row["size_bytes"] as? Int64 ?? -1,
                    mtime: (row["mtime"] as? Double).map(Date.init(timeIntervalSince1970:)),
                    engineVersion: Int(row["engine_version"] as? Int64 ?? 0),
                    missing: (row["missing"] as? Int64 ?? 0) != 0,
                    unit: row["unit"] as? String,
                    errors: errs
                )
                existingByPath[path] = sig
                let nfc = path.precomposedStringWithCanonicalMapping
                if nfc != path { existingByNFC[nfc] = sig }
            }

            // Skip files whose size + mtime match what we already scanned with this engine version (unless that scan failed).
            var todo: [(FileEntry, FileContext)] = []
            let isLocal = (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) ?? true
            for entry in plan.files {
                let old = existingByPath[entry.url.path] ?? existingByNFC[entry.url.path.precomposedStringWithCanonicalMapping]
                let stillCloud = old?.sha256.hasPrefix("cloud:") == true && !CloudPlaceholder.isDataless(entry.url)
                if !options.rescanUnchanged, let old, !stillCloud, old.sizeBytes == entry.size, Self.sameMoment(old.mtime, entry.modified),
                   old.engineVersion == Keepwise.engineVersion,
                   !Self.needsRetry(sha: old.sha256, unit: old.unit, errors: old.errors), !old.missing {
                    p.skipped += 1; continue
                }
                var ctx = FileContext()
                ctx.visionMaxPixel = options.visionMaxPixel
                ctx.trustCreated = !plan.untrustedCreation.contains(entry.url.deletingLastPathComponent().path)
                ctx.useSpotlight = isLocal
                if let old { ctx.oldSha = old.sha256; ctx.oldSize = old.sizeBytes; ctx.oldModified = old.mtime }
                todo.append((entry, ctx))
            }
            if !todo.isEmpty || !plan.units.isEmpty { try backupIfDue() }
            emit(p, force: true)

            // Folder units: no content reads, already measured while listing. Batch writes in chunks of 50.
            var pendingUnits: [MediaRecord] = []
            func flushUnits() throws {
                guard !pendingUnits.isEmpty else { return }
                let batch = pendingUnits; pendingUnits.removeAll(keepingCapacity: true)
                try db.transaction {
                    for fresh in batch {
                        let old = try db.record(path: fresh.path)
                        try db.upsert(Self.carryOver(fresh, from: old), featurePrint: nil)
                    }
                }
            }
            for (info, mark) in plan.units {
                if Task.isCancelled { p.stoppedReason = "cancelled"; break }
                let fresh = Self.unitRecord(info, mark: mark)
                let old = existingByPath[fresh.path] ?? existingByNFC[fresh.path.precomposedStringWithCanonicalMapping]
                if !options.rescanUnchanged, let old, old.sha256 == fresh.sha256, old.engineVersion == Keepwise.engineVersion, !old.missing {
                    p.skipped += 1; continue
                }
                pendingUnits.append(fresh)
                if pendingUnits.count >= 50 { try flushUnits() }
                p.done += 1; p.units += 1; p.current = fresh.filename
                if !fresh.errors.isEmpty { p.failed += 1 }
                emit(p)
            }
            try flushUnits()

            let width = isLocal ? options.concurrency : min(options.concurrency, options.networkConcurrency)
            // Keep Vision/ANE concurrency bounded separately from I/O concurrency to prevent Metal/ANE contention.
            let visionGate = AsyncSemaphore(limit: min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2)))
            if p.stoppedReason == nil {
                var pendingWrites: [(MediaRecord, Data?, [(FaceInfo, Data?)])] = []
                var lastFlush = Date()
                func flushWrites() throws {
                    guard !pendingWrites.isEmpty else { return }
                    let batch = pendingWrites; pendingWrites.removeAll(keepingCapacity: true)
                    lastFlush = Date()
                    try db.transaction {
                        for (fresh, fp, faces) in batch {
                            let old = try db.record(path: fresh.path)
                            var rec = Self.carryOver(fresh, from: old)
                            if old == nil, let ghost = try findGhost(sha: fresh.sha256, path: fresh.path) {
                                rec = Self.carryOver(fresh, from: ghost)
                                try db.run("UPDATE OR REPLACE embeddings SET path=? WHERE path=?", [fresh.path, ghost.path])
                                try db.deleteRecord(path: ghost.path)
                                p.relinked += 1
                            }
                            if try Self.reuseCachedAnalysis(&rec, db: db) { p.reused += 1 }
                            if old == nil, try Self.restoreRemovedChoices(&rec, db: db) { p.restoredChoices += 1 }
                            try db.upsert(rec, featurePrint: fp)
                            let decodeFailed = rec.errors.contains { $0.hasPrefix("could not decode") || $0.hasPrefix("unreadable:") || $0.hasPrefix("vision:") }
                            if rec.kind == .photo, !decodeFailed { try db.saveFaces(sha: rec.sha256, faces) }
                        }
                    }
                }
                try await withThrowingTaskGroup(of: (MediaRecord, Data?, [(FaceInfo, Data?)]).self) { group in
                    var iterator = todo.makeIterator()
                    for _ in 0..<max(1, width) {
                        guard let (e, c) = iterator.next() else { break }
                        group.addTask { await Self.process(e, context: c, visionGate: visionGate) }
                    }
                    while let (fresh, fp, faces) = try await group.next() {
                        if config.scanKinds.contains(fresh.kind) || fresh.unit != nil {
                            pendingWrites.append((fresh, fp, faces))
                            if pendingWrites.count >= 50 || Date().timeIntervalSince(lastFlush) >= 0.5 {
                                try flushWrites()
                            }
                        }
                        p.done += 1
                        // Damaged files and unknown formats are explained in To Review; only what a retry can fix counts here.
                        if Self.needsRetry(fresh) { p.failed += 1 }
                        p.current = fresh.filename
                        emit(p)
                        if Task.isCancelled { group.cancelAll(); p.stoppedReason = "cancelled"; break }
                        if let (e, c) = iterator.next() { group.addTask { await Self.process(e, context: c, visionGate: visionGate) } }
                    }
                }
                try flushWrites()
            }
        } catch { thrown = error }

        // Finally: even a cancelled or failed scan must leave verdicts and protection consistent with what it wrote.
        let stopped = thrown != nil || p.stoppedReason != nil || Task.isCancelled
        if stopped, p.stoppedReason == nil, Task.isCancelled { p.stoppedReason = "cancelled" }
        if !stopped {
            do {
                if options.geocode && config.lookupPlaces { try await resolvePlaces(in: root.path, progress: { p.current = $0; emit(p) }) }
            } catch is CancellationError { p.stoppedReason = "cancelled" } catch { p.warnings.append("place names: \(error)") }
            if p.stoppedReason == nil && !Task.isCancelled && (p.done > 0 || p.missing > 0 || p.relinked > 0) {
                p.current = "checking duplicates"; emit(p, force: true)
                do {
                    _ = try DuplicateFinder.run(db: db, threshold: options.nearDuplicateThreshold, log: { _ in lock.heartbeatIfDue() })
                    lock.heartbeatIfDue()
                    _ = try VersionFinder.run(db: db)
                    lock.heartbeatIfDue()
                } catch is CancellationError { p.stoppedReason = "cancelled" } catch { thrown = thrown ?? error }
            }
        }
        if p.done > 0 || p.missing > 0 || p.relinked > 0 {
            p.current = "recognising people"; emit(p, force: true)
            do {
                _ = try PeopleEngine.refresh(db: db) { p.current = $0; emit(p) }
                p.current = "updating verdicts"; emit(p, force: true)
                try Rules.reapply(db: db, config: config)
                lock.heartbeatIfDue()
            } catch { if thrown == nil { thrown = error } }
        }
        // Folders that keep a journal on the drive get what changed (switched-on folders only).
        do { try DriveJournal.sync(db: db) } catch { p.warnings.append("journal on the drive: \(error)") }
        p.current = ""
        emit(p, force: true)
        if let thrown { throw thrown }
        return p
    }

    /// Errors worth retrying on the next scan (permissions, files that were busy); not "this format can't be read".
    static func needsRetry(_ r: MediaRecord) -> Bool {
        needsRetry(sha: r.sha256, unit: r.unit, errors: r.errors)
    }

    public static func needsRetry(sha: String, unit: String?, errors: [String]) -> Bool {
        if unit != nil { return false }
        if sha.isEmpty { return true }
        let permanent = ["could not read a video frame", "content is ", "damaged or not really", "could not read audio",
                         "could not list ZIP", "could not decode image", "could not open PDF", "could not read Word", "could not read Excel",
                         "could not read PowerPoint", "could not read document text", "vision:"]
        // "ai: …" notes come from AI runs (rate limits, quota), not from reading the file: they never call for a re-scan.
        return errors.contains { e in !e.hasPrefix("ai: ") && !permanent.contains { e.hasPrefix($0) } }
    }

    /// Pre-scan safety copy of the library, at most once an hour.
    func backupIfDue() throws {
        guard (try db.query("SELECT 1 FROM media LIMIT 1")).first != nil else { return }
        let dir = db.url.deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let newest = files.filter { $0.pathExtension == "sqlite" && !$0.lastPathComponent.hasPrefix(".") }
            .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
        if let newest, Date().timeIntervalSince(newest) < 3600 { return }
        try db.backup(reason: "before-scan")
    }

    /// Rows under `root` whose file wasn't listed: gone → `missing`; back again → cleared; now inside a folder unit and
    /// carrying nothing of yours → removed (the unit row stands for them). Returns how many rows are newly missing.
    func markMissing(root: String, plan: ScanPlan, heartbeat: () -> Void = {}) throws -> Int {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let rows: [[String: Any]]
        if root == "/" {
            rows = try db.query("SELECT path, missing, moved_to FROM media")
        } else {
            rows = try db.query("SELECT path, missing, moved_to FROM media WHERE path >= ? AND path < ?", [prefix, String(prefix.dropLast()) + "0"])
        }
        guard !rows.isEmpty else { return 0 }
        var listed = Set(plan.files.map { $0.url.path.precomposedStringWithCanonicalMapping })
        for (u, _) in plan.units { listed.insert(u.url.path.precomposedStringWithCanonicalMapping) }
        let unitPathsNFC = Set(plan.unitPaths.map { $0.precomposedStringWithCanonicalMapping })
        let unreadableExact = Set(plan.unreadableDirs.map {
            let p = $0.precomposedStringWithCanonicalMapping
            return p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p
        })
        let unreadablePrefixes = unreadableExact.map { $0 == "/" ? "/" : $0 + "/" }
        let mountedVolumes = DriveRecovery.mounted()
        func insideUnit(_ p: String) -> Bool {
            var d = (p as NSString).deletingLastPathComponent
            while d.count >= max(1, prefix.count - 1) {
                if unitPathsNFC.contains(d) { return true }
                let next = (d as NSString).deletingLastPathComponent
                if next == d { break }
                d = next
            }
            return false
        }
        func existsAtExactCase(_ path: String) -> Bool {
            guard FileManager.default.fileExists(atPath: path) else { return false }
            let url = URL(fileURLWithPath: path)
            if let canonical = (try? url.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath {
                return canonical == path || canonical.precomposedStringWithCanonicalMapping == path.precomposedStringWithCanonicalMapping
            }
            return true
        }
        var toMark: [String] = [], toClear: [String] = [], subsumed: [String] = []
        for row in rows {
            guard let path = row["path"] as? String else { continue }
            let nfc = path.precomposedStringWithCanonicalMapping
            let isMissing = (row["missing"] as? Int64) == 1
            if listed.contains(nfc) { if isMissing { toClear.append(path) }; continue }
            if row["moved_to"] is String { continue }
            if unreadableExact.contains(nfc) || unreadablePrefixes.contains(where: { nfc.hasPrefix($0) }) { continue }
            if let vol = DriveRecovery.volume(path), !mountedVolumes.contains(vol) { continue }
            if existsAtExactCase(path) {
                if insideUnit(nfc) && !unitPathsNFC.contains(nfc) { subsumed.append(path) }
                else if isMissing { toClear.append(path) }
                continue
            }
            if !isMissing { toMark.append(path) }
        }
        func batch(_ paths: [String], _ change: @escaping (inout MediaRecord) -> Bool) throws {
            for chunk in stride(from: 0, to: paths.count, by: 500).map({ Array(paths[$0..<min($0 + 500, paths.count)]) }) {
                heartbeat()
                try db.transaction {
                    for path in chunk {
                        guard var r = try db.record(path: path) else { continue }
                        if change(&r) { try db.upsert(r, featurePrint: nil) } else { try db.deleteRecord(path: path) }
                    }
                }
            }
        }
        try batch(toMark) { $0.missing = true; return true }
        try batch(toClear) { $0.missing = nil; return true }
        try batch(subsumed) { r in
            // Keep rows you've touched; drop the rest.
            r.userVerdict != nil || r.userNote != nil || !(r.userTags ?? []).isEmpty || !(r.userPeople ?? []).isEmpty
        }
        return toMark.count
    }

    /// A row with the same content whose file is gone (renamed or moved outside Keepwise).
    func findGhost(sha: String, path: String) throws -> MediaRecord? {
        guard !sha.isEmpty, !sha.hasPrefix("cloud:") else { return nil }
        for row in try db.query("SELECT path, missing, moved_to FROM media WHERE sha256=? AND path<>?", [sha, path]) {
            guard let p = row["path"] as? String, !(row["moved_to"] is String) else { continue }
            if let root = DriveRecovery.volume(p), !DriveRecovery.mounted().contains(root) { continue }
            if (row["missing"] as? Int64) == 1 || !FileManager.default.fileExists(atPath: p) { return try db.record(path: p) }
        }
        return nil
    }

    /// Gives a record with no AI result the newest one made for the same content under any path.
    @discardableResult
    package static func reuseCachedAnalysis(_ r: inout MediaRecord, db: Database) throws -> Bool {
        guard r.ai == nil, r.sensitive != true, let ai = try db.cachedAnalysis(r.sha256) else { return false }
        r.ai = ai
        return true
    }

    /// A file back after Remove from Library (same content and name) gets your choices and first-seen time back.
    /// True when there was a choice of yours to bring back.
    @discardableResult
    package static func restoreRemovedChoices(_ r: inout MediaRecord, db: Database) throws -> Bool {
        guard r.userVerdict == nil, r.userNote == nil, (r.userTags ?? []).isEmpty, (r.userPeople ?? []).isEmpty,
              let (choices, firstSeen) = try db.takeRemovedChoices(contentID: r.sha256, filename: r.filename) else { return false }
        choices.apply(to: &r)
        if let firstSeen { r.firstSeen = firstSeen }
        return choices.hasAny
    }

    /// Stored dates are second-precision (ISO 8601); file system dates are not.
    static func sameMoment(_ a: Date?, _ b: Date?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return abs(a.timeIntervalSince(b)) < 1
    }

    /// A rescan must never throw away work: keep the user's verdict and note always, and the AI analysis,
    /// place name and duplicate links when the file's content is unchanged (or temporarily unreadable).
    static func carryOver(_ fresh: MediaRecord, from old: MediaRecord?) -> MediaRecord {
        guard let old else { return fresh }
        var r = fresh
        // When a previously indexed file becomes unreadable during rescan (permissions / transient disk error),
        // preserve all existing metadata (sha256, AI, place, GPS, Vision, docClass, duplicates) and note errors for retry.
        if r.sha256.isEmpty, !old.sha256.isEmpty, old.path == r.path {
            var preserved = old
            preserved.errors = r.errors
            preserved.missing = nil
            preserved.scannedAt = r.scannedAt
            preserved.engineVersion = r.engineVersion
            return preserved
        }
        // When an existing valid folder unit becomes unreadable during rescan, never overwrite it with 0 files / 0 bytes.
        if r.unit != nil, (r.unitFiles ?? 0) == 0, r.sizeBytes == 0, !r.errors.isEmpty,
           old.unit != nil, old.path == r.path, ((old.unitFiles ?? 0) > 0 || old.sizeBytes > 0) {
            var preserved = old
            preserved.errors = r.errors
            preserved.missing = nil
            preserved.scannedAt = r.scannedAt
            preserved.engineVersion = r.engineVersion
            return preserved
        }
        // Quick content ids ("q:…") replace full SHA-256 for big files: an unchanged file keeps its old id
        // (AI results and faces are keyed by it).
        if r.sha256.hasPrefix("q:"), !old.sha256.hasPrefix("q:"), !old.sha256.isEmpty, old.path == r.path,
           old.sizeBytes == r.sizeBytes, sameMoment(old.fileModified, r.fileModified) { r.sha256 = old.sha256 }
        r.userVerdict = old.userVerdict
        r.userNote = old.userNote
        r.userTags = old.userTags
        r.userPeople = old.userPeople
        r.rejectedPeople = old.rejectedPeople
        r.protectedBy = old.protectedBy
        if old.path == r.path, let moved = old.movedTo { r.movedTo = moved }
        if !old.sha256.isEmpty, old.sha256 == r.sha256 {
            r.ai = r.sensitive == true ? nil : old.ai     // never copy AI text back onto a file that is now private
            r.exactDuplicateOf = old.exactDuplicateOf
            r.nearDuplicateGroup = old.nearDuplicateGroup
            r.bestOfGroup = old.bestOfGroup
            r.suggestedPeople = old.suggestedPeople
            r.recognizedPeople = old.recognizedPeople
            r.importance = old.importance
            r.scores = old.scores
            if r.docClass == nil, old.docClass != nil { r.docClass = old.docClass; r.expires = old.expires }
            if r.place == nil, let g = r.gps, let og = old.gps,
               abs(g.latitude - og.latitude) < 0.0005, abs(g.longitude - og.longitude) < 0.0005 { r.place = old.place }
        }
        return r
    }

    // MARK: per item

    /// The record for a folder judged as one item.
    static func unitRecord(_ u: UnitInfo, mark: String?) -> MediaRecord {
        let url = u.url
        var r = MediaRecord(path: url.path, filename: url.lastPathComponent, folder: url.deletingLastPathComponent().path,
                            kind: u.kind, ext: url.pathExtension.lowercased(), sha256: u.contentID, sizeBytes: u.bytes, fileModified: u.newest)
        r.unit = u.unit
        r.unitFiles = u.files
        var c = FileContent()
        c.title = url.deletingPathExtension().lastPathComponent
        c.entries = u.files
        c.entryNames = Array(u.topNames.filter { $0 != ".DS_Store" }.prefix(12))
        c.rebuildableBytes = u.rebuildableBytes > 0 ? u.rebuildableBytes : nil
        if let s = u.sensitive { r.sensitive = true; c.sensitiveReason = s }
        r.content = c
        r.errors = u.errors
        r.bestDate = u.newest; r.bestDateSource = u.newest == nil ? nil : "folder"
        if u.unit == "package", let rec = Recognizer.recognize(filename: url.lastPathComponent, fallbackDate: u.newest) {
            r.docClass = rec.docClass; r.expires = rec.expires
        }
        if mark == "takeout" { r.origin = FileOrigin(); r.origin?.whereFrom = ["Google Takeout"] }
        r.heuristics = HeuristicRules.evaluate(r)
        return r
    }

    /// Compatibility entry point.
    public static func process(_ url: URL, visionMaxPixel: Int = 1600) async -> (MediaRecord, Data?, [(FaceInfo, Data?)]) {
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey])
        var ctx = FileContext(); ctx.visionMaxPixel = visionMaxPixel
        return await process(FileEntry(url: url, size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate,
                                       created: v?.creationDate, mark: nil), context: ctx)
    }

    /// Analyse one file. Never throws: problems are recorded in `errors` so one bad file can't stop a run.
    public static func process(_ entry: FileEntry, context ctx: FileContext) async -> (MediaRecord, Data?, [(FaceInfo, Data?)]) {
        await process(entry, context: ctx, visionGate: nil)
    }

    static func process(_ entry: FileEntry, context ctx: FileContext, visionGate: AsyncSemaphore?) async -> (MediaRecord, Data?, [(FaceInfo, Data?)]) {
        let url = entry.url
        let ext = url.pathExtension.lowercased()
        var r = MediaRecord(
            path: url.path, filename: url.lastPathComponent,
            folder: url.deletingLastPathComponent().path, kind: MediaKind.of(url), ext: ext,
            sha256: "", sizeBytes: entry.size, fileModified: entry.modified)
        let cls = FileClassifier.classify(name: r.filename, path: r.path)
        var content = FileContent()
        content.fileType = cls.fileType
        var sensitive = cls.sensitive
        r.origin = OriginReader.read(url, created: entry.created, trustCreated: ctx.trustCreated, useSpotlight: ctx.useSpotlight)
        if entry.mark == "takeout" {
            var o = r.origin ?? FileOrigin()
            o.whereFrom = (o.whereFrom ?? []) + ["Google Takeout"]
            r.origin = o
        }

        // Online-only placeholders and Google Drive pointers: never opened (opening would download them).
        let dataless = cls.fileType != "cloud_pointer" && CloudPlaceholder.isDataless(url)
        if cls.fileType == "cloud_pointer" || dataless {
            r.sha256 = "cloud:" + sha256Hex(r.path)
            if dataless { content.dataless = true }
            if let s = sensitive { r.sensitive = true; content.sensitiveReason = s }
            r.content = content
            setDates(&r, documentDate: nil, created: r.origin?.created)
            if let rec = Recognizer.recognize(filename: r.filename, fallbackDate: r.bestDate) { apply(rec, to: &r) }
            r.heuristics = HeuristicRules.evaluate(r)
            return (r, nil, [])
        }

        // What the bytes say (the name can be wrong or missing).
        var header = Data()
        do {
            let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
            header = try h.read(upToCount: 1024) ?? Data()
        } catch {
            r.errors.append("unreadable: \((error as NSError).localizedFailureReason ?? error.localizedDescription)")
            if let s = sensitive { r.sensitive = true; content.sensitiveReason = s }
            r.content = content
            setDates(&r, documentDate: nil, created: r.origin?.created)
            r.heuristics = HeuristicRules.evaluate(r)
            return (r, nil, [])
        }
        let res = Sniffer.resolve(url, header: header)
        r.kind = res.kind
        if let s = res.sniffed, s.format != "text", s.ext != ext, !(s.format == "jpeg" && ["jpg", "jpeg", "jpe", "jfif"].contains(ext)) {
            content.sniffed = s.format
        }
        if let m = res.mismatch { r.errors.append(m) }
        if let s = res.sniffed, s.sensitive {
            sensitive = sensitive ?? ["pem-private": "private key", "keepass": "KeePass password database", "putty": "PuTTY private key",
                                      "vcard": "contacts (other people's numbers and addresses)"][s.format] ?? "private data"
        }
        if ext == "key", res.sniffed?.format == "pem" { sensitive = sensitive ?? "key / certificate" }
        if ext == "key", res.kind != .presentation { sensitive = sensitive ?? "key file" }   // not Keynote: a raw key or licence
        if ["pem", "crt", "cer"].contains(ext), res.sniffed?.format == "pem" { sensitive = nil }   // a public certificate isn't a secret
        if cls.fileType == "recovered" || entry.mark == "recovered" {
            let recognised = res.sniffed.map { !["text"].contains($0.format) || ext != "chk" } ?? false
            content.fileType = recognised ? (content.fileType == "recovered" ? nil : content.fileType) : "recovered_fragment"
        }
        if let s = res.sniffed, ["macho", "elf"].contains(s.format), content.fileType == nil { content.fileType = "executable" }
        if [.text, .spreadsheet].contains(r.kind), let head = TextDecoding.decode(header) {
            let first = head.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            if ["csv", "tsv", "txt", ""].contains(ext) || r.kind == .spreadsheet, FileClassifier.isPasswordExport(first) {
                sensitive = "exported passwords"
            }
            if FileClassifier.isMessageBackup(head) { sensitive = "SMS / call-log backup" }
        }

        // Content id: reuse the stored one when the file is unchanged (no re-hash, and old full SHA-256 ids survive).
        if let old = ctx.oldSha, !old.isEmpty, !old.hasPrefix("cloud:"), ctx.oldSize == entry.size, sameMoment(ctx.oldModified, entry.modified) {
            r.sha256 = old
        } else {
            do { r.sha256 = try Hashing.sha256(of: url) } catch { r.errors.append("hash: \(error.localizedDescription)") }
        }

        var fp: Data?
        var faces: [(FaceInfo, Data?)] = []
        var fullText: String?
        var documentDate: Date?
        switch r.kind {
        case .photo:
            let (m, img) = ImageMetadata.readAndThumbnail(url, maxPixel: ctx.visionMaxPixel)
            r.width = m.width; r.height = m.height; r.camera = m.camera; r.gps = m.gps
            if let img {
                let v = await Self.runVision(img, mode: .photo, gate: visionGate)
                r.vision = v.info; fp = v.featurePrint; faces = v.faces; r.errors += v.errors
            } else if entry.size > 0 {
                r.errors.append("could not decode image")
            }
        case .video:
            let m = await VideoMetadata.read(url)
            r.width = m.width; r.height = m.height; r.durationSeconds = m.duration
            r.camera = m.camera; r.gps = m.gps
            if let frame = m.keyframe {
                let v = await Self.runVision(frame, mode: .video, gate: visionGate)
                r.vision = v.info; fp = v.featurePrint; r.errors += v.errors
            } else if entry.size > 0 {
                r.errors.append("could not read a video frame")
            }
        default:
            if sensitive != nil && r.kind != .audio { break }    // secrets: not read, not excerpted
            if content.fileType == "recovered_fragment" || entry.size == 0 { break }
            let read = await FileReader.readFull(url, kind: r.kind, ext: res.readExt)
            var c = read.content
            c.fileType = content.fileType; c.sniffed = content.sniffed
            content = c
            r.errors += read.errors
            fullText = read.fullText
            // Secrets inside the text (passwords, tokens, keys, password exports): private before anything is stored.
            if r.kind != .audio, let s = SecretScan.reason(in: fullText ?? content.excerpt ?? "",
                                                         strong: [.document, .presentation].contains(r.kind)) {
                sensitive = sensitive ?? s
            }
            documentDate = r.kind == .document ? DateSanity.plausibleDocumentDate(read.created) : DateSanity.plausible(read.created)
            if r.kind == .audio {
                let asset = AVURLAsset(url: url)
                let d = try? await asset.load(.duration)
                let tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
                if res.sniffed == nil, entry.size > 0, Sniffer.expectedFamily(ext) != nil {
                    // AVFoundation will happily "play" noise named .mp3: no valid header means it isn't audio.
                    r.errors.append("could not read audio (no valid .\(ext) header)")
                } else if let d, d.isNumeric, d.seconds > 0, !tracks.isEmpty { r.durationSeconds = d.seconds }
                else { r.errors.append("could not read audio (damaged, or not really an audio file)") }
            }
            // Scanned PDFs and textless documents/presentations get OCR on their first-page preview (skipping digital docs that already yielded text).
            let needsDocOCR = c.scanned == true || (r.kind == .document && (fullText ?? "").isEmpty)
                || (r.kind == .presentation && (fullText ?? "").count < 200)
            if !Task.isCancelled, c.locked != true, sensitive == nil, needsDocOCR,
               let img = await FileReader.preview(url, maxPixel: 1200) {
                let v = await Self.runVision(img, mode: .document, gate: visionGate)
                r.vision.text = v.info.text; r.vision.textLineCount = v.info.textLineCount
                r.vision.faceCount = v.info.faceCount
                if c.scanned == true, (content.excerpt ?? "").isEmpty, !v.info.text.isEmpty { content.excerpt = String(v.info.text.prefix(2000)) }
            }
        }

        if let side = TakeoutSidecar.find(for: url), let (t, g) = TakeoutSidecar.read(side) {
            r.takeout = t
            if r.gps == nil, let g { r.gps = g }
        }
        setDates(&r, documentDate: documentDate, created: r.origin?.created)

        // Paperwork: document text / OCR text + file name.
        if sensitive == nil {
            var text = fullText ?? ""
            if !r.vision.text.isEmpty, r.vision.textLineCount >= 3 || r.kind != .photo { text += "\n" + r.vision.text }
            let rec: Recognizer.Result?
            if content.locked == true || (text.isEmpty && [.document, .spreadsheet].contains(r.kind)) {
                rec = Recognizer.recognize(filename: r.filename, fallbackDate: r.bestDate)
            } else if !text.isEmpty {
                rec = Recognizer.recognize(text: text, filename: r.filename, fallbackDate: r.bestDate)
            } else { rec = nil }
            if let rec { apply(rec, to: &r) }
        }
        if r.kind == .document, r.expires == nil, let bd = r.bestDate, bd > Date() {
            r.expires = bd
        }
        if let docClass = r.docClass {
            if ["aadhaar", "pan", "passport", "voter_id", "driving_licence"].contains(docClass) {
                sensitive = sensitive ?? "identity document (\(Recognizer.label(docClass)))"
            } else if ["bank_statement", "itr", "form16", "form26as", "ais", "salary_slip", "medical", "fixed_deposit", "loan"].contains(docClass) {
                sensitive = sensitive ?? "private financial or medical document (\(Recognizer.label(docClass)))"
            }
        }
        // Photos and screenshots showing a password, one-time code, recovery codes or a card number.
        if sensitive == nil, r.docClass == "otp" { sensitive = "one-time code" }
        if sensitive == nil, !r.vision.text.isEmpty, let s = SecretScan.photoReason(ocr: r.vision.text) { sensitive = s }
        if let s = sensitive {
            r.sensitive = true
            content.sensitiveReason = s
            content.excerpt = nil     // never keep secret text in the library or hand it to a model
            r.vision.text = ""
            r.vision.textLineCount = 0
        }
        if r.kind.isVisualMedia, content.fileType == nil, content.sniffed == nil, r.sensitive != true { r.content = nil } else { r.content = content }
        r.heuristics = HeuristicRules.evaluate(r)
        return (r, fp, faces)
    }

    static func runVision(_ image: CGImage, mode: VisionAnalyzer.Mode, gate: AsyncSemaphore?) async -> VisionAnalyzer.Output {
        if let gate {
            await gate.wait()
            defer { Task { await gate.signal() } }
            return autoreleasepool { VisionAnalyzer.analyze(image, mode: mode) }
        }
        return autoreleasepool { VisionAnalyzer.analyze(image, mode: mode) }
    }

    static func apply(_ rec: Recognizer.Result, to r: inout MediaRecord) {
        r.docClass = rec.docClass
        r.expires = rec.expires
    }

    /// Best date: document's own date, camera/QuickTime, Takeout, file name, then the file system — each only if plausible
    /// (after 1990, not in the future for photos/videos; documents may carry future event/expiry dates up to 15 years).
    static func setDates(_ r: inout MediaRecord, documentDate: Date?, created: Date?) {
        r.bestDate = nil; r.bestDateSource = nil
        let isDoc = r.kind == .document
        let docDate = isDoc ? DateSanity.plausibleDocumentDate(documentDate) : DateSanity.plausible(documentDate)
        let nameDate = dateFromFilename(r.filename, allowFutureDocument: isDoc)
        if isDoc, let nf = nameDate, nf > Date(), (docDate == nil || docDate! <= Date()) {
            r.bestDate = nf; r.bestDateSource = "filename"
        } else if let d = docDate { r.camera.dateTaken = nil; r.bestDate = d; r.bestDateSource = "document" }
        else if let d = DateSanity.plausible(r.camera.dateTaken) { r.bestDate = d; r.bestDateSource = r.kind == .photo ? "exif" : "quicktime" }
        else if let d = DateSanity.plausible(r.takeout?.photoTaken) { r.bestDate = d; r.bestDateSource = "takeout" }
        else if let d = nameDate { r.bestDate = d; r.bestDateSource = "filename" }
        else if let d = [DateSanity.plausible(r.fileModified), DateSanity.plausible(created)].compactMap({ $0 }).min() {
            r.bestDate = d; r.bestDateSource = "file"
        }
    }

    static func sha256Hex(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// IMG-20240512-WA0001, IMG_20240512_101500, VID20240512…, Screenshot_2024-05-12-… → date.
    /// The date must stand alone (no digits right before or after) and be a real calendar day in a plausible year.
    static let filenameDate = try! NSRegularExpression(
        pattern: #"(?<!\d)(20\d{2}|19\d{2})([-_.]?)(0[1-9]|1[0-2])\2(0[1-9]|[12]\d|3[01])(?!\d)"#)
    static let filenameDateCompactTime = try! NSRegularExpression(
        pattern: #"(?<!\d)(20\d{2}|19\d{2})(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])(?=[_\-T ]?\d{6}(?!\d))"#)

    static func dateFromFilename(_ name: String, allowFutureDocument: Bool = false) -> Date? {
        let ns = name as NSString
        let range = NSRange(location: 0, length: ns.length)
        func accept(_ date: Date) -> Date? {
            allowFutureDocument ? DateSanity.plausibleDocumentDate(date) : DateSanity.plausible(date)
        }
        if let m = filenameDate.firstMatch(in: name, range: range),
           let y = Int(ns.substring(with: m.range(at: 1))), let mo = Int(ns.substring(with: m.range(at: 3))),
           let d = Int(ns.substring(with: m.range(at: 4))), let date = DateSanity.make(y, mo, d) {
            return accept(date)
        }
        // 20240512101500 / 20240512_101500 (date glued to a time).
        if let m = filenameDateCompactTime.firstMatch(in: name, range: range),
           let y = Int(ns.substring(with: m.range(at: 1))), let mo = Int(ns.substring(with: m.range(at: 2))),
           let d = Int(ns.substring(with: m.range(at: 3))), let date = DateSanity.make(y, mo, d) {
            return accept(date)
        }
        return nil
    }

    /// Fill in place names for every record that has GPS but no place yet. Stops promptly when cancelled, offline or disabled.
    public func resolvePlaces(in folder: String? = nil, hiding: [String] = [], progress: (String) -> Void = { _ in }) async throws {
        try AppConfig.requirePlaceLookup()
        guard AppConfig.load().lookupPlaces else { throw AppConfig.PlaceLookupDisabled() }
        let resolver = PlaceResolver(db: db)
        let scopeSQL = FolderScope.literalCondition(folder: folder, hiding: hiding) ?? "1=1"
        let pending = try db.allRecords(where: "lat IS NOT NULL AND place IS NULL AND sensitive IS NULL AND moved_to IS NULL AND (missing IS NULL OR missing=0) AND (\(scopeSQL))")
        var updates: [(String, PlaceInfo)] = []
        func flush() throws {
            guard !updates.isEmpty else { return }
            let batch = updates; updates.removeAll(keepingCapacity: true)
            try db.transaction {
                for (path, place) in batch {
                    guard var rec = try db.record(path: path) else { continue }
                    rec.place = place
                    try db.upsert(rec, featurePrint: nil)
                }
            }
        }
        for rec in pending {
            try Task.checkCancellation()
            if resolver.isOffline || resolver.isDisabled { break }
            guard (try? AppConfig.requirePlaceLookup()) != nil, AppConfig.load().lookupPlaces else { break }
            guard let g = rec.gps else { continue }
            if let place = await resolver.resolve(g) {
                updates.append((rec.path, place))
                if updates.count >= 50 { try flush() }
                progress("place: \(place.formatted)")
            }
            if resolver.isDisabled { break }
        }
        try flush()
        try Task.checkCancellation()
    }
}

/// Non-blocking async semaphore so Vision/ANE concurrency can be bounded without blocking cooperative threads.
actor AsyncSemaphore {
    private var permits: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.permits = max(1, limit) }

    func wait() async {
        if permits > 0 {
            permits -= 1
            return
        }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }

    func signal() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            permits += 1
        }
    }
}

/// Cooperative lock so two scans (app + CLI + MCP) don't process the same folders at once.
/// Stored in the `meta` table as `scan_lock:<token>` → JSON {pid, root, heartbeat}; a lock whose heartbeat is
/// older than 2 minutes, or whose process is gone, is taken over.
final class ScanLock {
    let db: Database
    let key: String
    let root: String
    private var lastBeat = Date()

    private init(db: Database, key: String, root: String) { self.db = db; self.key = key; self.root = root }

    static func overlaps(_ a: String, _ b: String) -> Bool {
        let x = a.hasSuffix("/") ? a : a + "/", y = b.hasSuffix("/") ? b : b + "/"
        return x.hasPrefix(y) || y.hasPrefix(x)
    }

    static func claim(db: Database, root: String) throws -> ScanLock {
        let key = "scan_lock:" + UUID().uuidString
        let pid = ProcessInfo.processInfo.processIdentifier
        var conflict: String?
        try db.transaction {
            for row in try db.query("SELECT key, value FROM meta WHERE key LIKE 'scan_lock:%'") {
                guard let k = row["key"] as? String, let v = row["value"] as? String,
                      let j = try? JSONSerialization.jsonObject(with: Data(v.utf8)) as? [String: Any] else { continue }
                let otherPid = (j["pid"] as? NSNumber)?.int32Value ?? 0
                let beat = (j["heartbeat"] as? NSNumber)?.doubleValue ?? 0
                let alive = otherPid > 0 && (kill(otherPid, 0) == 0 || errno == EPERM)
                if Date().timeIntervalSince1970 - beat > 120 || !alive { try db.run("DELETE FROM meta WHERE key=?", [k]); continue }
                if let other = j["root"] as? String, overlaps(other, root) {
                    conflict = "another scan of \(other) is already running (process \(otherPid)); try again when it finishes"
                    return
                }
            }
            try db.run("INSERT OR REPLACE INTO meta(key, value) VALUES(?,?)", [key, value(pid: pid, root: root)])
        }
        if let conflict { throw ScanError.busy(conflict) }
        return ScanLock(db: db, key: key, root: root)
    }

    static func value(pid: Int32, root: String) -> String {
        let j: [String: Any] = ["pid": pid, "root": root, "heartbeat": Date().timeIntervalSince1970]
        return String(data: try! JSONSerialization.data(withJSONObject: j), encoding: .utf8)!
    }

    func heartbeatIfDue() {
        guard Date().timeIntervalSince(lastBeat) > 30 else { return }
        lastBeat = Date()
        _ = try? db.run("UPDATE meta SET value=? WHERE key=?", [Self.value(pid: ProcessInfo.processInfo.processIdentifier, root: root), key])
    }

    func release() { _ = try? db.run("DELETE FROM meta WHERE key=?", [key]) }
}
