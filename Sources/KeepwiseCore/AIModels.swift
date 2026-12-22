import Foundation

public enum Verdict: String, Codable, Sendable, CaseIterable {
    case keep, review, junk, document, duplicate
    public var label: String {
        switch self {
        case .keep: "Keep"; case .review: "Review"; case .junk: "Junk"
        case .document: "Document"; case .duplicate: "Duplicate"
        }
    }
}

/// Answers from Gemini Decision 1 (calibrated probabilities, 0.01…0.99).
public struct DecisionSummary: Codable, Sendable {
    public var keep: Double?
    public var category: String?
    public var categoryProbabilities: [String: Double] = [:]
    public var forwarded: Double?
    public var screenshot: Double?
    public var importantDocument: Double?
    public var accidental: Double?
    public var peoplePresent: Double?
    /// 0 unusable … 4 excellent (probability-weighted).
    public var quality: Double?
    public var event: String?
    public var setting: String?
    public var inputTokens: Int?
    /// Files: made by or about the owner's family (vs generic downloaded material).
    public var personal: Double?
    /// Files: expired or no longer useful (old tickets, OTPs, one-off notices).
    public var outdated: Double?
    public init() {}
}

/// Free-text description written by Gemma / Gemini.
public struct DescriptionResult: Codable, Sendable {
    public var title: String?
    public var description: String?
    public var scene: String?
    public var setting: String?
    public var event: String?
    public var peopleCount: Int?
    public var people: [String]?
    public var objects: [String]?
    public var visibleText: String?
    public var locationGuess: String?
    public var timeOfDay: String?
    public var mood: String?
    public var tags: [String]?
    public var whyKeepOrNot: String?

    public init() {}

    /// Tolerant parse: models sometimes return numbers as strings, objects instead of strings, a string instead of a list.
    public static func lenient(_ data: Data) -> DescriptionResult? {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func str(_ k: String) -> String? {
            switch j[k] {
            case let s as String: return s.isEmpty ? nil : s
            case let n as NSNumber: return n.stringValue
            case let a as [Any]: return a.map { "\($0)" }.joined(separator: ", ")
            default: return nil
            }
        }
        func list(_ k: String) -> [String]? {
            switch j[k] {
            case let a as [Any]:
                return a.compactMap { e -> String? in
                    if let s = e as? String { return s }
                    if let d = e as? [String: Any] { return d.values.map { "\($0)" }.joined(separator: " ") }
                    return "\(e)"
                }
            case let s as String: return s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            default: return nil
            }
        }
        var d = DescriptionResult()
        d.title = str("title"); d.description = str("description"); d.scene = str("scene"); d.setting = str("setting")
        d.event = str("event"); d.visibleText = str("visible_text"); d.locationGuess = str("location_guess")
        d.timeOfDay = str("time_of_day"); d.mood = str("mood"); d.whyKeepOrNot = str("why_keep_or_not")
        d.people = list("people"); d.objects = list("objects"); d.tags = list("tags")
        if let n = j["people_count"] as? Int { d.peopleCount = n } else if let s = str("people_count") { d.peopleCount = Int(s.filter(\.isNumber)) }
        if d.locationGuess?.lowercased() == "null" { d.locationGuess = nil }
        return (d.title ?? d.description) == nil ? nil : d
    }

    enum CodingKeys: String, CodingKey {
        case title, description, scene, setting, event, people, objects, mood, tags
        case peopleCount = "people_count", visibleText = "visible_text", locationGuess = "location_guess"
        case timeOfDay = "time_of_day", whyKeepOrNot = "why_keep_or_not"
    }
}

extension MediaRecord {
    /// The same rule as `ScoreSQL.keepRest`, checked again when each file is saved.
    package var isUndecided: Bool {
        userVerdict == nil && (effectiveVerdict == nil || effectiveVerdict == .review) && movedTo == nil && missing != true
    }

    /// Manual choice beats AI; exact duplicates are always "duplicate"; nil until analysed.
    public var effectiveVerdict: Verdict? {
        if let u = userVerdict { return u }
        // Private outranks the AI: a secret is never "not needed" because a model said so.
        if sensitive == true, unit == nil { return autoVerdict ?? .keep }
        // A copy is "duplicate" unless it is sensitive, protected or a folder unit: those keep their own verdict.
        if exactDuplicateOf != nil, sensitive != true, protectedBy?.isEmpty ?? true, unit == nil { return .duplicate }
        if let d = ai?.decision, d.keep != nil || d.category != nil { return ai?.verdict ?? autoVerdict }
        return autoVerdict ?? ai?.verdict
    }

    /// Everything we know about the file as one searchable blob.
    public var searchText: String {
        var parts: [String] = [filename, (folder as NSString).lastPathComponent]
        if let p = place { parts.append(p.formatted) }
        if let c = camera.make { parts.append(c) }
        if let c = camera.model { parts.append(c) }
        parts += takeout?.people ?? []
        parts += recognizedPeople ?? []
        parts += userPeople ?? []
        parts += userTags ?? []
        parts += origin?.finderTags ?? []
        if let note = userNote, !note.isEmpty { parts.append(note) }
        if let p = folderPurpose { parts.append(p.title) }
        if let about = folderAbout { parts.append(about) }
        if let doc = docClass { parts.append(doc.replacingOccurrences(of: "_", with: " ")) }
        if let d = takeout?.description { parts.append(d) }
        if let d = ai?.description {
            parts += [d.title, d.description, d.scene, d.event, d.setting, d.locationGuess, d.mood, d.visibleText].compactMap { $0 }
            parts += (d.tags ?? []) + (d.objects ?? []) + (d.people ?? [])
        }
        if let c = ai?.decision?.category { parts.append(c.replacingOccurrences(of: "_", with: " ")) }
        if let e = ai?.decision?.event { parts.append(e) }
        if let v = effectiveVerdict { parts.append(v.rawValue) }
        parts += vision.labels.prefix(6).map { $0.label.replacingOccurrences(of: "_", with: " ") }
        if !vision.text.isEmpty { parts.append(String(vision.text.prefix(1500))) }
        if heuristics?.whatsapp.score ?? 0 >= 0.5 { parts.append("whatsapp") }
        if heuristics?.screenshot.score ?? 0 >= 0.5 { parts.append("screenshot") }
        if let c = content {
            parts += [c.title, c.author, c.artist, c.album, c.app].compactMap { $0 }
            if let e = c.excerpt { parts.append(String(e.prefix(1500))) }
            parts += c.entryNames ?? []
        }
        parts.append(kind.rawValue)
        if !kind.isVisualMedia { parts.append(ext) }
        return parts.joined(separator: " ")
    }
}

public struct AIResult: Codable, Sendable {
    public var decision: DecisionSummary?
    public var description: DescriptionResult?
    public var verdict: Verdict = .review
    public var verdictReasons: [String] = []
    /// Which model/account produced each part, e.g. "decision: gemini-decision-1@acct1".
    public var provenance: [String] = []
    public var tokens = 0
    public var errors: [String] = []
    public var analyzedAt = Date()
    public var hasEmbedding = false
    public init() {}
}
