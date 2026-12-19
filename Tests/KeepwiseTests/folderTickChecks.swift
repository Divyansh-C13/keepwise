import Foundation
import KeepwiseCore

/// Folder tick boxes: which folders the app shows, offline drives, and Remove from Library.
func folderTickChecks() throws {
    // Tree:  /Volumes/Photos ─ A ─ A1, A2      /Volumes/Photos/B      /Users/me/Pics
    let tree: [String: [String]] = [
        "/Volumes/Photos": ["/Volumes/Photos/A", "/Volumes/Photos/B"],
        "/Volumes/Photos/A": ["/Volumes/Photos/A/A1", "/Volumes/Photos/A/A2"],
    ]
    let kids: (String) -> [String] = { tree[$0] ?? [] }
    let none: Set<String> = []

    // Everything starts ticked; new folders are ticked without doing anything.
    var s = FolderSelection()
    check(s.state("/Volumes/Photos/A/A1", offline: none) == .on)
    check(s.hiddenFolders(offline: none).isEmpty)

    // Untick a subfolder: it's off, everything above it is partly ticked, its neighbours stay on.
    s.toggle("/Volumes/Photos/A/A1", offline: none, children: kids)
    check(s.state("/Volumes/Photos/A/A1", offline: none) == .off)
    check(s.state("/Volumes/Photos/A", offline: none) == .mixed)
    check(s.state("/Volumes/Photos", offline: none) == .mixed)
    check(s.state("/Volumes/Photos/A/A2", offline: none) == .on)
    check(s.state("/Users/me/Pics", offline: none) == .on)

    // Untick the parent: everything under it is off, and the inner untick is folded in.
    s.toggle("/Volumes/Photos/A", offline: none, children: kids)
    check(s.hidden == ["/Volumes/Photos/A"])
    check(s.state("/Volumes/Photos/A/A2", offline: none) == .off)

    // Tick one child of an unticked parent: only that child comes back.
    s.toggle("/Volumes/Photos/A/A2", offline: none, children: kids)
    check(s.state("/Volumes/Photos/A/A2", offline: none) == .on)
    check(s.state("/Volumes/Photos/A/A1", offline: none) == .off)
    check(s.state("/Volumes/Photos/A", offline: none) == .mixed)
    check(s.hidden == ["/Volumes/Photos/A/A1"])

    // Ticking a partly ticked folder unticks it (like Finder); ticking again brings everything back.
    s.toggle("/Volumes/Photos/A", offline: none, children: kids)
    check(s.state("/Volumes/Photos/A", offline: none) == .off)
    s.toggle("/Volumes/Photos/A", offline: none, children: kids)
    check(s.state("/Volumes/Photos/A/A1", offline: none) == .on && s.hidden.isEmpty)

    // An offline drive is unticked automatically, and back on when it reconnects.
    let offline: Set<String> = ["/Volumes/Photos"]
    check(s.state("/Volumes/Photos/B", offline: offline) == .off)
    check(s.hiddenFolders(offline: offline) == ["/Volumes/Photos"])
    check(s.state("/Volumes/Photos/B", offline: none) == .on)

    // You can tick an offline drive to look at what it had; once it reconnects, that choice is forgotten so the next
    // time it's unplugged it hides again.
    s.toggle("/Volumes/Photos", offline: offline, children: kids)
    check(s.state("/Volumes/Photos/B", offline: offline) == .on)
    s.prune(offline: none)
    check(s.state("/Volumes/Photos/B", offline: offline) == .off)

    // Show All brings back every folder, offline drives too.
    s.toggle("/Users/me/Pics", offline: offline, children: kids)
    s.showAll(offline: offline)
    check(s.hiddenFolders(offline: offline).isEmpty)

    // "Show only this folder" wins over a tick above it, but folders unticked inside it stay hidden.
    var t = FolderSelection()
    t.toggle("/Volumes/Photos/A", offline: none, children: kids)
    check(t.hiddenFolders(offline: none, within: "/Volumes/Photos/A/A1").isEmpty)
    t = FolderSelection()
    t.toggle("/Volumes/Photos/A/A1", offline: none, children: kids)
    check(t.hiddenFolders(offline: none, within: "/Volumes/Photos/A") == ["/Volumes/Photos/A/A1"])
    check(t.hiddenFolders(offline: none, within: "/Volumes/Photos/B").isEmpty)

    // Saved and loaded with the choice intact.
    let data = try JSONEncoder().encode(t)
    check(try JSONDecoder().decode(FolderSelection.self, from: data) == t)

    // The SQL the app's view uses keeps ticked folders and drops unticked ones.
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("ticks.sqlite"))
        for p in ["/Volumes/Photos/A/A1/x.jpg", "/Volumes/Photos/A/A2/y.jpg", "/Volumes/Photos/B/z.jpg", "/Users/me/Pics/w.jpg"] {
            try db.upsert(MediaRecord(file: URL(fileURLWithPath: p), kind: .photo, digest: p, size: 1), featurePrint: nil)
        }
        func shown(_ folder: String?, _ hidden: [String]) throws -> [String] {
            let cond = FolderScope.literalCondition(folder: folder, hiding: hidden) ?? "1"
            return try db.query("SELECT filename FROM media WHERE \(cond) ORDER BY filename").compactMap { $0["filename"] as? String }
        }
        check(try shown(nil, ["/Volumes/Photos/A/A1", "/Users/me/Pics"]) == ["y.jpg", "z.jpg"])
        check(try shown("/Volumes/Photos/A", ["/Volumes/Photos/A/A1"]) == ["y.jpg"])
        check(try shown(nil, ["/Volumes/Photo's"]) == ["w.jpg", "x.jpg", "y.jpg", "z.jpg"])
        check(FolderScope.literalCondition(folder: nil, hiding: []) == nil)
    }

    // Remove from Library: the folder's rows leave the lists; files on disk, AI results, your choices, reviewed marks
    // and what you taught it are kept, so adding the folder again brings everything back. Files Keepwise moved
    // aside stay listed.
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("remove.sqlite"))
        let file = root.appendingPathComponent("Trip/a.jpg")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: file)
        var a = MediaRecord(file: file, kind: .photo, digest: "sha-a", size: 3)
        var ai = AIResult()
        var d = DecisionSummary()
        d.keep = 0.8
        ai.decision = d
        a.ai = ai
        a.userVerdict = .keep
        a.userTags = ["tripword"]
        a.userNote = "grandma's house"
        try db.upsert(a, featurePrint: nil)
        try db.run("UPDATE media SET first_seen=100 WHERE path=?", [a.path])
        var moved = MediaRecord(file: root.appendingPathComponent("Trip/Set aside/b.jpg"), kind: .photo, digest: "sha-b", size: 3)
        moved.movedTo = moved.path
        try db.upsert(moved, featurePrint: nil)
        try db.upsert(MediaRecord(file: root.appendingPathComponent("Tripod/c.jpg"), kind: .photo, digest: "sha-c", size: 3), featurePrint: nil)
        try db.saveEmbedding(path: a.path, model: "m", vector: [1])
        let trip = root.appendingPathComponent("Trip").path
        try db.markFolderReviewed(trip)

        check(try db.libraryFiles(in: trip) == (files: 1, movedAside: 1))
        let result = try db.removeFromLibrary(trip)
        check(result.removed == 1 && result.keptMovedAside == 1)
        check(try db.record(path: a.path) == nil)
        check(try db.search("tripword").isEmpty)
        check(FileManager.default.fileExists(atPath: file.path))
        check(try db.record(path: moved.path) != nil)
        check(try db.record(path: root.appendingPathComponent("Tripod/c.jpg").path) != nil)
        check(try db.query("SELECT 1 FROM folder_reviews WHERE path=?", [trip]).count == 1)
        check(try db.query("SELECT 1 FROM embeddings WHERE path=?", [a.path]).count == 1)

        // A copy under another name doesn't inherit your choices.
        var copy = MediaRecord(file: root.appendingPathComponent("Other/copy.jpg"), kind: .photo, digest: "sha-a", size: 3)
        check(try !LocalPipeline.restoreRemovedChoices(&copy, db: db))
        check(copy.userVerdict == nil)

        // The same file coming back (same content and name) gets everything back, once.
        var back = MediaRecord(file: file, kind: .photo, digest: "sha-a", size: 3)
        check(try LocalPipeline.reuseCachedAnalysis(&back, db: db))
        check(try LocalPipeline.restoreRemovedChoices(&back, db: db))
        check(back.userVerdict == .keep && back.userTags == ["tripword"] && back.userNote == "grandma's house")
        check(back.ai?.decision?.keep == 0.8)
        try db.upsert(back, featurePrint: nil)
        check(try db.query("SELECT first_seen FROM media WHERE path=?", [a.path]).first?["first_seen"] as? Double == 100)
        check(try !db.search("tripword").isEmpty)
        var again = MediaRecord(file: file, kind: .photo, digest: "sha-a", size: 3)
        check(try !LocalPipeline.restoreRemovedChoices(&again, db: db))

        // Re-added somewhere else (moved folder): same name and content still counts.
        try db.removeFromLibrary(trip)
        var elsewhere = MediaRecord(file: root.appendingPathComponent("Moved/a.jpg"), kind: .photo, digest: "sha-a", size: 3)
        check(try LocalPipeline.restoreRemovedChoices(&elsewhere, db: db))
        check(elsewhere.userVerdict == .keep)
    }
}
