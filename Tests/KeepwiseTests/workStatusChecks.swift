import Foundation
import KeepwiseCore

/// Background progress files: written while working, marked finished, and a dead job counts as stopped.
func workStatusChecks() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ps-work-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = dir.appendingPathComponent("lib.sqlite")

    let w = WorkReporter(database: db, kind: "scan", title: "Scanning test", folder: "/x/test")
    w.progress(done: 3, total: 10, failed: 0, current: "a.jpg")
    w.progress(done: 4, total: 10, failed: 1, current: "b.jpg", lastError: "unreadable")
    var all = WorkStatus.readAll(database: db)
    check(all.count == 1 && all[0].finishedAt == nil && all[0].done == 4 && all[0].total == 10)
    check(all[0].log.contains { $0.contains("Problem with b.jpg: unreadable") })
    check(all[0].log.contains { $0.contains("Found 10 items") })
    w.finish("10 new")
    all = WorkStatus.readAll(database: db)
    check(all[0].finishedAt != nil && all[0].summary == "10 new")

    // A job whose process is gone without finishing reads as stopped.
    var dead = all[0]
    dead.id = "dead"; dead.pid = 999_999; dead.finishedAt = nil; dead.summary = nil
    let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
    try enc.encode(dead).write(to: WorkStatus.directory(for: db).appendingPathComponent("dead.json"))
    all = WorkStatus.readAll(database: db)
    check(all.count == 2 && all.allSatisfy { $0.finishedAt != nil })
    check(all.contains { $0.id == "dead" && $0.summary == "Stopped before it finished" })
}

/// Settings saved while Decision 1 was the default move to Decision 2, keeping the same limits.
func decisionModelUpgradeChecks() {
    var c = AppConfig()
    c.decisionModel = "gemini-decision-1"
    c.models = c.models.filter { $0.id != "gemini-decision-2" }
    c.upgradeDecisionModel()
    check(c.decisionModel == "gemini-decision-2")
    check(c.limit("gemini-decision-2")?.rpd == c.limit("gemini-decision-1")?.rpd)
    c.upgradeDecisionModel()
    check(c.models.filter { $0.id == "gemini-decision-2" }.count == 1)
    check(AppConfig().decisionModel == "gemini-decision-2")
}
