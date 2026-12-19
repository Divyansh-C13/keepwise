import Foundation
import KeepwiseCore

func comparisonChecks() throws {
    var a = MediaRecord(file: URL(fileURLWithPath: "/a"), kind: .photo, digest: "a", size: 2)
    var b = a
    a.vision.sharpness = 20
    b.vision.sharpness = 5
    check(DuplicateFinder.shotScore(a) > DuplicateFinder.shotScore(b))
    b.userVerdict = .keep
    check(DuplicateFinder.shotScore(b) > DuplicateFinder.shotScore(a))

    func photo(_ name: String) -> MediaRecord {
        MediaRecord(file: URL(fileURLWithPath: "/comparison/\(name).jpg"), kind: .photo, digest: name, size: 20)
    }
    let winner = photo("winner"), other = photo("other")
    var kept = photo("kept"), later = photo("later"), privateFile = photo("private")
    var protected = photo("protected"), missing = photo("missing"), moved = photo("moved")
    kept.userVerdict = .keep
    later.userVerdict = .review
    protected.protectedBy = ["family"]
    privateFile.sensitive = true
    missing.missing = true
    moved.movedTo = "/set-aside"
    let set = [winner, other, kept, later, protected, privateFile, missing, moved]
    let changes = ComparisonDecisions.changes(keeping: winner.path, in: set)
    check(changes == [winner.path: .keep, other.path: .junk])
    check(ComparisonDecisions.changes(keeping: kept.path, in: [kept, protected]).isEmpty)
    check(ComparisonDecisions.changes(keeping: missing.path, in: set).isEmpty)
    check(ComparisonDecisions.changes(keeping: "absent", in: set).isEmpty)
    check(winner.canReviewTogether && protected.canReviewTogether)
    check(!privateFile.canReviewTogether && !moved.canReviewTogether && !missing.canReviewTogether)
    check(!MediaRecord(file: URL(fileURLWithPath: "/memo"), kind: .document, digest: "memo", size: 12).canReviewTogether)
}
