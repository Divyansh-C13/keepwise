import Foundation
import KeepwiseCore

/// "What's in this folder?": the type and description you give a folder, and everything that follows from them.
func folderNoteChecks() throws {
    // The nearest type wins, descriptions add up, and "keep away from AI" can't be switched back on further down.
    let notes = FolderNotes([
        FolderNote(path: "/P/Work", purpose: .project, about: "Diwali poster\nfor the school "),
        FolderNote(path: "/P/Work/Lamps/", purpose: .samples, about: "Lamps to choose from", aiOff: true),
        FolderNote(path: "/P/Work/Lamps/Us", purpose: .personal),
        FolderNote(path: "/P/Old", about: "Scans from the attic"),
        FolderNote(path: "/P/Empty"),
    ])
    check(notes.purpose(of: "/P/Work/Drafts/2") == .project && notes.purpose(of: "/P/Work/Lamps/A") == .samples)
    check(notes.purpose(of: "/P/Work/Lamps/Us/2024") == .personal && notes.purpose(of: "/P/Workshop") == nil && notes.purpose(of: "/P") == nil)
    check(notes.about("/P/Work/Lamps/A") == "Lamps to choose from · Diwali poster for the school")
    check(notes.about("/P/Old/Box 1") == "Scans from the attic" && notes.about("/P") == nil && notes["/P/Empty"] == nil)
    check(notes.aiOff("/P/Work/Lamps/Us") && !notes.aiOff("/P/Work/Drafts"))
    check(FolderNote(path: "/x", about: String(repeating: "a", count: 2000)).about.count == FolderNote.maxLength)

    // Guesses come from the name or from files only design apps make; a folder of camera raws is no project.
    check(FolderPurpose.guess(folder: "/P/Stock photos", extensions: ["jpg": 40]) == .samples)
    check(FolderPurpose.guess(folder: "/P/Poster", extensions: ["jpg": 40, "psd": 3]) == .project)
    check(FolderPurpose.guess(folder: "/P/Client - Mehta", extensions: ["jpg": 400]) == .project)
    check(FolderPurpose.guess(folder: "/P/Goa 2023", extensions: ["jpg": 400, "cr2": 400]) == nil)
    check(FolderPurpose.guess(folder: "/P/Projector", extensions: [:]) == nil)

    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("notes.sqlite"))
        let config = AppConfig()
        let family = root.appendingPathComponent("Family"), work = root.appendingPathComponent("Work/Diwali"), web = root.appendingPathComponent("Web")
        let ours = work.appendingPathComponent("Us")
        for d in [family, work, web, ours] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }

        /// A picture the AI would clear out: stock-like, soft, "not the best shot".
        func picture(_ dir: URL, _ name: String, _ bytes: String, date: String, keep: Double = 0.02) throws -> MediaRecord {
            let url = dir.appendingPathComponent(name)
            try Data(bytes.utf8).write(to: url)
            var r = MediaRecord(file: url, kind: .photo, digest: Hashing.fullSHA256(url)!, size: Int64(bytes.utf8.count))
            r.width = 300; r.height = 200
            r.bestDate = ISO8601DateFormatter().date(from: date)
            r.vision.sharpness = 3
            var d = DecisionSummary()
            d.keep = keep; d.category = "art_wallpaper"; d.categoryProbabilities = ["art_wallpaper": 0.95]; d.quality = 1
            r.ai = AIResult(); r.ai?.decision = d
            return r
        }
        let lamp = try picture(work, "lamp.jpg", "lamp", date: "2024-01-01T10:00:00Z")
        let used = try picture(work, "group.jpg", "group", date: "2024-01-01T10:00:00Z")      // same picture, dated first
        let group = try picture(family, "group.jpg", "group", date: "2024-02-01T10:00:00Z")
        let own = try picture(ours, "us.jpg", "us", date: "2024-01-01T10:00:00Z")
        var saved = try picture(web, "saved.jpg", "saved", date: "2024-01-01T10:00:00Z", keep: 0.4)
        saved.ai?.decision?.category = "nature_animals"; saved.vision.sharpness = 60; saved.width = 3000
        var face = saved
        face.path = web.appendingPathComponent("face.jpg").path; face.filename = "face.jpg"; face.sha256 = "face_sha"; face.vision.faceCount = 1
        for r in [lamp, used, group, own, saved, face] { try db.upsert(r, featurePrint: nil) }
        _ = try DuplicateFinder.run(db: db)
        try Rules.reapply(db: db, config: config)
        func now(_ r: MediaRecord) throws -> MediaRecord { try db.record(path: r.path)! }

        // Before you say anything: the sample looks like clutter, and the family's photo like a copy of the project's.
        check(try now(lamp).effectiveVerdict == .junk && now(lamp).issues.contains { $0.kind == .tiny })
        check(try now(group).exactDuplicateOf == used.path && now(group).effectiveVerdict == .duplicate)
        check(try now(saved).effectiveVerdict == .review)
        let untouched = try db.query("SELECT path, record FROM media ORDER BY path").map { "\($0["record"]!)" }

        // A project: everything stays, nothing is flagged for looks, and the family's photo is the original again.
        let note = FolderNote(path: work.path, purpose: .project, about: "Sample files for the Diwali poster, call 9876543210")
        let before = try db.describeFolder(note, config: config)
        check(before.isEmpty && before.path == work.path)
        let kept = try now(lamp)
        check(kept.effectiveVerdict == .keep && kept.protectedBy == ["#project"] && kept.issues.isEmpty && kept.folderPurpose == .project)
        check(kept.ai?.verdictReasons == ["in a folder you marked “Project or work”"] && (kept.scores?.keep ?? 0) > 0.6)
        check(try now(group).exactDuplicateOf == nil && now(used).exactDuplicateOf == group.path && now(used).effectiveVerdict == .keep)
        check(try db.query("SELECT 1 FROM media WHERE \(ScoreSQL.cleanupEligibility) AND path=?", [lamp.path]).isEmpty)
        check(try db.search("Diwali").count == 3)

        // Your own choice still beats the folder.
        try db.modify(lamp.path) { $0.userVerdict = .junk }
        try Rules.reapply(db: db, config: config, paths: [lamp.path])
        check(try now(lamp).effectiveVerdict == .junk)
        try db.modify(lamp.path) { $0.userVerdict = nil }

        // A personal folder inside a project is personal, in the rules and in the lists.
        try db.describeFolder(FolderNote(path: ours.path, purpose: .personal), config: config)
        check(try now(own).effectiveVerdict == .junk && now(own).protectedBy == nil)
        let all = try db.folderNotes()
        let personal = try db.query("SELECT path FROM listing WHERE \(all.personalCondition()!)").compactMap { $0["path"] as? String }
        check(Set(personal) == Set([group.path, own.path, saved.path, face.path]))
        check(all.personalCondition(viewing: work.path) == nil && all.personalCondition(viewing: root.path) != nil)
        check(FolderNotes([FolderNote(path: "/a", purpose: .personal), FolderNote(path: "/b", about: "x")]).personalCondition() == nil)

        // The AI hears what the folder is for, with numbers masked. Without a note it hears nothing about the folder.
        let told = Prompts.context(for: try now(lamp))
        check(told.contains("Project or work") && told.contains("Sample files for the Diwali poster") && !told.contains("9876543210"))
        check(try !Prompts.context(for: now(group)).contains("Folder type"))

        // Downloads: clutter goes, but not a picture with someone in it.
        try db.describeFolder(FolderNote(path: web.path, purpose: .downloads), config: config)
        check(try now(saved).effectiveVerdict == .junk && now(face).effectiveVerdict == .review)

        // Kept away from AI: neither the app's check nor the SQL behind its counts lets a file through.
        try db.describeFolder(FolderNote(path: web.path, aiOff: true), config: config)
        check(try !AIPipeline.eligibleForCheck(now(saved), recheck: true) && AIPipeline.eligibleForCheck(now(lamp), recheck: true))
        let sendable = try db.query("SELECT path FROM media WHERE \(AIPipeline.eligibleSQL(recheck: true))").compactMap { $0["path"] as? String }
        check(Set(sendable) == Set([lamp.path, used.path, group.path, own.path]))

        // A renamed folder keeps what you said about it.
        _ = try VolumeMap.moveRows(db: db, from: work.path, to: root.path + "/Work/Poster")
        check(try db.folderNotes()[root.path + "/Work/Poster"]?.about == note.about && db.folderNotes()[work.path] == nil)
        _ = try VolumeMap.moveRows(db: db, from: root.path + "/Work/Poster", to: work.path)

        // Taking it all back leaves every file exactly as it was.
        for p in [work.path, ours.path, web.path] { try db.describeFolder(FolderNote(path: p), config: config) }
        check(try db.folderNotes().isEmpty)
        check(try db.query("SELECT path, record FROM media ORDER BY path").map { "\($0["record"]!)" } == untouched)
    }

    // People: a face in a client's photos never joins your people, unless you confirmed it.
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("faces.sqlite"))
        for (dir, name) in [("Client", "a"), ("Client", "b"), ("Family", "c")] {
            var r = MediaRecord(file: root.appendingPathComponent("\(dir)/\(name).jpg"), kind: .photo, digest: name, size: 10)
            r.vision.faceCount = 1
            try db.upsert(r, featurePrint: nil)
        }
        let person = try db.ensurePerson(named: "Asha").id
        for (sha, status) in [("a", "auto"), ("b", "confirmed"), ("c", "confirmed")] {
            try db.run("INSERT INTO faces(sha256, x, y, w, h, quality, pixels, person_id, person, status) VALUES(?,0,0,1,1,1,200,?,?,?)", [sha, person, "Asha", status])
        }
        try db.describeFolder(FolderNote(path: root.path + "/Client", purpose: .project), config: AppConfig())
        let left = try db.query("SELECT sha256 FROM faces WHERE person_id IS NOT NULL ORDER BY sha256").compactMap { $0["sha256"] as? String }
        check(left == ["b", "c"])
    }
}
