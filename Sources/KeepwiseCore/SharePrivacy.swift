import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Explicitly opt into original metadata. Never implicitly substitute an original on conversion failure.
public enum SharePrivacy {
    public static func eligible(_ r: MediaRecord) -> Bool {
        guard r.sensitive != true, r.unit == nil, r.movedTo == nil, r.missing != true,
              !r.sha256.hasPrefix("cloud:"), r.content?.dataless != true else {
            return false
        }
        let fileURL = URL(fileURLWithPath: r.path)
        if LibraryActions.isSymlink(fileURL) || CloudPlaceholder.isDataless(fileURL) {
            return false
        }
        return true
    }

    public static func csv(_ records: [MediaRecord], includeDetails: Bool = false) -> String {
        let safe = records.filter(eligible)
        if includeDetails { return LibraryActions.csv(safe) }
        var output = "kind,verdict,size_bytes\n"
        for r in safe {
            output += "\(r.kind.rawValue),\(r.effectiveVerdict?.rawValue ?? ""),\(r.sizeBytes)\n"
        }
        return output
    }

    /// The list as a spreadsheet for people: plain column names, dates that Excel and Numbers understand, and file
    /// names. Folders, places, people and descriptions only when asked for. (`csv` is the version for scripts.)
    public static func spreadsheet(_ records: [MediaRecord], includeDetails: Bool, choice: (Verdict) -> String) -> String {
        func cell(_ raw: String?) -> String {
            var s = raw ?? ""
            // A cell that starts like a formula would run as one.
            if let lead = s.first(where: { !$0.isWhitespace }), "=+-@".contains(lead) || s.first == "\t" || s.first == "\r" { s = "'" + s }
            return "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd HH:mm"
        var head = ["Name", "Type", "Date", "Size (bytes)", "Your choice", "Suggestion"]
        if includeDetails { head += ["Folder", "Title", "Description", "Category", "Place", "Latitude", "Longitude", "Camera", "People", "Tags"] }
        var out = "\u{FEFF}" + head.joined(separator: ",") + "\r\n"   // the mark makes Excel read accents correctly
        for r in records.filter(eligible) {
            var suggested = r; suggested.userVerdict = nil
            var row = [cell((r.path as NSString).lastPathComponent), cell(r.kind.title), cell(r.bestDate.map(day.string)), "\(r.sizeBytes)",
                       cell(r.userVerdict.map(choice)), cell(suggested.effectiveVerdict.map(choice))]
            if includeDetails {
                row += [cell((r.path as NSString).deletingLastPathComponent), cell(r.ai?.description?.title), cell(r.ai?.description?.description),
                        cell(r.ai?.decision?.category), cell(r.place?.formatted),
                        r.gps.map { "\($0.latitude)" } ?? "", r.gps.map { "\($0.longitude)" } ?? "",
                        cell([r.camera.make, r.camera.model].compactMap { $0 }.joined(separator: " ")),
                        cell(r.people.joined(separator: "; ")), cell(((r.ai?.description?.tags ?? []) + (r.userTags ?? [])).joined(separator: "; "))]
            }
            out += row.joined(separator: ",") + "\r\n"
        }
        return out
    }

    /// Render pixels into a new JPEG so GPS, EXIF, IPTC and XMP dictionaries aren't copied.
    public static func writePhoto(_ r: MediaRecord, to url: URL) throws {
        guard eligible(r), r.kind == .photo else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let src = URL(fileURLWithPath: r.path)
        guard !LibraryActions.isSymlink(src), !CloudPlaceholder.isDataless(src) else {
            throw CocoaError(.fileReadNoPermission)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: src.path, isDirectory: &isDir), !isDir.boolValue else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        guard !r.sha256.isEmpty, !r.sha256.hasPrefix("cloud:"), !r.sha256.hasPrefix("unit:") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let actualDigest = r.sha256.hasPrefix("q:") ? (try? Hashing.sha256(of: src)) : Hashing.fullSHA256(src)
        guard actualDigest == r.sha256 else {
            throw LibraryRecovery.problem("The photo changed on disk since it was scanned. Scan again before sharing.")
        }
        guard let image = ImageMetadata.thumbnail(src, maxPixel: 4096) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let bytes = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.93] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
        try (bytes as Data).write(to: url, options: .withoutOverwriting)
    }
}
