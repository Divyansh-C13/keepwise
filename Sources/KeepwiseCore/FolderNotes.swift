import Foundation

/// What a folder is for. You pick it (right-click a folder ▸ What’s in This Folder…); it covers every folder inside,
/// unless one of those has a type of its own. A folder without one is treated like personal files.
public enum FolderPurpose: String, Codable, CaseIterable, Sendable {
    case personal, project, samples, papers, downloads

    public var title: String {
        switch self {
        case .personal: "Personal photos and files"
        case .project: "Project or work"
        case .samples: "Samples and stock"
        case .papers: "Papers and records"
        case .downloads: "Downloads and forwards"
        }
    }

    /// For tight places: the folder bar, the sidebar's help text, the command line.
    public var shortTitle: String { self == .personal ? "Personal" : title }

    public var examples: String {
        switch self {
        case .personal: "Family, friends, trips and your own files"
        case .project: "Designs, edits, client shoots, video footage"
        case .samples: "Stock photos, templates, brushes, inspiration"
        case .papers: "Bills, scans, certificates, statements"
        case .downloads: "Saved from the web or chats, nothing special"
        }
    }

    /// What choosing it changes.
    public var effect: String {
        switch self {
        case .personal: "Handled as usual, with best moments, people and cleanup suggestions."
        case .project, .samples: "Not counted as family photos. Nothing here is suggested for cleanup, and copies here are left alone."
        case .papers: "Filed as documents. Nothing here is suggested for cleanup, and copies here are left alone."
        case .downloads: "Not counted as family photos. Pictures and videos are suggested for cleanup, unless they show people or look worth keeping."
        }
    }

    public var symbol: String {
        switch self {
        case .personal: "person.2"
        case .project: "paintbrush.pointed"
        case .samples: "photo.stack"
        case .papers: "doc.text"
        case .downloads: "tray.and.arrow.down"
        }
    }

    /// Belongs with your family photos: best moments, reviewing together, people.
    public var isPersonal: Bool { self == .personal }
    /// Everything in it stays: it is there for a reason Keepwise can't see in a single file.
    public var keepsEverything: Bool { self == .project || self == .samples || self == .papers }

    /// Shown as the reason for protection, next to "#private" and "#paperwork".
    var protectionTag: String? {
        switch self {
        case .project: "#project"
        case .samples: "#samples"
        case .papers: "#papers"
        case .personal, .downloads: nil
        }
    }

    /// Flags that still mean something in a folder where everything stays: they are about space, not worth.
    static let spaceIssues: Set<IssueKind> = [.duplicate, .largeVideo, .largeFile]

    /// How to read a picture from this folder, for the AI.
    var aiHint: String? {
        switch self {
        case .personal: nil
        case .project: "It is part of a project or work folder, not the family album. Judge whether it is useful to that project."
        case .samples: "It is sample, stock or reference material the owner collected on purpose, not a family photo."
        case .papers: "It is filed with the owner's papers and records."
        case .downloads: "It is in a folder of downloads and forwards that the owner says holds nothing special."
        }
    }

    // MARK: a first guess

    /// File types only creative and technical work leaves behind.
    public static let projectExtensions: Set<String> = [
        "psd", "psb", "ai", "indd", "idml", "xd", "fig", "sketch", "afphoto", "afdesign", "afpub", "xcf", "kra", "clip", "procreate", "cdr", "eps",
        "prproj", "aep", "drp", "veg", "blend", "c4d", "ma", "mb", "max", "skp", "dwg", "dxf", "f3d", "step", "stl", "lrcat", "cr2", "cr3", "nef", "arw", "dng", "raf",
    ]
    /// Of those, the ones a camera makes: plenty of family albums have them, so they don't suggest a project.
    static let rawExtensions: Set<String> = ["cr2", "cr3", "nef", "arw", "dng", "raf"]

    /// A guess from the folder's name and how many of its files come from design or editing apps. Nil: no idea, so
    /// nothing is suggested. Only ever a suggestion: a guess changes nothing by itself.
    public static func guess(folder: String, extensions: [String: Int]) -> FolderPurpose? {
        let words = Set((folder as NSString).lastPathComponent.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        let total = extensions.values.reduce(0, +)
        let work = extensions.filter { projectExtensions.subtracting(rawExtensions).contains($0.key.lowercased()) }.values.reduce(0, +)
        if !words.isDisjoint(with: ["stock", "samples", "sample", "templates", "template", "textures", "brushes", "mockups", "mockup", "moodboard", "references", "presets", "luts"]) { return .samples }
        if work >= 3 || (work >= 1 && work * 10 >= total) { return .project }
        if !words.isDisjoint(with: ["projects", "project", "client", "clients", "footage", "photoshop", "illustrator", "lightroom", "premiere", "figma", "designs", "thumbnails", "renders"]) { return .project }
        return nil
    }
}

/// What you said about one folder.
public struct FolderNote: Sendable, Equatable {
    public var path: String
    public var purpose: FolderPurpose?
    /// Your own words: "Sample files for the Diwali poster".
    public var about: String
    /// Nothing in here is ever sent to an AI provider.
    public var aiOff: Bool

    public static let maxLength = 400

    public init(path: String, purpose: FolderPurpose? = nil, about: String = "", aiOff: Bool = false) {
        self.path = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        self.purpose = purpose
        let oneLine = about.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        self.about = String(oneLine.prefix(Self.maxLength))
        self.aiOff = aiOff
    }

    public var isEmpty: Bool { purpose == nil && about.isEmpty && !aiOff }
}

/// Every folder you described, and what that means for the files inside.
public struct FolderNotes: Sendable, Equatable {
    public private(set) var byPath: [String: FolderNote]

    public init(_ notes: [FolderNote] = []) {
        byPath = Dictionary(notes.filter { !$0.isEmpty }.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
    }

    public var isEmpty: Bool { byPath.isEmpty }
    public subscript(_ path: String) -> FolderNote? { byPath[path] }

    /// The note on this folder and on the folders above it, nearest first.
    public func covering(_ folder: String) -> [FolderNote] {
        guard !byPath.isEmpty else { return [] }
        var out: [FolderNote] = [], p = folder
        while !p.isEmpty {
            if let n = byPath[p] { out.append(n) }
            if p == "/" { break }
            p = Scores.parentPath(p)
        }
        return out
    }

    /// The nearest type wins.
    public func purpose(of folder: String) -> FolderPurpose? { covering(folder).lazy.compactMap(\.purpose).first }

    /// Your words, the nearest folder's first: "Lamps to choose from · Diwali poster for the school".
    public func about(_ folder: String) -> String? {
        let parts = covering(folder).map(\.about).filter { !$0.isEmpty }.prefix(3)
        return parts.isEmpty ? nil : String(parts.joined(separator: " · ").prefix(2 * FolderNote.maxLength))
    }

    /// Kept from AI if you said so for this folder or any folder above it.
    public func aiOff(_ folder: String) -> Bool { covering(folder).contains(where: \.aiOff) }

    func isPersonal(_ folder: String) -> Bool { purpose(of: folder)?.isPersonal ?? true }

    /// The folder that sets these files apart from the family's ("" for family files). Similar shots are only
    /// compared within one of these, so an edited export never makes a family photo "not the best shot".
    func world(_ folder: String) -> String {
        guard let n = covering(folder).first(where: { $0.purpose != nil }), n.purpose?.isPersonal == false else { return "" }
        return n.path
    }

    func apply(to r: inout MediaRecord) {
        r.folderUse = purpose(of: r.folder)?.rawValue
        r.folderAbout = about(r.folder)
        r.aiOff = aiOff(r.folder) ? true : nil
    }

    /// The same, for a view that is narrowed to one folder. Looking inside a project, you want to see the project.
    public func personalCondition(viewing scope: String?) -> String? {
        if let scope, !isPersonal(scope) { return nil }
        return personalCondition()
    }

    /// SQL for "belongs with your family photos", or nil when no folder says otherwise. Ranges on `folder`, like the
    /// tick boxes, so it costs next to nothing.
    public func personalCondition(column: String = "folder") -> String? {
        // Only the folders where personal turns into not personal, or back again inside one.
        let typed = byPath.values.filter { $0.purpose != nil }.sorted { ($0.path.count, $0.path) < ($1.path.count, $1.path) }
        let turns = typed.filter { n in
            let above = n.path == "/" ? true : isPersonal(Scores.parentPath(n.path))
            return n.purpose!.isPersonal != above
        }
        func nearest(_ path: String) -> String? {
            turns.filter { $0.path != path && FolderScope.isInside(path, $0.path) }.max { $0.path.count < $1.path.count }?.path
        }
        func region(_ n: FolderNote) -> String {
            let inner = turns.filter { nearest($0.path) == n.path }.map { "NOT \(region($0))" }
            return "(" + ([FolderScope.literalCondition(n.path, column: column)] + inner).joined(separator: " AND ") + ")"
        }
        let top = turns.filter { nearest($0.path) == nil }.map { "NOT \(region($0))" }
        return top.isEmpty ? nil : top.joined(separator: " AND ")
    }
}

extension MediaRecord {
    /// What you said this file's folder is for.
    public var folderPurpose: FolderPurpose? { folderUse.flatMap(FolderPurpose.init(rawValue:)) }
}

extension Database {
    public func folderNotes() throws -> FolderNotes {
        FolderNotes(try query("SELECT path, purpose, about, ai_off FROM folder_notes").compactMap { r in
            guard let p = r["path"] as? String else { return nil }
            return FolderNote(path: p, purpose: (r["purpose"] as? String).flatMap(FolderPurpose.init(rawValue:)),
                              about: r["about"] as? String ?? "", aiOff: (r["ai_off"] as? Int64 ?? 0) != 0)
        })
    }

    /// Saves what you said about a folder (an empty note removes it) and brings the files inside up to date.
    /// Returns the note it replaced, for Undo.
    @discardableResult
    public func describeFolder(_ note: FolderNote, config: AppConfig) throws -> FolderNote {
        let before = try folderNotes()
        let old = before[note.path] ?? FolderNote(path: note.path)
        guard old != note else { return old }
        if note.isEmpty { try run("DELETE FROM folder_notes WHERE path=?", [note.path]) }
        else {
            try run("INSERT OR REPLACE INTO folder_notes(path, purpose, about, ai_off, changed) VALUES(?,?,?,?,?)",
                    [note.path, note.purpose?.rawValue, note.about, note.aiOff ? 1 : 0, Date().timeIntervalSince1970])
        }
        let (inside, args) = FolderScope.condition(note.path)
        // Moving in or out of the family photos can change which copy is the original, which shot is the best one,
        // and who is in People. Only looked at again when files here are tied to any of that.
        var everything = false
        if before.world(note.path) != (try folderNotes()).world(note.path) {
            let linked = try query("""
                SELECT 1 FROM main.media WHERE (exact_dup_of IS NOT NULL OR near_dup_group IS NOT NULL) AND (\(inside)
                    OR exact_dup_of IN (SELECT path FROM main.media WHERE \(inside))) LIMIT 1
                """, args + args)
            if !linked.isEmpty { _ = try DuplicateFinder.run(db: self); everything = true }
            let faces = try query("SELECT 1 FROM faces WHERE sha256 IN (SELECT sha256 FROM main.media WHERE \(inside) AND faces > 0) LIMIT 1", args)
            if !faces.isEmpty { _ = try PeopleEngine.run(db: self); everything = true }
        }
        let paths = everything ? nil : try query("SELECT path FROM main.media WHERE \(inside)", args).compactMap { $0["path"] as? String }
        try Rules.reapply(db: self, config: config, paths: paths)
        return old
    }

    /// How many files of each type a folder holds, for `FolderPurpose.guess`.
    public func fileTypes(in folder: String) throws -> [String: Int] {
        let (c, a) = FolderScope.condition(folder)
        var out: [String: Int] = [:]
        for r in try query("SELECT filename FROM listing WHERE \(c)", a) {
            guard let n = r["filename"] as? String else { continue }
            out[(n as NSString).pathExtension.lowercased(), default: 0] += 1
        }
        return out
    }
}
