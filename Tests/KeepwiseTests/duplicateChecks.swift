import Foundation
import KeepwiseCore

func duplicateChecks() throws {
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("test.sqlite"))
        var data = Data(repeating: 1, count: 12 << 20)
        var rows: [MediaRecord] = []
        for name in ["a", "b", "c"] {
            let file = root.appendingPathComponent(name)
            if name == "b" { data[6 << 20] = 2 }
            try data.write(to: file)
            let r = MediaRecord(file: file, kind: .photo, digest: try Hashing.sha256(of: file), size: Int64(data.count))
            try db.upsert(r, featurePrint: nil)
            rows.append(r)
        }
        check(rows[0].sha256 == rows[1].sha256)
        try check(DuplicateFinder.run(db: db).exactDuplicateFiles == 1)
        let b = rows[1].path, c = rows[2].path
        try check(db.record(path: c)?.exactDuplicateOf == b)
        try check(LibraryActions.partition([b, c], db: db, destination: nil).skipped.count == 1)
        let preview = try LibraryActions.partition([c], db: db, destination: nil)
        check(preview.targets(includeProtected: false) == [c] && preview.movableBytes == Int64(data.count))
        let skipped = try LibraryActions.partition([b, c], db: db, destination: nil)
        check(skipped.targets(includeProtected: true) == [b])
        var keep = try db.record(path: c)!
        keep.userVerdict = .keep
        try db.upsert(keep, featurePrint: nil)
        try check(LibraryActions.partition([c], db: db, destination: nil).movable.isEmpty)
        keep.userVerdict = nil
        try db.upsert(keep, featurePrint: nil)
        try Data([9]).write(to: URL(fileURLWithPath: b))
        try check(LibraryActions.partition([c], db: db, destination: nil).movable.isEmpty)
    }
}
