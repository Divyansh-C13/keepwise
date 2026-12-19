import Foundation

/// Applies today's privacy rules to files already in the library, using only what it holds (name, stored excerpt,
/// photo text). Marks files private; deletes nothing. Free: no file reads, no AI.
public enum PrivacyCheck {
    public struct Found: Sendable { public var path: String; public var reason: String; public var analysed: Bool }

    public static func run(db: Database, apply: Bool) throws -> [Found] {
        var out: [Found] = []
        for var r in try db.allRecords(where: "(sensitive IS NULL OR sensitive=0)") {
            guard let reason = SecretScan.reason(for: r) else { continue }
            out.append(Found(path: r.path, reason: reason, analysed: r.ai != nil))
            if apply {
                r.sensitive = true
                var c = r.content ?? FileContent()
                c.sensitiveReason = reason
                r.content = c
                try db.upsert(r, featurePrint: nil)
            }
        }
        return out
    }
}
