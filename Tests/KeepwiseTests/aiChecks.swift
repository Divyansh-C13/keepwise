import Foundation
import KeepwiseCore

func aiChecks() throws {
    var r = MediaRecord(file: URL(fileURLWithPath: "/a.jpg"), kind: .photo, digest: "abc", size: 123)
    check(AIPipeline.eligibleForCheck(r, recheck: false))
    r.exactDuplicateOf = "/b.jpg"
    check(!AIPipeline.eligibleForCheck(r, recheck: false))
    check(AIPipeline.eligibleForCheck(r, recheck: true))
    r.sensitive = true
    check(!AIPipeline.eligibleForCheck(r, recheck: true))
    r.sensitive = nil
    r.missing = true
    check(!AIPipeline.eligibleForCheck(r, recheck: true))
}

/// Fill-descriptions mode keeps the earlier decision and verdict and only adds the description.
func fillDescriptionChecks() throws {
    var old = AIResult()
    old.verdict = .junk
    var dec = DecisionSummary(); dec.keep = 0.08
    old.decision = dec
    old.errors = ["description: Claude gave none", "other note"]
    old.provenance = ["decision: claude-haiku-5-5@claude"]
    var new = AIResult()
    new.verdict = .keep
    var dec2 = DecisionSummary(); dec2.keep = 0.9
    new.decision = dec2
    new.provenance = ["decision: claude-haiku-5-5@claude", "description: claude-haiku-5-5@claude"]
    let d = try JSONDecoder().decode(DescriptionResult.self, from: Data(#"{"title":"Blank sky"}"#.utf8))
    let out = AIPipeline.fillingDescription(old, from: new, description: d)
    check(out.verdict == .junk)
    check(out.decision?.keep == 0.08)
    check(out.description?.title == "Blank sky")
    check(out.errors == ["other note"])
    check(out.provenance == ["decision: claude-haiku-5-5@claude", "description: claude-haiku-5-5@claude"])
}

/// AI notes (rate limits, retries) never make the scanner re-read a file; real read problems still do.
func aiNoteRetryChecks() {
    check(!LocalPipeline.needsRetry(sha: "abc", unit: nil, errors: ["ai: decision: rate limited retry in 1s: Grammar compilation"]))
    check(!LocalPipeline.needsRetry(sha: "abc", unit: nil, errors: ["could not decode image"]))
    check(LocalPipeline.needsRetry(sha: "abc", unit: nil, errors: ["could not read file"]))
    check(LocalPipeline.needsRetry(sha: "", unit: nil, errors: []))
    check(AIPipeline.clearingAINotes(["ai: decision: rate limited", "could not decode image"]) == ["could not decode image"])
}
