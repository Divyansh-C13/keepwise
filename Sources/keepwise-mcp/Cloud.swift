import Foundation
import CryptoKit
import KeepwiseCore

/// Only the serialized tool queue accesses these short-lived, single-use approvals.
/// Bind approval to the chosen rows and their indexed content, provider, settings and request options.
private var approvals: [String: (digest: SHA256.Digest, expiry: Date)] = [:]

private func remember(_ digest: SHA256.Digest, token: String) {
    let now = Date()
    approvals = approvals.filter { $0.value.expiry > now }
    if approvals.count >= 128, let oldest = approvals.min(by: { $0.value.expiry < $1.value.expiry }) {
        approvals.removeValue(forKey: oldest.key)
    }
    approvals[token] = (digest, now.addingTimeInterval(600))
}

private func consume(_ token: String, digest: SHA256.Digest) -> Bool {
    guard let approval = approvals.removeValue(forKey: token) else { return false }
    return approval.expiry > Date() && approval.digest == digest
}

/// Returns a preview or an approval error. A nil result means a matching confirmation was consumed.
func networkApproval(_ name: String, arguments: Object, config: AppConfig, summary: Object,
                     selection: [Object] = []) throws -> Object? {
    guard !config.localOnly else { return toolError("Local Only is enabled. No data was sent.") }
    try AppConfig.requireNetwork()
    let preview: Object = ["tool": name, "rows": selection,
                           "options": arguments.filter { !["confirm", "token"].contains($0.key) },
                           "settings": try JSONSerialization.jsonObject(with: JSONEncoder().encode(config))]
    guard JSONSerialization.isValidJSONObject(preview) else {
        return toolError("Could not serialize approval payload.")
    }
    let digest = SHA256.hash(data: try JSONSerialization.data(withJSONObject: preview, options: [.sortedKeys]))
    guard arguments["confirm"] as? Bool == true else {
        let token = UUID().uuidString
        remember(digest, token: token)
        var out = summary
        out["confirmation_required"] = true
        out["dry_run_token"] = token
        out["sent"] = 0
        return json(out)
    }
    guard let token = arguments["token"] as? String, consume(token, digest: digest) else {
        return toolError("Approval missing, expired or request changed. Preview \(name) again and ask for approval.")
    }
    try Task.checkCancellation()
    try AppConfig.requireNetwork()
    return nil
}

func analyze(_ args: Object, db: Database, progress: RequestProgress) async throws -> Object {
    let config = try savedConfig()
    guard !config.localOnly else { return toolError("Local Only is enabled. No files were sent.") }
    let force = args["force"] as? Bool ?? false
    let describe = args["describe"] as? Bool ?? true
    let requested = (args["paths"] as? [String])?.map(expand)
    let limit = args["limit"] as? Int ?? 50
    var filter = AIPipeline.eligibleSQL(recheck: force)
    var bindings: [Any?] = []
    if let requested {
        filter += " AND path IN (\(Array(repeating: "?", count: requested.count).joined(separator: ",")))"
        bindings = requested
    }
    let rows = try db.query("SELECT path, sha256, size_bytes, mtime FROM media WHERE \(filter) ORDER BY path LIMIT ?", bindings + [requested?.count ?? limit])
    let paths = rows.compactMap { $0["path"] as? String }
    let provider = config.aiProvider.rawValue
    if paths.isEmpty {
        return json(["confirmation_required": false, "eligible": 0, "sent": 0, "note": "No eligible files. Nothing sent."])
    }
    var preview: Object = ["provider": provider, "eligible": paths.count, "requested": requested?.count ?? limit,
                           "paths": paths, "force": force, "describe": describe,
                           "note": "No files sent. Ask for permission to send previews or text, filenames, dates, camera, places and tagged names. Visible details may be readable. Repeat the request with confirm=true and the token."]
    if config.aiProvider == .claude {
        preview["daily_budget_usd"] = config.claudeDailyBudget
        preview["paid"] = true
        preview["model"] = config.claudeModel
    } else {
        preview["model"] = config.decisionModel
        preview["description_models"] = config.describeChain
    }
    if let result = try networkApproval("analyze", arguments: args, config: config, summary: preview, selection: rows) {
        return result
    }
    // Check the current files before opening a cloud client, including a replacement at a known path.
    for row in rows {
        try Task.checkCancellation()
        guard let path = row["path"] as? String, let digest = row["sha256"] as? String,
              let record = try db.record(path: path), record.sha256 == digest,
              AIPipeline.eligibleForCheck(record, recheck: force) else {
            return toolError("Selection changed. Refresh your scan and preview again. No files sent.")
        }
        let url = URL(fileURLWithPath: path)
        guard !CloudPlaceholder.isDataless(url), Keepwise.canonicalPath(path) == path else {
            return toolError("A file moved or is offline. Refresh your scan before sending. No files sent.")
        }
        let current: String?
        if let unit = record.unit {
            current = UnitDetector.summarize(url, unit: unit, kind: record.kind).contentID
        } else if digest.hasPrefix("q:") {
            current = try? Hashing.sha256(of: url)
        } else {
            current = Hashing.fullSHA256(url)
        }
        guard current == digest else {
            return toolError("A file changed on disk. Refresh your scan before sending. No files sent.")
        }
    }
    try Task.checkCancellation()
    var options = AIPipeline.Options()
    options.paths = paths
    options.force = force
    options.describe = describe
    options.confirmedSelection = true
    let start = Date()
    let p = try await AIPipeline(db: db, config: config).run(options) { p in
        progress.report(p.done, p.total, "Checking files with \(provider)")
    }
    var out: Object = ["provider": provider, "processed": p.done, "of": p.total, "with_errors": p.failed,
                       "tokens": p.tokens, "cost_usd": p.usd, "seconds": Int(Date().timeIntervalSince(start))]
    if let e = p.lastError { out["last_error"] = e }
    if let s = p.stoppedReason { out["stopped"] = s }
    out["remaining_not_analysed"] = try db.query("SELECT COUNT(*) n FROM media WHERE \(AIPipeline.eligibleSQL(recheck: false))").first?["n"]
    return json(out)
}
