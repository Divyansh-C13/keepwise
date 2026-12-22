import Foundation
import KeepwiseCore

/// Lists sorted by date: days while they hold a few files each, months or years when they don't.
private func dateHeadingChecks() {
    check(DateGrain.fitting([]) == .day)
    check(DateGrain.fitting([20240501, 20240501, 20240501, 20240502]) == .day)
    // One photo a day for a month: thirty headings with one photo each would be no help.
    check(DateGrain.fitting((1...30).map { 20240500 + $0 }) == .month)
    check(DateGrain.fitting((1...12).map { 20190001 + $0 * 100 } + [20200301]) == .year)
    // One photo a year: no headings at all, undated files included.
    check(DateGrain.fitting([20190101, 20200301, 20210704, 20221224]) == .whole)
    check(DateGrain.whole.key(20190101) == DateGrain.whole.key(-1))
    // Undated files never decide.
    check(DateGrain.fitting([20240501, 20240501, 20240501] + Array(repeating: -1, count: 50)) == .day)
    check(DateGrain.day.key(20240517) == 20240517 && DateGrain.month.key(20240517) == 202405 && DateGrain.year.key(20240517) == 2024)
    check(DateGrain.month.key(-1) == -1)
}

/// "To Review" and Home count the same files: those in place that need a decision. Copies and suggested keeps don't.
private func toReviewChecks() throws {
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("review.sqlite"))
        for (i, v) in [Verdict.review, .junk, .keep, .document, .duplicate, nil].enumerated() {
            for decided in [false, true] {
                var r = MediaRecord(file: URL(fileURLWithPath: "/p/\(i)-\(decided).jpg"), kind: .photo, digest: "\(i)\(decided)", size: 1)
                r.autoVerdict = v
                r.userVerdict = decided ? .keep : nil
                try db.upsert(r, featurePrint: nil)
            }
        }
        check(try db.query("SELECT COUNT(*) n FROM listing WHERE \(ScoreSQL.homeReview)").first?["n"] as? Int64 == 3)
    }
}

/// Accounts are added by name only; the Keychain name is made from it and never reused.
private func accountNameChecks() {
    check(Account.newID(for: "Personal", taken: []) == "personal")
    check(Account.newID(for: "My work, 2nd!", taken: []) == "my-work-2nd")
    check(Account.newID(for: "Personal", taken: ["personal", "personal-2"]) == "personal-3")
    check(Account.newID(for: "मेरा", taken: []) == "key")
    check(Account(id: "personal", label: "Personal").detail == nil)
    check(Account(id: "main", label: "Personal", projectId: "p-1").detail == "main, p-1")
    // A removed key must also go under its name from before the rename, or it is found there and comes back.
    check(KeyStore.names("Keepwise.anthropic") == ["Keepwise.anthropic", "PhotoSense.anthropic"])
    check(KeyStore.names("KeepwiseDev.anthropic") == ["KeepwiseDev.anthropic"])
}

func polishChecks() async throws {
    dateHeadingChecks()
    try toReviewChecks()
    accountNameChecks()
    dateRangeChecks()
    try await cleanupFolderChecks()
    try await addedFolderChecks()
    try wholeGroupMoveChecks()
    undoStepChecks()
    unplayableVideoChecks()
    reviewPlaceChecks()
    keepRestChecks()
}

/// A folder's "to review" is the To Review list's own rule, and Undo puts older review marks back.
private func keepRestChecks() {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kw-rest-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try! Database(url: dir.appendingPathComponent("l.sqlite"))
    for (name, verdict) in [("none", nil), ("unsure", .review), ("blurry", .junk), ("good", .keep)] as [(String, Verdict?)] {
        var r = MediaRecord(file: URL(fileURLWithPath: "/p/sub/\(name).jpg"), kind: .photo, digest: name, size: 9)
        r.autoVerdict = verdict
        try! db.upsert(r, featurePrint: nil)
    }
    func count(_ rule: String) -> Int { try! db.query("SELECT path FROM media WHERE \(rule)").count }
    check(count(ScoreSQL.homeReview) == 3)
    check(count(ScoreSQL.keepRest) == 2)   // not the one suggested for cleanup
    check(try! db.query("SELECT path FROM media ORDER BY path").compactMap { try! db.record(path: $0["path"] as! String) }.filter(\.isUndecided).count == 2)
    check(try! db.folderStats().first?.toDecide == 3)

    let blurry = try! db.query("SELECT path FROM media WHERE verdict='junk'").first!["path"] as! String
    check(count("path='\(blurry)' AND \(ScoreSQL.openIssue)") == 1)
    _ = try! db.saveReviewedChoice(path: blurry, digest: "blurry", expected: nil, choice: .keep, together: false)
    check(count("path='\(blurry)' AND \(ScoreSQL.openIssue)") == 0)   // kept: no longer a cleanup suggestion

    try! db.markFolderReviewed("/p/sub")
    let before = try! db.folderMarks("/p")
    check(before.count == 1)
    try! db.unmarkFolderReviewed("/p")
    try! db.markFolderReviewed("/p")
    try! db.putBack(before, in: "/p")
    check(try! db.folderReviews().keys.sorted() == ["/p/sub"])
    try! db.putBack([], in: "/p")
    check(try! db.folderReviews().isEmpty)
}

/// Taking a choice back puts the file where it was in To Review, and a batch near the end carries on from the top.
private func reviewPlaceChecks() {
    let b = ReviewPosition.batch(["a", "b", "c", "d"], saved: "d", size: 3)
    check(b.paths == ["d", "a", "b"] && b.start == 0 && b.following == "c")
    check(ReviewPosition.batch(["a", "b"], saved: nil, size: 10).paths == ["a", "b"])
    check(ReviewPosition.batch([], saved: "x", size: 10).paths.isEmpty)

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kw-place-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try! Database(url: dir.appendingPathComponent("l.sqlite"))
    var r = MediaRecord(file: URL(fileURLWithPath: "/p/a.jpg"), kind: .photo, digest: "abc", size: 9)
    r.scores = FileScores(); r.scores?.priority = 0.4
    try! db.upsert(r, featurePrint: nil)
    func priority() -> Double? { (try! db.query("SELECT priority FROM media WHERE path='/p/a.jpg'").first?["priority"]) as? Double }
    check(try! db.saveReviewedChoice(path: r.path, digest: "abc", expected: nil, choice: .keep, together: false))
    check(priority() == nil)
    check(try! db.saveReviewedChoice(path: r.path, digest: "abc", expected: .keep, choice: nil, together: false))
    check(priority() == 0.4)
}

/// A video macOS has no player for is explained as that, and is neither a failed read nor "damaged".
private func unplayableVideoChecks() {
    var r = MediaRecord(file: URL(fileURLWithPath: "/p/a.mkv"), kind: .video, digest: "abc", size: 9)
    r.errors = ["could not read a video frame"]
    check(r.unplayableHere && !LocalPipeline.needsRetry(sha: r.sha256, unit: nil, errors: r.errors))
    var damaged = MediaRecord(file: URL(fileURLWithPath: "/p/a.mp4"), kind: .video, digest: "abd", size: 9)
    damaged.errors = r.errors
    check(!damaged.unplayableHere)
}

/// Two choices made without a mouse or key event between them are still two Undo steps.
private func undoStepChecks() {
    final class Log { var undone: [String] = [] }
    let log = Log(), manager = UndoManager()
    for name in ["Clear Choice", "Mark as Keep"] {
        manager.step(name) { manager.registerUndo(withTarget: log) { $0.undone.append(name) } }
    }
    check(manager.groupsByEvent && manager.undoActionName == "Mark as Keep")
    manager.undo()
    check(log.undone == ["Mark as Keep"] && manager.canUndo && manager.undoActionName == "Clear Choice")
}

/// Moving a whole list leaves what Keepwise suggests keeping; picking that file by hand still moves it.
private func wholeGroupMoveChecks() throws {
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("group.sqlite"))
        var paths: [String] = []
        for (name, v) in [("keep.mov", Verdict.keep), ("junk.mov", .junk), ("unsure.mov", .review)] {
            let f = root.appendingPathComponent(name)
            try Data(name.utf8).write(to: f)
            var r = MediaRecord(file: f, kind: .video, digest: Hashing.fullSHA256(f)!, size: Int64(name.utf8.count))
            r.autoVerdict = v
            try db.upsert(r, featurePrint: nil)
            paths.append(f.path)
        }
        func names(_ p: [String]) -> [String] { p.map { ($0 as NSString).lastPathComponent }.sorted() }
        let group = try LibraryActions.partition(paths, db: db, wholeGroup: true)
        check(names(group.movable) == ["junk.mov", "unsure.mov"] && names(group.skipped.map(\.path)) == ["keep.mov"])
        check(try LibraryActions.partition([paths[0]], db: db, destination: nil).movable.count == 1)
    }
}

/// Cleanup goes to the drive the files are on, and what was moved there never comes back as new files.
private func cleanupFolderChecks() async throws {
    let home = NSHomeDirectory()
    func suggest(_ p: String, _ used: [String] = [], exists: Bool = true) -> String {
        LibraryActions.suggestedCleanupFolder(for: [p], used: used, exists: { _ in exists }).path
    }
    check(suggest("\(home)/Pictures/a.jpg") == "\(home)/Keepwise Cleanup")
    check(suggest("/Volumes/Photos/x/a.jpg") == "/Volumes/Photos/Keepwise Cleanup")
    check(suggest("/Volumes/Photos/x/a.jpg", ["\(home)/Old", "/Volumes/Photos/Out"]) == "/Volumes/Photos/Out")
    check(suggest("/Volumes/Photos/x/a.jpg", ["\(home)/Old"]) == "/Volumes/Photos/Keepwise Cleanup")
    check(suggest("\(home)/a.jpg", ["\(home)/Gone"], exists: false) == "\(home)/Keepwise Cleanup")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    do {
        let photos = root.appendingPathComponent("photos"), out = photos.appendingPathComponent("Keepwise Cleanup")
        let mine = photos.appendingPathComponent("trip/Keepwise Cleanup")   // same name, but not made by a move
        for d in [out, mine] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data("kept".utf8).write(to: photos.appendingPathComponent("a.txt"))
        try Data("moved".utf8).write(to: out.appendingPathComponent("b.txt"))
        try Data("{}".utf8).write(to: out.appendingPathComponent("keepwise-moves-1.jsonl"))
        try Data("mine".utf8).write(to: mine.appendingPathComponent("c.txt"))
        let db = try Database(url: root.appendingPathComponent("lib.sqlite"))
        _ = try await LocalPipeline(db: db).scan(photos)
        check(try db.query("SELECT filename f FROM media ORDER BY f").compactMap { $0["f"] as? String } == ["a.txt", "c.txt"])
    }
}

/// The ready-made date ranges in Filters mean what they say, and are recognised again when a filter comes back.
private func dateRangeChecks() {
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Kolkata")!
    let now = cal.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 14))!
    func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d))! }
    let last = SearchFilters.dates(.lastYear, now: now, calendar: cal)
    check(last.from == day(2025, 1, 1) && last.through == day(2025, 12, 31))
    let month = SearchFilters.dates(.last30, now: now, calendar: cal)
    check(month.from == day(2026, 2, 3) && month.through == nil)
    for t in SearchFilters.Taken.allCases {
        var f = SearchFilters(); (f.from, f.through) = SearchFilters.dates(t, now: now, calendar: cal)
        check(f.taken(now: now, calendar: cal) == t)
    }
    var f = SearchFilters(); f.from = day(2024, 1, 1)
    check(f.taken(now: now, calendar: cal) == .custom)
}

/// "Check for New Files" looks where you added folders, and never brings back what you took out of the library.
private func addedFolderChecks() async throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let photos = tmp.appendingPathComponent("photos"), trip = photos.appendingPathComponent("trip")
    let old = tmp.appendingPathComponent("photos old")   // sorts between "photos" and "photos/trip"
    for d in [trip, old] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    func write(_ name: String, in d: URL) throws { try Data(name.utf8).write(to: d.appendingPathComponent(name)) }
    try write("a.txt", in: photos); try write("t1.txt", in: trip); try write("o.txt", in: old)
    let db = try Database(url: tmp.appendingPathComponent("lib.sqlite"))
    func names() throws -> [String] { try db.query("SELECT filename f FROM media ORDER BY f").compactMap { $0["f"] as? String } }
    func recheck() async throws {
        var o = LocalPipeline.Options(); o.recheck = true
        for f in try db.addedFolders() { _ = try await LocalPipeline(db: db, options: o).scan(URL(fileURLWithPath: f)) }
    }
    for d in [photos, trip, old] { _ = try await LocalPipeline(db: db).scan(d) }
    let real = Keepwise.canonicalPath(tmp.path)
    check(try db.addedFolders() == ["\(real)/photos old", "\(real)/photos"])
    try write("b.txt", in: photos); try write("t2.txt", in: trip)
    try await recheck()
    check(try names() == ["a.txt", "b.txt", "o.txt", "t1.txt", "t2.txt"])
    // A folder inside an added one, taken out: stays out, also when its parent is looked through again.
    try db.removeFromLibrary("\(real)/photos/trip")
    try await recheck()
    check(try names() == ["a.txt", "b.txt", "o.txt"])
    // An added folder, taken out: not looked at again.
    try db.removeFromLibrary("\(real)/photos old")
    check(try db.addedFolders() == ["\(real)/photos"])
    // Adding it yourself brings it back.
    _ = try await LocalPipeline(db: db).scan(trip)
    try write("t3.txt", in: trip)
    try await recheck()
    check(try names() == ["a.txt", "b.txt", "t1.txt", "t2.txt", "t3.txt"])
}
