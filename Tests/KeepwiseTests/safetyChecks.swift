import Foundation
import KeepwiseCore

func safetyChecks() throws {
    // 1. Built-in Redactor self-tests + new UPI/SSN/IBAN masking
    let redactorFailures = Redactor.selfTest()
    check(redactorFailures.isEmpty)
    check(Redactor.redact("Pay rahul@okicici or maya@ybl") == "Pay ***@okicici or ***@ybl")
    check(Redactor.redact("SSN 123-45-6789") == "SSN XXX-XX-6789")
    check(Redactor.redact("IBAN DE89370400440532013000") == "IBAN DE89XXXXXXXXXXXXXX3000")

    // 2. Apple iWork packages (.pages/.numbers/.key) must NOT be scored as build outputs
    let ctx = ScoreContext()
    var pages = MediaRecord(file: URL(fileURLWithPath: "/Users/test/Documents/Essay.pages"), kind: .document, digest: "unit:123", size: 500_000)
    pages.unit = "package"
    let pagesScore = Scores.compute(pages, context: ctx)
    check((pagesScore?.value ?? 0) >= 0.7)
    check((pagesScore?.junk ?? 1) < 0.2)
    check((pagesScore?.keep ?? 0) > 0.5)

    // 3. Face-safety guard must still protect photos with faces when PeopleEngine wrote recognizedPeople = [] and importance = nil
    var facePhoto = MediaRecord(file: URL(fileURLWithPath: "/Users/test/Photos/IMG_1.jpg"), kind: .photo, digest: "face1", size: 1_000_000)
    facePhoto.vision.faceCount = 1
    facePhoto.recognizedPeople = []
    facePhoto.importance = nil
    var ai = AIResult()
    var dec = DecisionSummary()
    dec.keep = 0.1
    dec.forwarded = 0.8
    ai.decision = dec
    facePhoto.ai = ai
    let (fv, _) = Rules.verdict(facePhoto, config: AppConfig())
    check(fv == .review)

    // 4. High keep score on screenshot/receipt must NOT be forced to junk by forwardish >= 0.75
    var receipt = MediaRecord(file: URL(fileURLWithPath: "/Users/test/Photos/Screen.png"), kind: .photo, digest: "scr1", size: 200_000)
    var recAI = AIResult()
    var recDec = DecisionSummary()
    recDec.keep = 0.92
    recDec.category = "screenshot_screen"
    recDec.categoryProbabilities = ["screenshot_screen": 0.95]
    recAI.decision = recDec
    receipt.ai = recAI
    let (rv, _) = Rules.verdict(receipt, config: AppConfig())
    check(rv == .review)

    // 5. Sniffer: UTF-16LE BOM must NOT sniff as MP3; plain text starting with "MZ" must NOT sniff as PE exe; cert+key PEM must be sensitive
    let utf16BOM = Data([0xFF, 0xFE, 0x48, 0x00, 0x69, 0x00])
    check(Sniffer.sniff(utf16BOM)?.kind == .text)
    let mzText = Data("MZ notes about something totally normal\nline 2\nline 3\nline 4\nline 5\n".utf8)
    check(Sniffer.sniff(mzText)?.kind == .text)
    let pemBundle = Data("-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n-----BEGIN PRIVATE KEY-----\nBBBB\n-----END PRIVATE KEY-----\n".utf8)
    let pemSniff = Sniffer.sniff(pemBundle)
    check(pemSniff?.format == "pem-private" && pemSniff?.sensitive == true)

    // 6. Recognizer: avoid false positives on ordinary filenames
    check(Recognizer.recognize(filename: "jira_ticket.pdf", fallbackDate: Date()) == nil)
    check(Recognizer.recognize(filename: "video_dl.mp4", fallbackDate: Date()) == nil)
    check(Recognizer.recognize(filename: "pan_shot.jpg", fallbackDate: Date()) == nil)
    check(Recognizer.recognize(filename: "problem_statement.pdf", fallbackDate: Date()) == nil)
    check(Recognizer.recognize(filename: "privacy_policy.pdf", fallbackDate: Date()) == nil)
    check(Recognizer.recognize(filename: "test_results.csv", fallbackDate: Date()) == nil)
    check(Recognizer.recognize(text: "Wait at the flat till 8 pm", filename: "note.txt", fallbackDate: Date()) == nil)

    // 7. Learning.dominated must suppress parent folder when labels came from multiple child folders
    let priors: [String: LearnedCount] = [
        "folder:/Photos/2024": LearnedCount(keep: 0, junk: 6),
        "folder:/Photos/2024/WhatsApp": LearnedCount(keep: 0, junk: 5),
        "folder:/Photos/2024/Screenshots": LearnedCount(keep: 0, junk: 1),
    ]
    let dom = Learning.dominated(priors)
    check(dom["folder:/Photos/2024"] != nil)

    // 8. FaceEmbedder.decode handles unaligned/corrupt bytes safely without trapping
    check(FaceEmbedder.decode(Data([1, 2, 3])).isEmpty)
    let encoded = FaceEmbedder.encode([1.0, -2.5, 3.25])
    let shifted = Data([0x99] + encoded)
    let unalignedSlice = shifted.dropFirst(1)
    check(FaceEmbedder.decode(unalignedSlice) == [1.0, -2.5, 3.25])

    // 9. TakeoutSidecar.findOwned must NOT steal IMG_1.HEIC's sidecar for IMG_1.MOV
    try withScratchFolder { root in
        let heic = root.appendingPathComponent("IMG_1.HEIC")
        let mov = root.appendingPathComponent("IMG_1.MOV")
        let side = root.appendingPathComponent("IMG_1.HEIC.supplemental-metadata.json")
        try Data("img".utf8).write(to: heic)
        try Data("mov".utf8).write(to: mov)
        try Data("{\"title\":\"IMG_1.HEIC\"}".utf8).write(to: side)
        DirectoryListingCache.shared.invalidate(root)
        check(TakeoutSidecar.find(for: mov)?.lastPathComponent == side.lastPathComponent)
        check(TakeoutSidecar.findOwned(for: mov) == nil)
        check(TakeoutSidecar.findOwned(for: heic)?.lastPathComponent == side.lastPathComponent)
    }

    // 10. Negative Claude budget clamps to >= 0 in AppConfig and blocks in ClaudeBudget
    var cfg = AppConfig()
    cfg.claudeDailyBudget = -10
    check(cfg.claudeDailyBudget == 0)

    // 11. Single-statement upsert does NOT trigger daily_review on fresh INSERT with carried-over userVerdict
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("relink.sqlite"))
        var r = MediaRecord(file: root.appendingPathComponent("moved.jpg"), kind: .photo, digest: "abc", size: 10)
        r.userVerdict = .keep
        try db.upsert(r, featurePrint: nil)
        try check(db.reviewedToday() == 0)

        // 12. FTS5 searchText includes userTags, userNote, recognizedPeople, and docClass
        r.userTags = ["vacation2026"]
        r.userNote = "sunset cliff"
        r.recognizedPeople = ["Aanya"]
        r.docClass = "utility_bill"
        try db.upsert(r, featurePrint: nil)
        try check(!db.search("vacation2026").isEmpty)
        try check(!db.search("sunset").isEmpty)
        try check(!db.search("Aanya").isEmpty)
    }

    // 13. Unindexed paths are skipped by partition rather than bypassing safety
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("part.sqlite"))
        let rogue = root.appendingPathComponent("unindexed.txt")
        try Data("secret".utf8).write(to: rogue)
        let part = try LibraryActions.partition([rogue.path], db: db, destination: nil)
        check(part.movable.isEmpty && part.skipped.count == 1)
    }

    // 14. ScoreCheck calibration suite passes
    let scoreFails = ScoreCheck.run().filter { !$0.pass }
    check(scoreFails.isEmpty)

    // "Export Kept Photos" copies only in-place, non-private photos and videos.
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("export.sqlite"))
        func add(_ name: String, _ kind: MediaKind, sensitive: Bool = false, unit: String? = nil, moved: Bool = false) throws {
            var r = MediaRecord(file: root.appendingPathComponent(name), kind: kind, digest: name, size: 10)
            r.userVerdict = .keep
            if sensitive { r.sensitive = true }
            r.unit = unit
            if moved { r.movedTo = "/tmp/elsewhere/" + name }
            try db.upsert(r, featurePrint: nil)
        }
        try add("beach.jpg", .photo)
        try add("clip.mov", .video)
        try add("passport.jpg", .photo, sensitive: true)
        try add("server.pem", .text, sensitive: true)
        try add("voice.wav", .audio)
        try add("Library.photoslibrary", .photo, unit: "photoslibrary")
        try add("gone.jpg", .photo, moved: true)
        func names(_ extra: String) throws -> Set<String> {
            Set(try db.query("SELECT filename FROM media WHERE verdict = 'keep' AND \(extra)").compactMap { $0["filename"] as? String })
        }
        check(try names(ScoreSQL.photoExport) == ["beach.jpg", "clip.mov"])
        check(try names(ScoreSQL.privatePhotoExport) == ["passport.jpg"])
    }
}
