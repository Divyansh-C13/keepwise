import Foundation
import KeepwiseCore

func newFileChecks() throws {
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("x.sqlite"))
        var old = MediaRecord(file: root.appendingPathComponent("a"), kind: .photo, digest: "a", size: 3)
        try db.upsert(old, featurePrint: nil)
        try db.markFolderReviewed(old.folder)
        old.scannedAt = Date().addingTimeInterval(1)
        try db.upsert(old, featurePrint: nil)
        var fresh = MediaRecord(file: root.appendingPathComponent("b"), kind: .photo, digest: "b", size: 4)
        fresh.scannedAt = old.scannedAt
        try db.upsert(fresh, featurePrint: nil)
        try check(db.folderStats().first?.newSinceReview == 1)
        fresh.missing = true
        try db.upsert(fresh, featurePrint: nil)
        try check(db.folderStats().first?.newSinceReview == 0)
    }
}
