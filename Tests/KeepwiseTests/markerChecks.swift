import Foundation
import KeepwiseCore

/// One hidden `.keepwise/root.json` per added folder lets Keepwise recognise it after a rename or move, and tell
/// a copy apart from the original.
func markerChecks() throws {
    let fm = FileManager.default
    func photo(_ url: URL, digest: String, verdict: Verdict? = nil) throws -> MediaRecord {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(digest.utf8).write(to: url)
        var r = MediaRecord(file: url, kind: .photo, digest: digest, size: Int64(digest.utf8.count))
        r.userVerdict = verdict
        return r
    }

    // Which drives get a marker: never FAT (TVs, cameras), read-only drives, or when switched off.
    check(FolderMarker.mayWrite(volumeType: "apfs", readOnly: false, enabled: true))
    check(FolderMarker.mayWrite(volumeType: "exfat", readOnly: false, enabled: true))
    check(!FolderMarker.mayWrite(volumeType: "msdos", readOnly: false, enabled: true))
    check(!FolderMarker.mayWrite(volumeType: "exfat", readOnly: true, enabled: true))
    check(!FolderMarker.mayWrite(volumeType: "apfs", readOnly: false, enabled: false))

    try withScratchFolder { scratch in
        let base = URL(fileURLWithPath: realpath(scratch.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? scratch.path)
        let db = try Database(url: base.appendingPathComponent("markers.sqlite"))
        let trip = base.appendingPathComponent("Trip")
        try db.upsert(try photo(trip.appendingPathComponent("a.jpg"), digest: "aaa", verdict: .keep), featurePrint: nil)

        // Adding a folder leaves one small marker and remembers it; the scan doesn't list it.
        guard case .registered(let id) = try FolderMarker.reconcile(db: db, root: trip.path, write: true) else { fatalError("no marker") }
        check(FolderMarker.read(trip.path)?.rootId == id)
        check(try FolderMarker.reconcile(db: db, root: trip.path, write: true) == .none)
        check(try LocalPipeline.plan(trip).files.allSatisfy { !$0.url.path.contains("/.keepwise") })
        check(try LocalPipeline.plan(trip).units.isEmpty)

        // A folder added inside it doesn't get a marker of its own.
        try fm.createDirectory(at: trip.appendingPathComponent("Day 1"), withIntermediateDirectories: true)
        check(try FolderMarker.reconcile(db: db, root: trip.appendingPathComponent("Day 1").path, write: true) == .none)
        check(FolderMarker.read(trip.appendingPathComponent("Day 1").path) == nil)

        // Renamed in Finder: found next to where it was, rows and choices follow.
        let holiday = base.appendingPathComponent("Holiday")
        try fm.moveItem(at: trip, to: holiday)
        let found = try FolderMarker.findRenamed(db: db)
        check(found.count == 1 && found.first?.from == trip.path && found.first?.to == holiday.path)
        check(try db.record(path: holiday.appendingPathComponent("a.jpg").path)?.userVerdict == .keep)
        check(try db.record(path: trip.appendingPathComponent("a.jpg").path) == nil)
        check(try FolderMarker.findRenamed(db: db).isEmpty)

        // Moved somewhere else and added again there: recognised as the same folder.
        let archived = base.appendingPathComponent("Archive/Holiday 2025")
        try fm.createDirectory(at: archived.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: holiday, to: archived)
        check(try FolderMarker.reconcile(db: db, root: archived.path, write: true) == .moved(from: holiday.path, to: archived.path, files: 1))
        check(try db.record(path: archived.appendingPathComponent("a.jpg").path)?.userVerdict == .keep)
        check(FolderMarker.read(archived.path)?.rootId == id)

        // A copy (the original is still there) is a different folder: it gets its own identity, nothing moves.
        let copy = base.appendingPathComponent("Copy of Holiday")
        try fm.copyItem(at: archived, to: copy)
        guard case .copied(let newID, let original) = try FolderMarker.reconcile(db: db, root: copy.path, write: true) else {
            fatalError("copy not detected")
        }
        check(newID != id && original == archived.path)
        check(FolderMarker.read(copy.path)?.rootId == newID && FolderMarker.read(copy.path)?.clonedFrom == id)
        check(FolderMarker.read(archived.path)?.rootId == id)
        check(try db.record(path: archived.appendingPathComponent("a.jpg").path)?.userVerdict == .keep)
        check(try FolderMarker.reconcile(db: db, root: copy.path, write: true) == .none)

        // Switched off (or a FAT / read-only drive): nothing is written.
        let plain = base.appendingPathComponent("Plain")
        try fm.createDirectory(at: plain, withIntermediateDirectories: true)
        check(try FolderMarker.reconcile(db: db, root: plain.path, write: false) == .none)
        check(!fm.fileExists(atPath: plain.appendingPathComponent(".keepwise").path))

        // A new library (the Mac's was lost) takes the folder's existing identity instead of making a new one.
        let fresh = try Database(url: base.appendingPathComponent("fresh.sqlite"))
        check(try FolderMarker.reconcile(db: fresh, root: archived.path, write: true) == .registered(id))
    }
}

/// Folders added before the rename keep their `.photosense` marker; new folders get `.keepwise`.
func legacyMarkerChecks() throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("keepwise-legacy-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: base) }
    let old = base.appendingPathComponent("old"), fresh = base.appendingPathComponent("new")
    try fm.createDirectory(at: old.appendingPathComponent(".photosense"), withIntermediateDirectories: true)
    try fm.createDirectory(at: fresh, withIntermediateDirectories: true)
    check(FolderMarker.folderURL(old.path).lastPathComponent == ".photosense")
    check(FolderMarker.folderURL(fresh.path).lastPathComponent == ".keepwise")
    check(Maintenance.snapshotStamp("photosense-nightly-2026-12-18.sqlite") == "2026-12-18")
    check(Maintenance.snapshotStamp("keepwise-nightly-2026-12-19.sqlite") == "2026-12-19")
    check(Keepwise.ownFiles.contains { "photosense-moves-20261219.jsonl".hasPrefix($0) })
}

/// Upgrading from PhotoSense opens the old library, even when an empty Keepwise folder already exists.
func legacyLibraryChecks() throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("keepwise-support-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: base) }
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    check(Keepwise.supportDirectory(in: base).lastPathComponent == "Keepwise")          // fresh install
    let legacy = base.appendingPathComponent("PhotoSense")
    try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
    try Data().write(to: legacy.appendingPathComponent("photosense.sqlite"))
    try fm.createDirectory(at: base.appendingPathComponent("Keepwise/models"), withIntermediateDirectories: true)
    check(Keepwise.supportDirectory(in: base).lastPathComponent == "PhotoSense")        // empty Keepwise folder ignored
    try Data().write(to: base.appendingPathComponent("Keepwise/keepwise.sqlite"))
    check(Keepwise.supportDirectory(in: base).lastPathComponent == "Keepwise")          // a Keepwise library wins
}
