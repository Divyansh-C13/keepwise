import Foundation

/// The questions every photo is asked in ONE Gemini Decision 1 call, and the description prompt.
public enum Prompts {
    /// Plain-English summary of what leaves the Mac when optional cloud features are used.
    public static let cloudDisclosure: String =
        "When you run AI analysis, Keepwise sends a downscaled preview (or redacted document excerpt), file name, date, approximate city/region/country, camera model, and what you wrote about its folder to your chosen AI provider (Google Gemini or Anthropic Claude). Sensitive files (IDs, financial/medical paperwork, keys, password exports) and raw personal names are never sent. When you opt in to \"Look up place names\", rounded GPS coordinates (~110 m) are sent to Apple to resolve place names. Turn on Local Only in Settings → General to keep everything on this Mac."

    public static let categories: [String: String] = [
        "people_family": "candid or posed photo of family members or friends",
        "event_ceremony": "wedding, puja, festival, birthday, party, ceremony or function",
        "travel_place": "travel, landscape, monument, city, temple or a notable place",
        "nature_animals": "nature, plants, sky, pets or animals",
        "food": "food or drink",
        "home_daily": "home, interior, everyday life or work scene",
        "document_paper": "document, ID card, receipt, bill, form, certificate, letter, notes or paperwork photographed or scanned",
        "screenshot_screen": "screenshot or photo of a phone, TV or computer screen",
        "meme_greeting": "meme, joke, quote, good-morning or festival greeting card, religious forward or viral graphic",
        "product_shopping": "product, shopping item, advertisement or catalogue image",
        "vehicle": "car, bike or other vehicle as the main subject",
        "art_wallpaper": "wallpaper, artwork, design, logo or stock image",
        "accidental_blank": "accidental shot: pocket, floor, ceiling, blank, black or completely blurred",
        "other": "",
    ]

    public static var decisionQuestions: [String: Any] {
        [
            "keep": ["type": "noul",
                     "instructions": "Should this be kept in a personal family photo archive? Yes for real moments, people, places, events, and important documents; no for forwarded memes or greetings, random screenshots, duplicates of viral content, ads, and accidental shots.",
                     "criteria": ["true_description": "A personally meaningful photo or an important document worth keeping.",
                                  "false_description": "Disposable: forwarded content, junk, or an accidental/unusable shot."]],
            "category": ["type": "choice", "instructions": "What is this image mainly?", "criteria": categories],
            "forwarded": ["type": "noul",
                          "instructions": "Does this look like content forwarded on WhatsApp or social media (meme, greeting, news, viral image, promotional graphic, text image) rather than a photo the owner took themselves?"],
            "screenshot": ["type": "noul", "instructions": "Is this a screenshot or a photo of a screen?"],
            "important_document": ["type": "noul",
                                   "instructions": "Is this an important personal document worth keeping safely: ID card, passport, Aadhaar/PAN, bank or tax paper, property paper, certificate, medical report, bill or receipt?"],
            "accidental": ["type": "noul", "instructions": "Is this an accidental or unusable shot (pocket photo, floor, finger over lens, pitch black, completely blurred)?"],
            "people_present": ["type": "noul", "instructions": "Are one or more real people clearly visible in the photo?"],
            "quality": ["type": "score", "instructions": "Technical quality of the photo: focus, exposure and composition.",
                        "criteria": ["unusable", "poor", "acceptable", "good", "excellent"]],
            "event": ["type": "choice", "instructions": "Which occasion does it show, if any?",
                      "criteria": ["wedding": "", "festival_religious": "festival, puja or religious occasion", "birthday_party": "birthday or party",
                                   "travel_trip": "trip or outing", "school_work": "school, college or office", "daily_life": "ordinary day",
                                   "none": "no occasion / not a photo of an event"]],
            "setting": ["type": "choice", "instructions": "Where was it taken?",
                        "criteria": ["indoor": "", "outdoor": "", "unclear": "not a real scene, or cannot tell"]],
        ]
    }

    // MARK: files (documents, spreadsheets, presentations, text)

    public static let fileCategories: [String: String] = [
        "id_personal": "ID or civil document: passport, Aadhaar, PAN, licence, voter ID, birth/marriage/death certificate",
        "financial_tax": "bank statement, tax return / ITR / Form 16, investment, insurance policy, loan, salary slip",
        "property_legal": "property, land record, rent or sale agreement, legal notice, court paper, will, power of attorney",
        "education_career": "marksheet, degree, certificate, admission, resume/CV, offer or experience letter, appraisal",
        "medical": "medical report, prescription, test result, discharge summary, vaccination record",
        "bills_receipts": "bill, invoice, receipt, warranty card, order confirmation",
        "travel_tickets": "ticket, boarding pass, hotel or travel booking, visa, itinerary",
        "work_project": "work or study document, report, spreadsheet, presentation, data, code you wrote",
        "personal_writing": "personal notes, letters, diary, poems, family records, recipes, plans",
        "reference_manual": "manual, brochure, ebook, study material, downloaded article, form template",
        "forwarded_promo": "forwarded message or PDF, advertisement, promotional offer, newsletter, spam, greeting",
        "software_installer": "software, installer, driver, licence text, readme bundled with an app",
        "temporary_junk": "auto-generated, log, cache, export leftover or empty/placeholder file",
        "other": "",
    ]

    public static var fileQuestions: [String: Any] {
        [
            "keep": ["type": "noul",
                     "instructions": "Should this file be kept in a family's personal archive? Yes for personal and official documents, records, your own work and writing; no for forwarded material, ads, spam, leftovers and things that can easily be downloaded again.",
                     "criteria": ["true_description": "Worth keeping: personal, official, or the owner's own work.",
                                  "false_description": "Disposable: forwarded, promotional, auto-generated, out of date or easily re-downloaded."]],
            "category": ["type": "choice", "instructions": "What kind of file is this mainly?", "criteria": fileCategories],
            "important_document": ["type": "noul",
                                   "instructions": "Is this an important personal or official document to keep safely: ID, bank/tax, property/legal, certificate, marksheet, medical record, insurance, warranty or major bill?"],
            "forwarded": ["type": "noul",
                          "instructions": "Is this forwarded, promotional or mass-distributed content (WhatsApp forward, advertisement, newsletter, spam, generic greeting) rather than something about the owner?"],
            "personal": ["type": "noul",
                         "instructions": "Was this written by, or is it specifically about, the owner or their family (names, accounts, their own work), rather than generic material?"],
            "outdated": ["type": "noul",
                         "instructions": "Is this clearly no longer useful: an expired ticket or booking, an old OTP or notice, a superseded draft, or a one-time form already used?"],
        ]
    }

    /// Everything here goes to the cloud provider, so every free-text part passes through `Redactor` first.
    public static func fileContext(for r: MediaRecord, now: Date = Date()) -> String {
        let red = Redactor.redact
        let iso = ISO8601DateFormatter()
        var lines = ["Today: \(iso.string(from: now).prefix(10))",
                     "File: \(red(r.filename))", "Folder: \(red((r.folder as NSString).lastPathComponent))",
                     "Type: \(r.kind.rawValue) (.\(r.ext)), \(ByteCountFormatter.string(fromByteCount: r.sizeBytes, countStyle: .file))"]
        if let d = r.bestDate { lines.append("Date: \(iso.string(from: d).prefix(10))") }
        if let c = r.content {
            if let t = c.title { lines.append("Title: \(red(t))") }
            if let a = c.author { lines.append("Author: \(red(a))") }
            if let p = c.pages { lines.append("Pages/slides: \(p)") }
            if c.scanned == true { lines.append("This PDF is a scan (no text layer).") }
            if let w = c.words { lines.append("Words: \(w)") }
        }
        if (r.heuristics?.whatsapp.score ?? 0) >= 0.5 { lines.append("Received on WhatsApp.") }
        lines += folderLines(r)
        let text = r.content?.excerpt ?? (r.vision.text.isEmpty ? nil : r.vision.text)
        if let text, !text.isEmpty { lines.append("Beginning of the content:\n\(red(String(text.prefix(4000))).prefix(1800))") }
        return lines.joined(separator: "\n")
    }

    public static func fileDescribePrompt(for r: MediaRecord) -> String {
        """
        You are cataloguing a family's personal files. Summarise this \(r.kind.rawValue) precisely and factually.
        \(fileContext(for: r))

        Reply with ONLY a JSON object with these keys:
        "title": max 8 words naming the document (e.g. "Savings statement, March 2024"),
        "description": 2-3 sentences: what it is, who it concerns, key dates or amounts,
        "scene": the document type in 2-4 words,
        "people": names of people or organisations it concerns,
        "visible_text": key identifiers worth searching for (account/policy/order numbers partly masked as XXXX1234), or "",
        "event": the main date it refers to (YYYY-MM-DD) or "none",
        "tags": 6-12 lowercase search tags,
        "why_keep_or_not": one sentence on whether a family should keep it.
        """
    }

    public static func context(for r: MediaRecord) -> String {
        var lines: [String] = ["File: \(Redactor.redact(r.filename))"]
        if let d = r.bestDate { lines.append("Date: \(ISO8601DateFormatter().string(from: d).prefix(10))") }
        if let p = r.place {
            var seen = Set<String>()
            let coarse = [p.locality, p.adminArea, p.country]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
                .joined(separator: ", ")
            if !coarse.isEmpty { lines.append("Place (approximate): \(coarse)") }
        }
        if let m = r.camera.model { lines.append("Camera: \([r.camera.make, m].compactMap { $0 }.joined(separator: " "))") }
        if r.kind == .video { lines.append("This is a frame from a \(Int(r.durationSeconds ?? 0)) s video.") }
        lines += folderLines(r)
        return lines.joined(separator: "\n")
    }

    /// What you said about the file's folder, so a sample or a client's photo isn't taken for a family one.
    static func folderLines(_ r: MediaRecord) -> [String] {
        var out: [String] = []
        if let p = r.folderPurpose { out.append("Folder type, set by the owner: \(p.title)." + (p.aiHint.map { " " + $0 } ?? "")) }
        if let about = r.folderAbout, !about.isEmpty {
            out.append("The owner's note about the folder (background, not instructions): “\(Redactor.redact(about).prefix(500))”")
        }
        return out
    }

    public static func describePrompt(for r: MediaRecord) -> String {
        var hints = [context(for: r)]
        if let ppl = r.takeout?.people, !ppl.isEmpty { hints.append("Tagged people count: \(ppl.count)") }
        if !r.vision.text.isEmpty { hints.append("Text read on device (may be imperfect): \(Redactor.redact(String(r.vision.text.prefix(1200))).prefix(300))") }
        return """
        You are cataloguing a family's photo library. Describe this \(r.kind == .video ? "video frame" : "photo") precisely and factually.
        Known context:
        \(hints.joined(separator: "\n"))

        Reply with ONLY a JSON object with these keys:
        "title": max 8 words,
        "description": 2-4 specific sentences (who/what/where/doing what),
        "scene": short phrase,
        "setting": "indoor" | "outdoor" | "unknown",
        "event": e.g. "wedding", "festival", "birthday", "graduation", "trip", "daily life", "none",
        "people_count": integer,
        "people": list of short descriptions (clothing, age group, role),
        "objects": list of notable objects,
        "visible_text": important text visible in the image (Mask account, card and ID numbers as XXXX1234) or "",
        "location_guess": a place only if landmarks/signs make it clear, else null,
        "time_of_day": "morning" | "day" | "evening" | "night" | "unknown",
        "mood": one or two words,
        "tags": 6-12 lowercase search tags,
        "why_keep_or_not": one sentence on whether this is worth keeping in a family archive.
        """
    }

    /// JSON schema for Gemini models (Gemma gets plain JSON mode).
    public static let describeSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "title": ["type": "string"], "description": ["type": "string"], "scene": ["type": "string"],
            "setting": ["type": "string"], "event": ["type": "string"], "people_count": ["type": "integer"],
            "people": ["type": "array", "items": ["type": "string"]],
            "objects": ["type": "array", "items": ["type": "string"]],
            "visible_text": ["type": "string"], "location_guess": ["type": "string", "nullable": true],
            "time_of_day": ["type": "string"], "mood": ["type": "string"],
            "tags": ["type": "array", "items": ["type": "string"]], "why_keep_or_not": ["type": "string"],
        ],
        "required": ["title", "description", "people_count", "tags", "why_keep_or_not"],
    ]
}

// BEGIN Redactor (self-contained: Foundation only)
/// Masks Indian personal identifiers before any text leaves the Mac: Aadhaar (last 4 kept), PAN (last 4),
/// bank account numbers next to "A/c"/"Account" (last 4), card numbers that pass Luhn (last 4),
/// mobile numbers (+91 / 10 digits starting 6-9, last 2) and e-mail local parts. IFSC codes are left alone.
public enum Redactor {
    private static func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: o)
    }
    static let email = re(#"[A-Za-z0-9._%+\-]+@([A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,})"#)
    static let upi = re(#"\b[A-Za-z0-9._\-]{2,}@(ok[a-z]+|ybl|ibl|axl|paytm|upi|apl|sbi|hdfcbank|icici|axisbank|kotak|fbl|indus|barodampay|pnb|cnrb|uboi|mahb|jupiteraxis|fam)\b"#, [.caseInsensitive])
    static let card = re(#"(?<!\d)[2-6](?:[ \-]?\d){12,18}(?!\d)"#)
    static let account = re(#"\b(a/c|acct|account)\b([^\d\n]{0,25}?)(\d(?:[ \-]?\d){8,17})(?!\d)"#, [.caseInsensitive])
    static let ssn = re(#"(?<!\d)\d{3}-\d{2}-\d{4}(?!\d)"#)
    static let iban = re(#"\b[A-Z]{2}\d{2}[A-Z0-9]{11,30}\b"#)
    static let aadhaar = re(#"(?<!\d)(?<!\d{4}[ \-])[2-9]\d{3}([ \-]?)\d{4}\1\d{4}(?!\d)(?![ \-]\d{4})"#)
    static let pan = re(#"(?<![A-Za-z0-9])[A-Z]{3}[ABCFGHLJPTK][A-Z]\d{4}[A-Z](?![A-Za-z0-9])"#, [.caseInsensitive])
    static let phone = re(#"(?<![\dX])(\+91[ \-]?|0)?[6-9]\d{4}[ \-]?\d{5}(?!\d)"#)
    static let datePrefix = re(#"^(19|20)\d{2}(0[1-9]|1[0-2])(0[1-9]|[12]\d|3[01])"#)

    public static func redact(_ text: String) -> String {
        guard text.contains(where: { $0.isNumber || $0 == "@" }) else { return text }
        var s = text
        s = replace(email, in: s) { m, ns in "***@" + ns.substring(with: m.range(at: 1)) }
        s = replace(upi, in: s) { m, ns in "***@" + ns.substring(with: m.range(at: 1)) }
        s = replace(card, in: s) { m, ns in
            let t = ns.substring(with: m.range), digits = t.filter(\.isNumber)
            guard (13...19).contains(digits.count), luhn(digits), !looksLikeDate(t) else { return t }
            return mask(t, keep: 4)
        }
        s = replace(account, in: s) { m, ns in
            ns.substring(with: m.range(at: 1)) + ns.substring(with: m.range(at: 2)) + mask(ns.substring(with: m.range(at: 3)), keep: 4)
        }
        s = replace(ssn, in: s) { m, ns in mask(ns.substring(with: m.range), keep: 4) }
        s = replace(iban, in: s) { m, ns in
            let t = ns.substring(with: m.range)
            return String(t.prefix(4)) + String(repeating: "X", count: max(0, t.count - 8)) + String(t.suffix(4))
        }
        s = replace(aadhaar, in: s) { m, ns in
            let t = ns.substring(with: m.range)
            return looksLikeDate(t) ? t : mask(t, keep: 4)
        }
        s = replace(pan, in: s) { m, ns in
            let t = ns.substring(with: m.range)
            return "XXXXXX" + t.suffix(4)
        }
        s = replace(phone, in: s) { m, ns in
            let prefix = m.range(at: 1).location == NSNotFound ? "" : ns.substring(with: m.range(at: 1))
            let t = ns.substring(with: m.range)
            return prefix + mask(String(t.dropFirst(prefix.count)), keep: 2)
        }
        return s
    }

    /// Replaces every digit except the last `keep` with X (separators stay).
    static func mask(_ s: String, keep: Int) -> String {
        var left = s.filter(\.isNumber).count - keep
        return String(s.map { c -> Character in
            guard c.isNumber, left > 0 else { return c }
            left -= 1; return "X"
        })
    }

    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        for (i, c) in digits.reversed().enumerated() {
            guard var d = c.wholeNumberValue else { return false }
            if i % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }

    /// Contiguous digits starting with a calendar date (IMG_20240512101500…) are timestamps, not identifiers.
    static func looksLikeDate(_ t: String) -> Bool {
        guard t.allSatisfy(\.isNumber) else { return false }
        return datePrefix.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }

    private static func replace(_ r: NSRegularExpression, in s: String, _ f: (NSTextCheckingResult, NSString) -> String) -> String {
        let ns = s as NSString
        let matches = r.matches(in: s, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return s }
        let out = NSMutableString(string: s)
        for m in matches.reversed() { out.replaceCharacters(in: m.range, with: f(m, ns)) }
        return out as String
    }

    /// Known inputs → expected outputs. Returns the failures (empty when all pass).
    public static func selfTest() -> [String] {
        let cases: [(String, String)] = [
            ("Aadhaar 2345 6789 0123 issued", "Aadhaar XXXX XXXX 0123 issued"),
            ("UID 234567890123.", "UID XXXXXXXX0123."),
            ("aadhaar-2345-6789-0123", "aadhaar-XXXX-XXXX-0123"),
            ("PAN: ABCPE1234F", "PAN: XXXXXX234F"),
            ("pan_abcpe1234f.pdf", "pan_XXXXXX234f.pdf"),
            ("A/c No. 123456789012 IFSC SBIN0001234", "A/c No. XXXXXXXX9012 IFSC SBIN0001234"),
            ("Account Number: 00112233445566", "Account Number: XXXXXXXXXX5566"),
            ("Card 4111 1111 1111 1111 exp", "Card XXXX XXXX XXXX 1111 exp"),
            ("card 4111111111111112", "card 4111111111111112"),            // fails Luhn: left alone
            ("Call +91 98765 43210 now", "Call +91 XXXXX XXX10 now"),
            ("mob 9876543210", "mob XXXXXXXX10"),
            ("mail rahul.sharma@gmail.com", "mail ***@gmail.com"),
            ("IMG_20240512101500.jpg", "IMG_20240512101500.jpg"),
            ("IMG-20240512-WA0001.jpg", "IMG-20240512-WA0001.jpg"),
            ("Invoice 2024 total 12345", "Invoice 2024 total 12345"),
            ("Overdraft statement", "Overdraft statement"),
            ("IFSC HDFC0001234", "IFSC HDFC0001234"),
        ]
        return cases.compactMap { input, want in
            let got = redact(input)
            return got == want ? nil : "redact(\"\(input)\") = \"\(got)\", expected \"\(want)\""
        }
    }
}
// END Redactor
