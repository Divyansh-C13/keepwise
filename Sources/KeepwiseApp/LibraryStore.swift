import Foundation
import AppKit
import Observation
import KeepwiseCore

/// One grid cell's worth of data (read from indexed columns, so the grid loads fast even for 100k files).
struct MediaItem: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let filename: String
    let kind: MediaKind
    var verdict: Verdict?
    var title: String?
    let date: Date?
    let place: String?
    let keep: Double?
    let category: String?
    let whatsapp: Double
    let screenshot: Double
    let nearGroup: Int?
    let sha: String
    /// Same bytes as another file that is the original.
    var exactCopy = false
    var isProtected = false
    var issues: [IssueKind] = []
    var bestOfGroup: Bool?
    var sizeBytes: Int64 = 0
    /// A folder judged as one item ("git", "node_modules", "app"…) and how many files it holds.
    var unit: String?
    var unitFiles: Int?
    var sensitive = false
    var docClass: String?
    /// Not at its path any more (moved or deleted outside Keepwise).
    var missing = false
    /// Moved out by Keepwise.
    var moved = false
    var keepP: Double?
    var relevance: Double?
    var priority: Double?
    var expires: Date?
}

enum LibraryFilter: Codable, Hashable, Sendable {
    case newFiles, overview, peopleMap, all, unanalysed, verdict(Verdict)
    case whatsapp, screenshots, videos, people, located, nearDuplicates
    case category(String), place(String), person(String), personCluster(Int64, String), folder(String)
    case issue(IssueKind), protected, tag(String), toConfirm, kind(MediaKind)
    // Smart views
    case safeToClear, needsEyes, postponed, bigStale, expiring, paperwork, units, sensitive, missing
    case docClass(String), unitKind(String)

    var title: String {
        switch self {
        case .overview: "Home"
        case .peopleMap: "People"
        case .newFiles: "New since review"
        case .all: "All Files"
        case .unanalysed: "No suggestion"
        case .verdict(.duplicate): "Exact Copies"
        case .verdict(.document): "Marked as Document"
        case .verdict(let v): v.suggestionName
        case .whatsapp: "WhatsApp"
        case .screenshots: "Screenshots"
        case .videos: "Videos"
        case .people: "With People"
        case .located: "Has Location"
        case .nearDuplicates: "Similar Shots"
        case .category(let c): c.prettyCategory
        case .place(let p): p
        case .person(let p): p == p.lowercased() ? p.capitalized : p
        case .personCluster(_, let label): label
        case .folder(let f): (f as NSString).lastPathComponent
        case .issue(let i): i.title
        case .protected: "Protected"
        case .tag(let t): "#\(t)"
        case .toConfirm: "Who's this?"
        case .kind(let k): k.title
        case .safeToClear: "Suggested Cleanup"
        case .needsEyes: "To Review"
        case .postponed: "Decide Later"
        case .bigStale: "Big & unused"
        case .expiring: "Out of date"
        case .paperwork: "Documents"
        case .units: "Folders as one"
        case .sensitive: "Private & sensitive"
        case .missing: "Missing files"
        case .docClass(let c): c.docClassTitle
        case .unitKind(let u): u.unitTitle
        }
    }

    /// One-line explanation shown under the title of smart views.
    /// Lists of files to clear out: the header offers to move them.
    var offersCleanup: Bool {
        switch self {
        case .verdict(.junk), .verdict(.duplicate), .safeToClear, .issue, .expiring: true
        default: false
        }
    }

    var subtitle: String? {
        switch self {
        case .safeToClear: "Low-scoring cleanup suggestions. Check these files before moving them."
        case .needsEyes: "Files that need a decision, the ones that need you most first."
        case .postponed: "You put these off. They wait here until you're ready."
        case .verdict(.duplicate): "Each one is identical to a file you keep somewhere else. Select it to see where the original is."
        case .verdict(.junk): "Suggested for cleanup, or marked by you. They stay where they are until you move them."
        case .nearDuplicates: "Several photos of the same moment. The star marks the best one."
        case .newFiles: "Added to a folder after you marked it reviewed."
        case .unanalysed: "Nothing stood out about these on this Mac. Cloud AI can take a closer look, if you want it to."
        case .bigStale: "The largest files you haven't touched in a long time."
        case .expiring: "Tickets, offers and documents whose recorded expiry date has passed."
        case .paperwork: "Tickets, bills, IDs, agreements and other papers Keepwise recognised."
        case .units: "Code projects, build outputs, apps and libraries, each judged as one item."
        case .sensitive: "Keys, password exports, contacts and chats. Never sent to AI, never marked for cleanup automatically."
        case .missing: "No longer at their path: moved or deleted outside Keepwise."
        default: nil
        }
    }

    /// Files still in place: smart views never offer moved-out or missing files.
    /// (Unary + keeps SQLite from picking the media_missing index, which matches nearly every row, over a selective one.)
    static let inPlace = "+moved_to IS NULL AND +missing IS NULL"
    static let expiredSQL = "expires IS NOT NULL AND expires < strftime('%Y-%m-%dT%H:%M:%SZ','now') AND \(inPlace)"
    /// Big: over 100 MB, or the top 1% of files by size (at least 10 MB).
    static let bigMin = "MIN(104857600, MAX(10485760, COALESCE((SELECT size_bytes FROM listing ORDER BY size_bytes DESC LIMIT 1 OFFSET (SELECT COUNT(*)/100 FROM listing)), 104857600)))"

    var sql: (String, [Any?]) {
        switch self {
        case .newFiles: (FolderScope.fresh("media"), [])
        case .all, .overview, .peopleMap: ("1=1", [])
        case .unanalysed: ("analyzed_at IS NULL AND exact_dup_of IS NULL AND verdict IS NULL", [])
        case .verdict(.duplicate): ("(verdict='duplicate' OR exact_dup_of IS NOT NULL) AND \(Self.inPlace)", [])
        case .verdict(.junk): ("verdict='junk' AND \(Self.inPlace)", [])
        case .verdict(let v): ("verdict=?", [v.rawValue])
        case .whatsapp: ("whatsapp>=0.5", [])
        case .screenshots: ("(screenshot>=0.5 OR ai_category='screenshot_screen')", [])
        case .videos: ("kind='video'", [])
        case .people: ("faces>0", [])
        case .located: ("lat IS NOT NULL", [])
        case .nearDuplicates: ("near_dup_group IS NOT NULL", [])
        case .category(let c): ("ai_category=?", [c])
        case .place(let p): ("place=?", [p])
        case .person(let p): ("((','||REPLACE(LOWER(people),', ',',')||',') LIKE ? OR (','||REPLACE(LOWER(people_suggested),', ',',')||',') LIKE ?)",
                              ["%,\(p.lowercased()),%", "%,\(p.lowercased()),%"])
        case .personCluster(let id, _): ("sha256 IN (SELECT sha256 FROM main.faces WHERE person_id=? AND status IN ('confirmed','seed','auto','cluster'))", [id])
        case .folder(let f): ("folder=?", [f])
        case .issue(let i): ("(','||issues||',') LIKE ? AND \(ScoreSQL.openIssue)", ["%,\(i.rawValue),%"])
        case .protected: ("protected=1", [])
        case .tag(let t): ("(','||REPLACE(LOWER(tags),', ',',')||',') LIKE ?", ["%,\(t.lowercased()),%"])
        case .toConfirm: ("people_suggested IS NOT NULL", [])
        case .kind(let k): ("kind=?", [k.rawValue])
        case .safeToClear: ("verdict='junk' AND " + ScoreSQL.cleanupEligibility, [])
        case .needsEyes: (ScoreSQL.homeReview, [])
        case .postponed: (ScoreSQL.postponed, [])
        case .bigStale: ("size_bytes>=\(Self.bigMin) AND (relevance<0.2 OR relevance IS NULL) AND \(Self.inPlace)", [])
        case .expiring: (Self.expiredSQL, [])
        case .paperwork: ("doc_class IS NOT NULL", [])
        case .units: ("unit IS NOT NULL", [])
        case .sensitive: ("sensitive=1", [])
        case .missing: ("missing=1", [])
        case .docClass(let c): ("doc_class=?", [c])
        case .unitKind(let u): ("unit=?", [u])
        }
    }

    /// The order a smart view opens in (the user can still change it).
    var preferredSort: LibrarySort? {
        switch self {
        case .needsEyes: .priority
        case .bigStale, .units, .unitKind: .largest
        case .expiring: .expiring
        case .safeToClear: .largest
        default: nil
        }
    }

    /// Lists grouped by a column instead of by day.
    var groupColumn: String? {
        switch self {
        case .paperwork: "doc_class"
        case .units: "unit"
        default: nil
        }
    }

    var isSmartView: Bool {
        switch self {
        case .safeToClear, .needsEyes, .bigStale, .expiring, .paperwork, .units, .sensitive, .missing, .docClass, .unitKind: true
        default: false
        }
    }
}

enum LibrarySort: String, Codable, CaseIterable, Identifiable, Sendable {
    case newest = "Date, newest first", oldest = "Date, oldest first", largest = "Size, largest first", name = "Name"
    case priority = "Needs you most", relevance = "Most relevant now", keepConfidence = "Keep confidence, lowest first"
    case expiring = "Expiry date"
    var id: String { rawValue }
    var isDate: Bool { self == .newest || self == .oldest }
    var short: String {
        switch self {
        case .newest, .oldest: "Date"
        case .largest: "Size"
        case .name: "Name"
        case .priority: "Priority"
        case .relevance: "Relevance"
        case .keepConfidence: "Keep confidence"
        case .expiring: "Expiry"
        }
    }
    var help: String {
        switch self {
        case .priority: "Undecided files that matter most come first (needs scores; otherwise by date)."
        case .relevance: "Files most likely to matter to you right now come first."
        case .keepConfidence: "Files Keepwise is least sure are worth keeping come first."
        default: rawValue
        }
    }
    /// NULLs sort last in DESC and are pushed last explicitly in ASC, so files without scores fall back to date order.
    var sql: String {
        switch self {
        case .newest: "best_date DESC"
        case .oldest: "best_date ASC"
        case .largest: "size_bytes DESC"
        case .name: "filename COLLATE NOCASE"
        case .priority: "priority DESC, best_date DESC"
        case .relevance: "relevance DESC, best_date DESC"
        case .keepConfidence: "COALESCE(keep_p, ai_keep) IS NULL, COALESCE(keep_p, ai_keep) ASC, best_date DESC"
        case .expiring: "expires IS NULL, expires ASC"
        }
    }
    /// Sorts offered in the menu (expiry only appears where it means something).
    static let menu: [LibrarySort] = [.newest, .oldest, .largest, .name, .priority, .relevance, .keepConfidence]
}

/// A short message after a bulk action, with an optional Undo.
struct Toast: Identifiable {
    let id = UUID()
    let text: String
    var actionTitle: String?
    var action: (() -> Void)?
}

/// A request to run the move flow (confirmation, protection check, destination) for some files.
struct MoveRequest: Identifiable, Equatable {
    let id = UUID()
    enum Source: Equatable { case paths([String]), query(ItemQuery) }
    let source: Source
    static func == (a: MoveRequest, b: MoveRequest) -> Bool { a.id == b.id }
}

@MainActor @Observable
final class LibraryStore {
    /// Main-thread connection: single-record lookups and rare small edits only. Lists, counts and bulk writes use
    /// `reader` / `writer`, which have their own connections and never block this thread.
    let db: Database
    let reader: LibraryReader
    /// Counts, sidebar lists and Home, on their own connection: a slow count never holds up the grid you're looking at.
    let counter: LibraryReader
    /// A read connection for small panels (Activity, usage, logs) so they never wait behind a big
    /// list. It has no folder scope.
    let side: LibraryReader
    let writer: LibraryWriter
    var config = AppConfig.load()
    /// Set by the app: used to throttle refreshes while a job runs and to run long bulk edits with progress.
    weak var jobs: JobRunner? {
        didSet { jobs?.store = self }
    }
    /// The main window's undo manager (verdict changes register here so ⌘Z works in the grid).
    weak var undoManager: UndoManager?
    /// Active tab/section in Activity & Recovery ("recovery" or "recent").
    var activityTab: String = "recovery"

    static let pageLimit = 20_000

    var watchedFolders: [String] { (try? db.addedFolders()) ?? [] }

    struct Bookmark: Codable {
        var query: ItemQuery
        var folder: String?
        var path: String?
        var reviewing: Bool
    }
    struct SavedSearch: Codable, Identifiable {
        var id = UUID()
        var name: String
        var query: ItemQuery
    }
    private var searchesKey: String { "savedSearches." + db.url.path }
    private(set) var savedSearches: [SavedSearch] = []
    func saveSearch(named name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        savedSearches.append(SavedSearch(name: name, query: currentQuery))
        persistSearches()
    }
    func removeSearch(_ id: UUID) {
        savedSearches.removeAll { $0.id == id }
        persistSearches()
    }
    private func persistSearches() {
        if let data = try? JSONEncoder().encode(savedSearches) { UserDefaults.standard.set(data, forKey: searchesKey) }
    }
    func openSearch(_ saved: SavedSearch) {
        searchTask?.cancel()
        let needsCounts = filter != saved.query.filter
        batchingFilter = true
        filter = saved.query.filter
        search = saved.query.search
        sort = saved.query.sort
        autoSorted = false
        refinements = saved.query.refinements ?? SearchFilters()
        selection = []; anchor = nil
        batchingFilter = false
        reload(countsToo: needsCounts)
    }
    var comparison: ComparisonRequest?
    var reviewPath: String?
    var reviewOpen = false
    private var resumeSelection: String?
    private var bookmarkKey: String { "workspace." + db.url.path }
    private var saveWorkspaceTask: Task<Void, Never>?
    func saveWorkspace(immediate: Bool = false) {
        guard filter != .overview || search.isEmpty else { return }
        saveWorkspaceTask?.cancel()
        if immediate {
            persistWorkspaceNow()
        } else {
            saveWorkspaceTask = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                persistWorkspaceNow()
            }
        }
    }
    private func persistWorkspaceNow() {
        let value = Bookmark(query: currentQuery, folder: scopeFolder,
                             path: reviewPath ?? selection.first ?? resumeSelection, reviewing: reviewPath != nil)
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: bookmarkKey) }
    }

    var filter: LibraryFilter = .overview {
        didSet {
            guard oldValue != filter else { return }
            selection = []; anchor = nil
            guard !batchingFilter else { return }
            if let s = filter.preferredSort { setSortQuietly(s); autoSorted = true }
            else if autoSorted { setSortQuietly(.newest); autoSorted = false }
            reload()
        }
    }
    var search = "" { didSet { if search != oldValue, !batchingFilter { scheduleSearch() } } }
    var sort: LibrarySort = .newest {
        didSet {
            guard oldValue != sort else { return }
            if !quietSort && !batchingFilter { autoSorted = false; reload() }
        }
    }
    private var quietSort = false
    private var autoSorted = false
    private var batchingFilter = false
    private var batchingScope = false
    private func setSortQuietly(_ s: LibrarySort) { quietSort = true; sort = s; quietSort = false }

    var items: [MediaItem] = []
    private(set) var sections: [DaySection] = []
    /// path → position in `items` (selection, arrow keys and shift-click without linear scans).
    private(set) var indexByPath: [String: Int] = [:]
    /// Index in `items` where each section starts.
    private(set) var sectionStarts: [Int] = []
    /// Everything matching the current list (items holds at most `pageLimit`).
    private(set) var matchingTotal = 0
    var isTruncated: Bool { matchingTotal > items.count }
    var loading = false
    /// Counted, and nothing was ever added: only what helps to start is shown.
    var isNew: Bool { facetsVersion > 0 && totalCount == 0 && folderStats.isEmpty }
    var selection: Set<String> = [] {
        didSet { if selection != oldValue { refreshSelectedRecord() } }
    }
    /// Cached full record for the single selected item, loaded off the main thread.
    private(set) var selectedRecord: MediaRecord?
    private var selectedRecordTask: Task<Void, Never>?
    /// Where shift-click ranges start.
    var anchor: String?

    private func rebuildSectionsLocally() {
        // Keep the headings as they are while you decide; only a reload may switch between days and months.
        sections = DaySection.group(items, mode: grouping, grain: sections.first?.grain)
        indexByPath = Dictionary(items.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { a, _ in a })
        var starts: [Int] = []
        starts.reserveCapacity(sections.count)
        var at = 0
        for s in sections { starts.append(at); at += s.items.count }
        sectionStarts = starts
    }

    private func refreshSelectedRecord() {
        selectedRecordTask?.cancel()
        guard selection.count == 1, let p = selection.first else {
            selectedRecord = nil
            return
        }
        selectedRecordTask = Task {
            let rec = await reader.record(path: p)
            guard !Task.isCancelled, selection.count == 1, selection.first == p else { return }
            selectedRecord = rec
        }
    }

    var counts: [LibraryFilter: Int] = [:]
    var sizes: [LibraryFilter: Int64] = [:]
    var categories: [(String, Int)] = []
    var places: [(String, Int)] = []
    var people: [(String, Int)] = []
    /// Everyone Keepwise knows (named people and unnamed face groups), with closeness to the core family.
    var persons: [Person] = []
    var edges: [PersonEdge] = []
    /// Lower-cased name → photos where that person is only suggested.
    var suggestedCounts: [String: Int] = [:]
    var tags: [(String, Int)] = []
    var issueCounts: [IssueKind: Int] = [:]
    var facets = LibraryFacets()
    /// Files per kind (only kinds present).
    var kindCounts: [(MediaKind, Int)] = []
    var folders: [(String, Int)] = []
    var units: [(String, Int, Int64)] = []
    var docClasses: [(String, Int)] = []
    /// Bytes Keepwise has moved out of the library so far.
    var freedBytes: Int64 = 0
    /// Bumped whenever counts change (views that load their own data key off it).
    private(set) var facetsVersion = 0
    /// True while face matching / verdict rules re-run in the background.
    var rechecking = false
    var totalCount = 0
    var lastError: String?
    // MARK: folder by folder

    /// The folder (and its subfolders) everything is narrowed to; nil = whole library. Remembered across launches.
    var scopeFolder: String? = UserDefaults.standard.string(forKey: "scopeFolder") {
        didSet {
            guard oldValue != scopeFolder else { return }
            UserDefaults.standard.set(scopeFolder, forKey: "scopeFolder")
            if !batchingScope { applyScope() }
        }
    }
    var folderStats: [FolderStat] = [] {
        didSet {
            rebuildFolderTree()
            if facetsVersion > 0 || !folderStats.isEmpty {
                let statsVolumes = Set(folderStats.compactMap { DriveRecovery.volume($0.path) })
                applyOfflineDrives(known: knownVolumes.union(statsVolumes))
            }
        }
    }

    // MARK: folder tick boxes

    /// Which folders are ticked in the sidebar (only unticked ones are stored, so new folders start ticked).
    var folderSelection: FolderSelection = LibraryStore.savedSelection() {
        didSet {
            guard oldValue != folderSelection else { return }
            if let d = try? JSONEncoder().encode(folderSelection) { UserDefaults.standard.set(d, forKey: "folderSelection") }
            applyScope()
        }
    }
    /// Drives with files in the library that aren't plugged in. They count as unticked until they come back.
    /// Folders you added (recognised by their hidden marker), and those keeping a journal on the drive.
    private(set) var addedFolders: Set<String> = []
    private(set) var journalFolders: Set<String> = []
    private var knownVolumes: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "knownDrives") ?? [])
    private var refreshDrivesTask: Task<Void, Never>?
    private(set) var offlineDrives: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "knownDrives") ?? [])
        .subtracting(DriveRecovery.mounted())

    private static func savedSelection() -> FolderSelection {
        guard let d = UserDefaults.standard.data(forKey: "folderSelection"),
              let s = try? JSONDecoder().decode(FolderSelection.self, from: d) else { return FolderSelection() }
        return s
    }

    func tickState(_ path: String) -> FolderSelection.State { folderSelection.state(path, offline: offlineDrives) }

    func toggleFolderTick(_ path: String) {
        var s = folderSelection
        let tree = folderTree
        s.toggle(path, offline: offlineDrives) { p in FolderNode.find(p, in: tree)?.children.map(\.path) ?? [] }
        folderSelection = s
    }

    func showAllFolders() {
        var s = folderSelection
        s.showAll(offline: offlineDrives)
        folderSelection = s
    }

    /// Shows saved previews for all currently offline drives without clearing manually unticked local folders.
    func browseOfflinePreviews() {
        var s = folderSelection
        s.hidden = s.hidden.filter { h in !offlineDrives.contains(where: { FolderScope.isInside(h, $0) }) }
        s.shownOffline.formUnion(offlineDrives)
        let selectionChanged = s != folderSelection
        let scopeChanged = scopeFolder != nil
        batchingFilter = true
        if filter != .all {
            selection = []; anchor = nil
            if autoSorted { setSortQuietly(.newest); autoSorted = false }
            filter = .all
        }
        batchingFilter = false
        if selectionChanged {
            if scopeChanged {
                batchingScope = true
                scopeFolder = nil
                batchingScope = false
            }
            folderSelection = s
        } else if scopeChanged {
            scopeFolder = nil
        } else {
            reload()
        }
    }

    /// Unticked folders and offline drives currently left out (what the summary line counts).
    var hiddenFolders: [String] { folderSelection.hiddenFolders(offline: offlineDrives) }

    /// Re-reads which drives are plugged in (including offline volumes whose rows are marked missing=1).
    func refreshDrives() {
        let statsVolumes = Set(folderStats.compactMap { DriveRecovery.volume($0.path) })
        if facetsVersion > 0 || !folderStats.isEmpty {
            applyOfflineDrives(known: knownVolumes.union(statsVolumes))
        }
        refreshDrivesTask?.cancel()
        refreshDrivesTask = Task { [weak self] in
            guard let self else { return }
            let volInfo = await self.counter.volumeStatus()
            let mounted = await Task.detached(priority: .utility) { DriveRecovery.mounted() }.value
            guard !Task.isCancelled else { return }
            self.knownVolumes = volInfo.all
            let currentStats = Set(self.folderStats.compactMap { DriveRecovery.volume($0.path) })
            self.applyOfflineDrives(known: volInfo.all.union(currentStats), mounted: mounted)
        }
    }

    private func applyOfflineDrives(known: Set<String>, mounted: Set<String>? = nil) {
        UserDefaults.standard.set(Array(known).sorted(), forKey: "knownDrives")
        let off = known.subtracting(mounted ?? DriveRecovery.mounted())
        guard off != offlineDrives else { return }
        offlineDrives = off
        var s = folderSelection
        s.prune(offline: off)
        if s != folderSelection { folderSelection = s } else { applyScope() }
    }

    /// The daily tidy-up and snapshot, on its own connection so nothing you click waits for it.
    func maintenanceIfDue() {
        let url = db.url
        Task {
            let note: String? = await Task.detached(priority: .background) {
                guard let db = try? Database(url: url), (try? Maintenance.isDue(db: db)) == true,
                      let r = try? Maintenance.run(db: db) else { return nil }
                return r.copyProblem ?? (r.tidied > 0 ? "Tidied away \(r.tidied.fileCountText) that have been missing for over 6 months (your choices are kept if they come back)." : nil)
            }.value
            if let note { showToast(note) }
        }
    }

    func refreshAddedFolders() {
        Task {
            guard let info = try? await writer.addedFolders() else { return }
            if info.added != addedFolders { addedFolders = info.added; rebuildFolderTree() }
            if info.journal != journalFolders { journalFolders = info.journal }
        }
    }

    /// Turns the copy on the drive on or off for a folder you added, and says what happened in plain words.
    func setJournal(_ on: Bool, folder: String) {
        Task {
            let name = (folder as NSString).lastPathComponent
            do {
                let n = try await writer.setJournal(on, root: folder)
                showToast(on ? "A copy of AI results and your choices is now kept on the drive for “\(name)” (\(n.fileCountText))."
                             : "No more copies on the drive for “\(name)”. What is already there stays.")
            } catch {
                showToast("\(error)")
            }
            refreshAddedFolders()
        }
    }

    /// Added folders that were renamed where they were: move their rows over and say so in plain words.
    func findRenamedFolders() {
        Task {
            guard let found = try? await writer.findRenamedFolders(), !found.isEmpty else { return }
            for f in found where scopeFolder.map({ FolderScope.isInside($0, f.from) }) ?? false { scopeFolder = nil }
            var s = folderSelection
            for f in found {
                s.hidden = Set(s.hidden.map { FolderScope.isInside($0, f.from) ? f.to + $0.dropFirst(f.from.count) : $0 })
            }
            if s != folderSelection { folderSelection = s }
            reload()
            let names = found.map { "“\(($0.from as NSString).lastPathComponent)” → “\(($0.to as NSString).lastPathComponent)”" }
            showToast("Folder renamed: \(names.joined(separator: ", ")). Your choices and AI results moved with it.")
        }
    }

    /// Asks, then takes a folder out of the library. Files on disk are not touched, and everything about them is
    /// remembered, so adding the folder again brings it all back for free.
    func confirmRemoveFromLibrary(_ folder: String) {
        Task {
            guard let (files, moved) = try? await writer.libraryFiles(in: folder) else { return }
            let name = FolderNode.find(folder, in: folderTree)?.label ?? (folder as NSString).lastPathComponent
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Remove “\(name)” from Keepwise?"
            var text = "\(files.fileCountText) will leave Keepwise’s lists. The files themselves stay where they are.\n\nAdd the folder again any time and your choices, tags and AI results come back."
            if moved > 0 { text += "\n\n\(moved.fileCountText) you moved to Cleanup stay listed, so you can still put them back." }
            alert.informativeText = text
            alert.addButton(withTitle: "Remove from Library")
            alert.addButton(withTitle: "Cancel")
            alert.buttons.first?.hasDestructiveAction = true
            guard await alert.answer() == .alertFirstButtonReturn else { return }
            do {
                _ = try await writer.removeFromLibrary(folder)
                if let s = scopeFolder, FolderScope.isInside(s, folder) { scopeFolder = nil }
                var sel = folderSelection
                sel.hidden = sel.hidden.filter { !FolderScope.isInside($0, folder) }
                folderSelection = sel
                showToast("Removed “\(name)” from Keepwise. Its files are still where they were.")
                applyScope()
                refreshCounts()
            } catch { lastError = "\(error)" }
        }
    }

    var folderReviews: [String: FolderReview] = [:] { didSet { rebuildFolderTree() } }
    /// Cached folder tree (rebuilt only when folderStats or folderReviews change, not on every SwiftUI body pass).
    private(set) var folderTree: [FolderNode] = []
    private func rebuildFolderTree() {
        folderTree = FolderNode.build(folderStats, reviews: folderReviews, added: addedFolders, notes: folderNotes)
    }

    // MARK: what a folder is for

    private(set) var folderNotes = FolderNotes() { didSet { rebuildFolderTree() } }
    /// The folder the "What’s in This Folder?" sheet is open for.
    var describing: FolderNoteRequest?
    private var describeTask: Task<Void, Never>?

    /// SQL that leaves out folders which aren't personal (projects, samples, papers, downloads), for the parts of the
    /// app that are about family photos. Looking inside such a folder shows it all.
    var personalOnly: String { folderNotes.personalCondition(viewing: scopeFolder) ?? "1=1" }

    /// Saves what you said about a folder, then brings its files up to date in the background.
    func describe(_ note: FolderNote, undoing: Bool = false) {
        let previous = describeTask, config = self.config
        rechecking = true
        // Shown at once; the files follow.
        folderNotes = FolderNotes(folderNotes.byPath.values.filter { $0.path != note.path } + [note])
        describeTask = Task { [weak self] in
            await previous?.value
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Database().describeFolder(note, config: config) }
            }.value
            guard let self else { return }
            rechecking = recheckTask != nil
            switch result {
            case .failure(let error): lastError = "Couldn’t save what’s in this folder: \(error.localizedDescription)"
            case .success(let old) where !undoing && old != note:
                let name = (note.path as NSString).lastPathComponent
                showToast(note.isEmpty ? "“\(name)” is handled like any other folder again."
                          : note.purpose != old.purpose && note.purpose != nil ? "Marked “\(name)” as “\(note.purpose!.title)”." : "Saved what’s in “\(name)”.",
                          action: "Undo") { [weak self] in self?.describe(old, undoing: true) }
            case .success: break
            }
            reload(countsToo: false)
            refreshCounts()
        }
    }

    /// "Looks like a project": only for a folder nobody has described, and never again after you said no.
    func folderGuess(_ folder: String) async -> FolderPurpose? {
        guard folderNotes.covering(folder).isEmpty, !dismissedGuesses.contains(folder),
              let types = try? await reader.fileTypes(in: folder) else { return nil }
        return FolderPurpose.guess(folder: folder, extensions: types)
    }

    private var dismissedGuesses: [String] { UserDefaults.standard.stringArray(forKey: "folderGuessesDismissed") ?? [] }
    func dismissFolderGuess(_ folder: String) { UserDefaults.standard.set(dismissedGuesses + [folder], forKey: "folderGuessesDismissed") }
    /// Folders you opened or closed in the sidebar tree (folders you never touched follow `isFolderOpen`'s default).
    private var folderOpenState: [String: Bool] = (UserDefaults.standard.dictionary(forKey: "folderOpenState") as? [String: Bool]) ?? [:] {
        didSet { UserDefaults.standard.set(folderOpenState, forKey: "folderOpenState") }
    }

    /// Keep the active path visible and large trees collapsed on first use.
    func isFolderOpen(_ n: FolderNode, depth: Int) -> Bool {
        guard !n.children.isEmpty else { return false }
        if let v = folderOpenState[n.path] { return v }
        if let s = scopeFolder, s != n.path, FolderScope.isInside(s, n.path) { return true }
        return depth == 0 && n.children.count <= 5
    }

    func setFolderOpen(_ path: String, _ open: Bool) { folderOpenState[path] = open }

    private var scopeGeneration = 0
    private var scopeTask: Task<Void, Never>?

    private func applyScope() {
        let f = scopeFolder
        let hidden = folderSelection.hiddenFolders(offline: offlineDrives, within: f)
        scopeGeneration += 1
        let gen = scopeGeneration
        scopeTask?.cancel()
        reloadTask?.cancel()
        // Counts for the old folder are no use now: stop them and start again for the new one.
        if countsTask != nil { countsAgain = true; countsTask?.cancel() }
        selection = []; anchor = nil; lastQuery = nil; loading = true; reviewPath = nil
        batchingFilter = true
        if refinements != SearchFilters() { refinements = SearchFilters() }
        if filter == .peopleMap { filter = .overview }
        batchingFilter = false
        scopeTask = Task {
            do { try await reader.setScope(f, hiding: hidden) } catch { lastError = "\(error)" }
            guard gen == scopeGeneration, !Task.isCancelled else { return }
            reload()
        }
    }

    /// Mark a folder (and its subfolders) as gone through. `keepRest` turns its undecided Review files into Keep.
    func markFolderReviewed(_ folder: String, keepRest: Bool) {
        let hidden = Array(Set(hiddenFolders).union(offlineDrives))
        guard !hidden.contains(where: { FolderScope.isInside(folder, $0) }) else {
            showToast("Show this folder and reconnect its drive before marking it reviewed.")
            return
        }
        Task {
            var kept: (old: [String: Verdict?], token: UUID?, manager: UndoManager?)?
            do {
                if keepRest {
                    let paths = try await reader.undecidedReview(in: folder, excluding: hidden)
                    guard Set(hidden) == Set(hiddenFolders).union(offlineDrives), !Task.isCancelled else { return }
                    if !paths.isEmpty {
                        let old = try await writer.restore(Dictionary(uniqueKeysWithValues: paths.map { ($0, Verdict.keep as Verdict?) }), preservingChoices: true)
                        let um = undoManager
                        kept = (old, registerUndo(restoring: old, redo: old.mapValues { _ in Verdict.keep }, name: "Keep the Rest", manager: um), um)
                    }
                }
                let (n, reviews, before) = try await writer.markFolderReviewed(folder, hiding: hidden)
                folderReviews = reviews
                let name = (folder as NSString).lastPathComponent
                let text = n > 1 ? "\(name) and \((n - 1).formatted()) \(n == 2 ? "subfolder" : "subfolders") marked reviewed" : "\(name) marked reviewed"
                showToast(kept.map { "Kept \($0.old.count.fileCountText). \(text)" } ?? text, action: "Undo") { [weak self] in
                    if let kept { self?.performToastUndo(old: kept.old, token: kept.token, manager: kept.manager) }
                    self?.putBack(before, in: folder)
                }
            } catch { lastError = "\(error)" }
            reload(countsToo: false)
            refreshCounts()
        }
    }

    private func putBack(_ marks: [FolderMark], in folder: String) {
        Task {
            do { folderReviews = try await writer.putBack(marks, in: folder) } catch { lastError = "\(error)" }
            reload(countsToo: false)
            refreshCounts()
        }
    }

    func unmarkFolderReviewed(_ folder: String) {
        Task {
            do {
                folderReviews = try await writer.unmarkFolderReviewed(folder)
            } catch { lastError = "\(error)" }
            refreshCounts()
        }
    }

    /// The next folder with files that isn't reviewed yet, after `from` in tree order (wrapping round).
    func nextUnreviewedFolder(after from: String?) -> String? {
        let excluded = Set(folderSelection.hidden).union(offlineDrives)
        let order = FolderNode.flatten(folderTree).map(\.path).filter { path in
            !excluded.contains { FolderScope.isInside(path, $0) }
        }
        let fresh = Set(folderStats.filter { $0.newSinceReview > 0 }.map(\.path))
        let open = order.filter { folderReviews[$0] == nil || fresh.contains($0) }
        guard !open.isEmpty else { return nil }
        guard let from else { return open.first }
        // First unreviewed folder after the current one in tree order, outside it (its subfolders were just
        // reviewed with it); wrap round to the start.
        let start = order.firstIndex(of: from) ?? order.firstIndex { $0 > from } ?? 0
        let rotated = order[start...] + order[..<start]
        return rotated.first { (folderReviews[$0] == nil || fresh.contains($0)) && !FolderScope.isInside($0, from) } ?? open.first
    }

    func goToNextFolder() {
        if let n = nextUnreviewedFolder(after: scopeFolder) {
            if filter == .newFiles && folderReviews[n] == nil { filter = .all }
            scopeFolder = n
            // Show in the sidebar where that is.
            var level = folderTree
            while let f = level.first(where: { $0.path != n && FolderScope.isInside(n, $0.path) }) {
                setFolderOpen(f.path, true)
                level = f.children
            }
        }
        else { toast = Toast(text: "Every folder is reviewed") }
    }

    /// Person whose names are being edited (opens the name editor sheet).
    var editingPersonId: Int64?
    var toast: Toast?
    var moveRequest: MoveRequest?
    @ObservationIgnored var homePage: HomePage?
    /// Bumped on every reload so views that read records straight from the database (inspector) refresh too.
    private(set) var revision = 0

    init() {
        let opened: (Database, LibraryReader, LibraryReader, LibraryReader, LibraryWriter)
        let target = Keepwise.defaultDatabaseURL
        let key = "restoreOnLaunch." + target.path
        var startupNotice: String?
        var startupError: String?
        if let path = UserDefaults.standard.string(forKey: key), !path.isEmpty {
            // One attempt only. A busy library or failed validation must never
            // trigger an unexpected restore on some later launch.
            UserDefaults.standard.removeObject(forKey: key)
            do {
                try LibraryRecovery.restore(URL(fileURLWithPath: path), to: target)
                startupNotice = "Library restored. Your previous library is listed under Safety copies."
            } catch {
                startupError = "Restore stopped. " + error.localizedDescription
            }
        }
        while true {
            do {
                opened = (try Database(), try LibraryReader(), try LibraryReader(), try LibraryReader(), try LibraryWriter())
                break
            } catch {
                // A lock, unavailable disk or cache error is not evidence of corruption.
                let alert = NSAlert()
                alert.messageText = "Keepwise couldn’t open your library"
                alert.informativeText = "No safety copy was substituted. Check access and free space, or close other Keepwise tasks and try again.\n\n\(error)"
                alert.addButton(withTitle: "Try Again")
                alert.addButton(withTitle: "Show Backups")
                alert.addButton(withTitle: "Quit")
                switch alert.runModal() {
                case .alertFirstButtonReturn: continue
                case .alertSecondButtonReturn:
                    NSWorkspace.shared.open(target.deletingLastPathComponent().appendingPathComponent("backups"))
                default: exit(EXIT_FAILURE)
                }
            }
        }
        (db, reader, counter, side, writer) = opened
        preparingLibrary = (try? !db.hasListIndex()) ?? false
        if let startupNotice { toast = Toast(text: startupNotice) }
        if let startupError { lastError = startupError }
        if let data = UserDefaults.standard.data(forKey: searchesKey) {
            savedSearches = (try? JSONDecoder().decode([SavedSearch].self, from: data)) ?? []
        }
        if let data = UserDefaults.standard.data(forKey: bookmarkKey),
           let mark = try? JSONDecoder().decode(Bookmark.self, from: data), mark.folder == scopeFolder {
            filter = mark.query.filter
            search = mark.query.search
            sort = mark.query.sort
            refinements = mark.query.refinements ?? SearchFilters()
            resumeSelection = mark.path
            if mark.reviewing { reviewPath = mark.path }
        }
        let hidden = folderSelection.hiddenFolders(offline: offlineDrives, within: scopeFolder)
        if let f = scopeFolder {
            // Pick up where you left off off the main thread (never query SQLite synchronously in init).
            Task { [weak self, reader] in
                let known = await reader.hasFiles(under: f)
                if known {
                    try? await reader.setScope(f, hiding: hidden)
                    self?.reload()
                } else {
                    self?.scopeFolder = nil
                }
            }
        } else if !hidden.isEmpty {
            Task { [weak self, reader] in
                try? await reader.setScope(nil, hiding: hidden)
                self?.reload()
            }
        } else { reload() }
        // Drives plugged in or out: offline drives count as unticked.
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshDrives(); self?.findRenamedFolders() }
            }
        }
        // Before a drive is ejected, give its journal the latest changes; and every minute while anything changes.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; Task { await self.writer.syncJournals(force: true) } }
        }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; Task { await self.writer.syncJournals() } }
        }
        if preparingLibrary { prepareLibrary() }
        refreshAddedFolders()
        // A folder renamed in Finder while Keepwise was away: look when the app comes back to the front.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.findRenamedFolders(); self?.catchUpIfNeeded() }
        }
        findRenamedFolders()
        // Once a day, quietly: tidy long-gone files, keep a snapshot (and copy it where you chose).
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.maintenanceIfDue() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in self?.maintenanceIfDue() }
        // Another process (CLI, MCP server, background job) committed → refresh, gently while a job is writing.
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkExternalChanges() }
        }
    }

    // MARK: loading

    /// True while a library from an older version gets its list index (once, up to a minute on a slow disk).
    private(set) var preparingLibrary = false

    private func prepareLibrary() {
        Task {
            // If it can't be built now (busy or full disk), everything still works, only slower; the next launch tries again.
            do { try await writer.buildListIndex() } catch { NSLog("Keepwise: list index not built: \(error)") }
            for r in [reader, counter, side] { try? await r.useListIndex() }
            preparingLibrary = false
            reload()
        }
    }

    private var seenVersion: Int64 = -1
    private var lastCountsAt = Date.distantPast
    private var gridStale = false
    private var checking = false

    private func checkExternalChanges() {
        guard !checking else { return }
        checking = true
        Task {
            let v = await reader.dataVersion()
            checking = false
            let outside = BackgroundWork.anyRunning
            if !outside, wasOutside {
                // Background work just finished: one full refresh with everything it added.
                wasOutside = false
                seenVersion = v
                gridStale = false
                reload()
                return
            }
            wasOutside = outside
            guard v != seenVersion else { return }
            // Hidden or in the background: nothing to show, so catch up when the window comes back.
            guard NSApp.isActive else { pendingWhileAway = true; return }
            seenVersion = v
            if jobs?.running == true || outside {
                // A scan or analysis commits every second: recounting 100,000 files each time kept the app busy and
                // everything else waiting. Counts at most every 30 s, the grid when the work finishes.
                gridStale = true
                if Date().timeIntervalSince(lastCountsAt) >= (totalCount < 5_000 ? 6 : 30) { refreshCounts() }
            } else {
                reload()
            }
        }
    }

    private var wasOutside = false
    private var pendingWhileAway = false

    /// The window came back to the front after changes arrived while it was away.
    func catchUpIfNeeded() {
        guard pendingWhileAway else { return }
        pendingWhileAway = false
        if BackgroundWork.anyRunning || jobs?.running == true { refreshCounts() } else { reload() }
    }

    /// Called by JobRunner when a job ends.
    func jobFinished() { gridStale = false; reload() }

    var grouping: DaySection.Mode {
        if let c = filter.groupColumn { return c == "unit" ? .unit : .docClass }
        return sort.isDate ? .day : .none
    }

    var refinements = SearchFilters() {
        didSet {
            guard oldValue != refinements else { return }
            selection = []; anchor = nil
            if !batchingFilter { reload(countsToo: false) }
        }
    }

    var currentQuery: ItemQuery {
        ItemQuery(filter: filter, search: search.trimmingCharacters(in: .whitespaces), sort: sort,
                  refinements: filter == .overview || filter == .peopleMap ? nil : refinements)
    }

    private var searchTask: Task<Void, Never>?
    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            reload(countsToo: false)
        }
    }

    private var reloadTask: Task<Void, Never>?
    private var reloadGeneration = 0

    /// Reloads the grid (and counts) off the main thread; stale results are dropped.
    func reload(countsToo: Bool = true) {
        if countsToo { refreshAddedFolders() }
        reloadTask?.cancel()
        reloadGeneration += 1
        let gen = reloadGeneration
        let q = currentQuery
        let isGrid = filter != .overview && filter != .peopleMap
        loading = true
        reloadTask = Task {
            do {
                guard isGrid else {
                    let v = await reader.dataVersion()
                    guard gen == reloadGeneration else { return }
                    seenVersion = max(seenVersion, v); items = []; sections = []; indexByPath = [:]; sectionStarts = []
                    matchingTotal = 0; revision += 1; refreshSelectedRecord(); loading = false
                    return
                }
                // A first screenful straight away (only when the list is about to change), then the full page.
                if items.isEmpty || lastQuery != q {
                    let first = try await reader.items(q, limit: Self.firstPage, countAll: false)
                    guard gen == reloadGeneration, !Task.isCancelled else { return }
                    publish(first, query: q, partial: first.items.count >= Self.firstPage)
                    if first.items.count < Self.firstPage { loading = false; return }
                }
                let page = try await reader.items(q, limit: Self.pageLimit)
                guard gen == reloadGeneration, !Task.isCancelled else { return }
                publish(page, query: q, partial: false)
                loading = false
            } catch is CancellationError {
            } catch {
                if gen == reloadGeneration { lastError = "\(error)"; loading = false }
            }
        }
        if countsToo { refreshCounts() }
    }

    static let firstPage = 600
    private var lastQuery: ItemQuery?

    private func publish(_ page: ItemPage, query: ItemQuery, partial: Bool) {
        seenVersion = max(seenVersion, page.version)
        items = page.items
        sections = page.sections
        indexByPath = page.indexByPath
        sectionStarts = page.sectionStarts
        // Until the full page arrives, don't flash unfiltered counts[filter] when a search or refinement is active.
        let refined = !query.search.isEmpty || (query.refinements != nil && query.refinements != SearchFilters())
        matchingTotal = partial ? (refined ? page.items.count : max(page.items.count, counts[filter] ?? page.items.count)) : page.total
        lastQuery = query
        selection = selection.filter { indexByPath[$0] != nil }
        if let a = anchor, indexByPath[a] == nil { anchor = nil }
        if let path = resumeSelection, !partial {
            if indexByPath[path] != nil && selection.isEmpty { selection = [path]; anchor = path }
            resumeSelection = nil
        }
        applyPendingSelection()
        revision += 1
        refreshSelectedRecord()
    }

    private var countsTask: Task<Void, Never>?
    private var countsAgain = false
    /// What the counts on screen were made from. (The day matters too: documents expire.)
    private struct CountsKey: Equatable { let version: Int64; let folder: String?; let hidden: [String]; let day: Date }
    private var countsShown: CountsKey?
    private var countsDebounceTask: Task<Void, Never>?

    /// Coalesces rapid single-file verdict count refreshes so triaging quickly doesn't trigger a query storm.
    func scheduleCountsRefresh() {
        countsDebounceTask?.cancel()
        countsDebounceTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            refreshCounts()
        }
    }

    func refreshCounts() {
        countsDebounceTask?.cancel()
        guard !preparingLibrary else { return }   // runs as soon as the index is ready
        if countsTask != nil { countsAgain = true; return }
        lastCountsAt = Date()
        let folder = scopeFolder, hidden = folderSelection.hiddenFolders(offline: offlineDrives, within: scopeFolder)
        countsTask = Task {
            do {
                try await counter.setScope(folder, hiding: hidden)
                // Only clicked to another list? Then nothing was written and every count still stands.
                let now = CountsKey(version: await counter.dataVersion(), folder: folder, hidden: hidden, day: Calendar.current.startOfDay(for: Date()))
                guard now != countsShown else { countsTask = nil; return }
                // Each part shows as soon as it's ready: counts, then the folder tree, then the longer lists.
                let f = try await counter.facets()
                facets = f
                counts = f.counts
                sizes = f.bytes
                totalCount = f.total
                kindCounts = f.kinds
                issueCounts = f.issues
                freedBytes = f.freedBytes
                let volInfo = await counter.volumeStatus()
                knownVolumes = volInfo.all
                let state = try await counter.folderState()
                (folderStats, folderReviews) = (state.0, state.1)
                if state.2 != folderNotes { folderNotes = state.2 }
                let l = try await counter.lists()
                categories = l.categories; places = l.places; folders = l.folders
                people = l.people; suggestedCounts = l.suggested; tags = l.tags
                persons = l.persons; edges = l.edges
                units = l.units; docClasses = l.docClasses
                facetsVersion += 1
                let statsVolumes = Set(folderStats.compactMap { DriveRecovery.volume($0.path) })
                countsShown = now
                applyOfflineDrives(known: volInfo.all.union(statsVolumes))
            } catch is CancellationError {
            } catch { lastError = "\(error)" }
            countsTask = nil
            // A folder being added right now goes to its own place in the tree at once, not when the scan ends.
            refreshAddedFolders()
            if countsAgain { countsAgain = false; refreshCounts() }
        }
    }

    /// Every path in the current list, beyond the loaded page (for Move list, Export, select-all actions).
    func allPaths(_ q: ItemQuery? = nil) async -> [String] {
        let q = q ?? currentQuery
        if !isTruncated, q == currentQuery { return items.map(\.path) }
        return (try? await reader.paths(q)) ?? []
    }

    // MARK: people, tags, protection

    func person(named n: String) -> Person? { persons.first { $0.matches(n) } }

    /// Protected: on the protected list, set to "always protect", or core family / close (unless turned off).
    func isProtected(person n: String) -> Bool {
        let p = person(named: n)
        if p?.policy == .never { return false }
        if p?.policy == .always { return true }
        if config.protection.people.contains(where: { $0.lowercased() == n.lowercased() || (p?.matches($0) ?? false) }) { return true }
        return config.protection.protectImportant && (p?.tier == .core || p?.tier == .close)
    }

    func setProtected(_ on: Bool, person n: String) {
        if var p = person(named: n) {
            p.policy = on ? .always : .never
            var prot = config.protection
            prot.people = prot.people.filter { !p.matches($0) }
            config.protection = prot
            do { try config.save() } catch { lastError = "\(error)" }
            let updated = p
            Task {
                do { try await writer.savePerson(updated) } catch { lastError = "\(error)" }
                reload(); recheck(matchFaces: false)
            }
            return
        }
        var p = config.protection
        p.people = p.people.filter { $0.lowercased() != n.lowercased() } + (on ? [n] : [])
        config.protection = p
        saveConfigAndRecheck()
    }

    // MARK: people edits (all run off the main thread, then re-run the people engine on-device)

    func updatePerson(_ id: Int64, _ change: (inout Person) -> Void) {
        guard var p = persons.first(where: { $0.id == id }) else { return }
        change(&p)
        if let idx = persons.firstIndex(where: { $0.id == id }) { persons[idx] = p }
        let updated = p
        Task {
            do { try await writer.savePerson(updated) } catch { lastError = "\(error)" }
            reload(); recheck(matchFaces: true)
        }
    }

    func renamePerson(_ id: Int64, to name: String) {
        Task {
            do { try await writer.renamePerson(id, to: name) } catch { lastError = "\(error)" }
            reload(); recheck(matchFaces: true)
        }
    }

    func mergePerson(_ from: Int64, into: Int64) {
        Task {
            do { try await writer.mergePerson(from, into: into) } catch { lastError = "\(error)" }
            reload(); recheck(matchFaces: true)
        }
    }

    func removeAlias(_ alias: String, from id: Int64) {
        Task {
            do { try await writer.removeAlias(alias, from: id) } catch { lastError = "\(error)" }
            reload(); recheck(matchFaces: true)
        }
    }

    /// Someone else already called `name` (or with it as another name), so renaming to it would merge the two.
    func personNamed(_ name: String, except id: Int64) -> Person? {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return nil }
        return persons.first { $0.id != id && $0.matches(n) }
    }

    func addAlias(_ alias: String, to id: Int64) {
        Task {
            do { try await writer.addAlias(alias, to: id) } catch { lastError = "\(error)" }
            reload(); recheck(matchFaces: true)
        }
    }

    func saveConfigAndRecheck() {
        do { try config.save() } catch { lastError = "Couldn't save settings: \(error)" }
        recheck(matchFaces: false)
    }

    func setTag(_ tag: String, on: Bool, for paths: some Sequence<String>) {
        let t = tag.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard !t.isEmpty else { return }
        let list = Array(paths)
        let config = self.config
        Task {
            do { try await writer.setTag(t, on: on, paths: list, config: config) } catch { lastError = "\(error)" }
            reload()
            if list.count > 1 { showToast("\(on ? "Tagged" : "Untagged") \(list.count.formatted()) files #\(t)") }
        }
    }

    func nameFace(_ id: Int64, as name: String) {
        Task {
            do { try await writer.nameFace(id, as: name) } catch { lastError = "\(error)" }
            reload(); recheck(matchFaces: true)
        }
    }

    func rejectFace(_ id: Int64) {
        Task {
            do { try await writer.rejectFace(id) } catch { lastError = "\(error)" }
            reload(); recheck(matchFaces: true)
        }
    }

    /// Names you've used, for the "Who is this?" menu.
    var knownNames: [String] {
        var seen = Set<String>(), out: [String] = []
        for p in persons.compactMap(\.name) where seen.insert(p.lowercased()).inserted { out.append(p) }
        for n in config.protection.people + people.map({ $0.0 }) where seen.insert(n.lowercased()).inserted { out.append(n) }
        return out
    }

    private var recheckTask: Task<Void, Never>?
    private var recheckAgain = false
    private var recheckNeedsFaceMatch = false

    /// Re-runs face matching (optional) and the verdict rules on a background connection, then refreshes.
    /// No API calls, so it's cheap to call after every tag, name or setting change.
    func recheck(matchFaces: Bool = true) {
        if recheckTask != nil {
            recheckAgain = true
            recheckNeedsFaceMatch = recheckNeedsFaceMatch || matchFaces
            return
        }
        rechecking = true
        let config = self.config
        recheckTask = Task.detached(priority: .utility) { [weak self] in
            var errMsg: String?
            do {
                let db = try Database()
                if matchFaces { try PeopleEngine.refresh(db: db) }
                try Rules.reapply(db: db, config: config)
            } catch {
                errMsg = "Re-check failed: \(error)"
            }
            let capturedErr = errMsg
            await MainActor.run { [weak self] in
                guard let self else { return }
                if let capturedErr { self.lastError = capturedErr }
                self.recheckTask = nil
                self.rechecking = false
                self.reload()
                if self.recheckAgain {
                    let needsFaces = self.recheckNeedsFaceMatch
                    self.recheckAgain = false
                    self.recheckNeedsFaceMatch = false
                    self.recheck(matchFaces: needsFaces)
                }
            }
        }
    }

    // MARK: verdicts (background, one transaction, undoable)

    /// Selected after the next reload if the triage flow removed the current photo from the list.
    private var pendingSelection: String?

    private func applyPendingSelection() {
        guard let p = pendingSelection else { return }
        pendingSelection = nil
        if selection.isEmpty, indexByPath[p] != nil { selection = [p] }
    }

    private var latestUndoToken: UUID?
    private var latestUndoName: String?

    private func performToastUndo(old: [String: Verdict?], token: UUID?, manager: UndoManager?) {
        // Only use the window's undo stack when its top step is still ours: typing in a
        // search or tag field adds steps of its own that the toast must never undo.
        if let manager, let token, latestUndoToken == token, manager.canUndo,
           manager.undoActionName == latestUndoName {
            manager.undo()
        } else {
            restoreVerdicts(old)
        }
    }

    /// The labels a comparison is saving, so Review can wait for them before it goes on.
    private(set) var comparisonWork: Task<Void, Never>?
    /// Takes the last comparison back, for Review's own Undo while its window is open.
    @ObservationIgnored private(set) var undoComparison: (@MainActor () async -> Void)?
    @ObservationIgnored private var restoreWork: Task<Void, Never>?

    func applyComparison(_ changes: [String: Verdict?], winner: MediaRecord, records: [MediaRecord]) {
        undoComparison = nil
        comparisonWork = Task {
            do {
                let old = try await writer.restore(changes, comparison: (winner, records))
                guard !old.isEmpty else { reload(); return }
                let applied = changes.filter { old.keys.contains($0.key) }
                let um = undoManager
                let token = registerUndo(restoring: old, redo: applied, name: "Compare photos", manager: um)
                undoComparison = { [weak self] in
                    self?.performToastUndo(old: old, token: token, manager: um)
                    await self?.restoreWork?.value
                }
                reload()
                showToast("Updated \(old.count.fileCountText). No files moved.", action: "Undo") { [weak self] in
                    self?.performToastUndo(old: old, token: token, manager: um)
                }
            } catch { lastError = error.localizedDescription; reload() }
        }
    }

    /// Registers a single Undo action + toast after closing Review so ⌘Z and toast Undo remain accessible.
    func registerReviewUndo(changes: [(path: String, previous: Verdict?)]) {
        guard !changes.isEmpty else { return }
        let old = Dictionary(changes.map { ($0.path, $0.previous) }, uniquingKeysWith: { first, _ in first })
        guard !old.isEmpty else { return }
        let count = old.count
        let actionName = count == 1 ? "Review 1 file" : "Review \(count.formatted()) files"
        let um = undoManager
        var token: UUID?
        if let um {
            let t = UUID()
            latestUndoToken = t
            latestUndoName = actionName
            token = t
            um.step(actionName) {
                um.registerUndo(withTarget: self) { store in
                    MainActor.assumeIsolated {
                        if store.latestUndoToken == t { store.latestUndoToken = nil }
                        store.restoreVerdicts(old)
                    }
                }
            }
        }
        let label = count == 1 ? "Saved 1 review choice" : "Saved \(count.formatted()) review choices"
        showToast(label, action: "Undo") { [weak self] in
            self?.performToastUndo(old: old, token: token, manager: um)
        }
    }

    /// Bulk edits above this size run as a job with progress.
    static let bulkJobThreshold = 2_000

    private func confirmKeepOverride(keptCount: Int, totalCount: Int) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if totalCount == 1 {
            alert.messageText = "Change your Keep choice to Mark for Cleanup?"
            alert.informativeText = "Only the label will change. This file will become eligible for cleanup."
        } else {
            alert.messageText = keptCount == 1
                ? "Change 1 Keep choice to Mark for Cleanup?"
                : "Change \(keptCount.formatted()) Keep choices to Mark for Cleanup?"
            alert.informativeText = "\(keptCount == 1 ? "One of the selected files was" : "\(keptCount.formatted()) of the selected files were") manually marked Keep. Only labels will change; nothing moves until you approve a cleanup."
        }
        alert.addButton(withTitle: "Leave as Keep")
        alert.addButton(withTitle: "Mark for Cleanup")
        alert.buttons.last?.hasDestructiveAction = true
        return await alert.answer() == .alertSecondButtonReturn
    }

    @discardableResult
    func setVerdict(_ v: Verdict?, for paths: some Sequence<String>, undo: UndoManager? = nil, quiet: Bool = false) -> Task<Void, Never>? {
        let list = Array(paths)
        guard !list.isEmpty else { return nil }
        if v == .junk {
            if list.count == 1, let rec = selectedRecord, rec.path == list[0] {
                if rec.userVerdict == .keep {
                    return Task {
                        guard await confirmKeepOverride(keptCount: 1, totalCount: 1) else { return }
                        await performSetVerdict(v, for: list, undo: undo, quiet: quiet)?.value
                    }
                }
            } else {
                return Task {
                    let kept = await reader.manuallyKeptPaths(in: list)
                    if !kept.isEmpty {
                        guard await confirmKeepOverride(keptCount: kept.count, totalCount: list.count) else { return }
                    }
                    await performSetVerdict(v, for: list, undo: undo, quiet: quiet)?.value
                }
            }
        }
        return performSetVerdict(v, for: list, undo: undo, quiet: quiet)
    }

    @discardableResult
    private func performSetVerdict(_ v: Verdict?, for list: [String], undo: UndoManager? = nil, quiet: Bool = false) -> Task<Void, Never>? {
        let new = Dictionary(list.map { ($0, v) }, uniquingKeysWith: { a, _ in a })
        if list.count < Self.bulkJobThreshold && (!quiet || !reviewOpen) { applyLocally(new) }
        let um = undo ?? (quiet ? nil : undoManager)
        let name = v.map { "Mark as \($0.displayName)" } ?? "Clear Choice"
        let finish: ([String: Verdict?]) -> Void = { [weak self] old in
            guard let self else { return }
            let token = self.registerUndo(restoring: old, redo: new.filter { old.keys.contains($0.key) }, name: name, manager: um)
            if !quiet {
                if list.count == 1 && v != nil {
                    // Single-item triage already updated the grid locally; refresh inspector & debounce counts.
                    self.revision += 1
                    self.refreshSelectedRecord()
                    self.scheduleCountsRefresh()
                } else {
                    self.reload()
                }
            }
            if list.count > 1, !old.isEmpty {
                let clearText = old.count == 1 ? "Cleared 1 choice" : "Cleared \(old.count.formatted()) choices"
                self.showToast(v.map { "Marked \(old.count.formatted()) as \($0.displayName)" } ?? clearText,
                               action: "Undo") { [weak self] in
                    self?.performToastUndo(old: old, token: token, manager: um)
                }
            }
        }
        if list.count >= Self.bulkJobThreshold, let jobs, !jobs.running {
            let writer = self.writer
            jobs.run("Marking \(list.count.fileCountText)", store: self) { ctx in
                let old = try await writer.setVerdict(v, paths: list) { n, t in ctx.progress(n, t, "") }
                await MainActor.run { finish(old) }
                return "Marked \(old.count.fileCountText) as \(v?.displayName ?? "undecided")."
            }
            return nil
        } else {
            return Task {
                do { finish(try await writer.setVerdict(v, paths: list)) } catch { lastError = "\(error)"; reload() }
            }
        }
    }

    /// Puts manual verdicts back (toast Undo, Review's ⌘Z).
    @discardableResult
    func restoreVerdicts(_ old: [String: Verdict?], quiet: Bool = false) -> Task<Void, Never> {
        if !quiet || !reviewOpen { applyLocally(old) }
        let work = Task {
            do { try await writer.restore(old) } catch { lastError = "\(error)" }
            if !quiet { reload() }
        }
        restoreWork = work
        return work
    }

    /// Edit ▸ Undo puts `old` back; while undoing it registers `new` again, so Redo works.
    @discardableResult
    private func registerUndo(restoring old: [String: Verdict?], redo new: [String: Verdict?], name: String, manager: UndoManager?) -> UUID? {
        guard let manager, !old.isEmpty else { return nil }
        let token = UUID()
        latestUndoToken = token
        latestUndoName = name
        manager.step(name) {
            manager.registerUndo(withTarget: self) { store in
                MainActor.assumeIsolated {
                    if store.latestUndoToken == token { store.latestUndoToken = nil }
                    store.registerUndo(restoring: new, redo: old, name: name, manager: manager)
                    store.restoreVerdicts(old)
                }
            }
        }
        return token
    }

    /// Shows a verdict change straight away (and drops files that leave a verdict list), before the database confirms it.
    private func applyLocally(_ verdicts: [String: Verdict?]) {
        let before = selection.count == 1 ? selection.first.flatMap { indexByPath[$0] } : nil
        /// Whether a file with this new manual verdict drops out of the current list.
        func leaves(_ v: Verdict?) -> Bool {
            guard let v else { return false }   // clearing: the AI verdict comes back; the reload decides
            switch filter {
            case .verdict(let fv): return v != fv
            case .needsEyes: return true
            case .postponed: return v != .review
            case .safeToClear: return v != .junk
            case .unanalysed: return true
            default: return false
            }
        }
        var next = items
        var gone = Set<String>()
        for (p, v) in verdicts {
            guard let i = indexByPath[p] else { continue }
            if leaves(v) { gone.insert(p) } else { next[i].verdict = v }
        }
        if !gone.isEmpty {
            next.removeAll { gone.contains($0.path) }
            selection.subtract(gone)
            // Triage flow: when the decided photo leaves this list, move on to the next one.
            if let before, selection.isEmpty, !next.isEmpty {
                let p = next[min(before, next.count - 1)].path
                selection = [p]; anchor = p; pendingSelection = p
            }
            matchingTotal = max(0, matchingTotal - gone.count)
        }
        items = next
        rebuildSectionsLocally()
    }

    func showToast(_ text: String, action: String? = nil, perform: (() -> Void)? = nil) {
        toast = Toast(text: text, actionTitle: action, action: perform)
    }

    // MARK: navigation helpers

    /// Section index for an item index (binary search over section starts).
    func section(ofItem i: Int) -> Int {
        var lo = 0, hi = sectionStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if sectionStarts[mid] <= i { lo = mid } else { hi = mid - 1 }
        }
        return max(0, lo)
    }
}

extension String {
    var prettyCategory: String {
        let names = [
            "people_family": "Family & people", "event_ceremony": "Events & ceremonies", "travel_place": "Travel & places",
            "nature_animals": "Nature & animals", "food": "Food", "home_daily": "Everyday at home",
            "document_paper": "Documents & papers", "screenshot_screen": "Screenshots", "meme_greeting": "Memes & greetings",
            "product_shopping": "Products & shopping", "vehicle": "Vehicles", "art_wallpaper": "Art & wallpapers",
            "accidental_blank": "Accidental shots", "other": "Other", "none": "None",
            "id_personal": "IDs & certificates", "financial_tax": "Bank & tax", "property_legal": "Property & legal",
            "education_career": "Education & career", "medical": "Medical", "bills_receipts": "Bills & receipts",
            "travel_tickets": "Tickets & travel", "work_project": "Work & projects", "personal_writing": "Notes & writing",
            "reference_manual": "Manuals & reference", "forwarded_promo": "Forwards & ads", "software_installer": "Software",
            "temporary_junk": "Leftover files",
        ]
        if let n = names[self] { return n }
        let t = replacingOccurrences(of: "_", with: " ")
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    /// "aadhaar" → "Aadhaar", "bank_statement" → "Bank statement".
    var docClassTitle: String {
        let names = ["aadhaar": "Aadhaar", "pan": "PAN card", "itr": "ITR", "bank_statement": "Bank statement", "ticket": "Ticket",
                     "passport": "Passport", "voter_id": "Voter ID", "driving_licence": "Driving licence", "form16": "Form 16",
                     "salary_slip": "Salary slip", "invoice": "Invoice", "receipt": "Receipt", "insurance": "Insurance",
                     "medical": "Medical record", "property": "Property paper", "certificate": "Certificate", "resume": "Résumé",
                     "boarding_pass": "Boarding pass", "offer": "Offer", "utility_bill": "Utility bill"]
        return names[self] ?? prettyCategory
    }

    /// Folder-as-one types: "node_modules" → "Node modules".
    var unitTitle: String {
        let names = ["git": "Code projects", "project": "Projects", "node_modules": "Node modules", "build": "Build outputs",
                     "venv": "Python environments", "app": "Apps", "photoslibrary": "Photos libraries", "package": "Packages",
                     "takeout": "Google Takeout folders", "ios_backup": "iPhone backups", "vm": "Virtual machines"]
        return names[self] ?? prettyCategory
    }
    var unitSingular: String {
        let names = ["git": "Code project", "project": "Project", "node_modules": "Node modules", "build": "Build output",
                     "venv": "Python environment", "app": "App", "photoslibrary": "Photos library", "package": "Package",
                     "takeout": "Google Takeout folder", "ios_backup": "iPhone backup", "vm": "Virtual machine"]
        return names[self] ?? prettyCategory
    }
    var unitSymbol: String {
        switch self {
        case "git", "project": "chevron.left.forwardslash.chevron.right"
        case "node_modules", "package": "shippingbox.fill"
        case "build": "hammer.fill"
        case "venv": "terminal.fill"
        case "app": "app.dashed"
        case "photoslibrary": "photo.stack.fill"
        case "takeout": "tray.full.fill"
        case "ios_backup": "iphone"
        case "vm": "desktopcomputer"
        default: "folder.fill"
        }
    }
}

extension Int64 {
    /// "4.2 GB" style.
    var bytesText: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

/// Grid section: one day, month or year (with the most common place), one document class / folder type, or one flat section.
struct DaySection: Identifiable, Sendable {
    enum Mode: Sendable { case day, docClass, unit, none }
    let id: String
    let title: String
    let subtitle: String?
    let items: [MediaItem]
    var grain: DateGrain?

    static func group(_ items: [MediaItem], mode: Mode, grain: DateGrain? = nil) -> [DaySection] {
        switch mode {
        case .none:
            return items.isEmpty ? [] : [DaySection(id: "all", title: "", subtitle: nil, items: items)]
        case .docClass, .unit:
            var out: [DaySection] = []
            var bucket: [MediaItem] = [], key: String?
            func flush() {
                guard let k = key, !bucket.isEmpty else { return }
                let bytes = bucket.reduce(Int64(0)) { $0 + $1.sizeBytes }
                out.append(DaySection(id: k, title: mode == .unit ? k.unitTitle : k.docClassTitle, subtitle: bytes.bytesText, items: bucket))
                bucket = []
            }
            for i in items {
                let k = (mode == .unit ? i.unit : i.docClass) ?? "other"
                if k != key { flush(); key = k }
                bucket.append(i)
            }
            flush()
            // Three headings with one file under each say less than the files do: their labels already name the type.
            if out.count > 1, items.count < out.count * 3 { return [DaySection(id: "all", title: "", subtitle: nil, items: items)] }
            return out
        case .day:
            break
        }
        let cal = Calendar.current
        let thisYear = cal.component(.year, from: Date())
        let days = items.map { i in i.date.map { let c = cal.dateComponents([.year, .month, .day], from: $0); return c.year! * 10_000 + c.month! * 100 + c.day! } ?? -1 }
        let grain = grain ?? DateGrain.fitting(days)
        if grain == .whole { return items.isEmpty ? [] : [DaySection(id: "all", title: "", subtitle: nil, items: items, grain: grain)] }
        var out: [DaySection] = []
        var bucket: [MediaItem] = []
        var currentKey: Int?
        func flush() {
            guard let key = currentKey, !bucket.isEmpty else { return }
            let date = bucket.first?.date
            let title = date.map { d -> String in
                switch grain {
                case .day:
                    let sameYear = cal.component(.year, from: d) == thisYear
                    return d.formatted(.dateTime.weekday(.wide).day().month(.wide).year(sameYear ? .omitted : .defaultDigits))
                case .month: return d.formatted(.dateTime.month(.wide).year())
                case .year, .whole: return d.formatted(.dateTime.year())
                }
            } ?? "Undated"
            var places: [String: Int] = [:]
            for i in bucket { if let p = i.place?.shortPlace { places[p, default: 0] += 1 } }
            // A whole month is only "in Goa" when most of its photos are.
            let place = places.max { $0.value < $1.value }.flatMap { grain == .day || $0.value * 2 > bucket.count ? $0.key : nil }
            out.append(DaySection(id: "\(key)-\(out.count)", title: title, subtitle: place, items: bucket, grain: grain))
            bucket = []
        }
        for (item, day) in zip(items, days) {
            let key = grain.key(day)
            if key != currentKey { flush(); currentKey = key }
            bucket.append(item)
        }
        flush()
        return out
    }
}

extension IssueKind {
    /// Why this is on the cleanup deck.
    var cleanupDetail: String {
        switch self {
        case .blurry: "Out of focus, nobody recognisable is lost."
        case .dark, .washedOut: "Exposure so far off there's little to save."
        case .tiny: "Thumbnails and icons, too small to print or view."
        case .forwarded, .promo, .meme: "Forwards, greetings and ads you didn't make."
        case .accidental: "Pocket shots and blank frames."
        case .similar: "A better photo of the same moment is in your library."
        case .largeVideo, .largeFile: "Taking the most space."
        case .temporary: "Leftovers from downloads and apps."
        case .installer: "Installers you've already used."
        case .olderVersion: "A newer copy sits in the same folder."
        case .outdated: "Its date has passed."
        case .empty: "Zero bytes."
        default: title
        }
    }
}
