import Foundation
import KeepwiseCore

func cleanupChecks() throws {
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("test.sqlite"))
        let sql = """
            WITH candidates(keep_p, protected, sensitive, missing, moved_to) AS (VALUES
              (NULL,NULL,NULL,NULL,NULL),(0.05,NULL,NULL,NULL,NULL),(0.01,1,NULL,NULL,NULL),
              (0.01,NULL,1,NULL,NULL),(0.01,NULL,NULL,1,NULL),(0.01,NULL,NULL,NULL,'x'),
              (0.04,NULL,NULL,NULL,NULL))
            SELECT keep_p FROM candidates WHERE
            """ + " " + ScoreSQL.cleanupEligibility
        let hits = try db.query(sql)
        check(hits.count == 1 && hits.first?["keep_p"] as? Double == 0.04)
    }
}
