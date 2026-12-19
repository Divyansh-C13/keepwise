import Foundation
import KeepwiseCore

func searchChecks() throws {
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("test.sqlite"))
        try db.exec("""
            WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<5001)
            INSERT INTO media_fts(rowid,body) SELECT i, iif(i=5001,'cake video','cake cake') FROM n;
            CREATE TEMP VIEW media AS SELECT rowid AS rowid, iif(rowid=5001,'video','photo') AS kind FROM media_fts;
            """)
        let args = [Database.searchExpression("cake")!]
        let hits = try db.query("SELECT rowid FROM media WHERE kind='video' AND " + Database.searchPredicate, args)
        check(hits.count == 1 && hits.first?["rowid"] as? Int64 == 5001)
        check(Database.searchExpression(" -- ") == nil)
    }
}
