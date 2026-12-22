import SwiftUI
import AppKit
import KeepwiseCore

@main
struct KeepwiseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var store = LibraryStore()
    @State private var jobs = JobRunner()
    @State private var work = BackgroundWork()

    init() { Self.carryOverSettings() }

    /// Settings saved by the app before it was renamed (bundle id com.divyansh.photosense) are copied over once.
    static func carryOverSettings() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "carriedOverLegacySettings") else { return }
        if let old = d.persistentDomain(forName: Keepwise.Legacy.bundleID) {
            for (k, v) in old where d.object(forKey: k) == nil { d.set(v, forKey: k) }
        }
        d.set(true, forKey: "carriedOverLegacySettings")
    }

    /// The Go menu, in sidebar order: ⌘1 to ⌘8.
    private static let places: [LibraryFilter] = [.overview, .all, .needsEyes, .verdict(.duplicate), .nearDuplicates, .verdict(.junk), .peopleMap, .paperwork]
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        // One window: a folder opened from Finder or the Dock joins it instead of opening another.
        Window("Keepwise", id: "main") {
            ContentView()
                .welcomeGuide()
                .aiSetup()
                .environment(store)
                .environment(jobs)
                .environment(work)
                .frame(minWidth: 820, minHeight: 560)
                .textSizeRoot()
                .shortcutGuide()
                .task { Updater.shared.start() }
        }
        .defaultSize(width: 1240, height: 780)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { openWindow(id: "update"); Updater.shared.check() }
            }
            CommandGroup(after: .newItem) {
                Button("Add Folder…") { NotificationCenter.default.post(name: .scanFolder, object: nil) }
                    .keyboardShortcut("o")
                    .disabled(jobs.running)
                Button("What’s in This Folder…") { if let f = store.scopeFolder { store.describing = FolderNoteRequest(path: f) } }
                    .disabled(store.scopeFolder == nil || store.reviewOpen)
                Button("Check for New Files") { jobs.checkForNewFiles(store: store) }
                    .keyboardShortcut("r")
                    .disabled(jobs.running || store.isNew)
                Button("Check All Ticked Folders with AI…") { jobs.analyze(store: store, whole: true) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(jobs.running || store.config.localOnly || store.isNew)
                Divider()
                Button("Export List as Spreadsheet (CSV)…") { NotificationCenter.default.post(name: .exportCSV, object: nil) }
                    .keyboardShortcut("e")
                    .disabled(store.filter == .overview || store.filter == .peopleMap || store.items.isEmpty)
                Button(store.selection.isEmpty ? "Move This List to Cleanup…" : "Move \(store.selection.count.fileCountText) to Cleanup…") { NotificationCenter.default.post(name: .moveList, object: nil) }
                    .disabled(jobs.running || store.filter == .overview || store.filter == .peopleMap || (store.selection.isEmpty && store.items.isEmpty))
            }
            CommandGroup(after: .textEditing) {
                Button("Find…") { NotificationCenter.default.post(name: .findFiles, object: nil) }
                    .keyboardShortcut("f").disabled(store.isNew || store.reviewOpen)
                Button("Save as a Search…") { NotificationCenter.default.post(name: .saveSearch, object: nil) }
                    .disabled(store.filter == .overview || store.filter == .peopleMap || store.reviewOpen)
            }
            CommandGroup(after: .sidebar) {
                Button("Show or Hide Details Panel") { NotificationCenter.default.post(name: .toggleInspector, object: nil) }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Divider()
                Button("Bigger Text") { TextSize.change(by: 1) }.keyboardShortcut("+", modifiers: .command)
                Button("Smaller Text") { TextSize.change(by: -1) }.keyboardShortcut("-", modifiers: .command)
                Button("Standard Text Size") { TextSize.reset() }.keyboardShortcut("0", modifiers: .command)
            }
            CommandGroup(replacing: .help) {
                Button("Keyboard Shortcuts") { NotificationCenter.default.post(name: .shortcutGuide, object: nil) }
                    .keyboardShortcut("/", modifiers: [.command, .shift])
                Button("Practice Review") { NotificationCenter.default.post(name: .practiceReview, object: nil) }
                Button("Welcome Guide") { NotificationCenter.default.post(name: .showWelcome, object: nil) }
            }
            CommandMenu("Go") {
                ForEach(Array(Self.places.enumerated()), id: \.offset) { i, f in
                    Button(f.title) { store.filter = f }
                        .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
                }
                .disabled(store.isNew || store.reviewOpen)
                Divider()
                Button("Activity & Recovery") { openWindow(id: "activity") }.keyboardShortcut("a", modifiers: [.command, .option])
                Button("AI Usage") { openWindow(id: "usage") }
            }
            CommandMenu("Choice") {
                Button("Keep") { store.setVerdict(.keep, for: store.selection) }.keyboardShortcut("k", modifiers: .command)
                    .disabled(store.selection.isEmpty || store.reviewOpen)
                Button("Mark for Cleanup") { store.setVerdict(.junk, for: store.selection) }.keyboardShortcut("j", modifiers: .command)
                    .disabled(store.selection.isEmpty || store.reviewOpen)
                Button("Decide Later") { store.setVerdict(.review, for: store.selection) }.keyboardShortcut("u", modifiers: .command)
                    .disabled(store.selection.isEmpty || store.reviewOpen)
                Button("Document") { store.setVerdict(.document, for: store.selection) }.keyboardShortcut("d", modifiers: [.command, .shift])
                    .disabled(store.selection.isEmpty || store.reviewOpen)
                Divider()
                Button("Clear My Choice") { store.setVerdict(nil, for: store.selection) }
                    .disabled(store.selection.isEmpty || store.reviewOpen)
            }
        }

        Window("Activity & Recovery", id: "activity") {
            ActivityView().environment(store).environment(jobs).environment(work).frame(minWidth: 720, minHeight: 500).textSizeRoot()
        }

        Window("AI Usage", id: "usage") {
            UsageView().environment(store).environment(jobs).frame(minWidth: 620, minHeight: 480).textSizeRoot()
        }
        .defaultSize(width: 900, height: 760)

        Window("Software Update", id: "update") {
            UpdateView().frame(minWidth: 460, idealWidth: 520, minHeight: 220, idealHeight: 420).textSizeRoot()
        }
        .defaultSize(width: 520, height: 420)
        .commandsRemoved()

        Settings {
            SettingsView().environment(store).frame(minWidth: 660, idealWidth: 700, minHeight: 540, idealHeight: 600).textSizeRoot()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static weak var activeJobs: JobRunner?
    /// Folders dropped on the Dock icon before the window was ready.
    @MainActor static var waitingFolders: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    /// Drop a folder on the Dock icon, or use Open With ▸ Keepwise, to add it.
    @MainActor func application(_ application: NSApplication, open urls: [URL]) {
        Self.waitingFolders += urls.filter(\.hasDirectoryPath)
        NotificationCenter.default.post(name: .openFolders, object: nil)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let jobs = Self.activeJobs, jobs.running else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Keepwise is still working"
        alert.informativeText = "\(jobs.title) isn’t finished. If you stop now, what is done so far is kept, and you can start it again later."
        alert.addButton(withTitle: "Keep Working")
        alert.addButton(withTitle: "Stop and Quit")
        if alert.runModal() == .alertSecondButtonReturn {
            jobs.cancel()
            return .terminateNow
        }
        return .terminateCancel
    }
    @MainActor func applicationWillTerminate(_ notification: Notification) {
        Updater.shared.installOnQuit()
        AppRestart.reopenIfWanted()
    }
}

extension Notification.Name {
    static let openFolders = Notification.Name("Keepwise.openFolders")
    static let findFiles = Notification.Name("Keepwise.findFiles")
    static let saveSearch = Notification.Name("Keepwise.saveSearch")
    static let openAISettings = Notification.Name("Keepwise.openAISettings")
    static let practiceReview = Notification.Name("Keepwise.practiceReview")
    static let shortcutGuide = Notification.Name("Keepwise.shortcutGuide")
    static let scanFolder = Notification.Name("Keepwise.scanFolder")
    /// A photo was clicked: bring the details panel back if it was hidden.
    static let showDetails = Notification.Name("Keepwise.showDetails")
    static let showWelcome = Notification.Name("Keepwise.showWelcome")
    static let setUpAI = Notification.Name("Keepwise.setUpAI")
    static let toggleInspector = Notification.Name("Keepwise.toggleInspector")
    static let exportCSV = Notification.Name("Keepwise.exportCSV")
    static let moveList = Notification.Name("Keepwise.moveList")
}
