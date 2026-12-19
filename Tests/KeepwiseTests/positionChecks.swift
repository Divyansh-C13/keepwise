import Foundation
import KeepwiseCore

func positionChecks() throws {
    var cursor: Int? = nil
    for expected in [0, 1, 2, 3, 3] {
        cursor = ReviewPosition.step(current: cursor, delta: 1, count: 4)
        check(cursor == expected)
    }
    check(ReviewPosition.step(current: cursor, delta: -1, count: 4) == 2)
    let paths = (0...20000).map(String.init)
    check(ReviewPosition.start(paths, saved: "20000") == 20000)
    check(ReviewPosition.start(paths, saved: "gone") == 0)
    check(ReviewPosition.start(paths.reversed(), saved: "0") == 20000)

    var trail = ReviewTrail()
    trail.record(index: 7, path: "a", digest: "sha-a", previous: .document, choice: .keep)
    trail.record(index: 8, path: "b", digest: "sha-b", previous: nil, choice: .review)
    trail.record(index: 7, path: "a", digest: "sha-a", previous: .keep, choice: .junk)
    check(trail.choices == ["a": .junk, "b": .review])
    check(trail.last?.previous == .keep && trail.last?.index == 7)
    trail.undo()
    check(trail.choices == ["a": .keep, "b": .review])
    trail.undo()
    check(trail.choices == ["a": .keep] && trail.last?.previous == .document)
    trail.undo()
    check(trail.choices.isEmpty && trail.last == nil)

    var local = MediaRecord(file: URL(fileURLWithPath: "/sample.jpg"), kind: .photo, digest: "a", size: 2)
    check(local.reviewSource == "No suggestion yet")
    local.autoVerdict = .review
    check(local.reviewSource == "Suggested on this Mac")
    var ai = AIResult()
    ai.decision = DecisionSummary()
    ai.decision?.keep = 0.9
    ai.verdict = .keep
    local.ai = ai
    check(local.reviewSource == "AI-assisted suggestion")
    local.exactDuplicateOf = "/original.jpg"
    check(local.reviewSource == "Copy found on this Mac")
    local.userVerdict = .keep
    check(local.reviewSource == "Your choice")
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("library.sqlite"))
        var r = MediaRecord(file: root.appendingPathComponent("picture.jpg"), kind: .photo, digest: "first", size: 3)
        try db.upsert(r, featurePrint: nil)
        func apply(_ expected: Verdict?, _ choice: Verdict?, together: Bool = false) throws -> Bool {
            try db.saveReviewedChoice(path: r.path, digest: "first", expected: expected, choice: choice, together: together)
        }
        try check(!apply(nil, .junk, together: true))
        try check(apply(nil, .keep, together: true))
        try check(!apply(nil, .junk))
        try check(apply(.keep, nil, together: true))
        r.protectedBy = ["family"]
        try db.upsert(r, featurePrint: nil)
        try check(!apply(nil, .junk))
        r.sensitive = true
        try db.upsert(r, featurePrint: nil)
        try check(!apply(nil, .keep, together: true))
        r.sha256 = "changed"
        try db.upsert(r, featurePrint: nil)
        try check(!apply(nil, .keep))
        try check(db.recentChoices().count == 2)
    }
}
