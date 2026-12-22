import SwiftUI
import AppKit
import UniformTypeIdentifiers
import KeepwiseCore

struct ContentView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(JobRunner.self) private var jobs
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.undoManager) private var undoManager
    @AppStorage("thumbSize") private var thumbSize: Double = 150
    struct ReviewSession: Identifiable {
        let id = UUID()
        let paths: [String]
        let start: Int
        let following: String?
        let together: Bool
        let requestedBatch: Int?
    }
    @State private var session: ReviewSession?
    @State private var continueNextBatch = false
    @State private var nextBatchSize: Int?
    @AppStorage("dailyGoal") private var dailyGoal = 0
    @AppStorage(SetupChoice.key) private var setupChoice = ""
    @AppStorage("simpleControls") private var simple = false
    @AppStorage("groupSimilar") private var groupSimilar = true
    @State private var preparingReview = false
    @State private var namingSearch = false
    @State private var savedName = ""
    @State private var showingPractice = false

    private func review(batch: Int? = nil, together: Bool = false) {
        guard !preparingReview, !store.loading, !store.reviewOpen else { return }
        let current = store.currentQuery, folder = store.scopeFolder, hidden = store.hiddenFolders
        guard !together || folder != nil else { store.showToast("Choose a folder first."); return }
        var query = current
        let home = current.filter == .overview
        if together {
            query = ItemQuery(filter: .all, sort: .newest)
        } else if home {
            query = ItemQuery(filter: .all, sort: .priority)
        }
        let offline = store.offlineDrives
        let onDisk = FolderScope.literalCondition(folder: nil, hiding: Array(offline)) ?? "1=1"
        query.extra = (together ? ScoreSQL.familyReview + " AND " + store.personalOnly : (home ? ScoreSQL.homeReview : LibraryFilter.inPlace)) + " AND " + onDisk
        preparingReview = true
        Task {
            defer { preparingReview = false }
            do {
                var length = batch
                if dailyGoal > 0 && !together {
                    let done = await store.reader.reviewedToday()
                    let remaining = done >= dailyGoal ? dailyGoal : dailyGoal - done
                    length = min(length ?? remaining, remaining)
                }
                let (paths, start, following) = try await store.reader.reviewQueue(
                    query, saved: together ? nil : store.reviewPath ?? store.selection.first, batch: length)
                guard current == store.currentQuery, folder == store.scopeFolder, offline == store.offlineDrives, hidden == store.hiddenFolders, !store.reviewOpen else { return }
                guard !paths.isEmpty else {
                    store.showToast(together ? "No available non-private photos in this folder." : "Nothing left to review here. Choose All Files to revisit decisions.")
                    return
                }
                // Another sheet (Compare, Practice, the shortcut guide) would block this one, and its
                // onDismiss would then never clear reviewOpen. The sheet's onAppear sets it instead.
                guard store.comparison == nil, !showingPractice else { return }
                session = ReviewSession(paths: paths, start: start, following: following, together: together,
                                        requestedBatch: length == nil ? nil : batch)
            } catch { store.lastError = error.localizedDescription }
        }
    }
    @State private var movePreview: MovePreview?
    @State private var searching = false
    @State private var roomy = true
    @State private var moveChosen: (paths: [String], includeProtected: Bool, to: URL, split: LibraryActions.Partition)?
    @State private var cleanupSummary: CleanupSummary?
    @State private var dropTargeted = false
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    /// The details panel on the right. Hide it with its ✕, the toolbar button or ⌥⌘I.
    @AppStorage("showInspector") private var showInspector = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Only with something selected, so an empty panel never takes room from the photos. Not on the People page
    /// (it has its own detail card).
    private var panelVisible: Bool {
        showInspector && panelReady && !store.selection.isEmpty && store.filter != .peopleMap
    }
    /// The panel narrows the grid, so it waits until a double-click would be over: the second click must land on the same photo.
    @State private var panelReady = false

    private func toggleDetails() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            if panelVisible { showInspector = false; return }
            showInspector = true
            // Nothing selected yet: show the first file rather than nothing.
            if store.selection.isEmpty, store.filter != .overview, let first = store.items.first?.path {
                store.selection = [first]; store.anchor = first
            }
        }
    }
    private var canShowDetails: Bool {
        store.filter != .peopleMap && (!store.selection.isEmpty || (store.filter != .overview && !store.items.isEmpty))
    }
    private var firstScanShowing: Bool { jobs.running && jobs.firstScan && (store.filter == .overview || store.totalCount == 0) }

    private var libraryLayout: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                // The sidebar list asks for its full unscrolled height; at large text sizes that is taller than the
                // window, which stretched the whole window and slid both columns under the toolbar. Let it scroll.
                .frame(minHeight: 0, maxHeight: .infinity)
                // Wider at large text sizes so folder names don't break mid-word.
                .navigationSplitViewColumnWidth(min: Theme.scale >= 1.5 ? 290 : 230,
                                                ideal: min(Theme.sz(290), 480), max: max(440, Theme.sz(290) + 60))
        } detail: {
            GeometryReader { geo in
            HStack(spacing: 0) {
            VStack(spacing: 0) {
                if (jobs.running || !jobs.title.isEmpty) && !firstScanShowing { JobBanner() }
                BackgroundWorkBanner()
                DriveBanner()
                FolderScopeBanner(onReviewTogether: { review(together: true) })
                if firstScanShowing {
                    ScanningView()
                } else if store.totalCount == 0 && !store.loading && store.facetsVersion > 0 {
                    EmptyLibraryView(onScan: chooseFolder)
                } else if store.filter == .overview {
                    OverviewView(preparing: preparingReview, startReview: { review(batch: 10) })
                } else if store.filter == .peopleMap {
                    PeopleView().opensFromTitle()
                } else {
                    LibraryHeader(thumbSize: $thumbSize)
                    if store.items.isEmpty {
                        if store.loading { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
                        else { EmptyLibraryView(onScan: chooseFolder) }
                    } else if store.filter == .nearDuplicates && groupSimilar {
                        StackGrid(thumbSize: thumbSize)
                    } else { GridView(thumbSize: thumbSize) }
                }
            }
            .background(Theme.lightbox)
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Theme.indigo, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                        .background(Theme.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        .overlay {
                            VStack(spacing: 8) {
                                Image(systemName: "folder.badge.plus").font(.system(size: Theme.sz(38))).foregroundStyle(Theme.indigo)
                                Text("Drop folder to scan").font(Theme.caption(20, weight: .bold))
                                Text("Nothing is moved or edited").font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary)
                            }
                            .padding(24)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .padding(14)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) { ToastView() }
            // Never let a page's content widen the window: it shrinks (or clips) inside its own area instead of
            // pushing the sidebar and the details panel off the screen.
            // minHeight 0 matters at large text sizes: without it a page taller than the window grows the whole
            // column, which is then centred and slides under the toolbar (and drags the sidebar with it).
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            if panelVisible {
                DetailsPanel(maxWidth: max(260, geo.size.width - 460))
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            }
            }
            }
            .navigationTitle("Keepwise")
        }
    }

    private var workspace: some View {
        @Bindable var store = store
        return libraryLayout
        .onReceive(NotificationCenter.default.publisher(for: .showDetails)) { _ in
            if !showInspector { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showInspector = true } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .toggleInspector)) { _ in
            if canShowDetails { toggleDetails() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .findFiles)) { _ in if !store.isNew { searching = true } }
        .onReceive(NotificationCenter.default.publisher(for: .openAISettings)) { _ in SettingsTab.ai.choose(); openSettings() }
        .searchable(text: $store.search, isPresented: $searching, placement: .toolbar, prompt: "Search: beach, receipt, birthday, family…")
        .onChange(of: store.search) {
            if !store.search.isEmpty && isPage { store.filter = .all }
        }
        // Home and People have nothing to search in: a word left in the box there would look like a broken search.
        .onChange(of: store.filter) { if isPage, !store.search.isEmpty { store.search = "" } }
        .appTint()
        .toolbar { toolbar }
        .toolbar(removing: .title)   // the sidebar says where you are; the buttons need the room
        .onGeometryChange(for: Bool.self) { $0.size.width >= 1000 } action: { roomy = $0 }
        .onAppear { store.jobs = jobs; jobs.store = store; store.undoManager = undoManager; AppDelegate.activeJobs = jobs }
        .onChange(of: undoManager) { store.undoManager = undoManager }
        .onChange(of: store.currentQuery) { store.reviewPath = nil; store.saveWorkspace() }
        .onChange(of: store.scopeFolder) { store.reviewPath = nil; store.saveWorkspace() }
        .onChange(of: store.selection) { old, new in
            store.saveWorkspace()
            if new.isEmpty { panelReady = false }
            else if !panelReady {
                Task {
                    try? await Task.sleep(for: .seconds(old.isEmpty ? min(0.4, NSEvent.doubleClickInterval) : 0))
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { panelReady = !store.selection.isEmpty }
                }
            }
        }
    }

    private func nameSearch() {
        savedName = store.search.isEmpty ? store.filter.title : store.search
        namingSearch = true
    }

    var body: some View {
        workspace
        .alert("Save this search", isPresented: $namingSearch) {
            TextField("Name", text: $savedName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { store.saveSearch(named: savedName) }
                .disabled(savedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { Text("Saves the search, filters and order. Open it in any visible folder.") }
        .sheet(isPresented: $showingPractice) { PracticeReview().environment(store).textSizeRoot() }
        .onReceive(NotificationCenter.default.publisher(for: .saveSearch)) { _ in nameSearch() }
        .onReceive(NotificationCenter.default.publisher(for: .practiceReview)) { _ in showingPractice = true }
        .sheet(item: Bindable(store).describing) { FolderNoteSheet(request: $0).environment(store).textSizeRoot() }
        .sheet(item: Bindable(store).comparison) { request in
            ComparisonView(request: request).environment(store).textSizeRoot()
        }
        .sheet(item: $session, onDismiss: {
            store.reviewOpen = false
            if continueNextBatch {
                let batch = nextBatchSize
                continueNextBatch = false
                nextBatchSize = nil
                store.refreshCounts()
                review(batch: batch)
            }
        }) { s in
            ReviewView(
                queue: s.paths,
                start: s.start,
                following: s.following,
                together: s.together,
                nextBatchTitle: s.requestedBatch == 10 ? "Review Next 10" : "Review More",
                onNextBatch: {
                    nextBatchSize = s.requestedBatch
                    continueNextBatch = true
                }
            )
            .environment(store)
            .textSizeRoot()
            .onAppear { store.reviewOpen = true }
        }
        .sheet(isPresented: Binding(get: { store.editingPersonId != nil }, set: { if !$0 { store.editingPersonId = nil } })) {
            if let id = store.editingPersonId { PersonNameEditor(personId: id).environment(store).textSizeRoot() }
        }
        // Opened by its contents, not by a flag beside them: a flag can show the sheet a moment before they arrive, and it stays blank.
        .sheet(item: $movePreview, onDismiss: {
            if let go = moveChosen {
                performMove(targets: go.paths, to: go.to, includeProtected: go.includeProtected, fingerprints: go.split.fingerprints, sizes: go.split.sizes)
            }
            moveChosen = nil
        }) { preview in
            CleanupPreview(split: preview.split) { chosen in
                if let chosen { moveChosen = (chosen.paths, chosen.includeProtected, chosen.to, preview.split) }
                movePreview = nil
            }
            .textSizeRoot()
        }
        .sheet(item: $cleanupSummary) { summary in
            CleanupSummarySheet(summary: summary) { log in
                putBack(log, store: store, jobs: jobs)
            }
            .environment(store)
            .textSizeRoot()
        }
        .onReceive(NotificationCenter.default.publisher(for: .scanFolder)) { _ in chooseFolder() }
        .onReceive(NotificationCenter.default.publisher(for: .openFolders)) { _ in addWaitingFolders() }
        .onAppear { addWaitingFolders() }
        .onReceive(NotificationCenter.default.publisher(for: .exportCSV)) { _ in exportCSV() }
        .onReceive(NotificationCenter.default.publisher(for: .moveList)) { _ in
            if !store.selection.isEmpty {
                store.moveRequest = MoveRequest(source: .paths(Array(store.selection)))
            } else if store.filter != .overview && store.filter != .peopleMap && !store.items.isEmpty {
                store.moveRequest = MoveRequest(source: .query(store.currentQuery))
            }
        }
        .onChange(of: store.moveRequest) { if let r = store.moveRequest { store.moveRequest = nil; prepareMove(r) } }
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter { $0.hasDirectoryPath }
            guard !jobs.running, !folders.isEmpty else { return false }
            jobs.scanFolders(folders, store: store)
            return true
        } isTargeted: { dropTargeted = $0 }
        .alert("Something went wrong", isPresented: Binding(get: { store.lastError != nil }, set: { if !$0 { store.lastError = nil } })) {
            Button("OK") { store.lastError = nil }
        } message: { Text(Self.friendlyError(store.lastError ?? "")) }
    }

    /// If you chose to stay on this Mac, AI waits in the "…" menu until you add a key.
    private var showsAIButton: Bool {
        !simple && !store.config.localOnly && (setupChoice != SetupChoice.mac || store.config.cloudAISetUp)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { chooseFolder() } label: { Label("Add Folder", systemImage: "folder.badge.plus") }
                .labelStyle(ToolbarLabel(titled: roomy || store.isNew))
                .help("Add a folder of photos or files. Keepwise reads it on this Mac; nothing is moved.")
                .disabled(jobs.running)
        }
        if !store.isNew { ToolbarItemGroup(placement: .primaryAction) {
            if showsAIButton {
            Menu {
                Button("Check This List…") { jobs.analyze(store: store) }
                Button("Check All Ticked Folders…") { jobs.analyze(store: store, whole: true) }
                Button(store.selection.isEmpty ? "Check Selected Files Again…" : "Check \(store.selection.count.fileCountText) Again…") { jobs.analyze(store: store, paths: Array(store.selection)) }
                    .disabled(store.selection.isEmpty)
                Divider()
                Button("Suggestions Only, No Descriptions…") { jobs.analyze(store: store, describe: false) }
            } label: {
                Label("Check with AI", systemImage: "sparkles")
            } primaryAction: {
                jobs.analyze(store: store)
            }
            .labelStyle(ToolbarLabel(titled: roomy))
            .help(store.config.aiProvider == .claude ? "Send to Claude (\(store.config.claudeModel)) for suggestions and descriptions"
                  : "Send to Gemini Decision 1 + Gemma for suggestions and descriptions")
            .disabled(jobs.running)

            }
            Button { review(batch: store.filter == .overview ? 10 : nil) } label: { Label(store.reviewPath == nil ? "Start Review" : "Continue Review", systemImage: "rectangle.stack.badge.person.crop") }
                .labelStyle(.titleAndIcon)
                .help("Look at the photos in this list one at a time, large, and decide each with a click or a key")
                .disabled((store.filter == .overview ? store.totalCount == 0 : store.items.isEmpty) || preparingReview || store.loading || store.reviewOpen)

            Menu {
                Button("Review Next 10") { review(batch: 10) }
                    .disabled(store.loading || store.totalCount == 0 || store.filter == .peopleMap)
                Button("Review Together…") { review(together: true) }
                    .disabled(store.scopeFolder == nil || store.loading || store.filter == .peopleMap)
                    .help("Choose a folder in the sidebar to review its photos with others in the room. Private files stay out.")
                if !showsAIButton && !store.config.localOnly {
                    Button("Check This View with AI…") { jobs.analyze(store: store) }.disabled(jobs.running)
                }
                Divider()
                Button("Check for New Files") { jobs.checkForNewFiles(store: store) }.disabled(jobs.running)
                Button("Refresh Suggestions") { store.recheck(matchFaces: true) }
                    .help("Work out copies, similar shots, problems and people again, on this Mac")
                Divider()
                Button("Save as a Search…") { nameSearch() }.disabled(isPage)
                Menu("Export") {
                    Button("This List to a Folder…") { exportCurrentListToFolder() }
                        .disabled(isPage || store.items.isEmpty || jobs.running)
                    Button("This List Without Locations, for Sharing…") { exportPrivatePhotos() }
                        .disabled(isPage || store.items.isEmpty || jobs.running)
                    Button("Kept Photos, in Year and Month Folders…") { exportKeepers(organizeByDate: true) }
                        .disabled((store.counts[.verdict(.keep)] ?? 0) == 0 || jobs.running)
                    Divider()
                    Button("This List as a Spreadsheet (CSV)…") { exportCSV() }
                        .disabled(isPage || store.items.isEmpty)
                }
                Divider()
                Button(store.selection.isEmpty ? "Move This List to Cleanup…" : "Move \(store.selection.count.fileCountText) to Cleanup…") {
                    prepareMove(MoveRequest(source: store.selection.isEmpty ? .query(store.currentQuery) : .paths(Array(store.selection))))
                }
                .disabled(isPage || store.items.isEmpty || jobs.running)
            } label: { Label("More", systemImage: "ellipsis.circle") }
            .help("Review, save, export and move the current list")

        } }
        if !store.isNew { ToolbarItem(placement: .primaryAction) {
            Button(action: toggleDetails) { Label("Details", systemImage: "sidebar.right") }
            .disabled(!canShowDetails)
            .help(panelVisible ? "Hide the details panel (⌥⌘I)" : "Show the details panel (⌥⌘I)")
        } }
    }

    /// Home and People have no list to save, export or move.
    private var isPage: Bool { store.filter == .overview || store.filter == .peopleMap }

    private func addWaitingFolders() {
        let folders = AppDelegate.waitingFolders
        guard !folders.isEmpty, !jobs.running else { return }
        AppDelegate.waitingFolders = []
        jobs.scanFolders(folders, store: store)
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true
        p.message = "Choose one or more folders to scan — your originals stay right where they are"
        p.prompt = "Scan"
        if let f = store.folders.first?.0 { p.directoryURL = URL(fileURLWithPath: f).deletingLastPathComponent() }
        // Your choice: also keep AI results and choices on the drive, so the library can be rebuilt from it.
        let box = NSButton(checkboxWithTitle: "Also keep a copy of AI results and my choices on the drive", target: nil, action: nil)
        box.state = UserDefaults.standard.bool(forKey: "addFolderKeepJournal") ? .on : .off
        box.toolTip = "Useful for external drives: if this Mac's library is ever lost, adding the drive again brings back the AI results (no new AI cost) and your Keep / Cleanup choices. Private files, people's names and text read from photos are never written. Not possible on FAT drives."
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 36))
        box.frame = NSRect(x: 16, y: 8, width: 500, height: 20)
        holder.addSubview(box)
        p.accessoryView = holder
        p.isAccessoryViewDisclosed = true
        if p.runModal() == .OK, !p.urls.isEmpty {
            let keep = box.state == .on
            UserDefaults.standard.set(keep, forKey: "addFolderKeepJournal")
            jobs.scanFolders(p.urls, store: store, keepJournal: keep)
        }
    }

    /// Copies kept photos and videos (organized into Year/Month subfolders) into a destination folder.
    /// Private files, non-photo files and folder units are never included; the summary says how many private ones were left out.
    private func exportKeepers(organizeByDate: Bool) {
        // Your album: client shoots and stock pictures are kept too, but they aren't family photos.
        let personal = store.personalOnly, mixed = personal != "1=1"
        let q = ItemQuery(filter: .verdict(.keep), extra: ScoreSQL.photoExport + " AND " + personal)
        let left = ItemQuery(filter: .verdict(.keep), extra: !mixed ? ScoreSQL.privatePhotoExport
            : "((\(ScoreSQL.privatePhotoExport)) OR (\(ScoreSQL.photoExport) AND NOT (\(personal))))")
        exportFiles(query: q, title: "Exporting Kept Photos", organizeByDate: organizeByDate, leftOutPrivate: left,
                    leftOutLabel: mixed ? "private, or in a folder you marked as something other than personal" : "private files or folder units",
                    note: mixed ? " Photos in folders you marked as projects, samples, papers or downloads stay out too." : "")
    }

    private func exportPrivatePhotos() {
        var q = store.currentQuery
        var left = q
        q.extra = "kind='photo' AND sensitive IS NULL AND unit IS NULL AND " + LibraryFilter.inPlace
        left.extra = "(kind <> 'photo' OR sensitive IS NOT NULL OR unit IS NOT NULL) AND " + LibraryFilter.inPlace
        exportFiles(query: q, title: "Exporting JPEG copies", organizeByDate: false, leftOutPrivate: left, leftOutLabel: "private or non-photo files", stripMetadata: true)
    }

    private func exportCurrentListToFolder() {
        var q = store.currentQuery
        var left = q
        q.extra = "sensitive IS NULL AND unit IS NULL AND " + LibraryFilter.inPlace
        left.extra = "(sensitive IS NOT NULL OR unit IS NOT NULL) AND " + LibraryFilter.inPlace
        exportFiles(query: q, title: "Exporting \(store.filter.title)", organizeByDate: false, leftOutPrivate: left)
    }

    private func exportFiles(query: ItemQuery, title: String, organizeByDate: Bool, leftOutPrivate: ItemQuery? = nil, leftOutLabel: String = "private files or folder units", note: String = "", stripMetadata: Bool = false) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.message = stripMetadata
            ? "Export non-private photos in this list as JPEGs without location tags. First frame only, up to 4096 pixels. Videos and other files stay out."
            : "Copy files with original metadata, including locations. Private files and folder units stay out.\(note) For sharing, use Export › This List Without Locations."
        p.prompt = "Copy Here"
        guard p.runModal() == .OK, let dest = p.url else { return }
        let reader = store.reader
        jobs.runWithOutcome(title: title, store: store) { progress in
            let paths = try await reader.paths(query)
            var excludedCount = 0
            if let leftOutPrivate { excludedCount = try await reader.paths(leftOutPrivate).count }
            let excludedNote = excludedCount > 0 ? " Left out \(excludedCount.fileCountText) (\(leftOutLabel))." : ""
            guard !paths.isEmpty else {
                return (message: "Nothing to copy." + excludedNote, outcome: excludedCount > 0 ? .attention : .complete, warnings: [])
            }
            let fm = FileManager.default
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = .current
            var copied = 0, failed = 0
            var warnings: [String] = []
            var nextPhotoIndex = 1
            for start in stride(from: 0, to: paths.count, by: 200) {
                try Task.checkCancellation()
                let recs = await reader.records(Array(paths[start..<min(start + 200, paths.count)]))
                for r in recs {
                    try Task.checkCancellation()
                    let src = URL(fileURLWithPath: r.path)
                    guard SharePrivacy.eligible(r) else {
                        failed += 1
                        warnings.append("\(src.lastPathComponent): private or no longer available")
                        continue
                    }
                    guard fm.fileExists(atPath: r.path) else {
                        failed += 1
                        warnings.append("\(src.lastPathComponent): missing from disk")
                        continue
                    }
                    let folder: URL
                    if organizeByDate, let d = r.bestDate {
                        let y = cal.component(.year, from: d)
                        let m = String(format: "%02d", cal.component(.month, from: d))
                        folder = dest.appendingPathComponent("\(y)", isDirectory: true).appendingPathComponent(m, isDirectory: true)
                    } else if organizeByDate {
                        folder = dest.appendingPathComponent("Undated", isDirectory: true)
                    } else {
                        folder = dest
                    }
                    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
                    let target: URL
                    if stripMetadata {
                        var candidate: URL
                        repeat {
                            candidate = folder.appendingPathComponent("Photo-\(nextPhotoIndex).jpg")
                            nextPhotoIndex += 1
                        } while fm.fileExists(atPath: candidate.path)
                        target = candidate
                    } else {
                        var candidate = folder.appendingPathComponent(src.lastPathComponent)
                        if fm.fileExists(atPath: candidate.path) {
                            let stem = src.deletingPathExtension().lastPathComponent
                            let ext = src.pathExtension
                            var n = 2
                            repeat {
                                let name = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
                                candidate = folder.appendingPathComponent(name)
                                n += 1
                            } while fm.fileExists(atPath: candidate.path)
                        }
                        target = candidate
                    }
                    do {
                        if stripMetadata { try autoreleasepool { try SharePrivacy.writePhoto(r, to: target) } }
                        else { try fm.copyItem(at: src, to: target) }
                        copied += 1
                    } catch {
                        failed += 1
                        warnings.append("\(src.lastPathComponent): \(error.localizedDescription)")
                    }
                    progress(copied + failed, paths.count, src.lastPathComponent)
                }
            }
            await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([dest]) }
            let msg = "Copied \(copied.fileCountText) to \(dest.lastPathComponent)"
                + (failed > 0 ? " (\(failed) couldn't be copied)." : ".")
                + excludedNote
            return (message: msg, outcome: failed > 0 ? .attention : .complete, warnings: warnings)
        }
    }

    static func friendlyError(_ raw: String) -> String {
        if raw.contains("NSCocoaErrorDomain") && raw.contains("257") {
            return "Keepwise doesn't have permission to open that folder. Allow access in System Settings → Privacy & Security → Files and Folders, then try again."
        }
        if raw.lowercased().contains("database is locked") || raw.lowercased().contains("sqlite_busy") {
            return "Another Keepwise task is currently updating the library. Wait a moment and try again."
        }
        return raw
    }

    /// Streams every file in the current list (not just the loaded page) directly to disk as CSV, in the background.
    private func exportCSV() {
        let p = NSSavePanel()
        p.allowedContentTypes = [.commaSeparatedText]
        let details = NSButton(checkboxWithTitle: "Also include folders, places, people and descriptions", target: nil, action: nil)
        details.state = .off
        details.sizeToFit()
        p.accessoryView = details
        p.message = "Lists each file’s name, type, date, size and choice. Private files, and folders treated as one item, are always left out."
        p.nameFieldStringValue = "Keepwise - \(store.filter.title).csv"
        guard p.runModal() == .OK, let url = p.url else { return }
        let includeDetails = details.state == .on
        let reader = store.reader, q = store.currentQuery
        let loaded: [String]? = store.isTruncated ? nil : store.items.map(\.path)
        jobs.run("Exporting \(store.filter.title)", store: store) { ctx in
            let paths: [String]
            if let loaded { paths = loaded }
            else { paths = try await reader.paths(q) }
            let tmp = url.deletingLastPathComponent().appendingPathComponent(".keepwise-csv-\(UUID().uuidString).tmp")
            FileManager.default.createFile(atPath: tmp.path, contents: nil)
            let handle = try FileHandle(forWritingTo: tmp)
            defer { try? handle.close() }
            var exported = 0
            do {
                for start in stride(from: 0, to: paths.count, by: 500) {
                    try ctx.checkCancelled()
                    let recs = await reader.records(Array(paths[start..<min(start + 500, paths.count)]))
                    exported += recs.filter(SharePrivacy.eligible).count
                    var chunk = SharePrivacy.spreadsheet(recs, includeDetails: includeDetails) { $0.displayName }
                    if start > 0, let nl = chunk.firstIndex(of: "\r\n") { chunk = String(chunk[chunk.index(after: nl)...]) }
                    if let data = chunk.data(using: .utf8) { try handle.write(contentsOf: data) }
                    ctx.progress(min(start + 500, paths.count), paths.count, url.lastPathComponent)
                }
                try handle.close()
                if FileManager.default.fileExists(atPath: url.path) {
                    _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
                } else {
                    try FileManager.default.moveItem(at: tmp, to: url)
                }
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                throw error
            }
            await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            let leftOut = paths.count - exported
            return "Exported \(exported.fileCountText) to \(url.lastPathComponent)." + (leftOut > 0 ? " Left out \(leftOut.fileCountText) (private files or folder units)." : "")
        }
    }

    // MARK: move (gather → protection check → confirm → destination → move, all heavy steps off the main thread)

    private func prepareMove(_ req: MoveRequest) {
        let reader = store.reader
        let gather: @Sendable () async throws -> [String] = {
            switch req.source {
            case .paths(let p): return await reader.inPlace(p)
            case .query(var q):
                q.extra = LibraryFilter.inPlace
                return try await reader.paths(q)
            }
        }
        let show: @MainActor ([String], LibraryActions.Partition) -> Void = { paths, split in
            guard !paths.isEmpty else { store.showToast("Nothing eligible to move to Cleanup. Check for missing files, Keep choices or copies without a verified original."); return }
            moveChosen = nil; movePreview = MovePreview(split: split)
        }
        let wholeGroup = if case .query = req.source { true } else { false }
        if case .paths(let p) = req.source, p.count < 1000 {
            Task {
                do {
                    let paths = try await gather()
                    let split = try await Task.detached(priority: .userInitiated) { try MoveService.partition(paths, wholeGroup: false) }.value
                    show(paths, split)
                } catch { store.lastError = "\(error)" }
            }
            return
        }
        jobs.run("Checking which files can move", store: store) { ctx in
            let paths = try await gather()
            try ctx.checkCancelled()
            ctx.progress(0, 0, "\(paths.count.fileCountText): checking protection")
            let split = try MoveService.partition(paths, wholeGroup: wholeGroup)
            try ctx.checkCancelled()
            await show(paths, split)
            return ""   // the preview says it all
        }
    }

    private func performMove(targets: [String], to url: URL, includeProtected: Bool, fingerprints: [String: String], sizes: [String: Int64]) {
        let expected = targets.count
        guard expected > 0 else { return }
        MoveService.remember(url)
        let sameDrive: Bool = {
            guard let first = targets.first else { return false }
            let srcVol = try? URL(fileURLWithPath: first).resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
            let dstVol = try? (FileManager.default.fileExists(atPath: url.path) ? url : url.deletingLastPathComponent()).resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
            return srcVol != nil && srcVol == dstVol
        }()
        let beforeCount = store.folderStats.isEmpty ? store.totalCount : store.folderStats.reduce(0) { $0 + $1.files }
        let beforeBytes = store.folderStats.isEmpty ? (store.sizes[.all] ?? 0) : store.folderStats.reduce(Int64(0)) { $0 + $1.bytes }
        let store = self.store
        jobs.runWithOutcome(title: "Moving \(expected.fileCountText) to Cleanup", store: store) { progress in
            progress(0, 0, "to \(url.lastPathComponent)")
            let r = try MoveService.move(targets, to: url, includeProtected: includeProtected, fingerprints: fingerprints)
            let stopped = Task.isCancelled
            var failedFroms = Set<String>()
            var succeededFroms = Set<String>()
            if let log = r.log, let entries = try? LibraryActions.MoveLog.read(log) {
                for e in entries {
                    if e.failed != nil { failedFroms.insert(e.from) }
                    else { succeededFroms.insert(e.from) }
                }
                succeededFroms.subtract(failedFroms)
            }
            let movedBytes: Int64 = if !succeededFroms.isEmpty {
                succeededFroms.reduce(Int64(0)) { $0 + (sizes[$1] ?? 0) }
            } else if r.moved == targets.count {
                targets.reduce(Int64(0)) { $0 + (sizes[$1] ?? 0) }
            } else {
                0
            }
            let summary = CleanupSummary(
                destination: url,
                log: r.log,
                beforeCount: beforeCount,
                beforeBytes: beforeBytes,
                movedCount: r.moved,
                movedBytes: movedBytes,
                skippedCount: r.skipped,
                failures: r.failures,
                sameDrive: sameDrive,
                stopped: stopped
            )
            await MainActor.run {
                if r.moved > 0 || r.skipped > 0 || !r.failures.isEmpty {
                    cleanupSummary = summary
                }
            }
            var warnings = r.failures
            if r.skipped > 0 {
                warnings.insert("\(r.skipped.fileCountText) skipped (missing, protected, Keep, or changed since preview).", at: 0)
            }
            let outcome: JobOutcome = stopped ? .stopped : ((!r.failures.isEmpty || r.skipped > 0) ? .attention : .complete)
            let msg = (stopped ? "Stopped. " : "")
                + (r.moved == expected ? "Moved \(expected.fileCountText)" : "Moved \(r.moved.formatted()) of \(expected.fileCountText)") + " to \(url.lastPathComponent)."
                + (r.skipped > 0 ? " \(r.skipped.formatted()) stayed where \(r.skipped == 1 ? "it was" : "they were")." : "")
                + (!r.failures.isEmpty ? " \(r.failures.count.formatted()) couldn’t be moved." : "")
            return (message: msg, outcome: outcome, warnings: warnings)
        }
    }
}

/// Words beside a toolbar symbol while the window has room for them.
private struct ToolbarLabel: LabelStyle {
    let titled: Bool
    func makeBody(configuration: Configuration) -> some View {
        if titled { HStack(spacing: 6) { configuration.icon; configuration.title } } else { configuration.icon }
    }
}

/// Puts a move batch back where it came from (Activity & Recovery, Cleanup Summary, and toast Undo).
@MainActor func putBack(_ log: URL, store: LibraryStore, jobs: JobRunner) {
    jobs.runWithOutcome(title: "Putting files back", store: store) { progress in
        progress(0, 0, log.lastPathComponent)
        let result = try MoveService.undo(log)
        await ThumbnailStore.shared.forgetFailures()
        let stopped = Task.isCancelled
        let problems = result.failures + result.skipped
        let warnings = problems.map { "\(($0.path as NSString).lastPathComponent) — \($0.reason)" }
        let summary = (stopped ? "Stopped. " : "") + (result.restored == 0 ? "Nothing was put back." : "Put \(result.restored.fileCountText) back where \(result.restored == 1 ? "it was" : "they were").")
            + (problems.isEmpty ? "" : " \(problems.count.fileCountText) stayed in Cleanup.")
        // The result line at the top says how it went.
        await MainActor.run {
            if !problems.isEmpty {
                store.lastError = summary + "\n" + problems.prefix(12).map { "\($0.path) — \($0.reason)" }.joined(separator: "\n")
            }
        }
        let outcome: JobOutcome = stopped ? .stopped : (!problems.isEmpty ? .attention : .complete)
        return (message: summary, outcome: outcome, warnings: warnings)
    }
}

/// What the "Move to Cleanup" sheet is about.
struct MovePreview: Identifiable {
    let id = UUID()
    let split: LibraryActions.Partition
}

struct LibraryHeader: View {
    @Environment(LibraryStore.self) private var store
    @Binding var thumbSize: Double
    @AppStorage("groupSimilar") private var groupSimilar = true
    @AppStorage("simpleControls") private var simple = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // One row when there's room; otherwise the controls drop to a second row instead of being cut off.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .lastTextBaseline, spacing: 12) {
                    titleAndCount
                    Spacer(minLength: 8)
                    controls
                }
                VStack(alignment: .leading, spacing: 8) {
                    titleAndCount
                    FlowLayout(spacing: 10) { controls }
                }
            }
            if !store.search.isEmpty, store.filter != .all || store.scopeFolder != nil {
                HStack(spacing: 6) {
                    Text("Only looking in “\(store.filter == .all ? (store.scopeFolder.map { ($0 as NSString).lastPathComponent } ?? "") : store.filter.title)”.")
                        .foregroundStyle(.secondary)
                    Button("Search Everything") { store.filter = .all; store.scopeFolder = nil; store.showAllFolders() }.buttonStyle(.link)
                }
                .font(.system(size: Theme.sz(12.5)))
            }
            if let sub = store.filter.subtitle, store.search.isEmpty {
                Text(sub).font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if store.filter == .nearDuplicates {
                Toggle("Stack similar photos", isOn: $groupSimilar)
                    .onChange(of: groupSimilar) { store.selection = [] }
            }
            FilterBar()
            // The whole library's split, so only over the whole library.
            if !simple && Theme.scale <= 1.5 && store.filter == .all && store.search.isEmpty, store.refinements == SearchFilters() { SortingBar(height: 6) }
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 6)
    }

    private var titleAndCount: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                headerTitle
                headerCount
                if store.loading { ProgressView().controlSize(.mini) }
            }
            VStack(alignment: .leading, spacing: 4) {
                headerTitle
                HStack(spacing: 8) {
                    headerCount
                    if store.loading { ProgressView().controlSize(.mini) }
                }
            }
        }
    }

    private var headerTitle: some View {
        Text(store.search.isEmpty ? store.filter.title : "“\(store.search)”")
            .font(Theme.caption(24, weight: .bold))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
    }

    private var headerCount: some View {
        Text(countLine)
            .font(.system(size: Theme.sz(12.5)))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .help(store.isTruncated ? "Showing the first \(store.items.count.formatted()). Move, Export and Review-all act on all \(store.matchingTotal.formatted())." : "")
    }

    @ViewBuilder private var controls: some View {
        sortMenu
        HStack(spacing: 6) {
            Image(systemName: "square.grid.4x3.fill").font(.system(size: Theme.sz(10))).foregroundStyle(.secondary).accessibilityHidden(true)
            Slider(value: $thumbSize, in: 90...300).frame(width: 80).controlSize(.small)
                .accessibilityLabel("Thumbnail size")
            Image(systemName: "square.grid.2x2.fill").font(.system(size: Theme.sz(13))).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .help("Thumbnail size")
        if store.filter.offersCleanup && !store.items.isEmpty {
            let some = store.selection.count > 1
            Button(some ? "Move \(store.selection.count.formatted()) Selected…" : "Move to Cleanup…") {
                store.moveRequest = MoveRequest(source: some ? .paths(Array(store.selection)) : .query(store.currentQuery))
            }
            .scaledButton(12.5, prominent: store.filter == .verdict(.junk))
            .disabled(store.jobs?.running == true)
            .help("Shows what would move and asks first. Protected files are skipped, nothing is deleted, and you can put them back.")
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort by", selection: Binding(get: { store.sort }, set: { store.sort = $0 })) {
                ForEach(LibrarySort.menu + (store.filter == .expiring ? [LibrarySort.expiring] : [])) { s in
                    Text(s.rawValue).tag(s).help(s.help)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down")
                Text("Sort: \(store.sort.short)")
                Image(systemName: "chevron.down").font(.system(size: Theme.sz(9), weight: .semibold))
            }
            .font(.system(size: Theme.sz(12))).contentShape(Rectangle())
        }
        // Not .borderlessButton: that one keeps its size at every text size.
        .menuStyle(.button).buttonStyle(.plain).foregroundStyle(Theme.indigo)
        .fixedSize()
        .help(store.sort.help)
        .accessibilityLabel("Sort by \(store.sort.rawValue)")
    }

    private var countLine: String {
        let n = store.items.count
        var s = store.isTruncated ? "\(n.formatted()) of \(store.matchingTotal.fileCountText)" : n.fileCountText
        if store.search.isEmpty, store.refinements == SearchFilters(), let b = store.sizes[store.filter], b > 0 { s += " · \(b.bytesText)" }
        if store.selection.count > 1 { s += ", \(store.selection.count.formatted()) selected" }
        return s
    }
}

/// "Marked 312 for Cleanup — Undo". Disappears on its own after a few seconds.
struct ToastView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let t = store.toast {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.leaf)
                Text(t.text).font(.system(size: Theme.sz(12.5), weight: .medium)).lineLimit(2)
                if let title = t.actionTitle, let action = t.action {
                    Button(title) { store.toast = nil; action() }
                        .buttonStyle(.borderless).font(.system(size: Theme.sz(12.5), weight: .semibold)).foregroundStyle(Theme.indigo)
                }
                Button { store.toast = nil } label: {
                    Image(systemName: "xmark").font(.system(size: Theme.sz(10), weight: .bold))
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline))
            .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
            .padding(.bottom, 22)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            .id(t.id)
            .task(id: t.id) {
                VoiceOver.announce(t.text)
                try? await Task.sleep(for: .seconds(7))
                if store.toast?.id == t.id { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { store.toast = nil } }
            }
            .accessibilityElement(children: .contain)
        }
    }
}

struct JobBanner: View {
    @Environment(LibraryStore.self) private var store
    @State private var showingWarnings = false
    @Environment(JobRunner.self) private var jobs
    @State private var dismissed = false
    var body: some View {
        if jobs.running || !dismissed {
            Group {
                if jobs.running {
                    runningContent
                } else {
                    finishedContent
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
            .onChange(of: jobs.running) { if jobs.running { dismissed = false } }
        }
    }

    private var runningContent: some View {
        HStack(alignment: .top, spacing: 12) {
            ProgressView().controlSize(.small).padding(.top, 2)
            VStack(alignment: .leading, spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        runningStats
                        Spacer(minLength: 8)
                        runningDetail
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        FlowLayout(spacing: 8) { runningStats }
                        if !jobs.detail.isEmpty { runningDetail }
                    }
                }
                if jobs.indeterminate { ProgressView().progressViewStyle(.linear).tint(Theme.indigo) }
                else { ProgressView(value: jobs.fraction).progressViewStyle(.linear).tint(Theme.indigo) }
            }
            Button(jobs.cancelling ? "Stopping…" : "Stop") { jobs.cancel() }.disabled(jobs.cancelling)
        }
    }

    @ViewBuilder private var runningStats: some View {
        Text(jobs.cancelling ? "Stopping…" : jobs.title).font(.system(size: Theme.sz(12.5), weight: .semibold))
        if !jobs.indeterminate { Text("\(jobs.done.formatted()) of \(jobs.total.formatted())").font(Theme.data).foregroundStyle(.secondary) }
        if let eta = jobs.etaText { Text("· \(eta)").font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary) }
        if jobs.tokens > 0 { Text("\(jobs.tokens.formatted()) tokens").font(Theme.data).foregroundStyle(.tertiary) }
    }

    private var runningDetail: some View {
        Text(jobs.detail).font(.system(size: Theme.sz(11))).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
    }

    private var finishedContent: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                outcomeIcon
                Text(jobs.title).font(.system(size: Theme.sz(12.5))).lineLimit(3).fixedSize(horizontal: false, vertical: true).help(jobs.title)
                Spacer(minLength: 8)
                finishedActions
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    outcomeIcon
                    Text(jobs.title).font(.system(size: Theme.sz(12.5))).lineLimit(4).fixedSize(horizontal: false, vertical: true).help(jobs.title)
                    Spacer(minLength: 4)
                    dismissBannerButton
                }
                if !jobs.scanWarnings.isEmpty || jobs.canRetry {
                    FlowLayout(spacing: 8) {
                        warningsButton
                        retryButton
                    }
                }
            }
        }
    }

    @ViewBuilder private var outcomeIcon: some View {
        switch jobs.outcome {
        case .complete: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.leaf).accessibilityLabel("Complete")
        case .stopped: Image(systemName: "stop.circle").accessibilityLabel("Stopped")
        case .attention: Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.marigold).accessibilityLabel("Needs attention")
        case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.brick).accessibilityLabel("Failed")
        }
    }

    @ViewBuilder private var warningsButton: some View {
        if !jobs.scanWarnings.isEmpty {
            Button(jobs.scanWarnings.count == 1 ? "1 warning" : "\(jobs.scanWarnings.count.formatted()) warnings") { showingWarnings = true }
                .popover(isPresented: $showingWarnings) {
                    ScrollView {
                        Text(jobs.scanWarnings.joined(separator: "\n\n"))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .frame(minWidth: 320, idealWidth: 420, minHeight: 200, idealHeight: 260)
                    .textSizeRoot()
                }
        }
    }

    @ViewBuilder private var retryButton: some View {
        if jobs.canRetry { Button(jobs.outcome == .stopped ? "Continue" : "Retry") { jobs.retryScan(store: store) } }
    }

    private var dismissBannerButton: some View {
        Button { dismissed = true } label: {
            Image(systemName: "xmark").frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(.borderless)
            .accessibilityLabel("Dismiss")
    }

    @ViewBuilder private var finishedActions: some View {
        warningsButton
        retryButton
        dismissBannerButton
    }
}

struct EmptyLibraryView: View {
    @Environment(LibraryStore.self) private var store
    var onScan: () -> Void

    /// Lists that are a to-do: when empty, you're done with them.
    private var isTodo: Bool {
        switch store.filter {
        case .verdict(.review), .verdict(.junk), .verdict(.duplicate), .unanalysed, .issue, .toConfirm,
             .safeToClear, .needsEyes, .bigStale, .expiring, .missing: true
        default: false
        }
    }

    /// The next most useful list to open.
    private var next: LibraryFilter? {
        [LibraryFilter.needsEyes, .safeToClear, .verdict(.duplicate), .bigStale, .expiring, .toConfirm, .unanalysed]
            .first { $0 != store.filter && (store.counts[$0] ?? 0) > 0 }
    }

    var body: some View {
        VStack(spacing: 12) {
            if store.totalCount == 0 && (!store.folderStats.isEmpty || !store.offlineDrives.isEmpty || !store.hiddenFolders.isEmpty) {
                Image(systemName: store.offlineDrives.isEmpty ? "folder.badge.questionmark" : "externaldrive.badge.questionmark")
                    .font(.system(size: Theme.sz(36), weight: .light))
                    .foregroundStyle(Theme.indigo)
                Text("No folders visible").font(Theme.caption(22))
                Text(store.offlineDrives.isEmpty ? "Choose another folder or show folders you hid." : "Reconnect the drive to open originals, or browse saved previews.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button(store.offlineDrives.isEmpty ? "Show All Folders" : "Browse Saved Previews") {
                    store.scopeFolder = nil
                    if store.offlineDrives.isEmpty {
                        store.showAllFolders()
                    } else {
                        store.browseOfflinePreviews()
                    }
                    store.filter = .all
                }.mainButton()
                Button("Add Another Folder…", action: onScan)
            } else if store.totalCount == 0 {
                FirstRunView(onChoose: onScan)
            } else if store.refinements != SearchFilters() {
                Text("No matches for these filters").font(Theme.caption(20))
                Button("Clear Filters") { store.refinements = SearchFilters() }
            } else if !store.search.isEmpty {
                Image(systemName: "magnifyingglass").font(.system(size: Theme.sz(40), weight: .light)).foregroundStyle(.secondary)
                Text("Nothing matches “\(store.search)”").font(Theme.caption(20))
                if store.scopeFolder != nil || store.filter != .all || !store.hiddenFolders.isEmpty {
                    Button("Search Everything") { store.filter = .all; store.scopeFolder = nil; store.showAllFolders() }
                }
                Text("Search looks in descriptions, places, people, cameras, file names and text inside files. Try a simpler word.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 360)
            } else if isTodo {
                Image(systemName: "checkmark.seal").font(.system(size: Theme.sz(44), weight: .light)).foregroundStyle(Theme.leaf)
                Text("All caught up").font(Theme.caption(24, weight: .bold))
                Text("Nothing left in “\(store.filter.title)”.").foregroundStyle(.secondary)
                if let n = next { NextCard(filter: n).padding(.top, 14) }
            } else {
                Image(systemName: "checkmark.circle").font(.system(size: Theme.sz(40), weight: .light)).foregroundStyle(Theme.leaf)
                Text("Nothing here").font(Theme.caption(20))
                Text("No files are in “\(store.filter.title)” right now.").foregroundStyle(.secondary)
            }
        }
        .padding(store.isNew ? 0 : 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// "Up next" suggestion shown when a list is empty.
struct NextCard: View {
    @Environment(LibraryStore.self) private var store
    let filter: LibraryFilter
    var body: some View {
        Button { store.filter = filter } label: {
            HStack(spacing: 14) {
                Image(systemName: filter.symbol).font(.system(size: Theme.sz(20))).foregroundStyle(filter.tint).frame(width: Theme.sz(30))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Up next").font(.system(size: Theme.sz(10.5), weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                    Text(filter.title).font(Theme.caption(17)).fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 16)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(minWidth: 260, maxWidth: max(360, Theme.sz(300)))
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
    }
    private var detail: String {
        let n = store.counts[filter] ?? 0
        var s = "\(n.formatted()) \(n == 1 ? "file" : "files")"
        if let b = store.sizes[filter], b > 0 { s += " · \(b.bytesText)" }
        return s
    }
}


/// The right-hand panel: details of the selected file. Has its own ✕ to close it and a draggable left edge.
struct DetailsPanel: View {
    @AppStorage("showInspector") private var showInspector = true
    @AppStorage("inspectorWidth") private var savedWidth: Double = 360
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The most it may take, so the photos always keep a usable width.
    let maxWidth: CGFloat
    @State private var dragStart: Double?
    @State private var liveWidth: Double?

    var body: some View {
        let w = min(max(liveWidth ?? savedWidth, 260), Double(maxWidth))
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sidebar.right").font(.system(size: Theme.sz(11))).foregroundStyle(.tertiary)
                Text("Details").font(.system(size: Theme.sz(12), weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showInspector = false } } label: {
                    Image(systemName: "xmark").font(.system(size: Theme.sz(10.5), weight: .bold))
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Close the details panel. Bring it back with the Details button or ⌥⌘I.")
                .accessibilityLabel("Close details panel")
            }
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
            .frame(minHeight: 36)
            Divider()
            InspectorView()
        }
        .frame(width: w)
        .frame(maxHeight: .infinity)
        .background(Theme.panel)
        .overlay(alignment: .leading) {
            // Hairline divider with a wider invisible grip for resizing.
            Rectangle().fill(Theme.hairline).frame(width: 1)
                .overlay {
                    Color.clear.frame(width: 9).contentShape(Rectangle())
                        .pointerStyle(.frameResize(position: .leading))
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { v in
                                if dragStart == nil { dragStart = w }
                                liveWidth = min(560, max(260, (dragStart ?? w) - v.translation.width))
                            }
                            .onEnded { _ in
                                if let liveWidth { savedWidth = liveWidth }
                                liveWidth = nil
                                dragStart = nil
                            })
                        .accessibilityHidden(true)
                }
        }
    }
}
