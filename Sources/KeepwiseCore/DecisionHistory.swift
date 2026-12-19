import Foundation

package struct DecisionChange: Identifiable, Sendable {
    package let id: Int64
    package let path: String
    package let digest: String
    package let previous: Verdict?
    package let choice: Verdict?
    package let changed: Date
    package let latest: Bool
}

extension Database {
    /// Called inside the same transaction as the new verdict.
    package func logChoice(_ before: MediaRecord, _ choice: Verdict?) throws {
        guard before.userVerdict != choice else { return }
        try run("INSERT INTO decision_history(path,digest,previous,choice,changed) VALUES(?,?,?,?,?)",
                [before.path, before.sha256, before.userVerdict?.rawValue, choice?.rawValue, Date().timeIntervalSince1970])
    }

    package func recentChoices() throws -> [DecisionChange] {
        try query("""
            SELECT h.*, NOT EXISTS (SELECT 1 FROM decision_history n WHERE n.path=h.path AND n.id>h.id) AS latest
            FROM decision_history h ORDER BY id DESC LIMIT 100
            """).compactMap { row in
                guard let id = row["id"] as? Int64, let path = row["path"] as? String,
                      let digest = row["digest"] as? String, let date = row["changed"] as? Double else { return nil }
                return DecisionChange(id: id, path: path, digest: digest,
                    previous: (row["previous"] as? String).flatMap(Verdict.init),
                    choice: (row["choice"] as? String).flatMap(Verdict.init),
                    changed: Date(timeIntervalSince1970: date), latest: row["latest"] as? Int64 == 1)
            }
    }

    package func undoChoice(_ change: DecisionChange) throws {
        var before: MediaRecord?
        try transaction {
            guard let r = try record(path: change.path), !change.digest.isEmpty, r.sha256 == change.digest,
                  r.userVerdict == change.choice, r.missing != true, r.movedTo == nil,
                  try query("SELECT MAX(id) AS latest FROM decision_history WHERE path=?", [change.path]).first?["latest"] as? Int64 == change.id
            else { throw DBError.sqlite("The file or decision has changed. Refresh the library and check its current verdict.") }
            before = r
            try logChoice(r, change.previous)
            var updated = r
            updated.userVerdict = change.previous
            try upsert(updated, featurePrint: nil)
        }
        if let before { Learning.record(db: self, record: before, verdict: change.previous) }
    }
}
