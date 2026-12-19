import Foundation

/// Cheap, explainable rules computed before any cloud model sees the file.
/// Scores are 0…1 "how likely", each with human-readable reasons shown in the app.
public enum HeuristicRules {
    /// Android: IMG-20240512-WA0001.jpg · iPhone/Desktop export: "WhatsApp Image 2024-05-12 at 10.15.01 AM.jpeg"
    static let waName = try! NSRegularExpression(
        pattern: #"(^(IMG|VID|AUD|PTT|DOC|STK)-\d{8}-WA\d{3,5})|(^WhatsApp (Image|Video|Audio|Ptt) \d{4}-\d{2}-\d{2} at )"#,
        options: [.caseInsensitive])
    static let screenshotName = try! NSRegularExpression(
        pattern: #"(screenshot|screen[ _-]?shot|screen[ _-]?recording|scr_\d|svid_\d|capture d.?[ée]cran)"#,
        options: [.caseInsensitive])
    /// Common phone screen widths (portrait) — exact pixel widths screenshots come out at.
    static let phoneScreenWidths: Set<Int> = [640, 720, 750, 828, 1080, 1125, 1170, 1179, 1206, 1220, 1242, 1260, 1284, 1290, 1320, 1440]
    /// Longest side WhatsApp re-encodes photos to (standard quality ≈1600, older/low ≈1280, HD ≈ 2560/4096).
    static let whatsappLongSides: Set<Int> = [1600, 1280, 1599, 2560]

    public static func evaluate(_ r: MediaRecord) -> Heuristics {
        let name = r.filename
        let range = NSRange(name.startIndex..., in: name)
        let pathLower = r.path.lowercased()
        let longSide = max(r.width ?? 0, r.height ?? 0)
        let shortSide = min(r.width ?? 0, r.height ?? 0)

        // WhatsApp
        var wa = 0.0, waWhy: [String] = []
        if waName.firstMatch(in: name, range: range) != nil { wa += 0.65; waWhy.append("WhatsApp file name pattern (\(name.prefix(20))…)") }
        if pathLower.contains("whatsapp") { wa += 0.3; waWhy.append("inside a WhatsApp folder") }
        if let f = r.takeout?.deviceFolder, f.lowercased().contains("whatsapp") { wa += 0.5; waWhy.append("Google Photos says it was uploaded from the phone folder “\(f)”") }
        if r.kind == .photo, !r.camera.hasExif, ["jpg", "jpeg"].contains(r.ext) {
            wa += 0.15; waWhy.append("JPEG with no camera EXIF (messaging apps strip it)")
        }
        if r.kind == .photo, whatsappLongSides.contains(longSide) { wa += 0.15; waWhy.append("long side is \(longSide)px, WhatsApp's resize size") }
        if r.gps == nil, r.camera.dateTaken == nil, r.kind == .photo { wa += 0.05 }

        // Screenshot / screen recording
        var ss = 0.0, ssWhy: [String] = []
        if screenshotName.firstMatch(in: name, range: range) != nil || pathLower.contains("/screenshots/") {
            ss += 0.7; ssWhy.append("screenshot file name or folder")
        }
        if r.camera.userComment?.lowercased() == "screenshot" { ss += 0.7; ssWhy.append("iOS marks it as a screenshot in EXIF") }
        if r.kind == .photo, r.ext == "png", r.camera.make == nil { ss += 0.2; ssWhy.append("PNG without camera data") }
        if shortSide > 0, phoneScreenWidths.contains(shortSide) {
            let ratio = Double(longSide) / Double(shortSide)
            if ratio > 1.95 && ratio < 2.4 && r.camera.make == nil { ss += 0.3; ssWhy.append("phone-screen shape \(shortSide)×\(longSide)") }
        }
        if r.vision.isUtility == true { ss += 0.15; ssWhy.append("Apple Vision flags it as a utility image") }
        if r.vision.textLineCount >= 8 && r.vision.faceCount == 0 { ss += 0.1; ssWhy.append("\(r.vision.textLineCount) lines of text, no faces") }

        let documentLikely = r.vision.isUtility == true && r.vision.textLineCount >= 5 && r.vision.faceCount == 0
        let cameraOriginal = r.camera.make != nil && r.camera.dateTaken != nil && wa < 0.5 && ss < 0.5

        return Heuristics(
            whatsapp: Signal(score: min(1, wa), reasons: waWhy),
            screenshot: Signal(score: min(1, ss), reasons: ssWhy),
            documentLikely: documentLikely,
            cameraOriginal: cameraOriginal)
    }
}
