import Foundation

/// Something about a photo that makes it less worth keeping. Shown as plain-English flags in the app.
public enum IssueKind: String, Codable, Sendable, CaseIterable {
    case blurry, dark, washedOut, tiny, whatsapp, forwarded, screenshot, screenRecording, meme, accidental
    case duplicate, similar, largeVideo, strangers
    case empty, temporary, installer, olderVersion, largeFile, outdated, promo

    public var title: String {
        switch self {
        case .blurry: "Blurry"
        case .dark: "Too dark"
        case .washedOut: "Washed out"
        case .tiny: "Very small image"
        case .whatsapp: "From WhatsApp"
        case .forwarded: "Forwarded, not personal"
        case .screenshot: "Screenshot"
        case .screenRecording: "Screen recording"
        case .meme: "Meme or greeting"
        case .accidental: "Accidental shot"
        case .duplicate: "Exact copy"
        case .similar: "Not the best shot"
        case .largeVideo: "Large video"
        case .strangers: "Only people you don't know"
        case .empty: "Empty file"
        case .temporary: "Temporary or leftover file"
        case .installer: "Installer"
        case .olderVersion: "Older version"
        case .largeFile: "Very large file"
        case .outdated: "Expired or out of date"
        case .promo: "Forwarded, ad or spam"
        }
    }
}

public struct Issue: Sendable, Hashable {
    public var kind: IssueKind
    public var detail: String
}

/// Quality thresholds, calibrated on the test library (sharpness is the Laplacian deviation of the sharpest tile).
public enum QualityRules {
    public static let blurrySharpness: Float = 10
    public static let softSharpness: Float = 15
    public static let tinyLongSide = 480
    public static let largeVideoBytes: Int64 = 300_000_000
    public static let largeFileBytes: Int64 = 500_000_000
    /// Office lock files, partial downloads and editor swap files. (Backups .bak/.old go to review, .chk is judged
    /// by its content, crash dumps and package-manager .lock files are handled elsewhere.)
    static let tempExtensions: Set<String> = ["tmp", "temp", "crdownload", "part", "partial", "download", "opdownload", "swp", "swo", "~"]
    static func isTemporary(_ name: String, ext: String) -> Bool {
        name.hasPrefix("~$") || (name.hasPrefix(".~lock.") && name.hasSuffix("#")) || name.hasSuffix("~") || tempExtensions.contains(ext)
            || name.lowercased().hasPrefix("unconfirmed ")
    }
}

extension MediaRecord {
    /// A video in a format macOS has no player for. Nothing is wrong with the file, and reading it again won't help.
    public var unplayableHere: Bool {
        kind == .video && ["mkv", "webm", "wmv", "asf", "flv", "f4v", "ogv", "rm", "rmvb", "divx"].contains(ext.lowercased())
            && errors.contains { $0.hasPrefix("could not read a video frame") }
    }

    /// A blank record with just these people, to ask "would a photo of them be protected?".
    public static func probe(people: [String]) -> MediaRecord {
        var r = MediaRecord(path: "", filename: "", folder: "", kind: .photo, ext: "", sha256: "", sizeBytes: 0)
        r.recognizedPeople = people
        return r
    }

    /// Names of people in this photo: Google Photos names + ones you added, minus ones you rejected.
    public var people: [String] {
        let rejected = Set((rejectedPeople ?? []).map { $0.lowercased() })
        var seen = Set<String>(), out: [String] = []
        for n in (recognizedPeople ?? ((takeout?.people ?? []) + (userPeople ?? []))) where !rejected.contains(n.lowercased()) {
            if seen.insert(n.lowercased()).inserted { out.append(n) }
        }
        return out
    }

    /// Face-match suggestions you haven't confirmed or rejected yet, best first.
    public var openSuggestions: [String] {
        let known = Set((people + (rejectedPeople ?? [])).map { $0.lowercased() })
        return (suggestedPeople ?? [:]).filter { !known.contains($0.key.lowercased()) }
            .sorted { $0.value > $1.value }.map(\.key)
    }

    public var isBlurry: Bool {
        guard kind == .photo, let s = vision.sharpness else { return false }
        if s >= QualityRules.blurrySharpness { return false }
        // A clear face rescues a soft photo (Apple face quality is high only for sharp, well-lit faces).
        if let fq = vision.faceQuality, fq >= 0.45 { return false }
        return vision.isUtility != true || s < QualityRules.blurrySharpness / 2
    }

    /// Everything that counts against keeping this file, in plain words.
    public var issues: [Issue] {
        var out: [Issue] = []
        let d = ai?.decision
        if isBlurry { out.append(Issue(kind: .blurry, detail: "Out of focus or shaken (sharpness \(Int((vision.sharpness ?? 0).rounded())))")) }
        // Night scenes and low-key portraits are dark on purpose: only flag near-black frames with no faces
        // that Gemini doesn't rate as a decent shot.
        if kind == .photo, let b = vision.brightness, b < 0.09, (vision.darkShare ?? 0) > 0.7, vision.faceCount == 0,
           (d?.quality ?? 0) < 1.8 {
            out.append(Issue(kind: .dark, detail: "Mostly black (\(Int(((vision.darkShare ?? 0) * 100).rounded()))% of pixels)"))
        }
        if kind == .photo, (vision.brightShare ?? 0) > 0.6, vision.isUtility != true {
            out.append(Issue(kind: .washedOut, detail: "Mostly white, likely overexposed"))
        }
        if kind == .photo, let w = width, let h = height, max(w, h) > 0, max(w, h) < QualityRules.tinyLongSide {
            out.append(Issue(kind: .tiny, detail: "Only \(w)×\(h) pixels"))
        }
        if (heuristics?.whatsapp.score ?? 0) >= 0.5 {
            out.append(Issue(kind: .whatsapp, detail: heuristics?.whatsapp.reasons.first ?? "WhatsApp file"))
        }
        if let f = d?.forwarded, f >= 0.7 { out.append(Issue(kind: .forwarded, detail: "AI: \(Int((f * 100).rounded()))% likely a forward")) }
        // A camera photo of a screen is not a screenshot (it has camera EXIF); only real captures count.
        let isScreenshot = (heuristics?.screenshot.score ?? 0) >= 0.5
            || (d?.category == "screenshot_screen" && heuristics?.cameraOriginal != true)
        if isScreenshot {
            out.append(Issue(kind: kind == .video ? .screenRecording : .screenshot,
                             detail: heuristics?.screenshot.reasons.first ?? "The AI says it's a screen capture"))
        }
        if d?.category == "meme_greeting" { out.append(Issue(kind: .meme, detail: "Meme, quote or good-morning style image")) }
        if let a = d?.accidental, a >= 0.7 { out.append(Issue(kind: .accidental, detail: "Pocket shot, blank or finger over lens")) }
        if let o = exactDuplicateOf { out.append(Issue(kind: .duplicate, detail: "Same file as \((o as NSString).lastPathComponent)")) }
        if bestOfGroup == false { out.append(Issue(kind: .similar, detail: "A sharper or better shot of this moment is kept")) }
        if kind == .photo, vision.faceCount > 0, let imp = importance, imp < 0.15 {
            out.append(Issue(kind: .strangers, detail: "Nobody in it appears with your family"))
        }
        let placeholder = content?.fileType == "placeholder"
        if unit == nil, content?.dataless != true, !placeholder, sizeBytes == 0 {
            out.append(Issue(kind: .empty, detail: "0 bytes"))
        }
        if !kind.isVisualMedia {
            if unit == nil, sizeBytes > 0, !placeholder, sensitive != true, content?.words == 0, [.text, .spreadsheet].contains(kind) {
                out.append(Issue(kind: .empty, detail: "No text in it"))
            }
            if unit == nil, QualityRules.isTemporary(filename, ext: ext) {
                out.append(Issue(kind: .temporary, detail: "Lock file, partial download or backup copy left behind by an app"))
            }
            if kind == .installer, unit == nil || unit == "app" { out.append(Issue(kind: .installer, detail: "Can usually be downloaded again from the maker")) }
            if let n = newerVersion { out.append(Issue(kind: .olderVersion, detail: "Newer: \((n as NSString).lastPathComponent)")) }
            if sizeBytes >= QualityRules.largeFileBytes {
                out.append(Issue(kind: .largeFile, detail: ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)))
            }
            if let o = d?.outdated, o >= 0.7 { out.append(Issue(kind: .outdated, detail: "AI: \(Int((o * 100).rounded()))% likely no longer needed")) }
            if let f = d?.forwarded, f >= 0.7 || ["forwarded_promo"].contains(d?.category ?? "") {
                out.removeAll { $0.kind == .forwarded }
                out.append(Issue(kind: .promo, detail: "Forwarded message, advert, newsletter or spam"))
            }
        }
        if kind == .video, sizeBytes >= QualityRules.largeVideoBytes {
            out.append(Issue(kind: .largeVideo, detail: ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)))
        }
        // A soft, small or near-identical picture is no fault in a project or among samples.
        if folderPurpose?.keepsEverything == true { out.removeAll { !FolderPurpose.spaceIssues.contains($0.kind) } }
        return out
    }
}

/// Turns everything known about a file into a verdict. Pure and cheap, so it re-runs (no API calls)
/// whenever you tag people, change protection or thresholds.
public enum Rules {
    /// Why this file must not be junked without asking: protected people (core family, people close to them,
    /// anyone you set to "always protect") and protected tags ("#family").
    public static func protection(_ r: MediaRecord, _ p: ProtectionSettings, people idx: PeopleIndex = PeopleIndex()) -> [String] {
        let listed = Set(p.people.map { $0.lowercased() })
        var names = r.people
        if p.includeSuggestions { names += r.openSuggestions }
        var out: [String] = []
        for n in names {
            let person = idx[n]
            if person?.policy == .never { continue }
            let byList = listed.contains(n.lowercased()) || (person.map { pr in listed.contains { pr.matches($0) } } ?? false)
            let byTier = p.protectImportant && person?.policy != .never && (person?.tier == .core || person?.tier == .close)
            if byList || person?.policy == .always || byTier { out.append(idx.canonical(n)) }
        }
        let tags = Set(p.tags.map { $0.lowercased() })
        out += (r.userTags ?? []).filter { tags.contains($0.lowercased()) }.map { "#\($0)" }
        // Built-in protection, independent of people: secrets / others' data, permanent paperwork, photo libraries.
        if r.sensitive == true, !isSupersededBackup(r) { out.append("#private") }
        if let c = r.docClass {
            let importantFinancial = Recognizer.retainedClasses.contains(c) || ["insurance", "loan", "rent_agreement"].contains(c)
            let unexpired = r.expires.map { $0 >= Date() } ?? true
            let upcomingTicket = c == "ticket" && ((r.expires.map { $0 >= Date() } ?? false) || (r.bestDate.map { $0 > Date() } ?? false))
            if Recognizer.permanentClasses.contains(c) || (importantFinancial && unexpired) || upcomingTicket {
                out.append("#paperwork")
            }
        }
        if r.unit == "photoslibrary" { out.append("#photo-library") }
        if let tag = r.folderPurpose?.protectionTag { out.append(tag) }
        var seen = Set<String>()
        return out.filter { seen.insert($0.lowercased()).inserted }
    }

    public static func verdict(_ r: MediaRecord, config: AppConfig) -> (Verdict, [String]) {
        var (v, why) = onDevice(r) ?? (r.kind.isVisualMedia ? base(r, config: config) : fileBase(r, config: config))
        // Faces not yet matched by the people engine: a photo of someone you love must not be junked unseen.
        // Note: PeopleEngine sets recognizedPeople = [] even when no people are named yet (importance stays nil),
        // so guard whenever no named people matched and no family-importance score has been established.
        if v == .junk, r.kind == .photo, r.vision.faceCount > 0, r.userVerdict == nil,
           (r.recognizedPeople == nil || (r.people.isEmpty && r.importance == nil)) {
            v = .review; why.append("faces not checked yet")
        }
        // Secrets, permanent paperwork and locked PDFs are never junk.
        if v == .junk, (r.sensitive == true && !isSupersededBackup(r) && !(ScanRules.check(r)?.allowPrivate ?? false)) || r.content?.locked == true
            || r.docClass.map({ Recognizer.permanentClasses.contains($0) }) == true {
            v = r.sensitive == true ? .keep : .review; why.append("but it's private or important paperwork")
        }
        // Unexpired future-dated documents, tickets and bookings are never auto-junked.
        if v == .junk, !r.issues.contains(where: { [.empty, .temporary].contains($0.kind) }) {
            let now = Date()
            let hasFutureExpiry = r.expires.map { $0 >= now } ?? false
            let hasFutureDocDate = r.kind == .document && (r.bestDate.map { $0 > now } ?? false)
            if hasFutureExpiry || hasFutureDocDate {
                v = .review; why.append("but it has an upcoming date")
            }
        }
        if v == .junk, let by = r.protectedBy, !by.isEmpty {
            let who = by.joined(separator: ", ")
            if config.protection.askInsteadOfKeep {
                v = .review; why.append("but \(who) is protected, so asking you first")
            } else {
                v = .keep; why.append("kept because \(who) is protected")
            }
        }
        return (v, why)
    }

    // MARK: on-device rules (no AI needed)

    /// Newest dated WhatsApp chat backup per folder, refreshed by `reapply`. Older dated ones are junk.
    nonisolated(unsafe) static var whatsappNewest: [String: Date] = [:]
    static let lock = NSLock()

    static func isSupersededBackup(_ r: MediaRecord) -> Bool {
        guard r.content?.fileType == "whatsapp_backup", let d = FileClassifier.whatsappBackupDate(r.filename) else { return false }
        lock.lock(); defer { lock.unlock() }
        guard let newest = whatsappNewest[r.folder] else { return false }
        return d < newest
    }

    static func day(_ d: Date) -> String { DateFormatter.localizedString(from: d, dateStyle: .medium, timeStyle: .none) }

    /// Verdicts that don't need Gemini: folder units, secrets, online-only files, empty/temporary/system files,
    /// recognised paperwork and locked PDFs. Nil when the file needs a closer look (AI or the kind's default rules).
    public static func onDevice(_ r: MediaRecord, now: Date = Date()) -> (Verdict, [String])? {
        // You said what this folder is for: that beats anything a single file looks like.
        if let p = r.folderPurpose, p.keepsEverything, r.sensitive != true {
            return (p == .papers ? .document : .keep, ["in a folder you marked “\(p.title)”"])
        }
        // Proven "not needed" signatures (tool folders, installers, restored Mac apps, old server session files).
        if let hit = ScanRules.check(r), r.sensitive != true || hit.allowPrivate {
            if let k = r.ai?.decision?.keep, k >= 0.5 {
                return (.review, [hit.reason, "but the AI thought it worth keeping — please check"])
            }
            return (.junk, [hit.reason])
        }
        if r.unit != nil, r.unit != "package", let u = UnitDetector.verdict(r) {
            if r.sensitive == true, u.0 == .junk { return (.review, u.1 + ["contains private data (\(r.content?.sensitiveReason ?? "keys"))"]) }
            return r.sensitive == true ? (u.0, u.1 + ["contains private data (\(r.content?.sensitiveReason ?? "keys"))"]) : u
        }
        if r.content?.fileType == "whatsapp_backup" {
            if isSupersededBackup(r) {
                lock.lock(); let newest = whatsappNewest[r.folder]; lock.unlock()
                return (.junk, ["older WhatsApp chat backup — the newest (\(newest.map(day) ?? "?")) is kept"])
            }
            return (.keep, ["WhatsApp chat backup (newest copy) — private, never sent to AI"])
        }
        if r.sensitive == true {
            let what = r.content?.sensitiveReason ?? "private data"
            if let c = r.docClass, Recognizer.permanentClasses.contains(c) {
                return (.document, ["\(Recognizer.label(c)) — permanent paperwork, private (never sent to AI)"])
            }
            return (.keep, ["private: \(what) — kept, never sent to AI"])
        }
        if r.content?.dataless == true {
            if let c = r.docClass { return (.document, ["online-only, not downloaded — looks like a \(Recognizer.label(c)) by its name"]) }
            if QualityRules.isTemporary(r.filename, ext: r.ext) { return (.review, ["online-only, not downloaded — temporary-looking name"]) }
            return (.keep, ["online-only, not downloaded — safe in the cloud, judged by name only"])
        }
        let issues = Set(r.issues.map(\.kind))
        if issues.contains(.empty) { return (.junk, [r.sizeBytes == 0 ? "empty file (0 bytes)" : "empty file (no text in it)"]) }
        if let t = r.content?.fileType, let (v, why) = FileClassifier.describe(t, name: r.filename) { return (v, [why]) }
        if issues.contains(.temporary) { return (.junk, ["temporary or leftover file (Office lock file, partial download, editor swap file)"]) }
        if let c = r.docClass { return paperwork(r, c, now: now) }
        if r.content?.locked == true {
            return (.review, ["locked PDF — usually a bank or tax statement; open it with its password to decide"])
        }
        if r.errors.contains(where: { $0.hasPrefix("unreadable:") }) {
            return (.review, ["couldn't be read (permissions or a disk error) — will retry on the next scan"])
        }
        if r.ai == nil, r.unplayableHere {
            return (.review, ["macOS can't play \(r.ext.uppercased()) videos; open it in another app to decide"])
        }
        if r.kind.isVisualMedia, r.ai == nil,
           r.errors.contains(where: { $0.hasPrefix("could not decode image") || $0.hasPrefix("could not read a video frame") }) {
            return (.review, ["can't be opened — damaged, or a format macOS can't read"])
        }
        let damaged = ["could not open PDF", "damaged or not really", "could not read Word", "could not read Excel", "could not read PowerPoint"]
        if r.ai == nil, r.errors.contains(where: { e in damaged.contains { e.hasPrefix($0) } }) {
            return (.review, ["can't be opened — damaged or not really a .\(r.ext) file"])
        }
        if r.kind == .audio, r.errors.contains(where: { $0.hasPrefix("could not read audio") }) {
            return (.review, ["audio file that won't play (damaged or not really audio)"])
        }
        if r.folderPurpose == .downloads, nothingSpecial(r) {
            return (.junk, ["in a folder you marked “\(FolderPurpose.downloads.title)”"])
        }
        return nil
    }

    /// A picture or video with no people in it, not from your camera, not of a paper, and not one the AI liked.
    /// Documents and everything else in such a folder are judged as usual.
    static func nothingSpecial(_ r: MediaRecord) -> Bool {
        guard r.kind.isVisualMedia, r.vision.faceCount == 0, r.people.isEmpty, r.heuristics?.cameraOriginal != true,
              r.heuristics?.documentLikely != true else { return false }
        guard let d = r.ai?.decision else { return true }
        return (d.keep ?? 0) < 0.5 && (d.importantDocument ?? 0) < 0.4 && (d.peoplePresent ?? 0) < 0.5 && d.category != "document_paper"
    }

    static func paperwork(_ r: MediaRecord, _ c: String, now: Date) -> (Verdict, [String]) {
        let label = Recognizer.label(c)
        var title = r.content?.title.map { ["“\($0)”"] } ?? []
        if r.content?.locked == true { title.append("locked PDF (password-protected), recognised by its name") }
        if Recognizer.permanentClasses.contains(c) { return (.document, ["\(label) — permanent paperwork, kept"] + title) }
        if Recognizer.transientClasses.contains(c) {
            if let bd = r.bestDate, bd > now, (r.expires.map { $0 < now } ?? false) {
                return (.document, ["\(label) for \(day(bd)) — upcoming"] + title)
            }
            guard let exp = r.expires else { return (.document, ["\(label) — date unknown"] + title) }
            let key = c == "ticket" ? r.ticketDay ?? exp : Calendar.current.date(byAdding: .day, value: -30, to: exp) ?? exp
            if exp < now {
                // A screenshot/photo with people in it is never junked for its text.
                if r.kind == .photo, r.vision.faceCount > 0 { return (.review, ["\(label) for \(day(key)) is over, but people are in it"]) }
                return (.junk, [c == "ticket" ? "ticket for \(day(key)) — trip is over" : "\(label) from \(day(key)) — expired"])
            }
            return (.document, [c == "ticket" ? "ticket for \(day(key)) — keep until \(day(exp))" : "\(label), valid until \(day(exp))"])
        }
        if Recognizer.taxClasses.contains(c), r.expires == nil { return (.document, ["\(label) — mentions foreign assets, keep permanently"] + title) }
        if let exp = r.expires {
            if exp < now {
                if c == "utility_bill" { return (.review, ["\(label) over a year old (kept until \(day(exp)))"]) }
                if Recognizer.retainedClasses.contains(c) {
                    return (.review, ["\(label) past its 8-year keeping period (\(day(exp)))"])
                }
                return (.review, ["\(label) past expiry (\(day(exp)))"])
            }
            return (.document, ["\(label) — keep until \(day(exp))"] + title)
        }
        return (.document, [label] + title)
    }

    /// Documents, audio, archives and everything else: Gemini's reading of the content when there is one,
    /// otherwise on-device rules. Leftovers (empty, temporary, installer) are junk either way.
    static func fileBase(_ r: MediaRecord, config: AppConfig) -> (Verdict, [String]) {
        let issues = Set(r.issues.map(\.kind))
        if issues.contains(.empty) { return (.junk, ["empty file"]) }
        if issues.contains(.temporary) { return (.junk, ["temporary or leftover file (lock file, partial download, backup)"]) }
        let d = r.ai?.decision
        if let d, (d.importantDocument ?? 0) >= 0.6 {
            return (.document, ["important document (\(Int(((d.importantDocument ?? 0) * 100).rounded()))%)"]
                    + (r.content?.title.map { ["“\($0)”"] } ?? []))
        }
        if r.kind == .installer { return (.junk, ["installer — can be downloaded again"]) }
        var (v, why): (Verdict, [String])
        if let d, let keep = d.keep {
            let pct = { (x: Double) in "\(Int((x * 100).rounded()))%" }
            let junkish = max(d.forwarded ?? 0, d.outdated ?? 0,
                              ["forwarded_promo", "temporary_junk", "software_installer"].contains(d.category ?? "") ? (d.categoryProbabilities[d.category!] ?? 0) : 0)
            if keep >= config.keepThreshold && junkish < 0.6 {
                (v, why) = (.keep, ["worth keeping (\(pct(keep)))"] + (d.category.map { ["\($0.replacingOccurrences(of: "_", with: " "))"] } ?? []))
                if (d.personal ?? 0) >= 0.6 { why.append("personal to your family") }
            } else if keep <= config.junkThreshold || junkish >= 0.75 {
                (v, why) = (.junk, ["keep probability \(pct(keep))"])
                if (d.forwarded ?? 0) >= 0.5 { why.append("forwarded / promotional (\(pct(d.forwarded!)))") }
                if (d.outdated ?? 0) >= 0.5 { why.append("out of date (\(pct(d.outdated!)))") }
                // Something written by or about the family is never auto-junked.
                if (d.personal ?? 0) >= 0.6 { return (.review, why + ["but it looks personal"]) }
            } else {
                (v, why) = (.review, ["uncertain: keep probability \(pct(keep))"])
            }
        } else {
            switch r.kind {
            case .audio:
                if !r.errors.isEmpty { (v, why) = (.review, ["audio file with problems: \(r.errors.first!)"]) }
                else if (r.heuristics?.whatsapp.score ?? 0) >= 0.5 { (v, why) = (.review, ["WhatsApp voice note or audio"]) }
                else { (v, why) = (.keep, ["music or recording"]) }
            case .archive: (v, why) = (.review, ["archive — open it to decide" + (r.content?.entries.map { " (\($0) files inside)" } ?? "")])
            case .other: (v, why) = (.review, ["unknown file type"])
            default: (v, why) = (.review, ["not analysed yet"])
            }
        }
        if issues.contains(.olderVersion), v == .keep { v = .review; why.append("a newer version is in the same folder") }
        else if issues.contains(.olderVersion) { why.append("a newer version exists") }
        if (r.heuristics?.whatsapp.score ?? 0) >= 0.5, !r.kind.isVisualMedia { why.append("from WhatsApp") }
        return (v, why)
    }

    /// Decision 1 probabilities + on-device signals, before protection.
    static func base(_ r: MediaRecord, config: AppConfig) -> (Verdict, [String]) {
        guard let d = r.ai?.decision, let keep = d.keep else { return (.review, ["not analysed by Decision 1"]) }
        var why: [String] = []
        let pct = { (x: Double) in "\(Int((x * 100).rounded()))%" }
        if (d.importantDocument ?? 0) >= 0.6 {
            return (.document, ["important document (\(pct(d.importantDocument!)))"])
        }
        let camera = r.heuristics?.cameraOriginal == true
        // A paper document someone photographed (letters, forms, ID cards, passports) is paperwork, never junk.
        if d.category == "document_paper", (d.categoryProbabilities["document_paper"] ?? 0.5) >= 0.5,
           (r.vision.faceCount == 0 && (d.peoplePresent ?? 0) < 0.5) || (d.importantDocument ?? 0) >= 0.4 {
            return (.document, ["photo of a paper document"] + (camera ? ["taken with the camera"] : []))
        }
        if (d.accidental ?? 0) >= 0.7 { return (.junk, ["accidental / unusable shot (\(pct(d.accidental!)))"]) }
        // A camera photo of a computer or phone screen is how many people note down work figures: not a
        // screenshot, not a forward. Never junk it on its own; let the person decide.
        let screenPhoto = camera && d.category == "screenshot_screen"
        // Blurry by measurement AND AI doesn't rate it well → junk. A blurry photo of people or high keep goes to review.
        if r.isBlurry, (d.quality ?? 4) < 2.2 {
            if (d.peoplePresent ?? 0) > 0.6 || r.vision.faceCount > 0 { return (.review, ["blurry, but people are in it"]) }
            if keep >= config.keepThreshold { return (.review, ["blurry, but looks worth checking (\(pct(keep)))"]) }
            return (.junk, ["blurry (sharpness \(Int((r.vision.sharpness ?? 0).rounded())))"])
        }
        let junkCats: Set<String> = ["meme_greeting", "screenshot_screen", "product_shopping", "art_wallpaper", "accidental_blank"]
        let forwardish = max(d.forwarded ?? 0, junkCats.contains(d.category ?? "") && !screenPhoto ? (d.categoryProbabilities[d.category!] ?? 0) : 0)
        if keep >= config.keepThreshold && forwardish < 0.6 {
            why.append("worth keeping (\(pct(keep)))")
            if let c = d.category { why.append("category: \(c.replacingOccurrences(of: "_", with: " "))") }
            if r.heuristics?.cameraOriginal == true { why.append("original camera photo") }
            if r.bestOfGroup == false { why.append("a better similar shot exists") }
            return (.keep, why)
        }
        // High keep score on a screenshot, product photo or artwork: let the person decide instead of auto-junking.
        if keep >= config.keepThreshold && forwardish >= 0.6 {
            return (.review, ["looks worth keeping (\(pct(keep))) — check before removing"])
        }
        if keep <= config.junkThreshold || forwardish >= 0.75 {
            if forwardish >= 0.5 { why.append("looks forwarded / not personal (\(pct(forwardish)))") }
            why.append("keep probability \(pct(keep))")
            if let s = r.heuristics?.whatsapp, s.score >= 0.5 { why.append("WhatsApp file") }
            if (r.heuristics?.screenshot.score ?? 0) >= 0.5 { why.append("screenshot") }
            // Photos with real people (including family photos shared via WhatsApp) are never auto-junked.
            if (d.peoplePresent ?? 0) > 0.6 || (camera && r.vision.faceCount > 0) {
                return (.review, why + ["but people are in it"])
            }
            if screenPhoto { return (.review, why + ["but it's a photo of a screen — may hold work notes"]) }
            return (.junk, why)
        }
        why.append("uncertain: keep probability \(pct(keep))")
        return (.review, why)
    }

    /// Recomputes protection, verdicts and scores for `paths` (or the whole library) and writes only what changed.
    /// Returns how many records changed.
    @discardableResult
    public static func reapply(db: Database, config: AppConfig, paths: [String]? = nil) throws -> Int {
        Scores.ensureIndexes(db: db)
        let recs: [MediaRecord]
        let idx = PeopleIndex.load(db)
        var scoreContext = ScoreContext.load(db: db)
        try refreshWhatsAppBackups(db: db)
        let notes = try db.folderNotes()
        var noted: [String: (use: String?, about: String?, aiOff: Bool?)] = [:]   // per folder: files share the answer
        if let paths { recs = try paths.compactMap { try db.record(path: $0) } } else { recs = try db.allRecords() }
        // Mirrored columns, to notice when only the rules (not the record) changed.
        // Only load the targeted paths when `paths` is scoped, avoiding a full-table scan on single-file edits.
        var stored: [String: (String?, String?)] = [:]
        if let paths {
            for start in stride(from: 0, to: paths.count, by: 400) {
                let chunk = Array(paths[start..<min(start + 400, paths.count)])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                for row in try db.query("SELECT path, issues, people FROM media WHERE path IN (\(placeholders))", chunk) {
                    if let p = row["path"] as? String { stored[p] = (row["issues"] as? String, row["people"] as? String) }
                }
            }
        } else {
            for row in try db.query("SELECT path, issues, people FROM media") {
                if let p = row["path"] as? String { stored[p] = (row["issues"] as? String, row["people"] as? String) }
            }
        }
        /// Protection, verdicts and scores applied to a record (scores read effectiveVerdict and protectedBy, so they go last).
        func judged(_ r: MediaRecord) -> MediaRecord {
            var rec = r
            if let n = noted[r.folder] { (rec.folderUse, rec.folderAbout, rec.aiOff) = (n.use, n.about, n.aiOff) }
            else { notes.apply(to: &rec); noted[r.folder] = (rec.folderUse, rec.folderAbout, rec.aiOff) }
            let prot = protection(rec, config.protection, people: idx)
            rec.protectedBy = prot.isEmpty ? nil : prot
            if rec.ai?.decision != nil {
                let (v, why) = Rules.verdict(rec, config: config)
                rec.ai?.verdict = v; rec.ai?.verdictReasons = why
            }
            // Files AI doesn't read, and files the on-device rules can judge, get a verdict without it.
            // (Other files AI will read wait for it.)
            let decisive = rec.issues.contains { [.empty, .temporary, .installer].contains($0.kind) } || onDevice(rec) != nil
            let auto = rec.ai?.decision == nil && (decisive || !rec.kind.isVisualMedia && !rec.kind.aiReadable)
                ? Rules.verdict(rec, config: config) : nil
            rec.autoVerdict = auto?.0; rec.autoReasons = auto?.1
            rec.scores = Scores.compute(rec, context: scoreContext)
            return rec
        }
        // Scores read folder-level context (verdict mix per folder) loaded before this pass. Where a verdict changed,
        // that folder's files are scored again with fresh context, so one pass settles (no drift on the next recheck).
        var touchedFolders: Set<String> = []
        var toWrite: [String] = []
        for r in recs {
            let next = judged(r)
            if next.effectiveVerdict != r.effectiveVerdict || next.protectedBy != r.protectedBy { touchedFolders.insert(r.folder) }
            let issues = next.issues.map(\.kind.rawValue).joined(separator: ","), people = r.people.joined(separator: ", ")
            let columnsCurrent = stored[r.path].map { ($0.0 ?? "") == issues && ($0.1 ?? "") == people } ?? true
            let same = columnsCurrent && next.folderUse == r.folderUse && next.folderAbout == r.folderAbout && next.aiOff == r.aiOff
                && next.protectedBy == r.protectedBy
                && next.ai?.verdict == r.ai?.verdict && next.ai?.verdictReasons == r.ai?.verdictReasons
                && next.autoVerdict == r.autoVerdict && next.autoReasons == r.autoReasons
                && !Scores.materiallyDifferent(next.scores, r.scores)
            if !same { toWrite.append(r.path) }
        }
        var changed = 0
        for start in stride(from: 0, to: toWrite.count, by: 200) {
            let chunk = toWrite[start..<min(start + 200, toWrite.count)]
            try db.transaction {
                for p in chunk {
                    guard let cur = try db.record(path: p) else { continue }
                    try db.upsert(judged(cur), featurePrint: nil)
                    changed += 1
                }
            }
        }
        if !touchedFolders.isEmpty {
            scoreContext = ScoreContext.load(db: db)
            let rescorePaths = recs.filter { touchedFolders.contains($0.folder) }.map(\.path)
            for start in stride(from: 0, to: rescorePaths.count, by: 200) {
                let chunk = rescorePaths[start..<min(start + 200, rescorePaths.count)]
                try db.transaction {
                    for p in chunk {
                        guard var cur = try db.record(path: p) else { continue }
                        let rescored = Scores.compute(cur, context: scoreContext)
                        if !Scores.materiallyDifferent(rescored, cur.scores) { continue }
                        cur.scores = rescored
                        try db.upsert(cur, featurePrint: nil)
                    }
                }
            }
        }
        return changed
    }

    /// Finds the newest dated WhatsApp chat backup (msgstore-YYYY-MM-DD.*) in each folder.
    static func refreshWhatsAppBackups(db: Database) throws {
        var newest: [String: Date] = [:]
        for row in try db.query("SELECT folder, filename FROM media WHERE filename LIKE 'msgstore-%' AND (missing IS NULL OR missing=0)") {
            guard let f = row["folder"] as? String, let n = row["filename"] as? String, let d = FileClassifier.whatsappBackupDate(n) else { continue }
            if d > (newest[f] ?? .distantPast) { newest[f] = d }
        }
        lock.lock(); whatsappNewest = newest; lock.unlock()
    }
}
