import Foundation
import KeepwiseCore

func withScratchFolder(_ work: (URL) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try work(dir)
}

func failedRecursiveRemovalKeepsCompleteCopy() throws {
    try withScratchFolder { root in
        let fm = FileManager.default
        let source = root.appendingPathComponent("from"), target = root.appendingPathComponent("to")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        for file in ["a", "b"] { try Data([1]).write(to: source.appendingPathComponent(file)) }
        do {
            try LibraryActions.copyAcrossVolumes(source, to: target, expectedSize: 2) { folder in
                try fm.removeItem(at: folder.appendingPathComponent("a"))
                throw CocoaError(.fileWriteNoPermission)
            }
            fatalError("Expected cleanup to fail")
        } catch {
            check(error.localizedDescription.contains(source.path))
            check(error.localizedDescription.contains(target.path))
        }
        for file in ["a", "b"] { try check(Data(contentsOf: target.appendingPathComponent(file)) == Data([1])) }
    }
}

func sizeMismatchPreservesSource() throws {
    try withScratchFolder { root in
        let source = root.appendingPathComponent("from"), target = root.appendingPathComponent("to")
        try Data([1]).write(to: source)
        do {
            try LibraryActions.copyAcrossVolumes(source, to: target, expectedSize: 5) { _ in fatalError("Unexpected removal") }
            fatalError("Expected size check failure")
        } catch {
        }
        try check(FileManager.default.contentsOfDirectory(atPath: root.path) == ["from"])
    }
}

func moveReceiptChecks() throws {
    try withScratchFolder { root in
        // Bind the approval to a sampled video's middle bytes as well as to the indexed
        // size and head/tail digest. Re-scans and metadata changes also need a new preview.
        let db = try Database(url: root.appendingPathComponent("library.sqlite"))
        let destination = root.appendingPathComponent("aside")
        let file = root.appendingPathComponent("video.mov")
        var bytes = Data(repeating: 1, count: 9 << 20)
        try bytes.write(to: file)
        var item = MediaRecord(file: file, kind: .video, digest: try Hashing.sha256(of: file), size: Int64(bytes.count))
        try db.upsert(item, featurePrint: nil)
        let preview = try LibraryActions.partition([file.path], db: db, destination: nil, captureFingerprints: true)
        let approvals = LibraryActions.MoveApprovalStore()
        let token = approvals.issue(paths: preview.movable, destination: destination, includeProtected: false, fingerprints: preview.fingerprints)
        let approval = approvals.consumePreview(token: token, destination: destination, includeProtected: false)!
        check(approval.fingerprints == preview.fingerprints && approval.fingerprints.count == 1)
        func confirm() throws -> LibraryActions.MoveResult {
            try LibraryActions.moveFiles(paths: [file.path], to: destination, db: db, approvedFingerprints: approval.fingerprints)
        }
        bytes[4 << 20] = 2
        try bytes.write(to: file)
        check(try Hashing.sha256(of: file) == item.sha256)
        check(try confirm().skipped.count == 1)
        bytes[4 << 20] = 1
        try bytes.write(to: file)
        item.userVerdict = .review
        try db.upsert(item, featurePrint: nil)
        check(try confirm().skipped.count == 1)
        item.userVerdict = nil
        try db.upsert(item, featurePrint: nil)
        let side = root.appendingPathComponent("video.mov.supplemental-metadata.json")
        try Data("{}".utf8).write(to: side)
        check(try confirm().skipped.count == 1)
        try FileManager.default.removeItem(at: side)
        check(try confirm().moves.count == 1)
    }

    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("test.sqlite"))
        let destination = root.appendingPathComponent("aside")
        func add(_ name: String, keep: Bool = false) throws -> URL {
            let file = root.appendingPathComponent(name)
            try Data([1, 2]).write(to: file)
            var item = MediaRecord(file: file, kind: .photo, digest: try Hashing.sha256(of: file), size: 2)
            if keep { item.userVerdict = .keep }
            try db.upsert(item, featurePrint: nil)
            return file
        }
        let paired = try ["live.HEIC", "live.MOV", "raw.CR3", "raw.jpg", "edits.jpg", "edits.xmp"].map { try add($0) }
        let kept = try add("family.jpg", keep: true)
        let candidates = (paired + [kept]).map(\.path)
        let split = try LibraryActions.partition(candidates, db: db, destination: destination)
        check(split.targets(includeProtected: true).isEmpty && split.skipped.count == candidates.count)
        let photo = try add("single.jpg")
        let side = root.appendingPathComponent("single.jpg.supplemental-metadata.json")
        try Data("{}".utf8).write(to: side)
        let other = try add("other.jpg")
        let moved = try LibraryActions.moveFiles(paths: [photo.path, other.path], to: destination, db: db)
        check(moved.moves.count == 2)
        let log = moved.log!
        let manifest = try LibraryActions.manifest(log: log, db: db)
        check(manifest.trashable.count == 2)
        let receipt = moved.moves[0]
        check(receipt.sidecarTo != nil && receipt.sidecarDigest != nil)
        let changed = URL(fileURLWithPath: moved.moves[1].to)
        try Data([0, 0]).write(to: changed)
        let valid = try LibraryActions.manifest(log: log, db: db)
        check(valid.issues.count == 1 && valid.trashable.map(\.from) == [photo.path])
        try Data([1, 2]).write(to: changed)
        var failed = moved.moves[1]
        failed.failed = "source cleanup incomplete"
        let mixed = destination.appendingPathComponent("mixed.json")
        try Database.encoder.encode(moved.moves + [failed]).write(to: mixed)
        let remaining = try LibraryActions.manifest(log: mixed, db: db)
        check(remaining.issues.count == 1 && remaining.trashable.map(\.from) == [photo.path])
        var pending = moved.moves[1]
        pending.committed = false
        try Database.encoder.encode([pending]).write(to: mixed)
        let interrupted = try LibraryActions.manifest(log: mixed, db: db)
        check(interrupted.ready.count == 1 && interrupted.trashable.isEmpty)
        let back = try LibraryActions.undoMoves(log: log, db: db)
        check(back.restored == 2 && FileManager.default.fileExists(atPath: side.path))
        check(try LibraryActions.undoMoves(log: log, db: db).restored == 0)
    }

    try withScratchFolder { root in
        // Crash between publishing the photo and moving its Takeout metadata.
        let db = try Database(url: root.appendingPathComponent("library.sqlite"))
        let folder = root.appendingPathComponent("aside")
        let file = root.appendingPathComponent("one.jpg")
        let side = root.appendingPathComponent("one.jpg.supplemental-metadata.json")
        try Data([1]).write(to: file)
        try Data("{}".utf8).write(to: side)
        try db.upsert(MediaRecord(file: file, kind: .photo, digest: try Hashing.sha256(of: file), size: 1), featurePrint: nil)
        let result = try LibraryActions.moveFiles(paths: [file.path], to: folder, db: db)
        let receipt = result.moves[0]
        let log = result.log!
        let line = try Data(contentsOf: log).split(separator: 0x0A).first!
        try Data(line).write(to: log)
        try FileManager.default.moveItem(atPath: receipt.sidecarTo!, toPath: side.path)
        let ready = try LibraryActions.manifest(log: log, db: db)
        check(ready.ready.count == 1 && ready.ready.first?.sidecarTo == nil && ready.trashable.isEmpty)
        try Data("[]".utf8).write(to: side)
        check(try LibraryActions.manifest(log: log, db: db).issues.count == 1)
        try Data("{}".utf8).write(to: side)
        check(try LibraryActions.undoMoves(log: log, db: db).restored == 1)
        check(try Data(contentsOf: side) == Data("{}".utf8))
        check(try Data(contentsOf: file) == Data([1]))
    }

    try withScratchFolder { root in
        // Re-check descendant protections when a folder has been indexed both as a unit and individually.
        let db = try Database(url: root.appendingPathComponent("library.sqlite"))
        let folder = root.appendingPathComponent("album")
        let file = folder.appendingPathComponent("inside.jpg")
        let destination = root.appendingPathComponent("aside")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data([1]).write(to: file)
        var unit = MediaRecord(file: folder, kind: .other, digest: "unit:album", size: 1)
        unit.unit = "package"
        try db.upsert(unit, featurePrint: nil)
        var item = MediaRecord(file: file, kind: .photo, digest: try Hashing.sha256(of: file), size: 1)
        item.userVerdict = .keep
        try db.upsert(item, featurePrint: nil)
        check(try LibraryActions.partition([folder.path], db: db, destination: destination).skipped.count == 1)
        item.userVerdict = nil
        item.sensitive = true
        try db.upsert(item, featurePrint: nil)
        check(try LibraryActions.partition([folder.path], db: db, destination: destination).protected == [folder.path])
        let result = try LibraryActions.moveFiles(paths: [folder.path], to: destination, db: db, includeProtected: true)
        check(result.moves.count == 1)
        let batch = try LibraryActions.manifest(log: result.log!, db: db)
        check(batch.ready.count == 1 && batch.trashable.isEmpty)
        check(try LibraryActions.undoMoves(log: result.log!, db: db).restored == 1)
    }

    try withScratchFolder { root in
        // A verified duplicate can become the only copy after its original is edited.
        let db = try Database(url: root.appendingPathComponent("library.sqlite"))
        let original = root.appendingPathComponent("original.jpg"), copy = root.appendingPathComponent("copy.jpg")
        for url in [original, copy] {
            try Data([2]).write(to: url)
            var item = MediaRecord(file: url, kind: .photo, digest: try Hashing.sha256(of: url), size: 1)
            if url == copy { item.exactDuplicateOf = original.path }
            try db.upsert(item, featurePrint: nil)
        }
        let result = try LibraryActions.moveFiles(paths: [copy.path], to: root.appendingPathComponent("aside"), db: db)
        check(try LibraryActions.manifest(log: result.log!, db: db).trashable.count == 1)
        try Data([3]).write(to: original)
        let batch = try LibraryActions.manifest(log: result.log!, db: db)
        check(batch.ready.count == 1 && batch.trashable.isEmpty)
    }
}

func restoreLibraryChecks() throws {
    try withScratchFolder { root in
        let url = root.appendingPathComponent("current.sqlite")
        let photo = root.appendingPathComponent("choice.jpg")
        var db: Database? = try Database(url: url)
        var item = MediaRecord(file: photo, kind: .photo, digest: "choice", size: 1)
        item.userVerdict = .keep
        try db!.upsert(item, featurePrint: nil)
        let copy = try db!.backup(reason: "test")
        item.userVerdict = .review
        try db!.upsert(item, featurePrint: nil)
        check((try? LibraryRecovery.restore(copy, to: url)) == nil)
        db = nil
        do {
            let reader = try Database(readOnly: url)
            withExtendedLifetime(reader) { check((try? LibraryRecovery.restore(copy, to: url)) == nil) }
        }
        let bad = root.appendingPathComponent("invalid.sqlite")
        try Data("incomplete".utf8).write(to: bad)
        check((try? LibraryRecovery.restore(bad, to: url)) == nil)
        let rollback = try LibraryRecovery.restore(copy, to: url)
        check(try Database(url: url).record(path: photo.path)?.userVerdict == .keep)
        check(try Database(url: rollback, cache: false).record(path: photo.path)?.userVerdict == .review)
    }
}
