import Foundation

/// Synthetic files with known "right answers", to calibrate the keep model (`keepwise score-check`).
public enum ScoreCheck {
    public struct Case: Sendable {
        public var name: String
        /// Target keep probability (nil: shown for information only).
        public var target: Double?
        public var record: MediaRecord
        public var context: ScoreContext
    }

    public struct Result: Sendable {
        public var name: String
        public var target: Double?
        public var scores: FileScores
        public var breakdown: Scores.Breakdown
        public var pass: Bool { target.map { abs((scores.keep ?? 0) - $0) <= 0.05 } ?? true }
    }

    public static let tolerance = 0.05

    public static func run(weights: ScoreWeights = .standard) -> [Result] {
        cases().map { c in
            var ctx = c.context; ctx.weights = weights
            let (s, b) = Scores.breakdown(c.record, context: ctx)
            return Result(name: c.name, target: c.target, scores: s ?? FileScores(), breakdown: b)
        }
    }

    public static func cases(now: Date = Date(timeIntervalSince1970: 1_796_860_800)) -> [Case] {   // 2026-12-10
        let day = 86400.0
        let home = "/Users/me"
        func ago(_ d: Double) -> Date { now.addingTimeInterval(-d * day) }
        func rec(_ path: String, _ kind: MediaKind, size: Int64) -> MediaRecord {
            let url = URL(fileURLWithPath: path)
            var r = MediaRecord(path: path, filename: url.lastPathComponent, folder: url.deletingLastPathComponent().path,
                                kind: kind, ext: url.pathExtension.lowercased(), sha256: "x", sizeBytes: size)
            r.heuristics = Heuristics(whatsapp: Signal(score: 0, reasons: []), screenshot: Signal(score: 0, reasons: []),
                                      documentLikely: false, cameraOriginal: false)
            return r
        }
        func ai(keep: Double, category: String, _ set: (inout DecisionSummary) -> Void = { _ in }) -> AIResult {
            var d = DecisionSummary(); d.keep = keep; d.category = category; d.categoryProbabilities = [category: 0.9]
            set(&d)
            var a = AIResult(); a.decision = d; return a
        }
        var base = ScoreContext(); base.now = now
        var out: [Case] = []

        // 1. Family camera photo with Papa and Mummy, two years old.
        var photo = rec("\(home)/Pictures/2024/Diwali/IMG_4512.HEIC", .photo, size: 3_800_000)
        photo.heuristics?.cameraOriginal = true
        photo.camera.make = "Apple"; photo.camera.dateTaken = ago(770)
        photo.bestDate = ago(770); photo.fileModified = ago(770)
        photo.recognizedPeople = ["Papa", "Mummy"]; photo.importance = 0.9
        photo.ai = ai(keep: 0.9, category: "people_family") { $0.peoplePresent = 0.97; $0.quality = 3.1 }
        photo.vision.sharpness = 40
        out.append(Case(name: "family camera photo", target: 0.95, record: photo, context: base))

        // 2. Forwarded good-morning meme in WhatsApp Images.
        var meme = rec("\(home)/Pictures/WhatsApp Images/IMG-20250114-WA0031.jpg", .photo, size: 95_000)
        meme.heuristics?.whatsapp = Signal(score: 0.95, reasons: ["WhatsApp file name pattern"])
        meme.bestDate = ago(330); meme.fileModified = ago(330)
        meme.ai = ai(keep: 0.05, category: "meme_greeting") { $0.forwarded = 0.95; $0.peoplePresent = 0.05 }
        meme.vision.sharpness = 30
        out.append(Case(name: "forwarded meme", target: 0.02, record: meme, context: base))

        // 3. IRCTC train ticket for a trip in March 2024.
        var ticket = rec("\(home)/Downloads/ticket_PNR4521889.pdf", .document, size: 180_000)
        ticket.docClass = "ticket"
        ticket.expires = ISO8601DateFormatter().date(from: "2024-03-15T00:00:00Z")
        var o = FileOrigin()
        o.created = ago(1025); o.downloaded = ago(1025); o.lastUsed = ago(1002); o.useCount = 2
        o.whereFrom = ["https://www.irctc.co.in/eticketing"]; o.quarantineAgent = "Safari"
        ticket.origin = o; ticket.fileModified = ago(1025); ticket.bestDate = ago(1025)
        ticket.ai = ai(keep: 0.25, category: "travel_tickets") { $0.outdated = 0.85; $0.importantDocument = 0.3; $0.personal = 0.5 }
        out.append(Case(name: "old train ticket", target: 0.03, record: ticket, context: base))

        // 4. Spreadsheet of a project worked on all week.
        var sheet = rec("\(home)/Work/Budget2027/plan.xlsx", .spreadsheet, size: 450_000)
        o = FileOrigin(); o.created = ago(60); o.lastUsed = ago(1); o.useCount = 25
        sheet.origin = o; sheet.fileModified = ago(1); sheet.bestDate = ago(1)
        sheet.ai = ai(keep: 0.75, category: "work_project") { $0.personal = 0.6; $0.importantDocument = 0.2 }
        var hot = base; hot.folderHeat[sheet.folder] = 8; hot.folderHeat["\(home)/Work"] = 5
        out.append(Case(name: "active project spreadsheet", target: 0.9, record: sheet, context: hot))

        // 5. A PDF downloaded months ago and never opened.
        var pdf = rec("\(home)/Downloads/whitepaper-cloud-2026.pdf", .document, size: 2_400_000)
        o = FileOrigin(); o.created = ago(200); o.downloaded = ago(200)
        o.whereFrom = ["https://www.example.com/resources/whitepaper.pdf"]; o.quarantineAgent = "Google Chrome"
        pdf.origin = o; pdf.fileModified = ago(200); pdf.bestDate = ago(200)
        pdf.ai = ai(keep: 0.4, category: "reference_manual") { $0.personal = 0.05; $0.forwarded = 0.2 }
        var dl = base; dl.folderHeat[pdf.folder] = 0.6
        out.append(Case(name: "download PDF never opened", target: 0.3, record: pdf, context: dl))

        // Information only: same files without Gemini, and a few others.
        var p2 = photo; p2.ai = nil
        out.append(Case(name: "  family photo, no Gemini", target: nil, record: p2, context: base))
        var s2 = sheet; s2.ai = nil
        out.append(Case(name: "  project sheet, no Gemini", target: nil, record: s2, context: hot))
        var f2 = pdf; f2.ai = nil
        out.append(Case(name: "  download PDF, no Gemini", target: nil, record: f2, context: dl))
        var aad = rec("\(home)/Documents/IDs/aadhaar_scan.pdf", .document, size: 900_000)
        aad.docClass = "aadhaar"; aad.content = FileContent(); aad.content?.scanned = true
        aad.fileModified = ago(1500); aad.bestDate = ago(1500)
        out.append(Case(name: "  Aadhaar scan, no Gemini", target: nil, record: aad, context: base))
        var dmg = rec("\(home)/Downloads/Zoom-6.2.dmg", .installer, size: 160_000_000)
        o = FileOrigin(); o.downloaded = ago(400); o.quarantineAgent = "Safari"; dmg.origin = o; dmg.fileModified = ago(400)
        out.append(Case(name: "  old installer", target: nil, record: dmg, context: base))
        var blur = rec("\(home)/Pictures/2023/IMG_0091.JPG", .photo, size: 2_900_000)
        blur.heuristics?.cameraOriginal = true; blur.camera.make = "Apple"; blur.vision.sharpness = 4
        blur.bestDate = ago(1000); blur.fileModified = ago(1000)
        blur.ai = ai(keep: 0.3, category: "home_daily") { $0.quality = 1.2; $0.accidental = 0.4 }
        out.append(Case(name: "  blurry camera photo", target: nil, record: blur, context: base))
        var sent = meme; sent.folder = "\(home)/Pictures/WhatsApp Images/Sent"; sent.ai = nil
        var learned = base; learned.priors["folder:\(sent.folder)"] = LearnedCount(keep: 0, junk: 14)
        out.append(Case(name: "  WhatsApp Sent, 14/14 junked", target: nil, record: sent, context: learned))
        return out
    }
}
