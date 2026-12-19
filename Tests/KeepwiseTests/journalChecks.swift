import Foundation
import KeepwiseCore

/// The optional journal on the drive: AI results and your Keep/Junk choices, one checked line each, so a lost
/// library can be rebuilt from the drive without paying for AI again. Nothing private goes there.
func journalChecks() throws {
    let fm = FileManager.default
    check(DriveJournal.crc32(Data("123456789".utf8)) == 0xCBF4_3926)

    try withScratchFolder { scratch in
        let base = URL(fileURLWithPath: realpath(scratch.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? scratch.path)
        let root = base.appendingPathComponent("Album")
        let db = try Database(url: base.appendingPathComponent("lib.sqlite"))
        func add(_ name: String, digest: String, keep: Double?, verdict: Verdict? = nil, sensitive: Bool = false) throws {
            let url = root.appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(digest.utf8).write(to: url)
            var r = MediaRecord(file: url, kind: .photo, digest: digest, size: 3)
            if let keep {
                var ai = AIResult()
                var d = DecisionSummary(); d.keep = keep; ai.decision = d
                var desc = DescriptionResult(); desc.title = "Picnic"; desc.people = ["Asha"]; desc.visibleText = "PAN ABCDE1234F"
                ai.description = desc
                r.ai = ai
            }
            r.userVerdict = verdict
            r.sensitive = sensitive ? true : nil
            try db.upsert(r, featurePrint: nil)
        }
        try add("a.jpg", digest: "aaa", keep: 0.8, verdict: .keep)
        try add("Day 2/b.jpg", digest: "bbb", keep: 0.3)
        try add("c.jpg", digest: "ccc", keep: nil)                       // nothing to save yet
        try add("id.jpg", digest: "ddd", keep: 0.9, sensitive: true)     // private: never written

        // Off until you turn it on, and only for a folder with a marker.
        check(try DriveJournal.sync(db: db) == 0)
        check(!fm.fileExists(atPath: DriveJournal.url(root.path).path))
        check(throws: { try DriveJournal.setEnabled(true, db: db, root: root.path) })
        _ = try FolderMarker.reconcile(db: db, root: root.path, write: true)
        try DriveJournal.setEnabled(true, db: db, root: root.path)
        check(try DriveJournal.enabledRoots(db: db) == [root.path])

        check(try DriveJournal.sync(db: db) == 2)
        var entries = DriveJournal.read(root.path)
        check(entries.count == 2)
        check(Set(entries.map(\.name)) == ["a.jpg", "b.jpg"])
        check(entries.first { $0.name == "b.jpg" }?.rel == "Day 2/b.jpg")
        check(entries.first { $0.name == "a.jpg" }?.verdict == .keep)
        let text = try String(contentsOf: DriveJournal.url(root.path), encoding: .utf8)
        check(!text.contains("Asha") && !text.contains("ABCDE1234F") && !text.contains("ddd") && text.contains("Picnic"))

        // Nothing changed: nothing written. A new choice: one line.
        check(try DriveJournal.sync(db: db) == 0)
        try Learning.setVerdict(db: db, path: root.appendingPathComponent("a.jpg").path, verdict: .junk)
        check(try DriveJournal.sync(db: db) == 1)
        entries = DriveJournal.read(root.path)
        check(entries.count == 2 && entries.first { $0.name == "a.jpg" }?.verdict == .junk)

        // A damaged line (drive pulled out mid-write, or edited) is skipped, not trusted.
        var lines = text.split(separator: "\n").map(String.init)
        lines[0] = lines[0].replacingOccurrences(of: "Picnic", with: "Picnix")
        let damaged = (lines + ["0000 {half a line"]).joined(separator: "\n") + "\n"
        try damaged.write(to: DriveJournal.url(root.path), atomically: true, encoding: .utf8)
        check(DriveJournal.read(root.path).count == 1)

        // The journal was deleted or replaced: the next sync writes everything again.
        try fm.removeItem(at: DriveJournal.url(root.path))
        check(try DriveJournal.sync(db: db) == 2)

        // This Mac's library is lost: a new one rebuilds from the drive. AI results come back with no AI call,
        // your choices come back for the same files; the library on the Mac stays the boss when it has its own.
        let fresh = try Database(url: base.appendingPathComponent("fresh.sqlite"))
        check(try FolderMarker.reconcile(db: fresh, root: root.path, write: true) != .none)
        check(try DriveJournal.enabledRoots(db: fresh) == [root.path])
        let restored = try DriveJournal.importEntries(db: fresh, root: root.path)
        check(restored.ai == 2 && restored.choices == 1)
        var a = MediaRecord(file: root.appendingPathComponent("a.jpg"), kind: .photo, digest: "aaa", size: 3)
        check(try LocalPipeline.reuseCachedAnalysis(&a, db: fresh))
        check(try LocalPipeline.restoreRemovedChoices(&a, db: fresh))
        check(a.ai?.decision?.keep == 0.8 && a.userVerdict == .junk)
        check(try DriveJournal.importEntries(db: db, root: root.path) == (ai: 0, choices: 0))

        // Turned off: nothing more is written (what's there stays).
        try DriveJournal.setEnabled(false, db: db, root: root.path)
        try Learning.setVerdict(db: db, path: root.appendingPathComponent("a.jpg").path, verdict: .keep)
        check(try DriveJournal.sync(db: db) == 0)
    }
}

private func check(throws body: () throws -> Void, file: StaticString = #file, line: UInt = #line) {
    do { try body(); check(false, file: file, line: line) } catch {}
}
