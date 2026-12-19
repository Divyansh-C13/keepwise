import Foundation

package enum DriveRecovery {
    package static func volume(_ path: String) -> String? {
        guard path.hasPrefix("/Volumes/"), let name = path.dropFirst(9).split(separator: "/").first else { return nil }
        return "/Volumes/" + name
    }

    package static func mounted() -> Set<String> {
        Set((FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []).map(\.path))
    }

    /// Check only indexed, missing records at the original mount point. Never
    /// import an entire disk or guess a replacement location by filename.
    package static func reconnect(_ rawRoot: String, db: Database, progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> (restored: Int, unresolved: Int) {
        let root = rawRoot.count > 1 && rawRoot.hasSuffix("/") ? String(rawRoot.dropLast()) : rawRoot
        guard volume(root) == root, mounted().contains(root) else {
            throw DBError.sqlite("Reconnect the drive at \(root) and try again.")
        }
        if let id = VolumeMap.volumeID(of: root) {
            try VolumeMap.reconcile(db: db, root: root, volumeID: id)
            try VolumeMap.remember(db: db, volumeID: id, mount: root, isMounted: { mounted().contains($0) })
        }
        let (clause, args) = FolderScope.condition(root)
        let rows = try db.query("SELECT path, sha256, unit FROM media WHERE missing=1 AND moved_to IS NULL AND " + clause, args)
        var restoredPaths: [String] = []
        let fm = FileManager.default
        for (idx, row) in rows.enumerated() {
            try Task.checkCancellation()
            if idx % 20 == 0 { progress(idx, rows.count) }
            guard let path = row["path"] as? String, let digest = row["sha256"] as? String,
                  volume(path) == root, !digest.isEmpty, !digest.hasPrefix("cloud:") else { continue }
            let url = URL(fileURLWithPath: path)
            if digest.hasPrefix("unit:") || row["unit"] != nil {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
            } else {
                guard !CloudPlaceholder.isDataless(url),
                      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      (digest.hasPrefix("q:") ? try? Hashing.sha256(of: url) : Hashing.fullSHA256(url)) == digest else { continue }
            }
            try db.modify(path) { r in
                if r.sha256 == digest && r.missing == true && r.movedTo == nil {
                    r.missing = nil
                    restoredPaths.append(path)
                }
            }
        }
        if !restoredPaths.isEmpty {
            _ = try? Rules.reapply(db: db, config: .load(), paths: restoredPaths)
        }
        progress(rows.count, rows.count)
        return (restoredPaths.count, rows.count - restoredPaths.count)
    }
}
