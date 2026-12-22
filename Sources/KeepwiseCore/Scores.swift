import Foundation

// Time / usefulness / relevance scoring. Pure, cheap, explainable functions over one record plus a
// library-wide `ScoreContext` that is precomputed with a handful of GROUP BY queries (never decodes records).
//
//   U  use            ACT-R base-level activation from use count, last use and age
//   F  folder heat    recent edits in the same folder tree (half-life 30 days)
//   C  current life   photo taken in one of the places you've been most in the last 12 months
//   R  relevance now  1 − (1−U)(1−0.8F)(1−0.7C)
//   V  value          irreplaceability by provenance (camera original … installer)
//   I  importance     people importance, paperwork class, personal content, protection
//   X  expiry         how far past its expiry date
//   J  junk evidence  noisy-OR of issues and Gemini's junk signals
//   keep = σ(z),  z = b + wV·V + wI·I + wR·R + wU·U − wJ·j(J) − wX·X + wAI·clip(logit(ai keep)) + learned prior
//                 j(J) = 0.6·ln(1/(1−J))/ln(1/0.4): equals J at 0, 0.6 and grows faster for decisive junk

/// Weights of the keep model. Hand-calibrated with `keepwise score-check`.
public struct ScoreWeights: Sendable {
    public var bias = -1.4
    public var value = 1.5
    public var importance = 2.5
    public var relevance = 1.0
    public var use = 0.25          // U also enters through R, so its direct weight is small
    public var junk = 2.5
    public var expiry = 2.0
    public var ai = 0.6            // Gemini's keep is already a probability; at 1.2 it swamped the file's own history
    public var aiClip = 3.0
    public init() {}
    public static let standard = ScoreWeights()
}

/// Library-wide aggregates the per-file scores need. Load once per `Rules.reapply`.
public struct ScoreContext: Sendable {
    public var now = Date()
    public var weights = ScoreWeights.standard
    /// Raw folder heat x (sum of edit weights, half of each child's passed up the tree).
    public var folderHeat: [String: Double] = [:]
    /// Review-queue group sizes keyed by `Scores.groupKey`.
    public var groupSizes: [String: Int] = [:]
    /// Cities of photos from the last 12 months → share of those photos.
    public var recentCities: [String: Double] = [:]
    /// Learned keep/junk counts from your own verdicts (see Learning).
    public var priors: [String: LearnedCount] = [:] { didSet { dominatedPriors = Learning.dominated(priors) } }
    var dominatedPriors: [String: String] = [:]
    public init() {}

    public static func load(db: Database) -> ScoreContext {
        var c = ScoreContext()
        Scores.ensureIndexes(db: db)
        let now = c.now.timeIntervalSince1970
        // Folder heat: edits in the last 182 days, one row per folder.
        if let rows = try? db.query(ScoreSQL.heat, [now, now - 182 * 86400]) {
            var own: [String: Double] = [:]
            for r in rows { if let f = r["folder"] as? String { own[f] = r["x"] as? Double ?? 0 } }
            var heat: [String: Double] = [:]
            for (f, x0) in own {
                // Downloading isn't working on something: new files in Downloads count for little.
                let x = Scores.isDownloadsPath(f) ? x0 * 0.3 : x0
                heat[f, default: 0] += x
                var p = f, share = x
                for _ in 0..<4 {
                    let parent = Scores.parentPath(p)
                    if parent == p || parent.isEmpty || parent == "/" { break }
                    share /= 2; p = parent
                    heat[p, default: 0] += share
                }
            }
            c.folderHeat = heat
        }
        if let rows = try? db.query(ScoreSQL.groups) {
            for r in rows {
                c.groupSizes[Scores.groupKey(folder: r["folder"] as? String ?? "", verdict: r["v"] as? String ?? "",
                                             cls: r["k"] as? String ?? "")] = Int(r["n"] as? Int64 ?? 0)
            }
        }
        let iso = ISO8601DateFormatter()
        if let rows = try? db.query(ScoreSQL.cities, [iso.string(from: c.now.addingTimeInterval(-365 * 86400))]) {
            let total = Double(rows.reduce(0) { $0 + ($1["n"] as? Int64 ?? 0) })
            if total >= 20 {
                for r in rows { if let city = r["city"] as? String { c.recentCities[city.lowercased()] = Double(r["n"] as? Int64 ?? 0) / total } }
            }
        }
        c.priors = Learning.loadPriors(db: db)
        return c
    }
}

public enum Scores {
    // MARK: entry point

    public static func compute(_ r: MediaRecord, context ctx: ScoreContext) -> FileScores? {
        compute(r, context: ctx, explain: nil)
    }

    /// Component values, for `score-check` and debugging.
    public struct Breakdown: Sendable {
        public var U = 0.0, F = 0.0, C = 0.0, R = 0.0, V = 0.0, I = 0.0, J = 0.0, X = 0.0
        public var aiTerm = 0.0, prior = 0.0, z = 0.0, groupSize = 1
        public var usageKnown = false
    }

    public static func breakdown(_ r: MediaRecord, context ctx: ScoreContext) -> (FileScores?, Breakdown) {
        var b = Breakdown()
        let s = compute(r, context: ctx, explain: &b)
        return (s, b)
    }

    static func compute(_ r: MediaRecord, context ctx: ScoreContext, explain: UnsafeMutablePointer<Breakdown>?) -> FileScores? {
        let w = ctx.weights, now = ctx.now
        var why: [(Double, String)] = []        // (signed contribution to z, phrase)
        let issues = r.issues
        let kinds = Set(issues.map(\.kind))
        let d = r.ai?.decision

        // U — use
        let (U, usageKnown, useWhy) = use(r, now: now)
        // F — folder heat
        let x = ctx.folderHeat[r.folder] ?? 0
        let F = 1 - exp(-x / 3)
        // C — current life (photos in the places you've been most this year)
        var C = 0.0, city: String?
        if r.kind.isVisualMedia, let loc = r.place?.locality, let share = ctx.recentCities[loc.lowercased()] {
            C = share >= 0.3 ? 0.6 : share >= 0.1 ? 0.3 : 0
            city = loc
        }
        let R = 1 - (1 - U) * (1 - 0.8 * F) * (1 - 0.7 * C)

        // V — irreplaceability by provenance
        let (V, vWhy) = value(r, kinds: kinds)
        // I — importance
        let (I, iWhy) = importance(r)
        // X — expiry
        var X = 0.0
        if let e = r.expires, e < now {
            X = min(1, max(0, now.timeIntervalSince(e) / 86400 / 30))
        }
        // J — junk evidence
        let (J, jWhy) = junk(r, kinds: kinds, issues: issues)

        var aiTerm = 0.0
        // The AI is asked about a family archive: that says nothing about project files, samples or filed papers.
        if let k = d?.keep, r.folderPurpose?.keepsEverything != true {
            let p = min(0.999, max(0.001, k))
            aiTerm = w.ai * min(w.aiClip, max(-w.aiClip, log(p / (1 - p))))
        }
        let (prior, priorWhy) = Learning.prior(for: r, priors: ctx.priors, dominated: ctx.dominatedPriors)

        // Junk evidence on a log scale: −ln(1−J)/ln(1/(1−0.6))·0.6 matches the linear wJ·J around J≈0.6 but lets
        // decisive evidence (empty file, temp file, meme: J ≥ 0.95) outweigh a hot folder or a "your own file" prior.
        let junkTerm = w.junk * 0.6 * log(1 / (1 - min(J, 0.98))) / log(1 / 0.4)
        let z = w.bias + w.value * V + w.importance * I + w.relevance * R + w.use * U
            - junkTerm - w.expiry * X + aiTerm + prior
        let keep = 1 / (1 + exp(-z))

        // Reasons: biggest contributions relative to an ordinary file.
        if let vWhy { why.append((w.value * (V - 0.4), vWhy)) }
        if let iWhy { why.append((w.importance * I, iWhy)) }
        // Parts of R scored on their own against an ordinary file (U 0.3), so each can be named.
        if let useWhy { why.append(((w.use + w.relevance) * (U - 0.3), useWhy)) }
        if F >= 0.4 { why.append((w.relevance * 0.8 * F * 0.7, "active folder (\(heatPhrase(x)))")) }
        if C > 0, let city { why.append((w.relevance * 0.7 * C * 0.7, "taken in \(city), where you are now")) }
        if let jWhy, !(X > 0 && jWhy == phrase(.outdated)) { why.append((-junkTerm, jWhy)) }
        if X > 0, let e = r.expires {
            why.append((-w.expiry * X, r.ticketDay.map { "trip was in \(monthYear($0))" } ?? "\(docName(r.docClass) ?? "document") expired \(monthYear(e))"))
        }
        if aiTerm != 0, let k = d?.keep { why.append((aiTerm * 0.8, "AI: \(Int((k * 100).rounded()))% worth keeping")) }
        if let priorWhy, abs(prior) >= 0.3 { why.append((prior, priorWhy)) }
        var reasons: [String] = []
        for (c, p) in why.sorted(by: { abs($0.0) > abs($1.0) }) where abs(c) >= 0.15 && reasons.count < 3 {
            // "installer" next to "installer (can be downloaded again)" says nothing new.
            if reasons.contains(where: { $0.lowercased().contains(p.lowercased()) || p.lowercased().contains($0.lowercased()) }) { continue }
            reasons.append(p)
        }
        if reasons.isEmpty, let top = why.max(by: { abs($0.0) < abs($1.0) }) { reasons = [top.1] }
        if !usageKnown, reasons.count < 2, !r.kind.isVisualMedia { reasons.append("usage unknown") }
        if r.sizeBytes >= 500_000_000 && reasons.count < 4 {
            reasons.append(ByteCountFormatter.string(fromByteCount: r.sizeBytes, countStyle: .file))
        }

        // Priority for the review queue: uncertain × big × part of a big similar group. Worked out for decided files
        // too: the list hides it while a choice stands, and taking the choice back puts the file where it was.
        let group = ctx.groupSizes[groupKey(r)] ?? 1
        var priority = 0.0
        if r.missing != true && r.movedTo == nil {
            let mb = Double(r.sizeBytes) / 1_048_576
            let raw = (1 - abs(2 * keep - 1)) * sqrt(max(mb, 0.05)) * (1 + log2(Double(max(1, group))))
            priority = raw / (raw + 10)        // monotone squash into 0…1 (ordering is what matters)
        }

        var s = FileScores()
        s.use = round4(U); s.relevance = round4(R); s.value = round4(V); s.importance = round4(I)
        s.expiry = round4(X); s.junk = round4(J); s.keep = round4(keep); s.priority = priority == 0 ? 0 : max(1e-6, round6(priority))
        s.reasons = reasons
        if let explain {
            explain.pointee = Breakdown(U: U, F: F, C: C, R: R, V: V, I: I, J: J, X: X, aiTerm: aiTerm, prior: prior,
                                        z: z, groupSize: group, usageKnown: usageKnown)
        }
        return s
    }

    /// Whether a recomputed score is worth writing back. Scores drift a little every day (recency), so
    /// `Rules.reapply` should skip the write unless keep moves ≥ 0.01, priority by ≥ 5 %, or the reasons change.
    public static func materiallyDifferent(_ a: FileScores?, _ b: FileScores?) -> Bool {
        guard let a, let b else { return (a == nil) != (b == nil) }
        if abs((a.keep ?? -1) - (b.keep ?? -1)) >= 0.01 || abs((a.relevance ?? -1) - (b.relevance ?? -1)) >= 0.02 { return true }
        let pa = a.priority ?? 0, pb = b.priority ?? 0
        if (pa == 0) != (pb == 0) || abs(pa - pb) > 0.05 * max(pa, pb) { return true }
        return a.reasons != b.reasons
    }

    // MARK: components

    /// ACT-R base-level activation (Petrov 2006 approximation, decay 0.5), ages in days.
    public static func activation(uses n: Double, sinceLast t1: Double, sinceFirst L: Double) -> Double {
        let dcy = 0.5
        let t = max(t1, 0.5)
        let l = max(L, t)
        var s = pow(t, -dcy)
        if n > 1 {
            if l - t < 1e-6 { s += (n - 1) * pow(t, -dcy) }
            else { s += (n - 1) * (pow(l, 1 - dcy) - pow(t, 1 - dcy)) / ((1 - dcy) * (l - t)) }
        }
        return log(max(s, 1e-12))
    }

    static func sigmoid(_ x: Double) -> Double { 1 / (1 + exp(-x)) }

    static func use(_ r: MediaRecord, now: Date) -> (Double, Bool, String?) {
        func days(_ d: Date) -> Double { max(0, now.timeIntervalSince(d) / 86400) }
        let o = r.origin
        if let last = o?.lastUsed {
            let n = Double(max(1, o?.useCount ?? 1))
            let t1 = days(last)
            let L = (o?.created ?? r.content?.created ?? o?.downloaded).map(days) ?? t1
            let U = sigmoid(activation(uses: n, sinceLast: t1, sinceFirst: L) + 1.5)
            let why: String
            if t1 < 2 { why = n >= 3 ? "opened \(Int(n)) times, last \(t1 < 1 ? "today" : "yesterday")" : "opened \(t1 < 1 ? "today" : "yesterday")" }
            else if t1 < 14 { why = "opened this \(t1 < 7 ? "week" : "fortnight")" + (n >= 3 ? " (\(Int(n)) times)" : "") }
            else if t1 > 365 { why = "not opened since \(year(last))" }
            else { why = "last opened \(monthYear(last))" }
            return (U, true, why)
        }
        if let o, (o.useCount ?? 0) == 0, let dl = o.downloaded ?? (o.quarantineAgent != nil ? r.fileModified : nil) {
            // Downloaded and never opened.
            let U = 0.5 * sigmoid(activation(uses: 1, sinceLast: days(dl), sinceFirst: days(dl)) + 1.5)
            return (U, true, "never opened (downloaded \(monthYear(dl)))")
        }
        // No usage data: a weak prior plus how recently the file was changed.
        let ref = r.fileModified ?? r.bestDate
        let U = 0.3 + 0.4 * (ref.map { exp(-M_LN2 * days($0) / 90) } ?? 0)
        return (U, false, nil)
    }

    static let buildUnits: Set<String> = ["build_output", "build", "node_modules", "venv", "cache", "deriveddata", "pods"]
    static let appUnits: Set<String> = ["app", "program_install", "installer"]

    static func value(_ r: MediaRecord, kinds: Set<IssueKind>) -> (Double, String?) {
        let d = r.ai?.decision
        var v: Double, why: String?
        let people = r.people
        let unit = r.unit?.lowercased()
        let agent = r.origin?.quarantineAgent?.lowercased()
        let wa = (r.heuristics?.whatsapp.score ?? 0) >= 0.5 || agent?.contains("whatsapp") == true
        let forward = kinds.contains(.forwarded) || kinds.contains(.promo) || kinds.contains(.meme)
            || (d?.forwarded ?? 0) >= 0.7 || ["meme_greeting", "forwarded_promo"].contains(d?.category ?? "")
        if let p = r.folderPurpose, p.keepsEverything {
            return (0.9, p == .papers ? "filed with your papers" : p == .project ? "part of your project" : "one of your samples")
        }
        let publicMedia = ["art_wallpaper", "product_shopping", "software_installer"].contains(d?.category ?? "")
        let downloaded = isDownload(r)
        if let unit, buildUnits.contains(unit) { v = 0.05; why = "build output (can be rebuilt)" }
        else if unit == "package", r.kind != .other { v = 0.8; why = "your document" }
        else if r.kind == .installer || unit.map(appUnits.contains) == true { v = 0.05; why = r.kind == .installer ? "installer (can be downloaded again)" : "installed app" }
        else if let unit, ["photoslibrary", "takeout"].contains(unit) { v = 0.9; why = "photo library" }
        else if let unit, ["project", "git"].contains(unit) { v = 0.8; why = "your own project" }
        else if unit == "ios_backup" { v = 0.7; why = "phone backup" }
        else if unit == "vm" { v = 0.3; why = "virtual machine" }
        else if forward { v = 0.15; why = wa ? "WhatsApp forward" : "forwarded / promotional" }
        else if publicMedia { v = 0.05; why = "stock or public image" }
        else if r.heuristics?.cameraOriginal == true {
            v = 0.9
            why = r.kind == .video ? "camera video" : "camera original"
            if !people.isEmpty { why! += " with " + people.prefix(2).joined(separator: ", ") }
        }
        else if wa { v = 0.5; why = r.kind.isVisualMedia ? "WhatsApp \(r.kind == .video ? "video" : "photo"), personal" : "from WhatsApp" }
        else if downloaded {
            v = 0.25
            if let host = r.origin?.whereFrom?.compactMap({ URL(string: $0)?.host }).first {
                why = "downloaded from \(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)"
            } else { why = "downloaded" }
        }
        else if r.content?.scanned == true || (r.docClass != nil && !r.kind.isVisualMedia) || r.heuristics?.documentLikely == true {
            v = 0.8; why = r.content?.scanned == true ? "your scan" : "your document"
        }
        else if [.document, .spreadsheet, .presentation, .text].contains(r.kind) { v = 0.8; why = "your own \(kindWord(r.kind))" }
        else if (r.heuristics?.screenshot.score ?? 0) >= 0.5 { v = 0.3; why = nil }
        else { v = 0.4; why = nil }
        if r.exactDuplicateOf != nil { v *= 0.3; why = "exact copy of another file" }
        else if let n = r.newerVersion { v *= 0.3; why = "older version of \((n as NSString).lastPathComponent)" }
        return (v, why)
    }

    /// Paperwork class → how bad losing it would be.
    public static func docPrior(_ cls: String) -> Double? {
        switch cls.lowercased() {
        case "aadhaar", "pan", "passport", "voter_id", "driving_licence", "driving_license", "birth_certificate",
             "marriage_certificate", "death_certificate", "property", "property_legal", "legal", "will", "rent_agreement",
             "id_personal", "vehicle", "sale_deed", "land_record": return 1.0
        case "degree", "marksheet", "certificate", "education_career": return 0.95
        case "medical": return 0.9
        case "itr", "form16", "bank_statement", "salary_slip", "gst_invoice", "tax", "investment", "loan", "financial_tax": return 0.85
        case "insurance": return 0.7
        case "utility_bill", "bill", "invoice", "receipt", "bills_receipts", "warranty": return 0.4
        case "ticket", "travel_tickets", "boarding_pass", "booking": return 0.3
        case "otp": return 0.05
        default: return nil
        }
    }

    static func importance(_ r: MediaRecord) -> (Double, String?) {
        let d = r.ai?.decision
        var cands: [(Double, String?)] = []
        if let imp = r.importance, imp > 0 {
            let ppl = r.people.prefix(3).joined(separator: ", ")
            cands.append((imp, ppl.isEmpty ? "people who matter to you" : "photo of \(ppl)"))
        }
        if let cls = r.docClass ?? (r.kind.isVisualMedia ? nil : d?.category), let p = docPrior(cls) {
            // A class recognised on this Mac without Gemini's opinion counts as fairly sure (0.85).
            let v = p * max(0.6, d?.importantDocument ?? 0.85)
            cands.append((v, "\(docName(cls) ?? cls) document"))
        } else if let idoc = d?.importantDocument, idoc >= 0.6 {
            cands.append((0.7 * idoc, "important document"))
        }
        if let p = d?.personal { cands.append((0.6 * p, r.kind.isVisualMedia ? "personal to your family" : "personal (about you or your family)")) }
        if r.sensitive == true { cands.append((0.8, "private / sensitive file")) }
        if let by = r.protectedBy, !by.isEmpty { cands.append((1.0, "protected (\(by.prefix(2).joined(separator: ", ")))")) }
        guard let best = cands.max(by: { $0.0 < $1.0 }) else { return (0, nil) }
        return (min(1, best.0), best.0 >= 0.3 ? best.1 : nil)
    }

    static let issueWeight: [IssueKind: Double] = [
        .blurry: 0.6, .dark: 0.6, .washedOut: 0.3, .tiny: 0.3, .whatsapp: 0.1, .forwarded: 0.8, .screenshot: 0.45,
        .screenRecording: 0.45, .meme: 0.9, .accidental: 0.9, .duplicate: 0.3, .similar: 0.35, .largeVideo: 0,
        .strangers: 0.2, .empty: 0.95, .temporary: 0.9, .installer: 0.7, .olderVersion: 0.5, .largeFile: 0,
        .outdated: 0.6, .promo: 0.85,
    ]
    static let clutterNames: Set<String> = [".ds_store", "thumbs.db", "desktop.ini", ".localized", "icon\r"]

    static func junk(_ r: MediaRecord, kinds: Set<IssueKind>, issues: [Issue]) -> (Double, String?) {
        var terms: [(Double, String)] = []
        for i in issues { if let w = issueWeight[i.kind], w > 0 { terms.append((w, phrase(i.kind))) } }
        if let u = r.unit?.lowercased(), buildUnits.contains(u) { terms.append((0.8, "build output")) }
        if clutterNames.contains(r.filename.lowercased()) || ["log", "cache"].contains(r.ext.lowercased()) {
            terms.append((0.9, "system clutter"))
        }
        if let d = r.ai?.decision {
            if !kinds.contains(.forwarded) && !kinds.contains(.promo) && !kinds.contains(.meme), let f = d.forwarded, f > 0.2 {
                terms.append((0.6 * f, "looks forwarded"))
            }
            if !kinds.contains(.outdated), let o = d.outdated, o > 0.2 { terms.append((0.5 * o, "probably out of date")) }
            if !kinds.contains(.accidental), let a = d.accidental, a > 0.2 { terms.append((0.7 * a, "looks accidental")) }
        }
        guard !terms.isEmpty else { return (0, nil) }
        let J = 1 - terms.reduce(1.0) { $0 * (1 - $1.0) }
        return (J, terms.max(by: { $0.0 < $1.0 })!.1)
    }

    static func phrase(_ k: IssueKind) -> String {
        switch k {
        case .forwarded: "forwarded, not personal"
        case .meme: "meme or greeting"
        case .promo: "forward, ad or spam"
        case .whatsapp: "from WhatsApp"
        default: k.title.lowercased()
        }
    }

    // MARK: helpers

    public static func groupKey(folder: String, verdict: String, cls: String) -> String { folder + "\u{1}" + verdict + "\u{1}" + cls }
    public static func groupKey(_ r: MediaRecord) -> String {
        groupKey(folder: r.folder, verdict: r.effectiveVerdict?.rawValue ?? "", cls: r.docClass ?? r.ai?.decision?.category ?? "")
    }

    /// "/a/b/c" → "/a/b" ("/a" → "/"). Much cheaper than NSString.deletingLastPathComponent in hot loops.
    public static func parentPath(_ p: String) -> String {
        var u = Substring(p)
        while u.count > 1, u.hasSuffix("/") { u = u.dropLast() }
        guard let i = u.lastIndex(of: "/") else { return "" }
        return i == u.startIndex ? "/" : String(u[..<i])
    }

    static func isDownloadsPath(_ p: String) -> Bool { p.contains("/Downloads/") || p.hasSuffix("/Downloads") }

    private static let personalTransferAgents: [String] = ["whatsapp", "airdrop", "sharingd", "mail", "messages", "imessage", "notes", "preview"]

    /// Came from the internet: a browser quarantine agent, a download URL, or the Downloads folder.
    public static func isDownload(_ r: MediaRecord) -> Bool {
        if let a = r.origin?.quarantineAgent?.lowercased(), !personalTransferAgents.contains(where: { a.contains($0) }) { return true }
        if let w = r.origin?.whereFrom, w.contains(where: { $0.hasPrefix("http") }) { return true }
        if r.origin?.downloaded != nil { return true }
        return isDownloadsPath(r.folder)
    }

    static func docName(_ cls: String?) -> String? {
        guard let c = cls?.lowercased() else { return nil }
        let names = ["aadhaar": "Aadhaar", "pan": "PAN card", "passport": "passport", "itr": "ITR", "form16": "Form 16",
                     "bank_statement": "bank statement", "salary_slip": "salary slip", "gst_invoice": "GST invoice",
                     "utility_bill": "utility bill", "rent_agreement": "rent agreement", "travel_tickets": "travel",
                     "id_personal": "ID", "financial_tax": "finance / tax", "property_legal": "property / legal",
                     "education_career": "education", "bills_receipts": "bill / receipt", "otp": "OTP"]
        return names[c] ?? c.replacingOccurrences(of: "_", with: " ")
    }

    static func kindWord(_ k: MediaKind) -> String {
        switch k { case .spreadsheet: "spreadsheet"; case .presentation: "presentation"; case .text: "text file"; default: "document" }
    }

    static func heatPhrase(_ x: Double) -> String {
        x >= 6 ? "edited this week" : x >= 2 ? "edited this month" : "edited recently"
    }

    private static let monthLock = NSLock()
    static let monthFmt: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "MMM yyyy"; return f }()
    static func monthYear(_ d: Date) -> String { monthLock.lock(); defer { monthLock.unlock() }; return monthFmt.string(from: d) }
    static func year(_ d: Date) -> String { String(Calendar(identifier: .gregorian).component(.year, from: d)) }
    static func round4(_ x: Double) -> Double { (x * 10_000).rounded() / 10_000 }
    static func round6(_ x: Double) -> Double { (x * 1_000_000).rounded() / 1_000_000 }

    // MARK: indexes

    /// Small indexes for ScoreContext and the ranking commands (the grouped passes use `listing`). Idempotent and
    /// cheap after the first run.
    public static func ensureIndexes(db: Database) {
        try? db.exec("""
        CREATE INDEX IF NOT EXISTS media_place_date ON media(best_date, place) WHERE place IS NOT NULL;
        CREATE INDEX IF NOT EXISTS media_clear ON media(verdict, keep_p, protected, sensitive, missing, moved_to, size_bytes, issues);
        CREATE INDEX IF NOT EXISTS media_keep ON media(keep_p);
        CREATE INDEX IF NOT EXISTS media_relevance ON media(relevance);
        """)
    }
}

/// Every query the scoring layer and its CLI commands run, in one place so `keepwise score-plan` can
/// EXPLAIN QUERY PLAN them (none should need a full table scan of `media`).
public enum ScoreSQL {
    public static let cleanupEligibility = "keep_p >= 0 AND keep_p < 0.05 AND protected IS NULL AND sensitive IS NULL AND missing IS NULL AND moved_to IS NULL"

    /// Most rows are live, so the (missing, moved_to) index is useless here; unary + keeps the planner off it.
    public static let live = "+missing IS NULL AND +moved_to IS NULL"
    /// Files "Export Kept Photos" may copy out: in-place photos and videos only. Never private/sensitive files
    /// (ID scans, keys, medical), non-photo files (documents, audio, keys) or folder units (a whole Photos library).
    public static let photoExport = "kind IN ('photo','video') AND +sensitive IS NULL AND +unit IS NULL AND \(live)"
    public static let familyReview = "kind='photo' AND sensitive IS NULL AND unit IS NULL AND user_verdict IS NULL AND \(live)"
    /// "To Review": files that need a decision, being the ones with no suggestion, an unsure one or a cleanup one.
    /// Exact copies have their own page, and a suggested Keep or Document needs nothing from anyone.
    public static let homeReview = "user_verdict IS NULL AND (verdict IS NULL OR verdict IN ('review','junk')) AND \(live)"
    /// What "Keep the rest" of a folder keeps: everything in To Review except what is suggested for cleanup.
    public static let keepRest = "user_verdict IS NULL AND (verdict IS NULL OR verdict='review') AND \(live)"
    /// Problems worth pointing out: not in a file you chose to keep, nor in one that is gone.
    public static let openIssue = "missing IS NULL AND moved_to IS NULL AND user_verdict IS NOT 'keep'"
    /// "Decide Later": looked at, put off, still in place.
    public static let postponed = "user_verdict='review' AND \(live)"
    /// Kept photos and videos left out of an export because they are private.
    public static let privatePhotoExport = "kind IN ('photo','video') AND +sensitive IS NOT NULL AND +unit IS NULL AND \(live)"
    /// Σ exp(−ln2·age/30) per folder, with the age taken at mid-week of 26 weekly buckets (SQLite may lack exp()).
    public static let heat = """
        SELECT folder, SUM(CASE CAST((? - mtime) / 604800 AS INTEGER) \(
            (0..<26).map { "WHEN \($0) THEN \(String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), exp(-M_LN2 * (Double($0) * 7 + 3.5) / 30)))" }.joined(separator: " "))
            ELSE 0 END) x FROM listing
        WHERE mtime > ? AND folder IS NOT NULL GROUP BY folder
        """
    public static let groups = """
        SELECT folder, COALESCE(verdict, '') v, COALESCE(doc_class, ai_category, '') k, COUNT(*) n FROM listing
        WHERE \(live) GROUP BY folder, v, k
        """
    /// Photos of the last 12 months by city (reads records, but only recent ones with a place, via the date index).
    public static let cities = """
        SELECT json_extract(record, '$.place.locality') city, COUNT(*) n FROM media
        WHERE best_date > ? AND place IS NOT NULL GROUP BY city
        """
    /// `by`: priority | relevance | keep | size.
    public static func rank(by: String, verdict: Bool, ascending: Bool = false) -> String {
        let col = ["relevance": "relevance", "keep": "keep_p", "size": "size_bytes"][by] ?? "priority"
        return """
        SELECT path, filename, size_bytes, verdict, keep_p, relevance, priority, record FROM media
        WHERE \(col) \(col == "priority" ? "> 0" : "IS NOT NULL") AND \(live)\(verdict ? " AND verdict = ?" : "")
        ORDER BY \(col) \(ascending ? "ASC" : "DESC") LIMIT ?
        """
    }
    public static let queue = """
        SELECT folder, COALESCE(verdict, '') v, COALESCE(doc_class, ai_category, '') k, COUNT(*) n,
               SUM(size_bytes) b, SUM(priority) p, AVG(keep_p) kp FROM listing
        WHERE priority > 0 AND \(live) GROUP BY folder, v, k ORDER BY p DESC LIMIT ?
        """
    public static let queueExamples = """
        SELECT filename, record FROM media
        WHERE folder = ? AND COALESCE(verdict, '') = ? AND COALESCE(doc_class, ai_category, '') = ? AND priority > 0 AND \(live)
        ORDER BY priority DESC LIMIT ?
        """
    public static let safeToClear = """
        SELECT path, issues, size_bytes FROM listing
        WHERE verdict = 'junk' AND keep_p < ? AND protected IS NULL AND sensitive IS NULL AND \(live)
        """
    public static let expiring = """
        SELECT path, filename, doc_class, expires, size_bytes, verdict FROM listing
        WHERE expires IS NOT NULL AND expires < ? AND \(live) ORDER BY expires
        """
    public static let bytesByVerdict = """
        SELECT COALESCE(verdict, 'not yet') v, COUNT(*) n, SUM(size_bytes) b FROM listing WHERE \(live) GROUP BY v ORDER BY b DESC
        """

    public static var all: [(String, String)] {
        [("context: folder heat", heat), ("context: group sizes", groups), ("context: recent cities", cities),
         ("rank --by priority", rank(by: "priority", verdict: false)), ("rank --by keep --verdict", rank(by: "keep", verdict: true)),
         ("rank --by relevance", rank(by: "relevance", verdict: false)), ("rank --by size", rank(by: "size", verdict: false)),
         ("queue", queue), ("queue examples", queueExamples), ("safe-to-clear", safeToClear), ("expiring", expiring),
         ("stats bytes per verdict", bytesByVerdict)] + Learning.plannedQueries
    }
}
