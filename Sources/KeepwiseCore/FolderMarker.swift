import Foundation

/// One small hidden file, `.keepwise/root.json`, in each folder you add. It holds a random id written once, so
/// Keepwise knows the folder after a rename or a move, and can tell a copy from the original. Nothing else is
/// written there: no AI results, faces, names or keys. Never on FAT drives (TVs and cameras may show or choke on it),
/// read-only drives, or when switched off in Settings.
package enum FolderMarker {
    package static let folderName = ".keepwise"
    static let fileName = "root.json"

    /// The marker folder in `root`: `.keepwise`, or an existing `.photosense` from before the rename (kept as is).
    package static func folderURL(_ root: String) -> URL {
        let base = URL(fileURLWithPath: root, isDirectory: true)
        let current = base.appendingPathComponent(folderName, isDirectory: true)
        let legacy = base.appendingPathComponent(Keepwise.Legacy.markerFolder, isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: current.path), fm.fileExists(atPath: legacy.path) { return legacy }
        return current
    }

    package struct Marker: Codable, Equatable {
        var app = "Keepwise"
        var version = 1
        package var rootId: String
        var createdAt = Date()
        /// The id of the folder this one was copied from.
        package var clonedFrom: String?
        var note = "Keepwise uses this to recognise this folder after it is renamed or moved. It is safe to delete."
    }

    package enum Outcome: Equatable {
        case none
        /// First time this folder was added (or a new library took its existing id).
        case registered(String)
        /// The folder was renamed or moved: its rows moved with it.
        case moved(from: String, to: String, files: Int)
        /// A copy of a folder that is still there: it got its own id.
        case copied(newID: String, original: String)
    }

    package static func mayWrite(volumeType: String?, readOnly: Bool, enabled: Bool) -> Bool {
        guard enabled, !readOnly else { return false }
        let fat: Set<String> = ["msdos", "fat", "fat12", "fat16", "fat32", "vfat", "cd9660", "udf"]
        return !fat.contains((volumeType ?? "").lowercased())
    }

    /// Whether this folder's drive may get a marker (filesystem type and read-only checked on disk).
    package static func mayWrite(at root: String, enabled: Bool) -> Bool {
        let values = try? URL(fileURLWithPath: root, isDirectory: true)
            .resourceValues(forKeys: [.volumeTypeNameKey, .volumeIsReadOnlyKey])
        return mayWrite(volumeType: values?.volumeTypeName, readOnly: values?.volumeIsReadOnly ?? false, enabled: enabled)
    }

    package static func read(_ root: String) -> Marker? {
        let url = folderURL(root).appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Database.decoder.decode(Marker.self, from: data)
    }

    /// Written to a temporary file and renamed into place, so a drive pulled out mid-write never leaves half a file.
    static func write(_ m: Marker, to root: String) throws {
        let dir = folderURL(root)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(m).write(to: dir.appendingPathComponent(fileName), options: .atomic)
    }

    static func remember(db: Database, id: String, path: String) throws {
        try db.run("INSERT INTO roots(id, path, seen) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET path=excluded.path, seen=excluded.seen",
                   [id, path, Date().timeIntervalSince1970])
    }

    package static func knownPath(db: Database, id: String) throws -> String? {
        try db.query("SELECT path FROM roots WHERE id=?", [id]).first?["path"] as? String
    }

    /// Before scanning a folder you added: recognise it by its marker, or give it one.
    @discardableResult
    package static func reconcile(db: Database, root rawRoot: String, write: Bool) throws -> Outcome {
        let root = VolumeMap.trimmed(rawRoot)
        let fm = FileManager.default
        if let marker = read(root) {
            let id = marker.rootId
            guard let known = try knownPath(db: db, id: id) else {
                try remember(db: db, id: id, path: root)
                // A new library taking over a folder that keeps a journal: keep it going.
                if FileManager.default.fileExists(atPath: DriveJournal.url(root).path) {
                    try db.run("UPDATE roots SET journal=1 WHERE id=?", [id])
                }
                return .registered(id)
            }
            if known == root {
                try db.run("UPDATE roots SET seen=? WHERE id=?", [Date().timeIntervalSince1970, id])
                return .none
            }
            // The original is still there (or on a drive that isn't plugged in, so we can't tell): this is a copy.
            let originalStillThere = fm.fileExists(atPath: known) && read(known)?.rootId == id
            let originalOffline = DriveRecovery.volume(known).map { !DriveRecovery.mounted().contains($0) } ?? false
            if originalStillThere || originalOffline || fm.fileExists(atPath: known) {
                guard write else { return .none }
                var copy = Marker(rootId: UUID().uuidString)
                copy.clonedFrom = id
                try self.write(copy, to: root)
                try remember(db: db, id: copy.rootId, path: root)
                return .copied(newID: copy.rootId, original: known)
            }
            // Gone from where it was: renamed or moved here.
            let files = try VolumeMap.moveRows(db: db, from: known, to: root)
            try remember(db: db, id: id, path: root)
            return .moved(from: known, to: root, files: files)
        }
        // No marker yet. A folder inside one you already added doesn't need its own.
        for row in try db.query("SELECT path FROM roots") {
            if let p = row["path"] as? String, p != root, FolderScope.isInside(root, p), fm.fileExists(atPath: p) { return .none }
        }
        guard write else { return .none }
        let marker = Marker(rootId: UUID().uuidString)
        try self.write(marker, to: root)
        try remember(db: db, id: marker.rootId, path: root)
        return .registered(marker.rootId)
    }

    /// Added folders that are gone from where they were but sit renamed next to it (same parent folder, same
    /// marker). Their rows follow them. Drives that aren't plugged in are left alone.
    @discardableResult
    package static func findRenamed(db: Database) throws -> [(from: String, to: String, files: Int)] {
        let fm = FileManager.default
        let mounted = DriveRecovery.mounted()
        var out: [(from: String, to: String, files: Int)] = []
        for row in try db.query("SELECT id, path FROM roots") {
            guard let id = row["id"] as? String, let path = row["path"] as? String, !fm.fileExists(atPath: path) else { continue }
            if let vol = DriveRecovery.volume(path), !mounted.contains(vol) { continue }
            let parent = (path as NSString).deletingLastPathComponent
            guard let names = try? fm.contentsOfDirectory(atPath: parent) else { continue }
            for name in names.sorted() where !name.hasPrefix(".") {
                let candidate = (parent as NSString).appendingPathComponent(name)
                guard read(candidate)?.rootId == id, try knownPath(db: db, id: id) == path else { continue }
                // Taken by another remembered folder? Then it's not this one moving.
                if try !db.query("SELECT 1 FROM roots WHERE path=? AND id<>?", [candidate, id]).isEmpty { continue }
                let files = try VolumeMap.moveRows(db: db, from: path, to: candidate)
                try remember(db: db, id: id, path: candidate)
                out.append((path, candidate, files))
                break
            }
        }
        return out
    }
}
