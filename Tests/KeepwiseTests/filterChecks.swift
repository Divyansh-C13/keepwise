import Foundation
import KeepwiseCore

func filterChecks() throws {
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("db"))
        var f = SearchFilters()
        f.person = "Sam"; f.kind = .photo; f.place = "O'Hare"; f.verdict = .keep
        f.from = Date(); f.through = Date()
        let sql = """
        WITH sample(people,people_suggested,kind,place,verdict,best_date) AS (VALUES
        ('Ann, Sam',NULL,'photo','O''Hare','keep',strftime('%Y-%m-%dT%H:%M:%SZ','now')),
        (NULL,'Sam','photo','O''Hare','keep',strftime('%Y-%m-%dT%H:%M:%SZ','now')),
        ('Sammy',NULL,'photo','O''Hare','keep',strftime('%Y-%m-%dT%H:%M:%SZ','now')))
        SELECT * FROM sample WHERE
        """ + " " + f.conditions.map(\.0).joined(separator: " AND ")
        try check(db.query(sql, f.conditions.map(\.1)).count == 2)
    }
}
