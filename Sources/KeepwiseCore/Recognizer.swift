import Foundation

/// On-device recogniser for Indian household paperwork. Runs on a document's text / a photo's OCR text plus its
/// file name, with no cloud calls. Result goes into `docClass`, `expires` (retention) and `sensitive`.
public enum Recognizer {
    public struct Result: Sendable, Equatable {
        public var docClass: String
        /// When the file stops being useful; nil = keep forever (or unknown).
        public var expires: Date?
        /// The date the retention was computed from (journey, bill, statement, assessment-year end).
        public var keyDate: Date?
        /// IDs, property papers, degrees, medical records, foreign-asset tax records: protected, never junk.
        public var permanent: Bool
    }

    public static let permanentClasses: Set<String> = ["aadhaar", "pan", "passport", "voter_id", "driving_licence", "property",
                                                       "marksheet", "degree", "medical", "vehicle", "noc"]
    public static let transientClasses: Set<String> = ["ticket", "otp", "offer"]
    public static let taxClasses: Set<String> = ["itr", "form16", "form26as", "ais"]
    /// Retained for 8 years (Income Tax Act reopening window), then reviewable.
    public static let retainedClasses: Set<String> = taxClasses.union(["bank_statement", "salary_slip", "fixed_deposit"])

    public static func label(_ c: String) -> String {
        [
            "aadhaar": "Aadhaar card", "pan": "PAN card", "passport": "passport", "voter_id": "voter ID", "driving_licence": "driving licence",
            "itr": "income-tax return", "form16": "Form 16", "form26as": "Form 26AS", "ais": "AIS / TIS tax statement",
            "bank_statement": "bank statement", "fixed_deposit": "fixed-deposit receipt", "loan": "loan paper", "noc": "loan NOC / no-dues",
            "insurance": "insurance policy", "property": "property paper", "utility_bill": "utility bill", "marksheet": "marksheet",
            "degree": "degree / certificate", "salary_slip": "salary slip", "rent_agreement": "rent agreement", "vehicle": "vehicle RC",
            "gst_invoice": "GST invoice", "medical": "medical record", "ticket": "ticket", "otp": "one-time code", "offer": "offer / coupon",
        ][c] ?? c.replacingOccurrences(of: "_", with: " ")
    }

    // MARK: recognition

    static func rx(_ p: String, _ opts: NSRegularExpression.Options = [.caseInsensitive]) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: opts) }
    static let aadhaarNum = rx(#"(?<!\d)([2-9]\d{3})[ \-]?(\d{4})[ \-]?(\d{4})(?!\d)"#, [])
    static let panNum = rx(#"(?<![A-Z0-9])[A-Z]{3}[ABCFGHLJPTK][A-Z]\d{4}[A-Z](?![A-Z0-9])"#, [])
    static let ifsc = rx(#"(?<![A-Z0-9])[A-Z]{4}0[A-Z0-9]{6}(?![A-Z0-9])"#, [])
    static let gstin = rx(#"(?<![A-Z0-9])\d{2}[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z](?![A-Z0-9])"#, [])
    static let mrz = rx(#"P<IND[A-Z<]{5,}"#, [])
    static let dlNum = rx(#"(?<![A-Z0-9])[A-Z]{2}[ \-]?\d{2}[ \-]?(19|20)\d{2}[ \-]?\d{7}(?!\d)"#, [])
    static let epicNum = rx(#"(?<![A-Z0-9])[A-Z]{3}\d{7}(?!\d)"#, [])
    static let pnr = rx(#"\bPNR\b[^A-Za-z0-9]{0,12}([A-Z0-9]{6,10})"#)
    static let assessmentYear = rx(#"assessment\s+year\s*[:\-]?\s*(20\d{2})\s*[-–/]\s*(\d{2,4})"#)
    static let financialYear = rx(#"(?:financial|previous)\s+year\s*[:\-]?\s*(20\d{2})\s*[-–/]\s*(\d{2,4})"#)

    static func has(_ t: String, _ any: [String]) -> Bool { any.contains { t.contains($0) } }
    static func count(_ t: String, _ any: [String]) -> Int { any.filter { t.contains($0) }.count }
    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool { re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    /// Verhoeff checksum (Aadhaar's last digit).
    static func verhoeff(_ digits: String) -> Bool {
        let d: [[Int]] = [[0,1,2,3,4,5,6,7,8,9],[1,2,3,4,0,6,7,8,9,5],[2,3,4,0,1,7,8,9,5,6],[3,4,0,1,2,8,9,5,6,7],[4,0,1,2,3,9,5,6,7,8],
                          [5,9,8,7,6,0,4,3,2,1],[6,5,9,8,7,1,0,4,3,2],[7,6,5,9,8,2,1,0,4,3],[8,7,6,5,9,3,2,1,0,4],[9,8,7,6,5,4,3,2,1,0]]
        let p: [[Int]] = [[0,1,2,3,4,5,6,7,8,9],[1,5,7,6,2,8,3,0,9,4],[5,8,0,3,7,9,6,1,4,2],[8,9,1,6,0,4,3,5,2,7],[9,4,5,3,1,2,6,8,7,0],
                          [4,2,8,6,5,7,3,9,0,1],[2,7,9,3,8,0,6,4,1,5],[7,0,4,6,9,1,3,2,5,8]]
        var c = 0
        for (i, ch) in digits.reversed().enumerated() {
            guard let n = ch.wholeNumberValue else { return false }
            c = d[c][p[i % 8][n]]
        }
        return c == 0
    }

    static func hasAadhaarNumber(_ s: String) -> Bool {
        let ns = s as NSString
        for m in aadhaarNum.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let num = (1...3).map { ns.substring(with: m.range(at: $0)) }.joined()
            if verhoeff(num) { return true }
        }
        return false
    }

    /// Classifies from text (document text or OCR) and file name. `fallbackDate` is used when the text has no date.
    public static func recognize(text rawText: String, filename: String, fallbackDate: Date?, now: Date = Date()) -> Result? {
        let text = String(rawText.prefix(60_000))
        let t = text.lowercased()
        let name = normalizedName(filename)
        guard let cls = classify(text: text, lower: t, name: name) else { return nil }
        return retention(cls, text: text, lower: t, fallbackDate: fallbackDate, now: now)
    }

    /// Class from the file name only (locked PDFs, online-only files).
    public static func recognize(filename: String, fallbackDate: Date?, now: Date = Date()) -> Result? {
        guard let cls = classifyName(normalizedName(filename)) else { return nil }
        if transientClasses.contains(cls) {
            let maxFuture = Calendar(identifier: .gregorian).date(byAdding: .year, value: 15, to: now)
                ?? now.addingTimeInterval(15 * 366 * 86400)
            let futureFromName = DateScanner.dates(in: filename).map(\.date)
                .filter { $0 > now && $0 <= maxFuture }.max()
            if let futureFromName {
                return retention(cls, text: filename, lower: filename.lowercased(), fallbackDate: futureFromName, now: now)
            }
            // Without the text or an explicit future date in the name, don't let a name-only ticket expire on a file date.
            var r = retention(cls, text: "", lower: "", fallbackDate: nil, now: now)
            r.expires = nil
            return r
        }
        return retention(cls, text: "", lower: "", fallbackDate: fallbackDate, now: now)
    }

    static func normalizedName(_ f: String) -> String {
        " " + ((f as NSString).deletingPathExtension.lowercased()
            .replacingOccurrences(of: #"[_\-\.\(\)\[\]]+"#, with: " ", options: .regularExpression)) + " "
    }

    static func classify(text: String, lower t: String, name: String) -> String? {
        let short = t.count < 2500
        // Identity documents.
        if has(t, ["unique identification authority", "uidai", "e-aadhaar", "eaadhaar", "आधार"])
            && (hasAadhaarNumber(text) || has(t, ["enrolment", "enrollment", "vid :", "vid:", "aadhaar no", "your aadhaar"])) { return "aadhaar" }
        if has(t, ["aadhaar", "aadhar"]) && hasAadhaarNumber(text) && short && !has(t, ["statement of account", "ifsc"]) { return "aadhaar" }
        if matches(mrz, text) || (has(t, ["republic of india"]) && t.contains("passport") && has(t, ["date of expiry", "place of issue", "passport no"])) {
            return "passport"
        }
        if matches(panNum, text) && has(t, ["permanent account number", "income tax department", "आयकर विभाग"])
            && !has(t, ["assessment year", "statement of account"]) { return "pan" }
        if has(t, ["election commission of india", "elector photo identity", "elector's photo", "electors photo"]) { return "voter_id" }
        if has(t, ["driving licence", "driving license", "licence to drive"]) && (matches(dlNum, text) || has(t, ["transport", "rto", "cov", "dl no"])) {
            return "driving_licence"
        }
        // Tax.
        if has(t, ["indian income tax return acknowledgement", "itr-v", "itr v", "acknowledgement number"]) && t.contains("assessment year") { return "itr" }
        if has(t, ["form no. 16", "form no.16", "form 16 ", "form16"]) && has(t, ["tds", "section 203", "deductor", "employer"]) { return "form16" }
        if has(t, ["form 26as", "annual tax statement"]) { return "form26as" }
        if has(t, ["annual information statement", "taxpayer information summary"]) { return "ais" }
        if has(t, ["indian income tax return", "income tax return"]) && t.contains("assessment year") && has(t, ["schedule", "verification"]) { return "itr" }
        // Property / land records.
        let strongProperty = ["sale deed", "khasra", "khatauni", "jamabandi", "bhu naksha", "bhunaksha", "sub-registrar", "sub registrar",
                              "conveyance deed", "gift deed", "encumbrance certificate", "खसरा", "खतौनी", "जमाबंदी", "रजिस्ट्री", "नामांतरण", "दाखिल खारिज", "भू नक्शा"]
        if count(t, strongProperty) >= 1 && count(t, strongProperty + ["mutation", "patta", "registry", "tehsil", "plot no", "survey no", "stamp duty", "khata"]) >= 2 {
            return "property"
        }
        // Banking.
        let ifscFound = matches(ifsc, text)
        if has(t, ["no objection certificate", "no dues certificate", "loan closure", "loan foreclosure"]) { return "noc" }
        if has(t, ["fixed deposit", "term deposit"]) && has(t, ["maturity", "receipt", "advice", "deposit no", "rate of interest"]) { return "fixed_deposit" }
        if (ifscFound || has(t, ["ifsc"])) && has(t, ["statement of account", "account statement", "opening balance", "closing balance", "transaction details"]) {
            return "bank_statement"
        }
        if has(t, ["loan account", "sanction letter", "loan agreement", "repayment schedule", "amortization schedule"]) { return "loan" }
        // Insurance.
        if (has(t, ["policy no", "policy number"]) && has(t, ["sum assured", "premium", "insured", "nominee"]))
            || has(t, ["life insurance corporation of india", "irdai", "irda regn"]) && has(t, ["policy", "premium"]) { return "insurance" }
        // Vehicle.
        if (has(t, ["registration certificate", "certificate of registration", "form 23"]) && has(t, ["chassis", "engine no", "maker"]))
            || has(t, ["vehicle registration"]) && has(t, ["chassis"]) { return "vehicle" }
        // Travel & events.
        if has(t, ["electronic reservation slip", "irctc", "boarding pass", "e-ticket", "eticket", "date of journey", "journey date",
                   "redbus", "booking confirmation", "reservation confirmation", "event ticket"])
            && (matches(pnr, text) || has(t, ["boarding", "departure", "train no", "flight", "seat", "coach", "berth",
                                              "check-in", "check in", "event date", "venue", "hotel"])) { return "ticket" }
        if t.contains("pnr") && has(t, ["departure", "boarding", "train", "flight", "bus"]) && short { return "ticket" }
        // Pay & employment.
        if has(t, ["salary slip", "pay slip", "payslip", "salary statement"]) || (has(t, ["earnings"]) && has(t, ["deductions"]) && has(t, ["net pay", "net salary", "basic"])) {
            return "salary_slip"
        }
        // Education.
        if has(t, ["statement of marks", "marksheet", "mark sheet", "marks obtained", "grade card", "secondary school examination", "senior school certificate"]) {
            return "marksheet"
        }
        if has(t, ["degree of", "provisional certificate", "convocation", "has been conferred", "is hereby awarded"]) && has(t, ["university", "institute", "board"]) {
            return "degree"
        }
        // Housing.
        if has(t, ["rent agreement", "rental agreement", "lease agreement", "leave and licence", "leave and license"])
            || (t.contains("tenant") && has(t, ["landlord", "lessor", "licensor"])) { return "rent_agreement" }
        // Bills.
        let discoms = ["bses", "tata power", "msedcl", "mahavitaran", "jvvnl", "avvnl", "jdvvnl", "uppcl", "pspcl", "tangedco", "tneb", "bescom",
                       "cesc", "dhbvn", "uhbvn", "torrent power", "adani electricity", "tpddl", "wbsedcl", "apspdcl", "tsspdcl", "kseb", "cspdcl",
                       "pvvnl", "dvvnl", "mvvnl", "kesco", "mpez", "msedc", "electricity board", "vidyut", "बिजली"]
        let billCue = has(t, ["consumer no", "consumer number", "ca no", "k no", "k. no", "account no", "bill no", "bill number"])
        if billCue && (has(t, ["kwh", "units consumed", "meter reading"]) || has(t, discoms)) { return "utility_bill" }
        if has(t, ["bill date", "billing date", "bill period"]) && has(t, ["due date", "amount due", "pay by"])
            && has(t, ["airtel", "jio", "vodafone", "vi ", "bsnl", "mtnl", "igl", "indraprastha gas", "mahanagar gas", "water", "broadband", "postpaid"]) {
            return "utility_bill"
        }
        // GST invoice.
        if matches(gstin, text) && has(t, ["invoice", "bill of supply", "tax invoice"]) { return "gst_invoice" }
        // Medical.
        let med = count(t, ["patient", "diagnosis", "prescription", "haemoglobin", "hemoglobin", "pathology", "laboratory", "discharge summary",
                            "blood group", "investigation", "radiology", "mri", "x-ray", "dr.", "hospital", "clinic", "reference range", "specimen"])
        if med >= 3 && has(t, ["patient", "diagnosis", "prescription", "reference range", "discharge summary", "specimen"]) { return "medical" }
        // One-time codes and offers (short messages / screenshots).
        if t.count < 1200, has(t, ["otp", "one time password", "one-time password", "verification code"]) && has(t, ["valid", "do not share", "don't share", "expires"]) {
            return "otp"
        }
        if t.count < 1500, has(t, ["coupon code", "use code", "offer valid till", "offer valid until", "promo code", "% off"]) && has(t, ["valid", "expires", "till", "until"]) {
            return "offer"
        }
        return classifyName(name)
    }

    static func classifyName(_ n: String) -> String? {
        func w(_ words: [String]) -> Bool { words.contains { n.contains($0) } }
        if w(["aadhaar", "aadhar", "adhaar", "adhar card", "eaadhaar", "uidai"]) { return "aadhaar" }
        if w([" pan card", "pancard", " pan no"]) { return "pan" }
        if w(["passport"]) { return "passport" }
        if w(["voter id", "voterid", "voter card", " epic "]) { return "voter_id" }
        if w(["driving licence", "driving license", "drivinglicence", "drivinglicense", "dl no"]) { return "driving_licence" }
        if w(["itr v", "itrv", " itr ", "itr1", "itr2", "itr3", "itr4", "income tax return", "itr acknowledgement"]) { return "itr" }
        if w(["form16", "form 16"]) { return "form16" }
        if w(["26as"]) { return "form26as" }
        if w([" ais ", " tis "]) { return "ais" }
        if w(["sale deed", "land registry", "khasra", "khatauni", "jamabandi", "naksha", "patta", "mutation", "property deed", "property paper"]) { return "property" }
        if w(["bank statement", "account statement", "acctstmt", "acct stmt", "estatement", "passbook"]) { return "bank_statement" }
        if w(["fixed deposit", " fd receipt", " fdr "]) { return "fixed_deposit" }
        if w([" noc ", "no dues", "no objection"]) { return "noc" }
        if w(["insurance", " lic ", "policy schedule", "policy bond", "insurance policy"]) { return "insurance" }
        if w(["electricity bill", "light bill", "bijli", "power bill", "water bill", "gas bill"]) { return "utility_bill" }
        if w(["marksheet", "mark sheet", "marks card", "grade card", "exam result", "board result"]) { return "marksheet" }
        if w(["degree", "diploma", "convocation"]) { return "degree" }
        if w(["salary slip", "salaryslip", "payslip", "pay slip"]) { return "salary_slip" }
        if w(["rent agreement", "rental agreement", "lease agreement"]) { return "rent_agreement" }
        if w(["registration certificate", "vehicle rc", " rc book", "rc card"]) { return "vehicle" }
        if w(["flight ticket", "train ticket", "bus ticket", "air ticket", "movie ticket", " pnr", "boarding pass", "eticket", "e ticket", "irctc",
              "flight booking", "hotel booking"]) { return "ticket" }
        if w(["prescription", "lab report", "blood report", "discharge summary", "medical report"]) { return "medical" }
        return nil
    }

    // MARK: retention

    static func retention(_ cls: String, text: String, lower t: String, fallbackDate: Date?, now: Date) -> Result {
        var r = Result(docClass: cls, expires: nil, keyDate: nil, permanent: permanentClasses.contains(cls))
        let all = DateScanner.dates(in: text)
        let maxFuture = Calendar(identifier: .gregorian).date(byAdding: .year, value: 15, to: now)
            ?? now.addingTimeInterval(15 * 366 * 86400)
        let newest = all.filter { $0.date <= maxFuture }.map(\.date).max()
        func near(_ labels: [String]) -> Date? {
            DateScanner.dateNear(labels, in: text).flatMap { $0 <= maxFuture ? $0 : nil }
        }
        func add(_ d: Date?, months: Int = 0, days: Int = 0, years: Int = 0) -> Date? {
            d.flatMap { Calendar.current.date(byAdding: DateComponents(year: years, month: months, day: days), to: $0) }
        }
        switch cls {
        case "ticket":
            let travel = near([
                "date of journey", "journey date", "doj", "departure", "date of departure", "scheduled departure",
                "date of travel", "travel date", "boarding date", "dep date", "flight date",
                "check-in", "check in", "checkin", "event date", "show date",
                "valid until", "valid through", "valid till"
            ])
            r.keyDate = travel ?? newest ?? fallbackDate
            r.expires = add(r.keyDate, months: 6)
        case "otp", "offer":
            if let explicit = near(["valid until", "valid through", "valid till", "valid thru", "expires on", "expiry date",
                                    "offer valid till", "offer valid until"]) {
                r.keyDate = explicit
                r.expires = explicit
            } else {
                r.keyDate = newest ?? fallbackDate
                r.expires = add(r.keyDate, days: 30)
            }
        case "utility_bill":
            r.keyDate = near(["bill date", "billing date", "date of bill", "bill dt", "issue date"]) ?? newest ?? fallbackDate
            r.expires = add(r.keyDate, months: 12)
        case _ where taxClasses.contains(cls):
            if has(t, ["schedule fa", "foreign asset", "foreign assets", "foreign source income", "schedule fsi", "schedule tr"]) {
                r.permanent = true; return r
            }
            r.keyDate = assessmentYearEnd(text) ?? newest ?? fallbackDate
            r.expires = add(r.keyDate, years: 8)
        case "fixed_deposit":
            r.keyDate = near(["maturity date", "date of maturity", "maturity", "matures on", "valid until", "valid through"])
                ?? newest ?? fallbackDate
            r.expires = add(r.keyDate, years: 8)
        case "bank_statement", "salary_slip":
            r.keyDate = newest ?? fallbackDate
            r.expires = add(r.keyDate, years: 8)
        case "insurance", "rent_agreement", "loan":
            let end = near(["valid until", "valid through", "valid till", "expiry date", "maturity date", "maturity", "end date", "policy end"])
            r.keyDate = end ?? newest ?? fallbackDate
            if let end { r.expires = end }
        default:
            r.keyDate = newest
        }
        return r
    }

    /// "Assessment Year 2024-25" → 31 March 2025; "Financial Year 2023-24" → 31 March 2025 (its assessment year's end).
    static func assessmentYearEnd(_ text: String) -> Date? {
        let ns = text as NSString
        if let m = assessmentYear.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), let y = Int(ns.substring(with: m.range(at: 1))) {
            return DateSanity.make(y + 1, 3, 31)
        }
        if let m = financialYear.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), let y = Int(ns.substring(with: m.range(at: 1))) {
            return DateSanity.make(y + 2, 3, 31)
        }
        return nil
    }
}

/// Finds dates written the Indian way (day first) and ISO dates in free text.
public enum DateScanner {
    static let months = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "sept": 9, "oct": 10, "nov": 11, "dec": 12]
    static let numeric = try! NSRegularExpression(pattern: #"(?<!\d)(\d{1,2})[\-/\.](\d{1,2})[\-/\.](\d{4}|\d{2})(?!\d)"#)
    static let iso = try! NSRegularExpression(pattern: #"(?<!\d)(\d{4})[\-/\.](\d{1,2})[\-/\.](\d{1,2})(?!\d)"#)
    static let named = try! NSRegularExpression(pattern: #"(?<!\d)(\d{1,2})(?:st|nd|rd|th)?[\-/ ,]*([A-Za-z]{3,9})[\-/ ,]*(\d{4}|\d{2})(?!\d)"#)
    static let namedUS = try! NSRegularExpression(pattern: #"\b([A-Za-z]{3,9})\.? (\d{1,2}),? (\d{4})(?!\d)"#)

    public static func dates(in text: String) -> [(date: Date, location: Int)] {
        let ns = text as NSString
        let range = NSRange(location: 0, length: min(ns.length, 60_000))
        var out: [(Date, Int)] = []
        func year(_ s: String) -> Int? { guard let y = Int(s) else { return nil }; return s.count == 2 ? (y >= 50 ? 1900 + y : 2000 + y) : y }
        func month(_ s: String) -> Int? {
            let l = s.lowercased()
            if let m = months[l] { return m }
            return ["january": 1, "february": 2, "march": 3, "april": 4, "june": 6, "july": 7, "august": 8, "september": 9,
                    "october": 10, "november": 11, "december": 12][l]
        }
        for m in numeric.matches(in: text, range: range) {
            guard let d = Int(ns.substring(with: m.range(at: 1))), let mo = Int(ns.substring(with: m.range(at: 2))),
                  let y = year(ns.substring(with: m.range(at: 3))), let date = DateSanity.make(y, mo, d) else { continue }
            out.append((date, m.range.location))
        }
        for m in iso.matches(in: text, range: range) {
            guard let y = Int(ns.substring(with: m.range(at: 1))), let mo = Int(ns.substring(with: m.range(at: 2))),
                  let d = Int(ns.substring(with: m.range(at: 3))), let date = DateSanity.make(y, mo, d) else { continue }
            out.append((date, m.range.location))
        }
        for m in named.matches(in: text, range: range) {
            guard let d = Int(ns.substring(with: m.range(at: 1))), let mo = month(ns.substring(with: m.range(at: 2))),
                  let y = year(ns.substring(with: m.range(at: 3))), let date = DateSanity.make(y, mo, d) else { continue }
            out.append((date, m.range.location))
        }
        for m in namedUS.matches(in: text, range: range) {
            guard let mo = month(ns.substring(with: m.range(at: 1))), let d = Int(ns.substring(with: m.range(at: 2))),
                  let y = Int(ns.substring(with: m.range(at: 3))), let date = DateSanity.make(y, mo, d) else { continue }
            out.append((date, m.range.location))
        }
        return out.filter { $0.0 >= DateSanity.earliest }.sorted { $0.1 < $1.1 }.map { (date: $0.0, location: $0.1) }
    }

    /// The first date within ~80 characters after one of the labels.
    public static func dateNear(_ labels: [String], in text: String) -> Date? {
        let lowerStr = text.lowercased()
        let lower = lowerStr as NSString
        let all = dates(in: lowerStr)
        for l in labels {
            var search = NSRange(location: 0, length: lower.length)
            while true {
                let r = lower.range(of: l, options: [], range: search)
                if r.location == NSNotFound { break }
                if let d = all.first(where: { $0.location >= r.location && $0.location - (r.location + r.length) <= 80 }) { return d.date }
                let next = r.location + r.length
                search = NSRange(location: next, length: lower.length - next)
            }
        }
        return nil
    }
}

extension MediaRecord {
    /// The day a ticket was for. `expires` is later: tickets are worth keeping for six months after the trip (see `retention`).
    public var ticketDay: Date? {
        guard docClass == "ticket", let expires else { return nil }
        return Calendar.current.date(byAdding: .month, value: -6, to: expires)
    }
}
