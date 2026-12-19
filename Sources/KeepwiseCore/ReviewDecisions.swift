/// The source follows effectiveVerdict's precedence, including locally detected copies.
extension MediaRecord {
    package var reviewSource: String {
        if userVerdict != nil { return "Your choice" }
        if effectiveVerdict == .duplicate, exactDuplicateOf != nil { return "Copy found on this Mac" }
        if let decision = ai?.decision, decision.keep != nil || decision.category != nil {
            return "AI-assisted suggestion"
        }
        if autoVerdict != nil { return "Suggested on this Mac" }
        return effectiveVerdict == nil ? "No suggestion yet" : "Keepwise suggestion"
    }

    package var availableForReview: Bool { missing != true && movedTo == nil }

    package var canReviewTogether: Bool {
        availableForReview && kind == .photo && unit == nil && sensitive != true
    }

    package var canFlagForCleanup: Bool {
        availableForReview && unit == nil && sensitive != true && (protectedBy?.isEmpty ?? true)
    }
}

package enum ComparisonDecisions {
    /// Preserve all explicit choices except the one file the reviewer directly selects.
    package static func changes(keeping winner: String, in records: [MediaRecord]) -> [String: Verdict?] {
        guard let target = records.first(where: { $0.path == winner }), target.availableForReview else { return [:] }
        var result: [String: Verdict?] = [:]
        if target.userVerdict != .keep { result[winner] = .keep }
        for item in records where item.path != winner && item.canFlagForCleanup && item.userVerdict == nil {
            result[item.path] = .junk
        }
        return result
    }
}

/// Count a file once even when a reviewer goes back, changes a choice and undoes it.
package struct ReviewTrail {
    package struct Change {
        package let index: Int
        package let path: String
        package let digest: String
        package let choice: Verdict
        package let previous: Verdict?
        fileprivate let earlierInSession: Verdict?
    }

    package init() {}
    private var changes: [Change] = []
    package private(set) var choices: [String: Verdict] = [:]
    package var last: Change? { changes.last }

    package mutating func record(index: Int, path: String, digest: String, previous: Verdict?, choice: Verdict) {
        changes.append(Change(index: index, path: path, digest: digest, choice: choice, previous: previous, earlierInSession: choices[path]))
        choices[path] = choice
    }

    package mutating func undo() {
        guard let last = changes.popLast() else { return }
        choices[last.path] = last.earlierInSession
    }
}

extension Database {
    /// A scan or another client can change the row between displaying a photo and pressing a key.
    /// Check the decision and content in the same write transaction as the label and its history.
    package func saveReviewedChoice(path: String, digest: String, expected: Verdict?, choice: Verdict?,
                                    together: Bool) throws -> Bool {
        var before: MediaRecord?
        try transaction {
            guard var r = try record(path: path), r.sha256 == digest, r.userVerdict == expected,
                  r.availableForReview, choice != .junk || r.canFlagForCleanup else { return }
            if together {
                guard r.canReviewTogether, (expected == nil && choice == .keep) ||
                        (expected == .keep && choice == nil) else { return }
            }
            before = r
            try logChoice(r, choice)
            r.userVerdict = choice
            if choice != nil { r.scores?.priority = nil }
            try upsert(r, featurePrint: nil)
        }
        guard let before else { return false }
        Learning.record(db: self, record: before, verdict: choice)
        return true
    }
}
